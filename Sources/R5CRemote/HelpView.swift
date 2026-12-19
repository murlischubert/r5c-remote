import SwiftUI
import WebKit

/// Shows the same pages as the project website, from the copy inside the app.
struct HelpView: View {
    var topic: HelpTopic?
    var folder = Bundle.main.resourceURL?.appending(path: "docs")

    var body: some View {
        if let folder, FileManager.default.fileExists(atPath: folder.appending(path: "help/index.html").path) {
            HelpPage(folder: folder, topic: topic)
        } else {
            ContentUnavailableView("Help Not Included", systemImage: "questionmark.circle", description: Text("Build the app with scripts/build-app.sh to include the help pages."))
        }
    }
}

private struct HelpPage: NSViewRepresentable {
    let folder: URL
    let topic: HelpTopic?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // Hides the website's header and footer.
        configuration.userContentController.addUserScript(WKUserScript(source: "document.documentElement.classList.add('in-app')",
                                                                       injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = NSColor(white: 0.086, alpha: 1)
        show(in: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.topic != topic { show(in: view, coordinator: context.coordinator) }
    }

    private func show(in view: WKWebView, coordinator: Coordinator) {
        coordinator.topic = topic
        let page = folder.appending(path: "help/index.html")
        let target = topic.flatMap { URL(string: page.absoluteString + "#" + $0.rawValue) } ?? page
        view.loadFileURL(target, allowingReadAccessTo: folder)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var topic: HelpTopic?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, !url.isFileURL else { return .allow }
            NSWorkspace.shared.open(url)
            return .cancel
        }
    }
}
