import CameraCore
import Foundation
import os
import Testing
@testable import R5CRemote

@Test func versionsAreComparedPartByPart() throws {
    let versions = ["0.6.1", "v0.6.1", "0.7", "0.10.0", "1.0.0"].map(AppVersion.init)
    #expect(versions.map { $0?.description } == ["0.6.1", "0.6.1", "0.7.0", "0.10.0", "1.0.0"])
    let small = try #require(AppVersion("0.9.0")), large = try #require(AppVersion("0.10.0"))
    #expect(small < large && AppVersion("0.6.1") == AppVersion("v0.6.1") && !(large < small))
    // Pre-releases, signs, spaces and missing parts are no versions, so they are never offered.
    for text in ["0.7.0-beta", "+0.7.0", "0.7.0 ", "7", "0..1", "", "v", "0.7.0.1", "１.0.0"] { #expect(AppVersion(text) == nil, "\(text)") }
}

@Test func onlyPublishedReleasesCount() throws {
    func release(_ tag: String, draft: Bool = false, prerelease: Bool = false) -> Data {
        Data(#"{"tag_name": "\#(tag)", "name": "R5C Remote", "draft": \#(draft), "prerelease": \#(prerelease), "html_url": "https://example.com/elsewhere"}"#.utf8)
    }
    #expect(try UpdateCheck.version(from: release("v0.7.0")).description == "0.7.0")
    for data in [release("v0.7.0", draft: true), release("v0.7.0", prerelease: true), release("latest"), Data("<html>".utf8)] {
        #expect(throws: UpdateCheck.Failure.unreadable) { try UpdateCheck.version(from: data) }
    }
    // Tags in another form still count, and the download is never a link from the answer, nor a page made from the tag.
    for tag in ["0.7.0", "v0.7", "v0.07.0"] { #expect(try UpdateCheck.version(from: release(tag)).description == "0.7.0", "\(tag)") }
    let update = AvailableUpdate(version: try #require(AppVersion("v0.7")), running: try #require(AppVersion("0.6.1")))
    #expect(update.page.absoluteString == "https://github.com/murlischubert/r5c-remote/releases/latest")
}

@Test func canonToolsAreFoundAmongProcesses() {
    let processes = ["launchd", "EOSWebcamService", "EOS Utility 3", "EOS Webcam Utili", "Finder", "EOS VR Utility", "Photos"]
    #expect(CameraTakers.canonTools(in: processes) == ["EOS Utility", "EOS Webcam Utility"])
    #expect(CameraTakers.warning(for: []) == nil)
    let warning = CameraTakers.warning(for: ["EOS Webcam Utility"]) ?? ""
    #expect(warning.contains("needs no Canon software") && warning.contains("Login Items & Extensions"))
    // The kernel's list of processes is readable and has this test in it.
    #expect(CameraTakers.processNames().contains(String(ProcessInfo.processInfo.processName.prefix(16))))
}

/// Asks GitHub once, for a developer: R5C_NETWORK=1 swift test --filter realReleasesAreRead
@Test(.enabled(if: ProcessInfo.processInfo.environment["R5C_NETWORK"] == "1")) func realReleasesAreRead() async throws {
    let latest = try await UpdateCheck.fetchLatest()
    #expect(latest >= AppVersion("0.6.0")!)
}

@MainActor
@Suite(.serialized)
struct UpdateTests {
    private let defaults: UserDefaults
    private let model: AppModel
    private let asked = OSAllocatedUnfairLock(initialState: 0)

    init() throws {
        defaults = try temporaryDefaults()
        model = try AppModel(defaults: defaults)
        model.runningVersion = AppVersion("0.6.1")
    }

    /// Counts the questions to GitHub from zero again.
    private func answer(_ result: Result<String, UpdateCheck.Failure>, delay: Duration = .zero) {
        asked.withLock { $0 = 0 }
        model.fetchLatestVersion = { [asked] in
            asked.withLock { $0 += 1 }
            try await Task.sleep(for: delay)
            return try AppVersion(result.get())!
        }
    }

    /// Turned on without the first check that the switch starts.
    private func turnOn() { defaults.set(true, forKey: "checksForUpdates") }

    private func checked(_ count: Int = 1) async throws {
        try await eventually("checked") { asked.withLock { $0 } == count && !model.isCheckingForUpdates }
    }

    @Test func nothingIsAskedUnlessTurnedOn() async throws {
        answer(.success("0.7.0"))
        #expect(!model.checksForUpdates)
        model.checkForUpdatesIfDue()
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.withLock { $0 } == 0 && model.availableUpdate == nil)
    }

    /// Found by itself, a new version is a note in the top bar, never a question in the middle of the work.
    @Test func turnedOnItLooksOnceADayAndOnlyLeavesANote() async throws {
        answer(.success("0.7.0"))
        var time = Date(timeIntervalSince1970: 2_000_000_000)
        model.now = { time }
        model.checksForUpdates = true
        try await checked()
        #expect(model.availableUpdate?.version.description == "0.7.0" && model.availableUpdate?.running.description == "0.6.1")
        #expect(model.updateNotice == nil && model.notice == nil && model.errorText == nil)
        time += 23 * 3600
        model.checkForUpdatesIfDue()
        try await Task.sleep(for: .milliseconds(100))
        #expect(asked.withLock { $0 } == 1)
        time += 2 * 3600
        model.checkForUpdatesIfDue()
        try await checked(2)
        // A clock that was ahead once must not stop the checks.
        time -= 30 * 24 * 3600
        model.checkForUpdatesIfDue()
        try await checked(3)
    }

    /// The packaged version must stay quiet while it is itself the latest release.
    @Test func theSameOrAnOlderVersionIsNoUpdate() async throws {
        turnOn()
        for latest in ["0.6.1", "0.6.0"] {
            answer(.success(latest))
            model.checkForUpdates(manually: false)
            try await checked()
            #expect(model.availableUpdate == nil && model.updateNotice == nil && model.notice == nil)
        }
        // Asked for, it says so.
        model.checkForUpdates(manually: true)
        try await eventually("answered") { model.notice != nil }
        #expect(model.notice?.title == "R5C Remote is up to date" && model.notice?.text.contains("0.6.1") == true)
    }

    @Test func failuresAreQuietUnlessAskedFor() async throws {
        turnOn()
        answer(.failure(.unreachable))
        model.checkForUpdates(manually: false)
        try await checked()
        #expect(model.notice == nil && model.errorText == nil)
        // Without internet, the next hour is tried, not the next day.
        #expect(defaults.object(forKey: "lastUpdateCheck") == nil)
        // A refusal by GitHub is not asked again every hour.
        answer(.failure(.refused(403)))
        model.checkForUpdates(manually: false)
        try await checked()
        #expect(defaults.object(forKey: "lastUpdateCheck") != nil && model.notice == nil)
        answer(.failure(.unreachable))
        model.checkForUpdates(manually: true)
        try await eventually("answered") { model.notice != nil }
        #expect(model.notice?.title == "Could not check for updates" && model.notice?.text.contains("internet") == true)
    }

    /// The answer to the menu never covers another question; it waits in the status line.
    @Test func answersDoNotCoverOtherQuestions() async throws {
        answer(.success("0.6.1"))
        model.notice = ("Series", "Please check the camera")
        model.checkForUpdates(manually: true)
        try await checked()
        #expect(model.notice?.title == "Series" && model.status.contains("up to date"))
        // A newer version found then is a note, not a second question.
        answer(.success("0.7.0"))
        model.checkForUpdates(manually: true)
        try await checked()
        #expect(model.updateNotice == nil && model.availableUpdate?.version.description == "0.7.0" && model.status.contains("0.7.0"))
    }

    @Test func skippedVersionsAreOnlyShownWhenAsked() async throws {
        turnOn()
        answer(.success("0.7.0"))
        model.checkForUpdates(manually: false)
        try await checked()
        let update = try #require(model.availableUpdate)
        model.skip(update)
        #expect(model.availableUpdate == nil && defaults.string(forKey: "availableUpdate") == nil)
        model.checkForUpdates(manually: false)
        try await checked(2)
        #expect(model.availableUpdate == nil)
        // A newer one comes back.
        answer(.success("0.7.1"))
        model.checkForUpdates(manually: false)
        try await checked()
        #expect(model.availableUpdate?.version.description == "0.7.1" && model.updateNotice == nil)
        // Asked for, even the skipped one is shown.
        answer(.success("0.7.0"))
        model.checkForUpdates(manually: true)
        try await eventually("shown when asked") { model.updateNotice?.version.description == "0.7.0" }
        let opened = OSAllocatedUnfairLock(initialState: [URL]())
        model.openExternally = { url in opened.withLock { $0.append(url) } }
        model.showNews(of: try #require(model.updateNotice))
        #expect(opened.withLock { $0.map(\.absoluteString) } == ["https://github.com/murlischubert/r5c-remote/releases/latest"])
    }

    /// Skipped stays skipped in the top bar, also after asking by the menu, which still names the version.
    @Test func skippedVersionsStayOutOfTheTopBar() async throws {
        turnOn()
        answer(.success("0.7.0"))
        model.checkForUpdates(manually: false)
        try await checked()
        model.skip(try #require(model.availableUpdate))
        model.checkForUpdates(manually: true)
        try await eventually("shown when asked") { model.updateNotice?.version.description == "0.7.0" }
        model.updateNotice = nil
        #expect(model.availableUpdate == nil && defaults.string(forKey: "availableUpdate") == nil)
        // Over another question, the status line says that it was skipped, instead of pointing at a note that is not there.
        model.notice = ("Series", "Please check the camera")
        model.checkForUpdates(manually: true)
        try await eventually("answered") { model.status.contains("skipped") }
        #expect(model.availableUpdate == nil && model.notice?.title == "Series")
    }

    /// Without the daily check nothing keeps a note up to date, so it is not kept across launches.
    @Test func withoutTheDailyCheckTheNoteIsNotKept() async throws {
        answer(.success("0.7.0"))
        model.checkForUpdates(manually: true)
        try await eventually("shown") { model.updateNotice != nil }
        #expect(model.availableUpdate?.version.description == "0.7.0" && defaults.string(forKey: "availableUpdate") == nil)
        // Also a note kept by an earlier version is not shown again while the check is off.
        defaults.set("0.7.0", forKey: "availableUpdate")
        let next = try AppModel(defaults: defaults)
        next.runningVersion = AppVersion("0.6.1")
        next.restoreAvailableUpdate()
        #expect(next.availableUpdate == nil && defaults.string(forKey: "availableUpdate") == nil)
    }

    /// Turned off and on again within a day, it looks at once, so a known version is not hidden until the next day.
    @Test func turningOnAgainLooksAtOnce() async throws {
        answer(.success("0.7.0"))
        let time = Date(timeIntervalSince1970: 2_000_000_000)
        model.now = { time }
        model.checksForUpdates = true
        try await checked()
        #expect(model.availableUpdate?.version.description == "0.7.0")
        model.checksForUpdates = false
        #expect(model.availableUpdate == nil)
        answer(.success("0.7.0"))
        model.checksForUpdates = true
        try await checked()
        #expect(model.availableUpdate?.version.description == "0.7.0" && defaults.string(forKey: "availableUpdate") == "0.7.0")
    }

    /// Turned off while GitHub answers, nothing is shown, and an earlier note goes.
    @Test func turningOffEndsTheNotes() async throws {
        turnOn()
        answer(.success("0.7.0"))
        model.checkForUpdates(manually: false)
        try await checked()
        #expect(model.availableUpdate != nil)
        answer(.success("0.8.0"), delay: .milliseconds(300))
        model.checksForUpdates = true
        defaults.removeObject(forKey: "lastUpdateCheck")
        model.checkForUpdatesIfDue()
        model.checksForUpdates = false
        #expect(model.availableUpdate == nil)
        try await checked()
        #expect(model.availableUpdate == nil && defaults.string(forKey: "availableUpdate") == nil)
    }

    /// A note found just before quitting is still there at the next launch, until this version is as new.
    @Test func notesLastAcrossLaunches() async throws {
        turnOn()
        answer(.success("0.7.0"))
        model.checkForUpdates(manually: false)
        try await checked()
        let next = try AppModel(defaults: defaults)
        next.runningVersion = AppVersion("0.6.1")
        next.restoreAvailableUpdate()
        #expect(next.availableUpdate?.version.description == "0.7.0")
        let updated = try AppModel(defaults: defaults)
        updated.runningVersion = AppVersion("0.7.0")
        updated.restoreAvailableUpdate()
        #expect(updated.availableUpdate == nil && defaults.string(forKey: "availableUpdate") == nil)
    }

    @Test func runningCanonToolsAreNamedBeforeUSB() {
        model.runningProcesses = { ["EOSWebcamService", "Finder"] }
        model.select(connection: .usbPhoto)
        #expect(model.isConfirmingUSB && model.usbWarning?.hasPrefix("EOS Webcam Utility is running.") == true)
        model.isConfirmingUSB = false
        model.runningProcesses = { ["Finder"] }
        model.select(connection: .usbPhoto)
        #expect(model.usbWarning == nil)
        model.isConfirmingUSB = false
        model.runningProcesses = { ["EOS Utility 3"] }
        model.report(CameraError.inUse)
        #expect(model.errorText?.hasPrefix("EOS Utility") == true)
    }
}
