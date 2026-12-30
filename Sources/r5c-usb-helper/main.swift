import Foundation
import GPhotoBridge
import USBLink

// Replies use a private copy of stdout, so stray prints from libraries cannot corrupt them.
let replies = FileHandle(fileDescriptor: dup(STDOUT_FILENO))
dup2(STDERR_FILENO, STDOUT_FILENO)

// If the app dies during a request, the helper must still get to close the camera.
signal(SIGPIPE, SIG_IGN)

// The finished app brings its own camera driver. Without it, as in tests, the installed libgphoto2 is used.
if let folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().appending(path: "PlugIns"),
   FileManager.default.fileExists(atPath: folder.path) {
    setenv("CAMLIBS", folder.appending(path: "camlibs").path, 1)
    setenv("IOLIBS", folder.appending(path: "iolibs").path, 1)
}

// The app says where photos wait that the camera does not keep.
let session = GPhotoSession(waitingRoom: CommandLine.arguments.dropFirst().first.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? WaitingRoom.standard)

/// Waits for the next request. If none comes while the release is held down, the app has a problem, so the helper lets go itself,
/// and tries again until the camera reacts.
@MainActor func nextRequest() -> HelperRequest? {
    while let deadline = session.releaseDeadline {
        var input = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        // Rounded up, so that the time has really passed afterwards.
        let left = max(0, (deadline - .now) / .milliseconds(1)) + 2
        guard poll(&input, 1, Int32(min(left, Double(Int32.max)))) == 0 else { break }
        session.releaseOverdue()
    }
    return try? HelperFraming.read(HelperRequest.self, from: .standardInput).message
}

// Ends when the app closes the pipe, also if the app crashes.
while let request = nextRequest() {
    let (reply, payload) = session.handle(request)
    do { try HelperFraming.write(reply, payload: payload, to: replies) } catch { break }
}
session.close()
