import CameraCore
import SwiftUI

/// Ends sequences, recordings and the USB connection before the app quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if let running = model.runningWork {
            let alert = NSAlert()
            alert.messageText = running.title
            alert.informativeText = running.text
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Stop and Quit")
            if alert.runModal() == .alertFirstButtonReturn { return stay(sender) }
        }
        var finishesCopies = false
        if model.waitingCopies > 0 || model.isMerging {
            let alert = NSAlert()
            alert.messageText = model.waitingCopies == 0 ? "A series is still being merged" : model.waitingCopies == 1 ? "One photo is still being copied" : "\(model.waitingCopies) photos are still being copied"
            alert.informativeText = model.waitingCopies == 0 ? "The photos of the series are saved in any case." : "The originals stay on the camera's card."
            alert.addButton(withTitle: "Finish and Quit")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Now")
            switch alert.runModal() {
            case .alertFirstButtonReturn: finishesCopies = true
            case .alertSecondButtonReturn: return stay(sender)
            default: break
            }
        }
        let missing = model.uncopied.count
        if missing > 0 {
            let alert = NSAlert()
            Self.describe(missing, in: alert)
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertSecondButtonReturn { return stay(sender) }
        }
        Task {
            await model.shutdown(finishingCopies: finishesCopies)
            // The last copies may have failed after the question.
            let left = model.uncopied.count
            if finishesCopies, left > missing {
                let alert = NSAlert()
                Self.describe(left, in: alert)
                alert.addButton(withTitle: "Quit")
                alert.runModal()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// The question may have come up because the window was closed.
    private func stay(_ sender: NSApplication) -> NSApplication.TerminateReply {
        sender.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
        return .terminateCancel
    }

    private static func describe(_ missing: Int, in alert: NSAlert) {
        alert.messageText = missing == 1 ? "One photo is only on the card" : "\(missing) photos are only on the card"
        alert.informativeText = "\(missing == 1 ? "It" : "They") could not be copied to this Mac. The originals are on the camera's card, so do not format it before you have copied them."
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

        Window("R5C Remote Help", id: "help") { HelpView(topic: try? model.get().helpTopic, request: (try? model.get().helpRequest) ?? 0).frame(minWidth: 620, minHeight: 420).preferredColorScheme(.dark) }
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
        ViewerSettings(desqueeze: model.viewer.desqueeze, mirrored: model.isLiveMirrored, upsideDown: model.viewer.upsideDown)
    }
}

/// Opened in the browser. The app itself talks to the camera, and to GitHub only to check for updates when the user asks.
private enum ProjectLinks {
    static let page = URL(string: "https://murlischubert.github.io/r5c-remote/")!
    static let releases = URL(string: "https://github.com/murlischubert/r5c-remote/releases")!
    static let newIssue = URL(string: "https://github.com/murlischubert/r5c-remote/issues/new/choose")!
}

/// Every menu is a view of its own. Otherwise any change of the app would build the whole menu bar again, with all lists of photos behind it.
struct AppCommands: Commands {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                // The answer appears in the main window, which may have been closed.
                openWindow(id: "main")
                model.checkForUpdates(manually: true)
            }.disabled(model.isCheckingForUpdates)
            Toggle("Check for Updates Automatically", isOn: $model.checksForUpdates)
        }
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
            CameraItems(model: model)
        }
        CommandMenu("Workflow") {
            WorkflowMenuItems(model: model)
        }
        CommandMenu("Shooting") {
            ShootingItems(model: model)
        }
        CommandMenu("Photo") {
            PhotoItems(model: model)
        }
        CommandGroup(replacing: .newItem) {
            Button("Open Folder…") { model.chooseFolder() }.keyboardShortcut("o")
        }
        CommandGroup(before: .toolbar) {
            ViewItems(model: model)
        }
        CommandMenu("Monitor") {
            MonitorItems(model: model)
        }
    }
}

private struct CameraItems: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Take Photo") { once(model.capture) }.keyboardShortcut(.return).disabled(!model.has(.stillCapture) || !model.isIdle)
        Button(model.isRecording ? "Stop Clip in Camera" : "Record Clip in Camera") { once(model.toggleRecording) }.keyboardShortcut("r").disabled(!model.has(.movieRecording) || !model.canToggleClip)
        Button(model.isRecordingOnMac ? "Stop Recording on This Mac" : "Record on This Mac") { once(model.toggleMacRecording) }.keyboardShortcut("r", modifiers: [.command, .option]).disabled(!model.isLive)
        Divider()
        Group {
            Button("Focus Nearer") { model.driveFocus(.near, .medium) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Focus Farther") { model.driveFocus(.far, .medium) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
        }
        .disabled(!model.has(.focusDrive) || !model.isIdle)
        Divider()
        Button("How to Switch to VIDEO (Cinema)…") { model.modeGuide = .video }
        Button("How to Switch to PHOTO…") { model.modeGuide = .photo }
        Button("Apply Suggested Settings") { model.applyChecks() }.keyboardShortcut("d", modifiers: [.command, .shift])
            .disabled(!model.isIdle || model.isRecording || model.checks.allSatisfy(\.changes.isEmpty))
        Divider()
        Button("Canon's Browser Remote Page") { if model.webAccess == nil { model.isConnectingNetwork = true } else { openWindow(id: "browser-remote") } }
        Button("Save Connection Report…") { model.askForReport() }.disabled(model.connectionLog.isEmpty)
        Divider()
        Button("Reload Settings") { model.refreshSettings() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.info == nil || !model.isIdle)
        Button("Disconnect") { model.select(connection: .none) }.disabled(model.connection == .none)
    }
}

private struct WorkflowMenuItems: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("All Workflows") { model.goHome() }.keyboardShortcut("h", modifiers: [.command, .shift])
        Button("Next Step") { model.moveStep(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(model.workflow?.steps.isEmpty != false || model.showsHome)
        Button("Previous Step") { model.moveStep(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(model.workflow?.steps.isEmpty != false || model.showsHome)
        Button("Find a Function…") {
            openWindow(id: "main")
            model.showsPalette.toggle()
        }.keyboardShortcut("k")
        Divider()
        WorkflowItems(model: model)
    }
}

private struct ShootingItems: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            Button("Start Exposure Bracket") { once(model.startBracket) }.keyboardShortcut("e", modifiers: [.command, .shift])
            Button("Start Focus Bracket") { once(model.startFocusStack) }.keyboardShortcut("f", modifiers: [.command, .shift]).disabled(!model.has(.focusDrive) && !model.stacksInCamera)
            Button("Start Long Exposure") { model.startLongExposure() }.disabled(model.longExposure == nil)
            Button("Start Interval Series") { once(model.startInterval) }.keyboardShortcut("i", modifiers: [.command, .option])
        }
        .disabled(!model.has(.stillCapture) || !model.isIdle)
        Button("Stop Series") { once(model.cancelSequence) }.keyboardShortcut(".").disabled(!model.isSequenceRunning)
        Divider()
        Button("Bracketing and Series Settings") {
            (model.showsHome, model.showsTools) = (false, true)
            model.tool = .shooting
        }
        if let series = model.selectedSeries {
            Divider()
            ForEach(model.recipes(for: series), id: \.label) { item in
                Button(item.label) { model.merge(series.id, item.recipe) }.disabled(model.session.shots(of: series.id).count < 2)
            }
            Button("Make Movie…") { model.askForMovie(series.id) }.disabled(model.session.shots(of: series.id).count < 2)
        }
    }
}

private struct PhotoItems: View {
    @Bindable var model: AppModel

    var body: some View {
        Button("Previous Photo") { model.selectNeighbor(-1) }.keyboardShortcut("[").disabled(model.session.groups.isEmpty)
        Button("Next Photo") { model.selectNeighbor(1) }.keyboardShortcut("]").disabled(model.session.groups.isEmpty)
        Button("Select All Photos") { model.markAll() }.keyboardShortcut("a", modifiers: [.command, .option]).disabled(model.session.groups.isEmpty)
        Divider()
        PhotoActions(model: model, shots: model.chosen).disabled(model.chosen.isEmpty)
        Button("Deliver Photos…") { model.askForExport() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(!model.hasDeliverable)
        Button("Delete Rejected Photos…") { model.askToDelete(model.rejected) }.disabled(model.rejected.isEmpty)
        Divider()
        Button("Develop as Film") { model.setFilm(model.chosen, isFilm: true) }.disabled(model.chosen.isEmpty)
        Button("Save Positive") { once { model.saveFilm(model.chosen) } }.keyboardShortcut("e", modifiers: [.command, .option]).disabled(!model.hasChosenFilm)
        Divider()
        Button("Find Series by Capture Time") { model.findSeries() }.disabled(model.session.groups.isEmpty)
    }
}

private struct ViewItems: View {
    @Bindable var model: AppModel

    var body: some View {
        Picker("View", selection: $model.workspace) {
            ForEach(Array(zip(Workspace.allCases, ["1", "2", "3"])), id: \.0) { item, key in
                Text(item.rawValue).tag(item).keyboardShortcut(KeyEquivalent(Character(key)), modifiers: [.command, .option])
            }
        }
        .pickerStyle(.inline).labelsHidden()
        Divider()
        Toggle("Filmstrip", isOn: $model.showsFilmstrip).keyboardShortcut("b", modifiers: [.command, .option])
        Toggle("Scopes", isOn: $model.showsScopes).keyboardShortcut("s", modifiers: [.command, .option])
        Toggle("Tools", isOn: $model.showsTools).keyboardShortcut("t", modifiers: [.command, .option])
        Button("Picture Only") { model.togglePictureOnly() }.keyboardShortcut("t")
        Divider()
        Picker("Filter", selection: Binding(get: { model.session.filter }, set: { model.session.filter = $0 })) { ForEach(ShotFilter.allCases, id: \.self) { Text($0.label).tag($0) } }
        Divider()
        Button("Zoom to Fit") { model.viewer.zoom = .fit }.keyboardShortcut("0")
        Button("Zoom 1:1") { model.viewer.zoom = .full }.keyboardShortcut("1")
        Button("Zoom 2:1") { model.viewer.zoom = .double }.keyboardShortcut("2")
        Divider()
    }
}

private struct MonitorItems: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Toggle("Zebra", isOn: $model.options.zebra).keyboardShortcut("z", modifiers: [.command, .option])
        Toggle("Focus Peaking", isOn: $model.options.peaking).keyboardShortcut("p", modifiers: [.command, .option])
        Toggle("Focus Point", isOn: $model.focusesByClick).keyboardShortcut("k", modifiers: [.command, .option]).disabled(!model.isAvailable(.focus))
        Toggle("Focus Frames of the Camera", isOn: $model.showsFocusFrames)
        Toggle("False Color", isOn: $model.options.falseColor).keyboardShortcut("f", modifiers: [.command, .option])
        Toggle("Skin Zebra", isOn: $model.options.zebraBand)
        Toggle("Spot Meter", isOn: model.binding(.spot)).keyboardShortcut("x", modifiers: [.command, .option])
        Toggle("Overlay", isOn: $model.showsOverlay).keyboardShortcut("g", modifiers: [.command, .option])
        Divider()
        Button(model.viewing == .live ? "Freeze Picture" : "Back to Live") { model.toggleFreeze() }.keyboardShortcut("l").disabled(!model.isLive && model.viewing == .live)
        Button("Grab Still") { once(model.grabStill) }.keyboardShortcut("g").disabled(!model.canGrabStill)
        Toggle("Compare with Reference", isOn: $model.isComparing).keyboardShortcut("c", modifiers: [.command, .option]).disabled(model.referenceName == nil)
        Divider()
        Button("Clean Output Window") { openWindow(id: "output") }.keyboardShortcut("o", modifiers: [.command, .option])
        Divider()
        Button(model.activeLUT == nil ? "Turn LUT On" : "Turn LUT Off") { model.toggleLUT() }.keyboardShortcut("l", modifiers: [.command, .option])
        Button("Import LUTs…") { model.isImportingLUT = true }.keyboardShortcut("i", modifiers: [.command, .shift])
    }
}
