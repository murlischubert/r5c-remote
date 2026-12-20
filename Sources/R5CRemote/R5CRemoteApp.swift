import CameraCore
import SwiftUI

/// Ends sequences, recordings and the USB connection before the app quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        var finishesCopies = false
        if model.waitingCopies > 0 {
            let alert = NSAlert()
            alert.messageText = model.waitingCopies == 1 ? "One photo is still being copied" : "\(model.waitingCopies) photos are still being copied"
            alert.informativeText = "The originals stay on the camera's card."
            alert.addButton(withTitle: "Finish Copying and Quit")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Now")
            switch alert.runModal() {
            case .alertFirstButtonReturn: finishesCopies = true
            case .alertSecondButtonReturn: return .terminateCancel
            default: break
            }
        }
        Task {
            await model.shutdown(finishingCopies: finishesCopies)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct R5CRemoteApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = Result { try AppModel() }

    var body: some Scene {
        Window("R5C Remote", id: "main") {
            switch model {
            case .success(let model): ContentView(model: model).onAppear { delegate.model = model }
            case .failure(let error):
                ContentUnavailableView("Cannot Start", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription))
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands { if case .success(let model) = model { AppCommands(model: model) } }

        Window("Clean Output", id: "output") {
            if case .success(let model) = model { CleanOutput(model: model) }
        }
        .defaultSize(width: 960, height: 540)
        .commandsRemoved()

        Window("Canon Browser Remote", id: "browser-remote") {
            if case .success(let model) = model {
                WebRemoteView(model: model).frame(minWidth: 560, minHeight: 420).preferredColorScheme(.dark)
                    // The camera accepts one device per user name.
                    .onAppear { if model.connection == .networkVideo { model.select(connection: .none) } }
            }
        }
        .defaultSize(width: 1080, height: 760)
        .commandsRemoved()

        Window("R5C Remote Help", id: "help") { HelpView(topic: try? model.get().helpTopic).frame(minWidth: 620, minHeight: 420).preferredColorScheme(.dark) }
            .defaultSize(width: 980, height: 720)
            .commandsRemoved()
    }
}

/// The picture with LUT, without any aids. Put it on a second display and make it full screen.
private struct CleanOutput: View {
    let model: AppModel

    var body: some View {
        MonitorView(renderer: model.renderer, look: ViewLook(output: .clean, settings: settings))
            .background(.black).ignoresSafeArea().preferredColorScheme(.dark)
            .onAppear { model.showsCleanOutput = true }
            .onDisappear { model.showsCleanOutput = false }
    }

    /// Keeps the shape and orientation of the viewer, always fitted to the window.
    private var settings: ViewerSettings {
        ViewerSettings(desqueeze: model.viewer.desqueeze, mirrored: model.viewer.mirrored, upsideDown: model.viewer.upsideDown)
    }
}

/// Opened in the browser. The app itself only talks to the camera.
private enum ProjectLinks {
    static let page = URL(string: "https://murlischubert.github.io/r5c-remote/")!
    static let releases = URL(string: "https://github.com/murlischubert/r5c-remote/releases")!
    static let newIssue = URL(string: "https://github.com/murlischubert/r5c-remote/issues/new/choose")!
}

struct AppCommands: Commands {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .help) {
            Button("R5C Remote Help") {
                model.helpTopic = nil
                openWindow(id: "help")
            }.keyboardShortcut("?")
            Divider()
            Link("Project Page", destination: ProjectLinks.page)
            Link("Releases", destination: ProjectLinks.releases)
            Link("Report a Problem or Test Result", destination: ProjectLinks.newIssue)
            if let licenses = Bundle.main.resourceURL?.appending(path: "Licenses") {
                Divider()
                Button("Licenses") { NSWorkspace.shared.open(licenses) }
            }
        }
        CommandMenu("Camera") {
            Button("Take Photo") { model.capture() }.keyboardShortcut(.return).disabled(!model.has(.stillCapture) || !model.isIdle)
            Button(model.isRecording ? "Stop Recording" : "Start Recording") { model.toggleRecording() }.keyboardShortcut("r").disabled(!model.has(.movieRecording))
            Button(model.isRecordingOnMac ? "Stop Recording on This Mac" : "Record on This Mac") { model.toggleMacRecording() }.keyboardShortcut("r", modifiers: [.command, .option]).disabled(!model.isLive)
            Divider()
            Group {
                Button("Focus Nearer") { model.driveFocus(.near, .medium) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Focus Farther") { model.driveFocus(.far, .medium) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            }
            .disabled(!model.has(.focusDrive) || !model.isIdle)
            Divider()
            Button("How to Switch to VIDEO…") { model.modeGuide = .video }
            Button("How to Switch to PHOTO…") { model.modeGuide = .photo }
            Button("Set Studio Standards") { model.applyStudioStandards() }.keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(model.info?.mode != .video || model.isRecording || model.studioChecks.allSatisfy(\.changes.isEmpty))
            Divider()
            Button("Canon's Browser Remote Page") { if model.webAccess == nil { model.isConnectingNetwork = true } else { openWindow(id: "browser-remote") } }
            Button("Save Connection Report…") { model.askForReport() }.disabled(model.connectionLog.isEmpty)
            Divider()
            Button("Reload Settings") { model.refreshSettings() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.info == nil || !model.isIdle)
            Button("Cancel Sequence") { model.cancelSequence() }.keyboardShortcut(".").disabled(!model.isSequenceRunning)
            Button("Disconnect") { model.select(connection: .none) }.disabled(model.connection == .none)
        }
        CommandMenu("Monitor") {
            Toggle("Zebra", isOn: $model.options.zebra).keyboardShortcut("z", modifiers: [.command, .option])
            Toggle("Focus Peaking", isOn: $model.options.peaking).keyboardShortcut("p", modifiers: [.command, .option])
            Toggle("False Color", isOn: $model.options.falseColor).keyboardShortcut("f", modifiers: [.command, .option])
            Divider()
            Button(model.viewing == .live ? "Freeze Picture" : "Back to Live") { model.toggleFreeze() }.keyboardShortcut("l").disabled(!model.isLive && model.viewing == .live)
            Button("Newer Photo") { model.showNeighbor(-1) }.keyboardShortcut("[").disabled(model.session.items.isEmpty)
            Button("Older Photo") { model.showNeighbor(1) }.keyboardShortcut("]").disabled(model.session.items.isEmpty)
            Button("Grab Still") { model.grabStill() }.keyboardShortcut("g").disabled(!model.hasPicture)
            Toggle("Compare with Reference", isOn: $model.isComparing).keyboardShortcut("c", modifiers: [.command, .option]).disabled(model.referenceName == nil)
            Divider()
            Button("Scopes") { model.bottomPanel = model.bottomPanel == .scopes ? .hidden : .scopes }.keyboardShortcut("s", modifiers: [.command, .option])
            Button("Browser") { model.bottomPanel = model.bottomPanel == .browser ? .hidden : .browser }.keyboardShortcut("b", modifiers: [.command, .option])
            Button("Clean Output Window") { openWindow(id: "output") }.keyboardShortcut("o", modifiers: [.command, .option])
            Divider()
            Button(model.activeLUT == nil ? "Turn LUT On" : "Turn LUT Off") { model.toggleLUT() }.keyboardShortcut("l", modifiers: [.command, .option])
            Button("Import LUTs…") { model.isImportingLUT = true }.keyboardShortcut("i", modifiers: [.command, .shift])
            Divider()
            Button("Zoom to Fit") { model.viewer.zoom = .fit }.keyboardShortcut("0")
            Button("Zoom 1:1") { model.viewer.zoom = .full }.keyboardShortcut("1")
            Button("Zoom 2:1") { model.viewer.zoom = .double }.keyboardShortcut("2")
        }
    }
}
