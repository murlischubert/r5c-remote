import CameraCore
import Foundation

public protocol HelperTransport: Sendable {
    func send(_ request: HelperRequest, timeout: Duration) async throws -> (reply: HelperReply, payload: Data)
    /// Ends the helper after the current request, so it can release the camera properly. Returns when it has quit.
    func finish() async
}

/// Runs the USB helper as a child process. A camera that stops responding can block libusb forever,
/// so a request that takes too long ends the helper instead of the app.
public final class HelperProcess: HelperTransport, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let grace: Duration
    private let captureGrace: Duration
    private let exited = DispatchGroup()
    /// Serializes requests. A timeout therefore only counts from when its request is actually sent.
    private let queue = DispatchQueue(label: "r5c.usb.helper", qos: .userInitiated)
    private let watchdog = DispatchQueue(label: "r5c.usb.watchdog", qos: .userInitiated)
    private let lock = NSLock()
    private var timedOut = false
    private var isFinished = false
    private var isCapturing = false

    /// `grace` is how long the helper may take to complete a request and close the camera after `finish`.
    /// A running exposure gets `captureGrace`, which covers the longest timed exposure of 30 seconds.
    public init(executable: URL, arguments: [String] = [], grace: Duration = .seconds(5), captureGrace: Duration = .seconds(40)) throws {
        self.grace = grace
        self.captureGrace = captureGrace
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.terminationHandler = { [exited] _ in exited.leave() }
        // Writing to a helper that has quit must be an error, not a signal that ends the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        exited.enter()
        do { try process.run() } catch {
            exited.leave()
            throw error
        }
    }

    deinit { beginFinishing() }

    public func send(_ request: HelperRequest, timeout: Duration) async throws -> (reply: HelperReply, payload: Data) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try self.exchange(request, timeout: timeout) }) }
        }
    }

    private func exchange(_ request: HelperRequest, timeout: Duration) throws -> (reply: HelperReply, payload: Data) {
        guard !lock.withLock({ isFinished }) else { throw CameraError.notConnected }
        let expiry = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.timedOut = true }
            Self.kill(self.process)
        }
        watchdog.asyncAfter(deadline: .now() + timeout / .seconds(1), execute: expiry)
        lock.withLock { isCapturing = request == .capture }
        defer {
            expiry.cancel()
            lock.withLock { isCapturing = false }
        }
        do {
            try HelperFraming.write(request, to: input.fileHandleForWriting)
            let answer = try HelperFraming.read(HelperReply.self, from: output.fileHandleForReading)
            return (answer.message, answer.payload)
        } catch {
            Self.kill(process)
            throw CameraError.connectionLost(lock.withLock { timedOut } ? "The camera stopped responding." : "The USB helper quit unexpectedly.")
        }
    }

    public func finish() async {
        beginFinishing()
        await withCheckedContinuation { done in exited.notify(queue: watchdog) { done.resume() } }
    }

    /// The helper closes the camera and quits when its input ends. Cutting it off in the middle of a transfer
    /// can leave the camera blocked until the battery is removed (libgphoto2 pull request 1490), so that only
    /// happens if it does not finish in time.
    private func beginFinishing() {
        let (wasFinished, limit) = lock.withLock {
            defer { isFinished = true }
            return (isFinished, isCapturing ? captureGrace : grace)
        }
        guard !wasFinished else { return }
        queue.async { [input] in try? input.fileHandleForWriting.close() }
        watchdog.asyncAfter(deadline: .now() + limit / .seconds(1)) { [process] in Self.kill(process) }
    }

    private static func kill(_ process: Process) {
        if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
    }
}
