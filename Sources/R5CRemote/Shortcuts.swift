import AppIntents

// Actions for Apple's Shortcuts app, and with it for Siri, a Stream Deck or a schedule.
// This file is also compiled on its own when the app is packaged, to tell macOS about the actions, so it only knows `ShortcutActions` and not the rest of the app.

/// What a shortcut can ask for. The app answers with a sentence, or with an error that says what is missing.
enum ShortcutAction: Sendable, Equatable {
    case photo, main, stop, clip(starts: Bool), macRecording(starts: Bool), still, preset(String)
}

@MainActor
enum ShortcutActions {
    static var run: (@MainActor (ShortcutAction) async throws -> String)?

    static func answer(_ action: ShortcutAction) async throws -> IntentDialog {
        // Started by the shortcut itself, the app needs a moment until its window is there.
        for _ in 0..<50 where run == nil { try await Task.sleep(for: .milliseconds(100)) }
        guard let run else { throw ShortcutProblem.notReady }
        return IntentDialog(stringLiteral: try await run(action))
    }
}

enum ShortcutProblem: Error, CustomLocalizedStringResourceConvertible {
    case notReady, message(String)
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Open R5C Remote first."
        case .message(let text): "\(text)"
        }
    }
}

struct TakePhotoIntent: AppIntent {
    static let title: LocalizedStringResource = "Take a Photo"
    static let description = IntentDescription("Presses the release once, with the settings of the camera.")
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await ShortcutActions.answer(.photo)) }
}

struct StartMainActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Press the Main Button"
    static let description = IntentDescription("Does what the round button of the open workflow does: a photo, a bracket, a focus stack, a time-lapse or a clip.")
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await ShortcutActions.answer(.main)) }
}

struct StopSeriesIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop the Series"
    static let description = IntentDescription("Ends a running series, for example a time-lapse. The photos taken until then are kept.")
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await ShortcutActions.answer(.stop)) }
}

struct ClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Record a Clip in the Camera"
    static let description = IntentDescription("Starts or stops a clip in VIDEO (Cinema).")
    @Parameter(title: "Start", description: "On starts a clip, off stops it.", default: true) var starts: Bool
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await ShortcutActions.answer(.clip(starts: starts))) }
}

struct MacRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Record on This Mac"
    static let description = IntentDescription("Starts or stops the recording of the picture on this Mac.")
    @Parameter(title: "Start", description: "On starts the recording, off stops it.", default: true) var starts: Bool
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await ShortcutActions.answer(.macRecording(starts: starts))) }
}

struct GrabStillIntent: AppIntent {
    static let title: LocalizedStringResource = "Grab a Still"
    static let description = IntentDescription("Saves the picture in the viewer on this Mac.")
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await ShortcutActions.answer(.still)) }
}

struct ApplyPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply a Camera Preset"
    static let description = IntentDescription("Sets the camera to a preset that was saved in R5C Remote.")
    @Parameter(title: "Preset", description: "The name of the preset, as saved in the app.") var name: String
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog { .result(dialog: try await ShortcutActions.answer(.preset(name))) }
}

struct R5CShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TakePhotoIntent(), phrases: ["Take a photo with \(.applicationName)"], shortTitle: "Take a Photo", systemImageName: "camera")
        AppShortcut(intent: StartMainActionIntent(), phrases: ["Press the main button in \(.applicationName)"], shortTitle: "Main Button", systemImageName: "record.circle")
        AppShortcut(intent: StopSeriesIntent(), phrases: ["Stop the series in \(.applicationName)"], shortTitle: "Stop the Series", systemImageName: "stop.fill")
    }
}
