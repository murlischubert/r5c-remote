import AppKit
import SwiftUI
import Testing
import WebKit
@testable import R5CRemote

/// The pieces of the app on the project page can be tried there, so they have to say what the app says.
@MainActor
@Test func theProjectPageShowsWhatTheAppDoes() throws {
    let docs = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../docs").standardizedFileURL
    let script = try String(contentsOf: docs.appending(path: "page.js"), encoding: .utf8), page = try String(contentsOf: docs.appending(path: "index.html"), encoding: .utf8)
    let model = try AppModel(defaults: temporaryDefaults()), items = model.paletteItems(openWindow: { _ in })
    let answers = script.matches(of: /'?(?<word>[a-z ]+)'?: \[(?<found>\[.+?\])\](?=[, ])/)
    #expect(answers.count == 4)
    for answer in answers {
        let shown = answer.found.matches(of: /'([^']+)', '([^']+)'/).map { [String($0.1), String($0.2)] }
        let found = PaletteItem.matches(String(answer.word).trimmingCharacters(in: .whitespaces), in: items).map { [$0.title, $0.shortcut.isEmpty ? "Workflow" : $0.shortcut] }
        #expect(shown == found, "\(answer.word): \(found)")
        #expect(page.contains(">\(answer.word.trimmingCharacters(in: .whitespaces))</button>"))
    }
    #expect(page.contains("<h2>Fifteen answers.</h2>") && Workflow.allCases.count { $0 != .everything } == 15)
}

/// Loads the real help pages and jumps to the topic of an error message.
@MainActor
@Test(arguments: HelpTopic.allCases)
func helpOpensAtTheTopic(topic: HelpTopic) async throws {
    _ = NSApplication.shared
    let docs = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../docs").standardizedFileURL
    let host = NSHostingView(rootView: HelpView(topic: topic, folder: docs))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    func find(_ view: NSView) -> WKWebView? { view as? WKWebView ?? view.subviews.lazy.compactMap(find).first }
    try await eventually("web view") { find(host) != nil }
    let page = try #require(find(host))
    try await eventually("page loaded") { !page.isLoading && page.title == "R5C Remote Help" }
    // Polled instead of waiting for a redraw, which never comes while the window is hidden or the display sleeps.
    let deadline = ContinuousClock.now + .seconds(10)
    var state: [Bool]?
    repeat {
        state = try await page.evaluateJavaScript("""
            (() => {
              const top = document.getElementById('\(topic.rawValue)').getBoundingClientRect().top;
              return [document.documentElement.classList.contains('in-app'), getComputedStyle(document.querySelector('.top')).display === 'none', top > -5 && top < innerHeight];
            })()
            """) as? [Bool]
        if state == [true, true, true] { return }
        try await Task.sleep(for: .milliseconds(50))
    } while ContinuousClock.now < deadline
    Issue.record("in-app style, hidden header, topic visible: \(String(describing: state))")
}
