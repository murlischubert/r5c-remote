import AppKit
import BrowserRemote
import CameraCore
import SwiftUI
import WebKit

/// Canon's own Browser Remote page. It always works, also if a firmware speaks to its page in a way this app does not know yet.
/// Requests of the page are added to the connection report, which shows how to support such a firmware.
struct WebRemoteView: View {
    let model: AppModel

    var body: some View {
        if let access = model.webAccess {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("Canon Browser Remote").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("Try every control once, then save the report. It contains no passwords, names or addresses.").font(Theme.label).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer()
                    Button("Save Connection Report…") { model.askForReport() }.buttonStyle(FlatButtonStyle())
                }
                .padding(.horizontal, 12).frame(height: 36).background(Theme.panel)
                // A corrected address or password needs a fresh page.
                WebPage(access: access, log: model.connectionLog).id(access)
            }
        } else {
            ContentUnavailableView("No Address", systemImage: "network", description: Text("Choose Network: Video (WFT-R10) and enter the address of the camera."))
        }
    }
}

private struct WebPage: NSViewRepresentable {
    let access: RemoteAccess
    let log: ConnectionLog

    func makeCoordinator() -> Coordinator { Coordinator(access: access, log: log) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: Self.recorder, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        configuration.userContentController.add(context.coordinator, name: "r5c")
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: access.url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeAllScriptMessageHandlers()
        view.stopLoading()
    }

    /// Notes what the page asks the camera. Live pictures would fill the report, so each address is only noted once for those.
    private static let recorder = """
    (() => {
      const note = text => { try { webkit.messageHandlers.r5c.postMessage(text) } catch {} };
      const seen = new Set();
      const isPicture = url => /lvgetimg|\\.(jpe?g|png|gif)/i.test(url);
      const first = url => { const key = String(url).split('?')[0]; if (seen.has(key)) return false; seen.add(key); return true };
      const open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (method, url) { this.r5c = [method, String(url)]; return open.apply(this, arguments) };
      XMLHttpRequest.prototype.send = function (body) {
        this.addEventListener('loadend', () => {
          const [method, url] = this.r5c || ['', ''];
          if (isPicture(url) && !first(url)) return;
          let text = '';
          try { text = this.responseType === '' || this.responseType === 'text' ? this.responseText : '<' + this.responseType + '>' } catch {}
          note('PAGE ' + method + ' ' + url + (typeof body === 'string' ? '\\nBODY ' + body.slice(0, 2000) : '') + '\\n→ ' + this.status + '\\n' + text.slice(0, 20000));
        });
        return send.apply(this, arguments);
      };
      const ask = window.fetch;
      if (ask) window.fetch = async (...input) => {
        const answer = await ask(...input), url = String(input[0]?.url ?? input[0]);
        if (!isPicture(url) || first(url)) answer.clone().text().then(text => note('PAGE fetch ' + url + '\\n→ ' + answer.status + '\\n' + text.slice(0, 20000))).catch(() => {});
        return answer;
      };
      try { new PerformanceObserver(list => { for (const entry of list.getEntries()) if (first(entry.name)) note('PAGE loads ' + entry.name) }).observe({ type: 'resource', buffered: true }) } catch {}
    })();
    """

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        private let access: RemoteAccess
        private let log: ConnectionLog

        init(access: RemoteAccess, log: ConnectionLog) {
            self.access = access
            self.log = log
            log.begin("Canon's page", hiding: [access.url.host() ?? "", access.user, access.password])
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let text = message.body as? String { log.add(text) }
        }

        /// The login goes to the camera only, never to a page it might link to.
        func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            let space = challenge.protectionSpace
            guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod),
                  space.host == access.url.host(), challenge.previousFailureCount == 0 else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(user: access.user, password: access.password, persistence: .forSession))
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url, url.host() != access.url.host(), ["http", "https"].contains(url.scheme ?? "") else { return .allow }
            NSWorkspace.shared.open(url)
            return .cancel
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            log.add("Page failed: \((error as NSError).domain) \((error as NSError).code)")
            let text = error.localizedDescription.replacingOccurrences(of: "<", with: "&lt;")
            webView.loadHTMLString("<body style='font:14px -apple-system;background:#1c1c1e;color:#ccc;padding:40px'><h2>The camera does not answer</h2><p>\(text)</p><p>Check the address, the switch and the network connection, then open this window again.</p>", baseURL: nil)
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async { _ = ask(message, buttons: ["OK"]) }
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool { ask(message, buttons: ["OK", "Cancel"]) }

        private func ask(_ message: String, buttons: [String]) -> Bool {
            let alert = NSAlert()
            alert.messageText = "Message from the camera"
            alert.informativeText = message
            for title in buttons { alert.addButton(withTitle: title) }
            return alert.runModal() == .alertFirstButtonReturn
        }
    }
}
