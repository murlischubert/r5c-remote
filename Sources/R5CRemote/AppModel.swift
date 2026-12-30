import AppKit
import AVFoundation
import ImageIO
import BrowserRemote
import CameraCore
import FilmScan
import Merging
import Monitoring
import Observation
import os
import UniformTypeIdentifiers
import USBLink

enum ConnectionChoice: String, CaseIterable, Identifiable {
    case none, usbPhoto, networkVideo, simulatedPhoto, simulatedVideo
    var id: Self { self }

    /// The switch position this connection needs. The app cannot read the switch itself.
    var mode: CameraMode? {
        switch self {
        case .none: nil
        case .usbPhoto, .simulatedPhoto: .photo
        case .networkVideo, .simulatedVideo: .video
        }
    }

    var label: String {
        switch self {
        case .none: "Not connected"
        case .usbPhoto: "USB: PHOTO"
        case .networkVideo: "Network: VIDEO (Cinema)"
        case .simulatedPhoto: "Simulator: PHOTO"
        case .simulatedVideo: "Simulator: VIDEO (Cinema)"
        }
    }

    /// For the top bar, where the mode bar below already names the side of the camera.
    var shortLabel: String {
        switch self {
        case .usbPhoto: "USB"
        case .networkVideo: "Network"
        case .simulatedPhoto, .simulatedVideo: "Simulator"
        default: label
        }
    }

    /// Real cameras are never connected without being asked, see `AppModel.select(connection:)`.
    var isHardware: Bool { self == .usbPhoto || self == .networkVideo }
}

enum VideoChoice: Hashable {
    case none, backend, device(CaptureDeviceSource.Device)
}

enum Tool: String, CaseIterable, Identifiable {
    case guide = "Guide", camera = "Camera", shooting = "Bracketing & Series", film = "Film Scan", cinema = "Cinema Setup", exposure = "Exposure & Focus Aids", look = "Look", framing = "Framing", session = "Session"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .guide: "list.bullet.clipboard"
        case .camera: "camera.aperture"
        case .cinema: "movieclapper"
        case .exposure: "circle.lefthalf.filled"
        case .look: "camera.filters"
        case .framing: "rectangle.dashed"
        case .shooting: "square.stack.3d.down.right"
        case .film: "film"
        case .session: "folder"
        }
    }

    /// Below the symbol, where there is little room.
    var short: String {
        switch self {
        case .guide: "Guide"
        case .camera: "Camera"
        case .shooting: "Series"
        case .film: "Film"
        case .cinema: "Cinema"
        case .exposure: "Expose"
        case .look: "Look"
        case .framing: "Frame"
        case .session: "Session"
        }
    }
}

/// What fills the middle of the window.
enum Workspace: String, CaseIterable, Codable, Identifiable {
    case viewer = "Viewer", grid = "Grid", series = "Series"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .viewer: "rectangle"
        case .grid: "square.grid.3x2"
        case .series: "square.stack"
        }
    }
}

/// What the viewer shows: the live picture, the last frame before freezing, or a file.
enum Viewing: Equatable {
    case live, frozen, item(SessionItem.ID)
    /// A movie that plays in the viewer.
    case movie(SessionItem.ID)
    /// The photos of a series, one after another at the speed of the movie that can be made from them.
    case flipbook(PhotoSeries.ID)
}

struct LUTFile: Codable, Hashable, Identifiable {
    let path: String
    var id: String { path }
    var name: String { builtIn.map { "\($0.curve.rawValue) / \($0.space.rawValue) to Rec.709" } ?? URL(filePath: path).deletingPathExtension().lastPathComponent }
    var isBuiltIn: Bool { builtIn != nil }

    /// Calculated by the app, for looking at log and HDR signals on a normal display.
    var builtIn: (curve: SignalCurve, space: SignalSpace)? {
        switch path {
        case "built-in:canon-log-3": (.canonLog3, .cinemaGamut)
        case "built-in:canon-log-3-bt2020": (.canonLog3, .bt2020)
        case "built-in:canon-log-3-bt709": (.canonLog3, .bt709)
        case "built-in:pq": (.pq, .bt2020)
        case "built-in:hlg": (.hlg, .bt2020)
        default: nil
        }
    }

    static let canonLog3 = LUTFile(path: "built-in:canon-log-3")
    static let builtIns = ["canon-log-3", "canon-log-3-bt2020", "canon-log-3-bt709", "pq", "hlg"].map { LUTFile(path: "built-in:" + $0) }

    /// The one that makes this signal look right, `nil` for Rec.709.
    static func viewing(_ curve: SignalCurve, _ space: SignalSpace) -> LUTFile? { builtIns.first { $0.builtIn! == (curve, space) } ?? (curve.isHDR ? builtIns.first { $0.builtIn!.curve == curve } : nil) }
}

@MainActor
@Observable
final class AppModel {
    // Connections
    private(set) var connection = ConnectionChoice.none
    private(set) var video = VideoChoice.none
    private(set) var devices: [CaptureDeviceSource.Device] = []
    private(set) var audioDevices: [CaptureDeviceSource.Device] = []
    /// Sound input that is recorded with a capture device, `nil` for silent.
    private(set) var audio: CaptureDeviceSource.Device?
    private(set) var info: CameraInfo? { didSet { if info != nil { followPlan() } } }
    private var reported: [CameraSetting] = []
    /// Values that have been chosen but not confirmed by the camera yet.
    private var requested: [SettingKey: String] = [:]
    /// Counts the changes of each setting by the user.
    @ObservationIgnored private var changes: [SettingKey: Int] = [:]
    /// Values that the camera did not take, so they are not offered again until the mode changes.
    private(set) var refused: [SettingKey: Set<String>] = [:]
    /// The live view kept its brightness although the exposure changed, so the camera does not show the exposure in it.
    private(set) var isLiveViewUnexposed = false
    /// Shows chosen values right away, so quick steps add up instead of repeating the same one.
    var settings: [CameraSetting] { requested.isEmpty ? reported : reported.map { item in requested[item.key].map { item.with(value: $0) } ?? item } }
    var status = "Ready"
    var isConfirmingUSB = false
    /// Canon's tools that were running when the user chose USB. They can hold the camera.
    private(set) var usbWarning: String?
    var isConnectingNetwork = false
    /// Explains how to turn the switch on the camera to the other mode.
    var modeGuide: CameraMode?
    /// What the camera reports by itself in VIDEO mode.
    private(set) var cameraStatus: CameraStatus?
    /// On its own, because it changes several times per second, and only one text shows it.
    private(set) var timecode: String?
    private(set) var hasTimecode = false
    /// Conversation with the camera over the network, for a connection report.
    let connectionLog = ConnectionLog()
    let network: NetworkSettings
    /// Where the window with Canon's own page connects to.
    var webAccess: RemoteAccess?
    let takes: TakeLog
    var project = ShootProject() {
        didSet {
            // Choosing another format can end a speed that only the old one had.
            var fitting = project
            if project.format != oldValue.format || project.frameRate != oldValue.frameRate || project.frame != oldValue.frame {
                fitting.fitCaptureRate(isFast: oldValue.captureRate == project.captureRate ? oldValue.slowdown < 1 : nil)
            }
            // What was ticked off belongs to the mode before.
            if fitting.modeLabel != oldValue.modeLabel, project.done == oldValue.done {
                fitting.done.remove(.speed)
                for step in [BodyStep.relay, .timecode] where step.text(fitting) != step.text(oldValue) { fitting.done.remove(step) }
            }
            if fitting != project { project = fitting }
            store(project, "project")
            if project != oldValue { configureSimulator() }
            if project.picture != oldValue.picture { followCurve() }
        }
    }
    var errorText: String?
    /// Something to know that is no error, for example that a complete series could not put the exposure back.
    var notice: (title: String, text: String)?
    /// Section of the help that explains `errorText`.
    private(set) var errorTopic: HelpTopic?
    /// Counts errors, so that a shortcut knows whether there was one since it began.
    @ObservationIgnored private(set) var reports = 0

    // Updates. Checking is the user's choice; nothing is sent to GitHub otherwise.
    /// The question about a newer version. Only shown when the user asks: by the menu, or by clicking the note in the top bar.
    var updateNotice: AvailableUpdate?
    /// A newer version on GitHub, shown as a small note in the top bar, so it never interrupts a photo, a series or a question.
    private(set) var availableUpdate: AvailableUpdate?
    private(set) var isCheckingForUpdates = false
    /// How much of an update has been loaded, from 0 to 1.
    private(set) var updateProgress: Double?
    /// Loaded, checked and opened.
    var readyUpdate: ReadyUpdate?
    @ObservationIgnored var fetchLatestVersion: @Sendable () async throws -> AppVersion = { try await UpdateCheck.fetchLatest() }
    @ObservationIgnored var loadUpdate: @Sendable (AppVersion, @escaping @Sendable (Double) -> Void) async throws -> ReadyUpdate = { try await UpdateCheck.load($0, progress: $1) }
    @ObservationIgnored var runningVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Replaced in tests.
    @ObservationIgnored var runningProcesses: () -> [String] = { CameraTakers.processNames() }
    static let updateInterval: TimeInterval = 24 * 60 * 60
    var helpTopic: HelpTopic? { didSet { helpRequest += 1 } }
    /// Counts the questions, so that asking for the same topic again jumps there again.
    private(set) var helpRequest = 0

    // Capture
    let session: SessionStore
    private(set) var isCapturing = false { didSet { noteWork() } }
    /// Several settings are being sent, by a preset or by Apply All.
    private(set) var isApplying = false { didSet { noteWork() } }
    /// The release is held down for continuous shooting.
    private(set) var isBursting = false { didSet { noteWork() } }
    /// Photos of the last burst that have arrived.
    private(set) var burstCount = 0
    private(set) var isSequenceRunning = false { didSet { noteWork() } }
    /// For live view, which waits for a camera that is taking or writing photos. Read away from the main thread.
    @ObservationIgnored private let cameraWorking = OSAllocatedUnfairLock(initialState: false)
    /// The sequence has been cancelled and is cleaning up, for example driving focus back.
    private(set) var isCancelling = false
    private(set) var isSwitchingRecording = false
    private(set) var progress: SequenceProgress?
    /// What the sequence is doing between two photos.
    private(set) var phase: SequencePhase?
    private(set) var recordingStart: Date?
    private(set) var macRecordingStart: Date?
    var plan = ShootingPlan() {
        didSet {
            store(plan, "shooting")
            // Positions are counted in moves of one size.
            if plan.focusStep != oldValue.focusStep { focusMarks = FocusMarks() }
        }
    }
    private(set) var focusMarks = FocusMarks() { didSet { if focusMarks.range != oldValue.range { followPlan() } } }
    /// Focus moves that the camera has not made yet. Until then, nobody knows where a series would start.
    private(set) var pendingMoves = 0
    let merges = MergeQueue()
    /// Merges that wait for the copies of their photos.
    private var preparing: [UUID: (task: Task<Void, Never>, shots: Set<UUID>)] = [:]
    /// Series that is being shot.
    var runningSeries: PhotoSeries.ID?

    // Film
    let film: FilmDesk
    @ObservationIgnored let developer = FilmDeveloper()
    /// The film photo in the viewer with linear values, so that every change shows at once.
    @ObservationIgnored private var negative: (shot: UUID, item: SessionItem.ID, image: FilmImage, isLarge: Bool)?
    @ObservationIgnored private var isDeveloping = false
    @ObservationIgnored private var filmIsOutdated = false
    @ObservationIgnored private var liveLookToken = 0
    @ObservationIgnored private var isMeasuringFilm = false

    // Picture
    /// Size of the picture in the viewer, `nil` without one.
    private(set) var imageSize: CGSize?
    private(set) var framesPerSecond: Double?
    private(set) var scopes: ScopeImages?
    /// `nil` without sound.
    private(set) var audioLevels: AudioLevels?
    /// The source delivers pictures, even if the viewer currently shows a still.
    private(set) var isLive = false { didSet { updateActivity() } }
    /// The source is connected, but no new frame has arrived for a while.
    private(set) var isStalled = false
    var viewing = Viewing.live {
        // A movie that is no longer shown must not go on playing, with its sound.
        didSet { if case .movie = oldValue, viewing != oldValue { stopPlayback() } }
    }
    private(set) var referenceName: String?
    private(set) var luts: [LUTFile] = [] { didSet { store(luts, "luts") } }
    private(set) var activeLUT: LUTFile?
    var options = AnalysisOptions() {
        didSet {
            store(options, "analysis")
            configurePump()
            if options.lutStrength != oldValue.lutStrength || options.expandsRange != oldValue.expandsRange { updateLiveFilm() }
        }
    }
    /// What the scopes measure. Apart from `options`, because the guide, the bar below the picture and the menus depend on those and would be laid out again with every click on a scope.
    var measuring = ScopeMeasuring() {
        didSet {
            store(measuring, "measuring")
            configurePump()
        }
    }
    var scopeSettings = ScopeSettings() { didSet { store(scopeSettings, "scopes") } }
    /// Place in the picture that the spot meter reads, from 0 to 1 from the top left. `nil` while it is off.
    var spot: CGPoint? { didSet {
        // One click cannot do two things.
        if spot != nil { focusesByClick = false }
        measureSpot()
    } }
    /// A click in the live view moves the focus point of the camera there.
    var focusesByClick = false { didSet { if focusesByClick, spot != nil { spot = nil } } }
    /// Where the camera focuses, as it draws it on its own screen.
    private(set) var focusFrames: [FocusFrame] = []
    /// The place of a click, until the camera answers.
    private(set) var focusTarget: CGPoint?
    var showsFocusFrames = true { didSet { store(showsFocusFrames, "showsFocusFrames") } }
    @ObservationIgnored private var followingFocus: Task<Void, Never>?
    private(set) var spotReading: SpotReading?
    var waveformMode = WaveformMode.parade { didSet { store(waveformMode, "waveform"); configurePump() } }
    var viewer = ViewerSettings() {
        didSet {
            store(viewer, "viewer")
            if viewer.zoom != oldValue.zoom { loadFullPhotoIfNeeded() }
        }
    }
    var pan = CGSize.zero
    var isComparing = false
    var wipe = 0.5
    /// Set while the clean output window is open.
    var showsCleanOutput = false { didSet { pump.setWantsClean(showsCleanOutput) } }

    // Workflows
    /// The job that was chosen last, `nil` until somebody has chosen one.
    var workflow: Workflow?
    /// The page with all workflows. The app begins there, because the job decides about everything else.
    var showsHome = true
    /// Whether a job was chosen since the app was opened. The one of the last time is only remembered.
    @ObservationIgnored var hasBegun = false
    /// The animation of Stop Motion while another job is open.
    @ObservationIgnored var restingAnimation: PhotoSeries.ID?
    /// `followCurve` has taken a LUT away, because the signal needed none.
    @ObservationIgnored var hidLUT = false
    /// Begins with the workflow of the last time instead.
    var skipsHome = false { didSet { store(skipsHome, "skipsHome") } }
    var workflowSettings = WorkflowSettings() { didSet { if workflowSettings != oldValue { store(workflowSettings, "workflowSettings") } } }
    /// The step that is open in the guide.
    var openStep: GuideStep?
    /// Steps that somebody has left behind with Next.
    var finishedSteps: Set<GuideStep> = []
    /// Camera settings with a name.
    var presets: [CameraPreset] = [] { didSet { store(presets, "presets") } }
    /// The stop-motion movie that new frames belong to.
    var animation: PhotoSeries.ID? { didSet { session.pinned = animation ?? restingAnimation } }
    /// The first photo of a job may focus, the others keep that focus.
    var hasFocused = false
    /// Somebody wants the next photo to focus again, for example for another roll of film.
    var focusesNext = false
    /// When the current job was chosen, to see whether anything was taken for it.
    var jobStart = Date()
    /// Shows only the overlay while a button is held.
    var peeksAtOverlay = false
    /// What was around the picture before it was shown alone.
    @ObservationIgnored var hiddenLayout: (tools: Bool, filmstrip: Bool, scopes: Bool)?
    @ObservationIgnored private var runsOnFilm = false
    @ObservationIgnored var flipbook: Task<Void, Never>?
    /// A picture laid over the live view: a layout, a still, or the last photo.
    var showsOverlay = false { didSet { if showsOverlay, !oldValue { refreshOverlay() } } }
    var overlayStrength = 0.4 { didSet { store(overlayStrength, "overlayStrength") } }
    var overlaySource = OverlaySource.lastPhoto { didSet { if overlaySource != oldValue { refreshOverlay() } } }
    var hasOverlay = false
    @ObservationIgnored var overlayToken = 0
    /// What is being delivered.
    var exportRequest: ExportRequest?
    var exportSettings: ExportSettings { load("export") ?? ExportSettings() }
    /// Search for every function.
    var showsPalette = false

    // Layout
    var tool = Tool.camera
    /// The tools at the left. Without them, there is more room for the picture.
    var showsTools = true
    var workspace = Workspace.viewer {
        didSet {
            store(workspace, "workspace")
            if workspace != .viewer { pausePlayback() }
        }
    }
    /// Opens a file in the app macOS chooses. Replaced in tests.
    @ObservationIgnored var openExternally: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var showsScopes = true { didSet { store(showsScopes, "showsScopes") } }
    var showsFilmstrip = true { didSet { store(showsFilmstrip, "showsFilmstrip") } }
    var thumbnailWidth = 220.0 { didSet { store(thumbnailWidth, "thumbnailWidth") } }
    /// Photo that is marked in the filmstrip and the grid. With several marked photos, the one that was clicked last.
    var selection: UUID? { didSet { if selection != oldValue || marked.count > 1 { marked = selection.map { [$0] } ?? [] } } }
    /// All marked photos. Stars, turns and deleting apply to every one of them.
    private(set) var marked: Set<UUID> = []
    /// Where marking a range with the shift key begins.
    @ObservationIgnored private var anchor: UUID?
    /// Photos that are about to be deleted, once that has been confirmed.
    var deletion: Deletion?
    @ObservationIgnored weak var undoManager: UndoManager?
    var bottomHeight = 200.0 { didSet { store(bottomHeight, "bottomHeight") } }
    var isImportingLUT = false

    @ObservationIgnored let renderer: MonitorRenderer
    @ObservationIgnored let processor: MonitorProcessor
    @ObservationIgnored private let pump: FramePump
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored let freeSpace: @Sendable (URL) -> Int64?
    let secondCopies: SecondCopies
    /// Plays a movie in the viewer.
    private(set) var player: AVPlayer?
    /// A series for which a movie is being set up.
    var movieRequest: MovieRequest?
    /// Replaces the real cameras in tests.
    @ObservationIgnored private let makeBackend: (@MainActor (ConnectionChoice) -> (any CameraBackend)?)?
    @ObservationIgnored private var access: RemoteAccess?
    @ObservationIgnored private var watching: Task<Void, Never>?
    /// Number of the latest choice. Results of earlier attempts no longer count.
    @ObservationIgnored private var connectionToken = 0
    /// A camera that is still being connected.
    @ObservationIgnored private var connecting: (any CameraBackend)?
    @ObservationIgnored private(set) var camera: (any CameraBackend)?
    @ObservationIgnored private var source: (any VideoSource)?
    @ObservationIgnored private var sequence: Task<Void, Never>?
    @ObservationIgnored private var sequenceControl = SequenceControl()
    @ObservationIgnored private var sequenceToken = 0
    @ObservationIgnored private var burst: Task<Void, Never>?
    @ObservationIgnored private var isReleaseDown = false
    /// The last burst, while the camera may still be writing its photos to the card.
    @ObservationIgnored private var lateSeries: PhotoSeries.ID?
    /// Drive mode to put back after a burst.
    @ObservationIgnored var originalDriveMode: String?
    /// Focus bracketing was on at the camera before a series of the app, and has to be on again afterwards.
    @ObservationIgnored private var pausedStack = false
    /// Photos of this connection by name, so that files arriving later find their photo.
    @ObservationIgnored private var recentShots: [String: (shot: UUID, series: PhotoSeries.ID?, date: Date)] = [:]
    /// Files that have been listed, with the time. The camera may announce a file twice.
    @ObservationIgnored private var knownFiles: [CapturedFile: Date] = [:]
    /// After this time, the same name is another photo, because the camera can start its numbers again, for example after formatting the card.
    @ObservationIgnored var nameLifetime = 600.0
    @ObservationIgnored private var lastSettingsRead = ContinuousClock.now
    /// An earlier camera that is still completing its last command.
    @ObservationIgnored private var releasing: Task<Void, Never>?
    @ObservationIgnored private var savingMovie: Task<Void, Never>?
    @ObservationIgnored private var background: Task<Void, Never>?
    @ObservationIgnored private var lutCache: [LUTFile: (modified: Date?, lut: CubeLUT)] = [:]
    @ObservationIgnored private var lutToken = 0
    @ObservationIgnored private var activeCube: CubeLUT?
    @ObservationIgnored private var lastLUT: LUTFile?
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var copying: Task<Void, Never>?
    @ObservationIgnored private var videoToken = 0
    @ObservationIgnored private var deviceToken = 0
    @ObservationIgnored private var still: VideoFrame?
    /// How the photo in the viewer was turned when it was loaded.
    @ObservationIgnored private var shownTurns = 0
    @ObservationIgnored private var stillToken = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var isRenderingStill = false
    @ObservationIgnored private var stillIsOutdated = false
    @ObservationIgnored private var macRecorder: MovieRecorder?
    @ObservationIgnored private var activity: (any NSObjectProtocol)?

    private static let connectionKey = "connection"
    private nonisolated static let pollInterval = Duration.seconds(5)
    private static let watchInterval = Duration.milliseconds(200)
    private static let stallLimit = Duration.seconds(2)
    /// How long a camera may take to confirm a new value before it counts as refused.
    static let confirmationTime = Duration.seconds(2)
    /// No burst is this long on purpose.
    private static let burstLimit = Duration.seconds(30)
    /// Recording on the Mac stops before the disk is completely full.
    static let reservedBytes: Int64 = 2_000_000_000

    /// `trash` replaces the Trash of the user in tests.
    /// `freeSpace` tells the free bytes of the disk a file goes to, and replaces the real disks in tests.
    init(defaults: UserDefaults = .standard, makeBackend: (@MainActor (ConnectionChoice) -> (any CameraBackend)?)? = nil, trash: (@Sendable (URL) throws -> URL)? = nil,
         freeSpace: (@Sendable (URL) -> Int64?)? = nil) throws {
        self.defaults = defaults
        self.freeSpace = freeSpace ?? { SessionStore.availableBytes(at: $0) }
        self.makeBackend = makeBackend
        session = SessionStore(defaults: defaults, trash: trash)
        secondCopies = SecondCopies(defaults: defaults, freeSpace: self.freeSpace) { [session] in session.folder }
        network = NetworkSettings(defaults: defaults)
        takes = TakeLog(defaults: defaults)
        film = FilmDesk(defaults.data(forKey: "film").flatMap { try? JSONDecoder().decode(FilmSettings.self, from: $0) } ?? FilmSettings())
        processor = try MonitorProcessor()
        renderer = try MonitorRenderer(processor: processor)
        pump = FramePump(processor: processor)
        options = load("analysis") ?? options
        waveformMode = load("waveform") ?? waveformMode
        // Version 0.8.0 kept them with the other options.
        measuring = load("measuring") ?? ScopeMeasuring(options)
        scopeSettings = load("scopes") ?? scopeSettings
        viewer = load("viewer") ?? viewer
        plan = load("shooting") ?? plan
        workspace = load("workspace") ?? workspace
        showsScopes = load("showsScopes") ?? showsScopes
        showsFilmstrip = load("showsFilmstrip") ?? showsFilmstrip
        thumbnailWidth = load("thumbnailWidth") ?? thumbnailWidth
        bottomHeight = load("bottomHeight") ?? bottomHeight
        luts = load("luts") ?? luts
        project = load("project") ?? project
        workflowSettings = load("workflowSettings") ?? workflowSettings
        workflow = load("workflow")
        skipsHome = load("skipsHome") ?? false
        showsFocusFrames = load("showsFocusFrames") ?? showsFocusFrames
        showsHome = !skipsHome || workflow == nil
        presets = load("presets") ?? presets
        overlayStrength = load("overlayStrength") ?? overlayStrength
        if !showsHome, let workflow {
            (openStep, tool) = (workflow.steps.first, workflow.tools[0])
            // The simulator or a camera are not there yet, but film and overlay belong to the job from the start.
            hasBegun = true
            enter(workflow, from: nil)
        }
        film.onSettings = { [weak self] old in self?.filmChanged(old) }
        film.onView = { [weak self] in self?.filmViewChanged() }
        // Tests have settings of their own, and must not touch what waits for somebody.
        if defaults === UserDefaults.standard { Task { await fetchWaiting() } }
        session.onProblem { [weak self] folder in Task { @MainActor in self?.tellUnsaved(folder) } }
        configurePump()
    }

    /// Photos of cameras that do not keep them wait here until they are in their folder.
    @ObservationIgnored var waitingRoom = WaitingRoom.standard

    /// Photos that were left from last time, because the disk was full or the app was ended too early.
    func fetchWaiting() async {
        let files = WaitingRoom.files(in: waitingRoom)
        guard !files.isEmpty else { return }
        var count = 0
        for url in files {
            do {
                let target = try session.destination(for: url.lastPathComponent, sharing: [])
                defer { session.release(target) }
                try await Task.detached(priority: .userInitiated) { try WaitingRoom.deliver(url.filePath, to: target) }.value
                session.add(.photo, name: target.lastPathComponent, detail: "", state: .onMac(target))
                secondCopies.add(target)
                count += 1
            } catch {
                notice = ("Photos are still waiting", "\(files.count - count) photo\(files.count - count == 1 ? "" : "s") from last time could not be moved to the folder of today: \(error.localizedDescription) They are safe in \(waitingRoom.filePath)")
                return
            }
        }
        notice = (count == 1 ? "One photo was still waiting" : "\(count) photos were still waiting", "They came from the camera last time, but did not get into their folder. Now they are in the folder of today.")
    }

    /// A camera with the basic functions only.
    var experimentalBrand: CameraBrand? { mode == .photo && connection == .usbPhoto ? info.flatMap { CameraBrand(model: $0.model) }.flatMap { $0.isExperimental ? $0 : nil } : nil }

    private func backend(for choice: ConnectionChoice) -> (any CameraBackend)? {
        if let makeBackend { return makeBackend(choice) }
        switch choice {
        case .none: return nil
        case .usbPhoto: return USBCamera(helper: Bundle.main.bundleURL.appending(path: "Contents/MacOS/r5c-usb-helper"), log: connectionLog, waitingRoom: waitingRoom)
        case .networkVideo: return access.map { BrowserRemoteCamera(access: $0, log: connectionLog) }
        case .simulatedPhoto: return SimulatedCamera(mode: .photo)
        case .simulatedVideo: return SimulatedCamera(mode: .video)
        }
    }

    /// False colour has to know the curve of the incoming picture. The simulator also shows log the way people expect to see it.
    func followCurve() {
        let picture = (mode ?? workflow?.mode) == .photo ? ShootProject.Picture(curve: .rec709, space: .bt709) : project.picture
        take(signal: picture)
        // A built-in LUT only fits its own signal. One that somebody has imported stays.
        let fitting = LUTFile.viewing(picture.curve, picture.space)
        if activeLUT?.isBuiltIn == true {
            if activeLUT != fitting {
                apply(lut: fitting)
                hidLUT = fitting == nil
            }
        } else if activeLUT == nil, connection == .simulatedVideo || hidLUT, let fitting {
            apply(lut: fitting)
        }
    }

    /// The simulator follows the project. On a real camera the same values have to be set in its menus.
    private func configureSimulator() {
        guard let simulator = camera as? SimulatedCamera else { return }
        let rate = project.sensorRate, picture = project.picture
        let mode = project.recordingMode, frames = project.frameCount
        Task { await simulator.setOnBody(frameRate: rate, curve: picture.curve, space: picture.space, recordingMode: mode, frames: frames) }
    }

    /// What cannot be written never takes the place of what is saved.
    func store(_ value: some Encodable, _ key: String) { if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) } }

    private func load<Value: Decodable>(_ key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    func has(_ capability: CameraCapabilities) -> Bool { info?.capabilities.contains(capability) ?? false }
    var isSimulated: Bool { connection == .simulatedPhoto || connection == .simulatedVideo }
    /// Nothing that must not be disturbed. While a list of settings is being sent, a photo or a series would get half of the old and half of the new values.
    var isIdle: Bool { !isCapturing && !isBursting && !isSequenceRunning && !isApplying }
    var isRecording: Bool { recordingStart != nil }
    /// The last press in frame recording that came from this app.
    @ObservationIgnored private var lastPress: ContinuousClock.Instant?
    var isRecordingOnMac: Bool { macRecordingStart != nil }
    /// PHOTO or VIDEO, as needed by the current connection.
    var mode: CameraMode? { info?.mode ?? connection.mode }
    var hasPicture: Bool { imageSize != nil }

    func setting(_ key: SettingKey) -> CameraSetting? { settings.first { $0.key == key } }

    /// Exposure at a glance, for example “ISO 400 · 1/125 · f/4”.
    private func exposureSummary(shutter: String? = nil, change: BracketPlan.Frame? = nil) -> String {
        let balance = mode == .video ? (setting(.whiteBalance)?.value == "awb" ? "AWB" : setting(.colorTemperature)?.displayValue) : nil
        let iso = setting(.iso).map { $0.format == .gain ? $0.displayValue : "ISO \($0.value)" }
        let speed = shutter ?? (change?.key == .shutterSpeed ? change?.value : nil) ?? setting(.shutterSpeed)?.displayValue
        return [iso, speed, setting(.aperture)?.displayValue, balance, change.map { Self.stops($0.stops) }].compactMap(\.self).joined(separator: " · ")
    }

    /// For example “−1⅓ EV”.
    static func stops(_ value: Double) -> String {
        let thirds = Int((value * 3).rounded())
        return thirds == 0 ? "0 EV" : (thirds < 0 ? "−" : "+") + ShootingPlan.stopsLabel(abs(thirds))
    }

    /// Runs independently of any window, because other windows may stay open without the main one.
    func begin() {
        guard background == nil else { return }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareForSleep() }
        }
        // Without this, switching to another app while holding the button would keep the camera shooting.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.endBurst() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.session.refresh() }
        }
        ShortcutActions.run = { [weak self] action in
            guard let self else { throw ShortcutProblem.notReady }
            return try await perform(action)
        }
        session.refresh()
        secondCopies.begin()
        restoreAvailableUpdate()
        background = Task { await run() }
    }

    /// Restores the last connection, then watches devices, signal and disk space.
    private func run() async {
        if let saved = defaults.string(forKey: Self.connectionKey).flatMap(ConnectionChoice.init), saved != .none, !saved.isHardware {
            select(connection: saved)
        }
        await withTaskGroup(of: Void.self) { group in
            for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
                group.addTask {
                    for await _ in NotificationCenter.default.notifications(named: name).map({ _ in () }) { await self.refreshDevices() }
                }
            }
            // Listening has begun, so nothing that is plugged in meanwhile is missed.
            group.addTask { await self.refreshDevices() }
            group.addTask {
                while (try? await Task.sleep(for: Self.pollInterval)) != nil { await self.poll() }
            }
            group.addTask {
                // The first look waits, so it never holds up the start of the app or a connection.
                guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
                repeat { await self.checkForUpdatesIfDue() } while (try? await Task.sleep(for: .seconds(60 * 60))) != nil
            }
            group.addTask {
                var second = 0
                while (try? await Task.sleep(for: .seconds(1))) != nil {
                    await self.checkSignal()
                    if second.isMultiple(of: 5) { await self.checkDisk() }
                    second += 1
                }
            }
        }
    }

    /// Dials on the camera and the battery change without the app, and a pulled cable shows up here too.
    private func poll() async {
        guard connection == .usbPhoto, isIdle, requested.isEmpty, let camera else { return }
        do {
            let current = try await camera.settings()
            if isCurrent(camera), requested.isEmpty { update(current) }
            // Photos taken with the button on the camera, and files that came late.
            if isCurrent(camera), isIdle { collect(try await camera.newFiles(within: .zero), in: lateSeries ?? animationForNewPhotos) }
        } catch {
            if case CameraError.connectionLost = error, isCurrent(camera) { report(error) }
        }
    }

    /// In PHOTO mode, settings that the camera decides itself in its exposure mode are shown, but locked, with the reason.
    func update(_ current: [CameraSetting]) {
        let shown = mode == .photo ? SettingRules.apply(current) : current
        // Values the camera refused may work in another mode.
        if ExposureMode(shown.first { $0.key == .exposureMode }?.value) != ExposureMode(reported.first { $0.key == .exposureMode }?.value) { refused = [:] }
        // A camera that was only slow takes the value after all.
        for setting in shown where refused[setting.key]?.contains(setting.value) == true { refused[setting.key]?.remove(setting.value) }
        if reported != shown {
            reported = shown
            followPlan()
        }
        lastSettingsRead = .now
    }

    /// Follows a camera in VIDEO mode, which reports changes itself. Recording may also be started on its body.
    private func watch(_ camera: any CameraBackend) {
        watching = Task { [weak self] in
            while !Task.isCancelled, await self?.look(at: camera) == true { try? await Task.sleep(for: Self.watchInterval) }
        }
    }

    /// Returns whether it makes sense to look again.
    private func look(at camera: any CameraBackend) async -> Bool {
        guard isCurrent(camera) else { return false }
        do {
            if let status = try await camera.status(), isCurrent(camera) { update(status) }
            let current = try await camera.settings()
            if isCurrent(camera), requested.isEmpty { update(current) }
        } catch {
            guard !Task.isCancelled, isCurrent(camera) else { return false }
            if case CameraError.connectionLost = error {
                report(error)
                return false
            }
        }
        return true
    }

    private func update(_ status: CameraStatus) {
        if timecode != status.timecode { timecode = status.timecode }
        if hasTimecode != (status.timecode != nil) { hasTimecode = status.timecode != nil }
        var rest = status
        rest.timecode = nil
        guard rest != cameraStatus else { return }
        let previous = cameraStatus
        cameraStatus = rest
        switch status.recording {
        case .recording where recordingStart == nil:
            let isFrame = RecordingMode.reported(status.recordingText) == .frame
            // The press of the app itself is counted when the camera has taken it, see `toggleRecording`.
            if !isFrame || !isSwitchingRecording && lastPress.map({ .now - $0 > .seconds(2) }) ?? true { takes.begin(project, timecode: status.timecode, exposure: exposureSummary(), isFrame: isFrame) }
            recordingStart = isFrame ? Date() : takes.takes.first?.start ?? Date()
            self.status = isFrame ? "Taking \(project.frameCount == 1 ? "a frame" : "\(project.frameCount) frames")" : "Recording a clip in the camera"
        case .standby where RecordingMode.reported(status.recordingText) == .frame && takes.animation != nil:
            // The camera stops by itself after its frames, and the clip goes on with the next press.
            if recordingStart != nil { self.status = "\(takes.animation?.presses ?? 0) presses so far" }
            recordingStart = nil
        case .standby where takes.animation != nil && previous.flatMap({ RecordingMode.reported($0.recordingText) }) == .frame:
            // Leaving the mode joins the frames to one clip.
            takes.end(timecode: status.timecode)
            recordingStart = nil
            self.status = "The camera joins the frames to one clip"
        case .standby:
            takes.end(timecode: recordingStart == nil ? nil : status.timecode, isSeen: recordingStart != nil)
            guard recordingStart != nil else { break }
            recordingStart = nil
            self.status = "Clip stopped"
            clearStatus("Clip stopped", after: .seconds(6))
        default: break
        }
    }

    func isCurrent(_ camera: any CameraBackend) -> Bool { self.camera === camera }

    /// News that is old after a moment. Anything that came later stays.
    private func clearStatus(_ text: String, after time: Duration) {
        Task {
            try? await Task.sleep(for: time)
            if status == text { status = "Connected to \(info?.model ?? "the camera")" }
        }
    }

    /// A USB session that is cut off by sleep can leave the camera blocked.
    private func prepareForSleep() {
        guard connection.isHardware, let camera else { return }
        // macOS waits for this handler before it sleeps, so it has to block until the camera is closed.
        let closed = DispatchSemaphore(value: 0)
        Task.detached {
            await camera.disconnect()
            closed.signal()
        }
        _ = closed.wait(timeout: .now() + 10)
        select(connection: .none)
        errorText = "The camera was disconnected because the Mac went to sleep. Connect it again to continue."
        errorTopic = nil
    }

    /// macOS can take a while to answer, for example when an iPhone nearby offers its camera, so it is not asked on the main thread.
    private func refreshDevices() async {
        deviceToken += 1
        let token = deviceToken
        let found = await Task.detached(priority: .userInitiated) { (CaptureDeviceSource.availableDevices(), CaptureDeviceSource.availableAudioDevices()) }.value
        guard token == deviceToken else { return }
        (devices, audioDevices) = found
        let lost = audio.flatMap { audioDevices.contains($0) ? nil : $0 }
        if lost != nil { (audio, audioLevels) = (nil, nil) }
        if case .device(let active) = video, !devices.contains(active) {
            // A capture card takes its own sound with it, so there is only one thing to say.
            select(video: .none)
            errorText = "“\(active.name)” was disconnected."
            errorTopic = .picture
        } else if let lost, video != .none {
            // The picture goes on, and so does its recording. Only the sound is missing from here on.
            answer("The sound has stopped", "“\(lost.name)” was disconnected. The picture\(isRecordingOnMac ? " and its recording go" : " goes") on without sound.")
        }
    }

    private func checkSignal() {
        // While the shutter is open or the release is held, the camera sends no picture.
        let stalled = isLive && isIdle && (pump.timeSinceNewestFrame ?? .zero) > Self.stallLimit
        if isStalled != stalled { isStalled = stalled }
        measureLiveFilm()
    }

    private func checkDisk() async {
        guard isRecordingOnMac, let free = await session.freeBytes(), free < Self.reservedBytes else { return }
        await stopMacRecording(because: CameraError.deviceFailure("The disk is almost full, so the recording was stopped. The movie is saved."))
    }

    /// Keeps the Mac awake while something is running, and the display while a live picture is shown.
    private func noteWork() {
        let isWorking = !isIdle
        cameraWorking.withLock { $0 = isWorking }
    }

    /// The Mac does not go to sleep by itself.
    var keepsAwake: Bool { activity != nil }

    func updateActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        // Sleep would end the connection to a real camera, and recordings would no longer be noted.
        guard isLive || isSequenceRunning || isRecordingOnMac || merges.isBusy || (info != nil && connection.isHardware) else { return }
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, isLive ? .idleDisplaySleepDisabled : .idleSystemSleepDisabled], reason: "Monitoring, capturing or controlling a camera")
    }

    /// Ends everything in an orderly way before the app quits.
    func shutdown(finishingCopies: Bool = false) async {
        keepChoices()
        await stopSequence()
        await stopBurst()
        await stopMacRecording()
        await savingMovie?.value
        await source?.stop()
        if finishingCopies {
            await copying?.value
            await secondCopies.finish()
            for job in Array(preparing.values) { await job.task.value }
            await merges.finish()
        } else {
            for job in preparing.values { job.task.cancel() }
            await merges.cancelAll()
        }
        if leftStackOn, let camera { _ = await Task { _ = try? await camera.set(.focusBracketing, to: "Off") }.finishes(within: .seconds(5)) }
        await camera?.disconnect()
        await releasing?.value
        session.close()
    }

    /// A merge is running, or waits for its photos.
    var isMerging: Bool { merges.isBusy || !preparing.isEmpty }

    func useSecondFolder(_ url: URL?) { do { try secondCopies.use(url) } catch { report(error) } }

    /// The camera and the connection a photo comes from.
    @ObservationIgnored private var origins: [SessionItem.ID: (connection: Int, identity: Int?)] = [:]
    /// How far the clock of the camera is from the one of this Mac, by the last photo.
    @ObservationIgnored private var clockOffset: TimeInterval?
    @ObservationIgnored private var hasToldUncopied = false
    @ObservationIgnored private var toldFolders: Set<String> = []

    /// Photos that have not arrived on this Mac yet.
    var waitingCopies: Int { session.items.count { $0.state == .copying } }

    // MARK: - Connections

    /// A USB camera is only connected after the user has confirmed the switch position, and it is never
    /// restored at launch: remote control commands can freeze the R5 C while it is in VIDEO mode.
    func select(connection choice: ConnectionChoice) {
        switch choice {
        case .usbPhoto:
            usbWarning = CameraTakers.warning(for: CameraTakers.canonTools(in: runningProcesses()))
            isConfirmingUSB = true
        case .networkVideo: isConnectingNetwork = true
        default: start(choice)
        }
    }

    /// Browser Remote in VIDEO mode. The address and login are shown in the camera's network settings.
    func connectNetwork(_ access: RemoteAccess) {
        self.access = access
        start(.networkVideo)
    }

    func connectConfirmedUSB() { start(.usbPhoto) }

    private func start(_ choice: ConnectionChoice) {
        connection = choice
        refused = [:]
        isLiveViewUnexposed = false
        connectionToken += 1
        let token = connectionToken
        // An attempt that is still waiting for an answer would hold up the next one.
        if let connecting { Task { await connecting.disconnect() } }
        defaults.set(choice.isHardware ? ConnectionChoice.none.rawValue : choice.rawValue, forKey: Self.connectionKey)
        enqueue { await self.apply(connection: choice, token: token) }
    }

    func select(video choice: VideoChoice) {
        video = choice
        enqueue { await self.apply(video: choice) }
    }

    func select(audio choice: CaptureDeviceSource.Device?) {
        guard audio != choice else { return }
        // Another input means a new start of the picture, which would end the recording.
        guard !isRecordingOnMac else { return answer("The Mac is recording", "Stop the recording first, then choose another sound input.") }
        audio = choice
        if video != .none { select(video: video) }
    }

    /// Connection changes run strictly one after another, even when switching quickly.
    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = transition
        transition = Task {
            await previous?.value
            await operation()
        }
    }

    private func apply(connection choice: ConnectionChoice, token: Int) async {
        await stopSequence()
        await stopBurst()
        if video == .backend {
            video = .none
            await apply(video: .none)
        }
        // Commands still waiting for the old camera may fail now, which must not affect the new one.
        if let previous = camera {
            let earlier = releasing
            // The series of the camera goes on by itself, but the next press on its body must not begin another one.
            let switchesOff = leftStackOn
            releasing = Task {
                await earlier?.value
                if switchesOff { _ = await Task { _ = try? await previous.set(.focusBracketing, to: "Off") }.finishes(within: .seconds(5)) }
                await previous.disconnect()
            }
        }
        watching?.cancel()
        (cameraStatus, timecode, hasTimecode) = (nil, nil, false)
        camera = nil
        info = nil
        reported = []
        requested = [:]
        progress = nil
        phase = nil
        recordingStart = nil
        isCapturing = false
        isBursting = false
        lateSeries = nil
        originalDriveMode = nil
        pausedStack = false
        (hasFocused, focusesNext) = (false, false)
        recentShots = [:]
        knownFiles = [:]
        focusMarks = FocusMarks()
        clockOffset = nil
        isSwitchingRecording = false
        status = "Not connected"
        updateActivity()
        guard token == connectionToken, let backend = backend(for: choice) else { return }
        status = choice == .networkVideo ? "Connecting, which can take half a minute. Allow access to the local network if macOS asks." : "Connecting…"
        // The same camera can only be opened again once its last session has ended.
        if choice.isHardware { await releasing?.value }
        connecting = backend
        defer { connecting = nil }
        do {
            let connected = try await backend.connect(), current = try await backend.settings()
            guard token == connectionToken else { return await backend.disconnect() }
            update(current)
            camera = backend
            info = connected
            status = "Connected: \(connected.model)"
            updateActivity()
            followCurve()
            if connected.mode == .video {
                configureSimulator()
                watch(backend)
            } else {
                await putFilmInSimulator()
                await switchOffForgottenStack(backend)
            }
            // USB live view is unconfirmed for the R5 C, so there it only starts on request.
            if connected.capabilities.contains(.liveView) && video == .none && !choice.isHardware {
                video = .backend
                await apply(video: .backend)
            }
        } catch {
            await backend.disconnect()
            // Only reset if nothing else has been selected in the meantime.
            guard token == connectionToken else { return }
            connection = .none
            status = "Not connected"
            report(error, during: choice)
        }
    }

    private func apply(video choice: VideoChoice) async {
        videoToken += 1
        let token = videoToken
        await stopMacRecording()
        await source?.stop()
        source = nil
        followingFocus?.cancel()
        (focusFrames, focusTarget) = ([], nil)
        isLive = false
        isStalled = false
        framesPerSecond = nil
        audioLevels = nil
        pump.reset()
        showLive()
        renderer.show(clean: nil)
        let next: (any VideoSource)? = switch choice {
        case .none: nil
        case .backend: camera.map { [cameraWorking, audio] in
                let picture = BackendLiveViewSource(camera: $0, hasTestTone: connection == .simulatedVideo && audio == nil, isCameraWorking: { cameraWorking.withLock { $0 } })
                return audio.map { SourceWithSound(picture: picture, sound: CaptureDeviceSource(sound: $0), onSilence: { [weak self] error in Task { @MainActor in self?.soundFailed(error, token: token) } }) } ?? picture
            }
        case .device(let device): CaptureDeviceSource(device: device, audio: audio)
        }
        guard let next else { return }
        // Weak, so a model that is no longer used also ends its source.
        let fail: @Sendable (any Error) -> Void = { [weak self] error in
            Task { @MainActor in self?.videoFailed(error, choice: choice, token: token) }
        }
        do {
            try await next.start(onFrame: { [pump, weak self] frame in
                do { try pump.handle(frame) { [weak self] in self?.show($0, token: token) } } catch { fail(error) }
            }, onAudio: { [pump, weak self] chunk in
                pump.handle(chunk) { [weak self] levels in if let self, token == self.videoToken { self.audioLevels = levels } }
            }, onFailure: fail)
            source = next
            if choice == .backend, has(.focusFrames), let camera { followFocus(of: camera, token: token) }
        } catch {
            await next.stop()
            videoFailed(error, choice: choice, token: token)
        }
    }

    /// The frames come with the live view, so looking at them costs the camera nothing.
    private func followFocus(of camera: any CameraBackend, token: Int) {
        followingFocus = Task { [weak self] in
            while !Task.isCancelled {
                let frames = await camera.focusFrames()
                guard let self, token == videoToken, !Task.isCancelled else { return }
                let shown = isStalled ? [] : frames
                if focusFrames != shown { focusFrames = shown }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// A microphone that does not work is no reason to go without the picture.
    private func soundFailed(_ error: any Error, token: Int) {
        guard token == videoToken, audio != nil else { return }
        audio = nil
        audioLevels = nil
        answer("There is no sound", "\(error.localizedDescription) The picture goes on without it.")
    }

    private func videoFailed(_ error: any Error, choice: VideoChoice, token: Int) {
        guard token == videoToken, video == choice else { return }
        report(error)
        select(video: .none)
    }

    private func show(_ delivery: FrameDelivery, token: Int) {
        guard token == videoToken else { return }
        if !isLive { isLive = true }
        if isStalled { isStalled = false }
        if let clean = delivery.clean { renderer.show(clean: clean) }
        if let rate = delivery.framesPerSecond { framesPerSecond = rate }
        // The first look at the film does not wait for the next second.
        if film.settings.isOn, film.liveAnalysis == nil { measureLiveFilm() }
        if viewing == .live { show(delivery) }
    }

    private func show(_ delivery: FrameDelivery) {
        guard let texture = delivery.texture else { return }
        let size = CGSize(width: texture.width, height: texture.height)
        if imageSize != size { imageSize = size }
        renderer.show(monitor: texture)
        if let images = delivery.scopes {
            scopes = images
            measureSpot()
        }
    }

    /// Reads the signal, like the scopes: before any LUT, and as often as they do.
    private func measureSpot() {
        guard !isShowingMovie else { return spotReading = nil }
        let level = spot.flatMap { spot in (still ?? pump.newestFrame)?.level(x: spot.x, y: spot.y, expandsRange: shownOptions.expandsRange) }
        let reading = level.map { SpotReading(level: $0, curve: shownOptions.curve, space: shownOptions.space, lut: usesLUT ? activeCube : nil, strength: options.lutStrength) }
        if spotReading != reading { spotReading = reading }
    }

    /// The options as they fit what the viewer shows. Photos and stills are finished pictures, whatever signal the live picture has.
    var shownOptions: AnalysisOptions {
        guard isShowingFile else { return options }
        var fitting = options
        (fitting.curve, fitting.space, fitting.expandsRange) = (.rec709, .bt709, false)
        return fitting
    }

    /// Stills already have the LUT, and one for a log or HDR signal does not fit photos.
    private var usesLUT: Bool {
        guard isShowingFile else { return true }
        let isStill = if case .item(let id) = viewing { session.items.first { $0.id == id }?.kind == .still } else { false }
        return !options.curve.needsViewingLUT && !isStill
    }

    private var isShowingFile: Bool {
        switch viewing {
        case .item, .flipbook: true
        default: false
        }
    }

    /// The LUT is part of what is on the screen, so the scopes can measure it.
    var isMeasuringLUTPossible: Bool { activeLUT != nil && usesLUT && !showsPositive }
    /// What the waveform and the histogram show. A picture with its LUT is in Rec.709.
    var waveformCurve: SignalCurve { isMeasuringLUTPossible && measuring.waveformAfterLUT ? .rec709 : shownOptions.curve }
    var vectorSpace: SignalSpace { isMeasuringLUTPossible && measuring.vectorAfterLUT ? .bt709 : shownOptions.space }

    /// What the incoming picture is. In VIDEO (Cinema), it is a part of the project.
    func choose(signal picture: ShootProject.Picture) {
        if mode == .video || mode == nil && workflow?.mode == .video { project.picture = picture } else { take(signal: picture) }
    }

    /// The level for skin moves along, unless somebody has chosen another one.
    func take(signal picture: ShootProject.Picture) {
        guard options.curve != picture.curve || options.space != picture.space else { return }
        var new = options
        (new.curve, new.space) = (picture.curve, picture.space)
        if abs(options.zebraBandLevel - workflowSettings.skin.level(in: options.curve)) < 1 { new.zebraBandLevel = workflowSettings.skin.level(in: picture.curve) }
        options = new
    }

    // MARK: - Stills

    func toggleFreeze() {
        if viewing != .live { return showLive() }
        guard isLive, let frame = pump.newestFrame else { return }
        present(still: frame, as: .frozen)
    }

    /// Marks a photo and shows it in the viewer, with all aids and scopes. Movies open in their default app.
    /// `isExplicit` is a double-click or Play, not just stepping through the photos. `isArriving` is a new photo that opens by itself.
    func show(_ item: SessionItem, isExplicit: Bool = false, isArriving: Bool = false) {
        selection = item.shot
        guard item.url != nil else { return }
        // Its next frame would take the place of the photo again.
        flipbook?.cancel()
        if item.kind == .movie { play(item, isExplicit: isExplicit) } else { load(item, isArriving: isArriving) }
    }

    /// Plays a movie in the viewer if macOS can. Others, such as Cinema RAW Light, only open in their own app when that is asked for.
    private func play(_ item: SessionItem, isExplicit: Bool) {
        guard let url = item.url else { return }
        stillToken += 1
        let token = stillToken
        Task {
            let isPlayable = (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
            guard token == stillToken else { return }
            guard isPlayable else {
                if isExplicit {
                    openExternally(url)
                    status = "Opened \(item.name) in another app, because this Mac cannot play it here"
                } else { status = "\(item.name) cannot be played here. Double-click it to open it in its own app." }
                return
            }
            still = nil
            // Leaving another movie ends its player, so the new one comes afterwards.
            viewing = .movie(item.id)
            stopPlayback()
            player = AVPlayer(url: url)
            pump.setPaused(true)
            // The numbers would be those of the live picture.
            (scopes, spotReading) = (nil, nil)
            // Stepping through the photos only shows it, a double-click plays.
            if isExplicit { player?.play() }
        }
    }

    /// Nobody sees a movie or a flipbook behind another page.
    func pausePlayback() {
        player?.pause()
        if case .flipbook = viewing { showLive() }
    }

    private func stopPlayback() {
        player?.pause()
        player = nil
    }

    private func load(_ item: SessionItem, isArriving: Bool = false) {
        guard let url = item.url else { return }
        stillToken += 1
        let token = stillToken, previous = loading
        // One after another, so holding an arrow key does not start dozens of RAW conversions at once. Photos passed on the way are left out.
        loading = Task {
            await previous?.value
            guard token == stillToken else { return }
            // The orientation may have been corrected meanwhile.
            let turns = session.items.first { $0.id == item.id }?.turns ?? item.turns
            if session.items.first(where: { $0.id == item.id })?.film != nil {
                shownTurns = turns
                if await !showFilm(item, turns: turns, token: token), token == stillToken { cannotDisplay(item, isArriving: isArriving) }
                return
            }
            let frame = await Self.load(url, maxPixelSize: viewer.zoom == .fit ? Self.previewSize : Self.fullSize, turns: turns)
            guard token == stillToken else { return }
            shownTurns = turns
            if let frame { present(still: frame, as: .item(item.id)) } else { cannotDisplay(item, isArriving: isArriving) }
        }
    }

    /// Marks the photo to the left (`-1`) or right (`1`) in the filmstrip. The viewer follows.
    func selectNeighbor(_ offset: Int, extends: Bool = false) {
        let shots = session.visibleShots
        guard !shots.isEmpty else { return }
        let current = shots.firstIndex { $0.id == selection }
        let next = current.map { min(shots.count - 1, max(0, $0 + offset)) } ?? shots.count - 1
        guard next != current else { return }
        if extends { extend(to: shots[next].id) } else { select(shots[next]) }
    }

    func select(_ shot: Shot) {
        selection = shot.id
        anchor = shot.id
        if workspace == .viewer { show(shot.lead) }
    }

    /// Opens a photo from the grid in the viewer.
    func open(_ shot: Shot) {
        workspace = .viewer
        show(shot.lead, isExplicit: true)
    }

    var selectedShot: Shot? { selection.flatMap { id in session.groups.lazy.flatMap(\.shots).first { $0.id == id } } }

    /// The marked series, or else the latest one.
    var selectedSeries: PhotoSeries? {
        if let shot = selectedShot { return shot.lead.series.flatMap { session.series[$0] } }
        return session.groups.last { $0.series != nil }?.series
    }

    /// The marked photos that can be seen. Nothing must happen to photos that a filter or another folder hides.
    var chosen: Set<UUID> { marked.isEmpty ? [] : marked.intersection(session.groups.lazy.flatMap(\.shots).map(\.id)) }

    /// A marked photo is film. Goes through the photos once, whatever is marked.
    var hasChosenFilm: Bool { !marked.isEmpty && session.groups.contains { $0.shots.contains { marked.contains($0.id) && $0.items.contains { $0.film != nil } } } }

    func rate(_ rating: Int) { rate(chosen, rating) }

    /// A frame that is left out must not shine through any longer.
    func rate(_ shots: Set<UUID>, _ rating: Int) {
        session.rate(shots, rating)
        followLastPhoto()
    }

    /// In Stop Motion also while the overlay is off, because a button shows the last frame.
    private func followLastPhoto() { if showsOverlay || workflow == .stopMotion, overlaySource == .lastPhoto { refreshOverlay() } }

    /// By a quarter, clockwise with 1 and back with -1.
    func rotate(_ shots: Set<UUID>, by turns: Int) {
        session.rotate(shots, by: turns)
        updateShownPhoto()
    }

    /// Shows the photos of another folder.
    func open(_ place: Place) {
        selection = nil
        session.open(place)
    }

    func browse(_ folder: URL?) {
        selection = nil
        session.browse(folder)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open"
        panel.message = "Choose a folder with photos. Folders directly inside it are listed too."
        panel.directoryURL = session.root
        guard panel.runModal() == .OK, let url = panel.url else { return }
        showPhotos()
        browse(url)
    }

    /// Whoever opens a folder wants to see what is in it.
    func showPhotos() {
        if showsHome { begin(.review) } else if workspace == .viewer, !showsFilmstrip { workspace = .grid }
    }

    /// The folder that a movie of an earlier day goes on in, if another one is open.
    private func show(_ folder: URL) {
        guard !session.shows(folder) else { return }
        selection = nil
        session.show(folder)
    }

    /// Photos about to be taken have to be on the screen.
    private func showNewPhotos() {
        let place = session.place, root = session.root
        session.showNewPhotos()
        if session.place != place || session.root != root { selection = nil }
    }

    func findSeries() {
        Task {
            let count = await session.findSeries()
            status = count == 0 ? "No series found among the single photos" : "Found \(count) series"
        }
    }

    /// Loads the photo in the viewer again if it has been turned.
    private func updateShownPhoto() {
        if case .item(let id) = viewing, let item = session.items.first(where: { $0.id == id }), item.turns != shownTurns { load(item) }
    }

    // MARK: - Marking photos

    /// A click on a photo. With ⌘ it is added or taken away, with ⇧ everything up to it is marked.
    func click(_ shot: Shot, modifiers: NSEvent.ModifierFlags = []) {
        if modifiers.contains(.command) {
            var all = marked
            if all.remove(shot.id) == nil { all.insert(shot.id) }
            mark(all, active: all.contains(shot.id) ? shot.id : session.visibleShots.last { all.contains($0.id) }?.id)
            anchor = shot.id
        } else if modifiers.contains(.shift) { extend(to: shot.id) } else { select(shot) }
    }

    /// Marks everything between the last click and this photo.
    private func extend(to shot: UUID) {
        let shots = session.visibleShots.map(\.id), start = anchor ?? selection
        guard let end = shots.firstIndex(of: shot) else { return }
        let from = start.flatMap(shots.firstIndex) ?? end
        mark(Set(shots[min(from, end)...max(from, end)]), active: shot)
        anchor = start ?? shot
    }

    private func mark(_ shots: Set<UUID>, active: UUID?) {
        selection = active
        marked = shots
    }

    func markAll() { mark(Set(session.groups.flatMap(\.shots).map(\.id)), active: selection ?? session.visibleShots.last?.id) }

    /// All photos of a series, with the results that were merged from them.
    func markSeries(_ id: PhotoSeries.ID) {
        let shots = session.groups.first { $0.id == id }?.shots.map(\.id) ?? []
        mark(Set(shots), active: shots.first)
        anchor = shots.first
    }

    /// The marked photos, or only this one if it is not among them. That is what people expect from a context menu.
    func targets(of shot: Shot) -> Set<UUID> { marked.contains(shot.id) ? chosen.union([shot.id]) : [shot.id] }

    // MARK: - Deleting photos

    struct Deletion: Identifiable, Equatable {
        let id = UUID()
        /// Everything, and what is left of it if merged results are kept.
        let shots: Set<UUID>
        let photos: Set<UUID>
        let files: Int
        /// `nil` for very many files, because reading their sizes would hold up the question.
        let bytes: Int64?
        var results: Int { shots.count - photos.count }
    }

    /// Asks before photos are moved to the Trash, unless a single one is deleted and that has been switched off.
    func askToDelete(_ shots: Set<UUID>) {
        let chosen = session.shots(shots), files = session.files(of: shots)
        guard !chosen.isEmpty else { return }
        guard !files.isEmpty else { return report(CameraError.deviceFailure("These photos are only on the camera's card, and the app never deletes anything there. Use Remove from List to hide them.")) }
        let used = merges.photosInUse, waiting = preparing.values.reduce(into: Set<UUID>()) { $0.formUnion($1.shots) }
        let isNeeded = chosen.contains { shot in
            waiting.contains(shot.id) || shot.items.contains { item in item.isBusy || item.url.map(used.contains) == true || item.series != nil && (item.series == runningSeries || item.series == lateSeries) }
        }
        guard !chosen.contains(where: { $0.items.contains { $0.folder.map(session.cards.contains) == true } }) else {
            return report(CameraError.deviceFailure("These photos are on a camera's card, and the app never deletes anything there. Copy them to this Mac first, for example with the Finder."))
        }
        guard !isNeeded else { return report(CameraError.deviceFailure("Some of these photos are still being taken, copied or merged. Delete them when that has finished.")) }
        let bytes = files.count > 500 ? nil : files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        // Everything but pictures and movies that can be merged again.
        let photos = Set(chosen.filter { shot in shot.lead.kind != .merged && !(shot.lead.kind == .movie && MergedName((shot.lead.name as NSString).deletingPathExtension) != nil) }.map(\.id))
        let request = Deletion(shots: Set(chosen.map(\.id)), photos: photos.isEmpty ? Set(chosen.map(\.id)) : photos, files: files.count, bytes: bytes)
        if chosen.count == 1, deletesWithoutAsking { confirm(request) } else { deletion = request }
    }

    /// Single photos go to the Trash at once.
    var deletesWithoutAsking: Bool {
        get { access(keyPath: \.deletesWithoutAsking); return defaults.bool(forKey: "deletesWithoutAsking") }
        set { withMutation(keyPath: \.deletesWithoutAsking) { defaults.set(newValue, forKey: "deletesWithoutAsking") } }
    }

    func confirm(_ request: Deletion, keepingResults: Bool = false) {
        deletion = nil
        let doomed = keepingResults ? request.photos : request.shots, shots = session.visibleShots
        // The next photo takes over, as in other photo apps, or the one before at the end.
        let last = shots.lastIndex { doomed.contains($0.id) } ?? 0
        let next = shots[min(last, shots.count)...].first { !doomed.contains($0.id) } ?? shots[..<min(last, shots.count)].last { !doomed.contains($0.id) }
        let isShown = switch viewing {
        case .item(let id), .movie(let id): session.items.contains { $0.id == id && doomed.contains($0.shot) }
        default: false
        }
        // A movie must not play from a file that is going to the Trash.
        if isShown, case .movie = viewing { stopPlayback() }
        Task {
            let (removal, failure) = await session.delete(doomed)
            let count = Set(removal.items.map(\.shot)).count
            selection = next?.id
            if isShown, removal.items.contains(where: { item in viewing == .item(item.id) || viewing == .movie(item.id) }) { if let next, next.lead.kind != .movie, next.lead.url != nil { show(next.lead) } else { showLive() } }
            if count > 0 {
                status = "Moved \(count) photo\(count == 1 ? "" : "s") to the Trash"
                let undo = undoManager ?? NSApp.mainWindow?.undoManager
                undo?.registerUndo(withTarget: self) { model in MainActor.assumeIsolated { model.restore(removal) } }
                undo?.setActionName("Move to Trash")
            }
            if let failure { report(failure) }
        }
    }

    private func restore(_ removal: SessionStore.Removal) {
        Task {
            do {
                try await session.restore(removal)
                status = "Put back \(Set(removal.items.map(\.shot)).count) from the Trash"
            } catch { report(error) }
            if let shot = removal.items.first?.shot, session.items.contains(where: { $0.shot == shot }) { mark(Set(removal.items.map(\.shot)), active: shot) }
        }
    }

    /// The photos of a series that can be seen, with its results.
    func visibleShots(of series: PhotoSeries.ID) -> Set<UUID> { Set(session.groups.first { $0.id == series }?.shots.map(\.id) ?? []) }

    /// A series that is still being taken cannot be changed.
    private func isFinished(_ series: PhotoSeries.ID) -> Bool {
        guard series == runningSeries || series == lateSeries else { return true }
        report(CameraError.deviceFailure("This series is still being taken. Change it when it has finished."))
        return false
    }

    func ungroup(_ series: PhotoSeries.ID) { if isFinished(series) { session.ungroup(series) } }

    func group(_ shots: Set<UUID>, as kind: PhotoSeries.Kind) {
        if Set(session.shots(shots).compactMap(\.lead.series)).allSatisfy(isFinished) { session.group(shots, as: kind) }
    }

    /// Photos on the screen that were marked with X.
    var rejected: Set<UUID> { Set(session.groups.flatMap(\.shots).filter { $0.rating < 0 }.map(\.id)) }

    func showLive() {
        flipbook?.cancel()
        stopPlayback()
        stillToken += 1
        still = nil
        negative = nil
        film.isFraming = false
        viewing = .live
        pump.setPaused(false)
        pump.releaseStill()
        guard !isLive else { return }
        imageSize = nil
        scopes = nil
        pan = .zero
        renderer.show(monitor: nil)
    }

    /// Saves the current picture with the LUT but without aids, and makes it the reference for comparisons.
    /// Stills that are being written. Several quick ones are all kept.
    @ObservationIgnored private var unsavedStills = 0
    var isSavingStill: Bool { unsavedStills > 0 }

    func grabStill() {
        guard canGrabStill, let frame = still ?? pump.newestFrame else { return }
        let processor = processor, look = AnalysisOptions(lutStrength: options.lutStrength, expandsRange: shownOptions.expandsRange), usesFilm = still == nil || viewing == .frozen, usesLUT = usesLUT
        unsavedStills += 1
        Task {
            defer { unsavedStills -= 1 }
            do {
                let picture = try await Task.detached(priority: .userInitiated) {
                    PixelFrame(try processor.process(frame, options: look, isStill: true, usesFilm: usesFilm, usesLUT: usesLUT).texture)
                }.value
                let url = try session.destination(for: "Still_\(Self.timestamp).png")
                defer { session.release(url) }
                try await Task.detached(priority: .userInitiated) { try picture.write(to: url, as: .png) }.value
                session.add(.still, name: url.lastPathComponent, detail: exposureSummary(), state: .onMac(url))
                secondCopies.add(url)
                renderer.setReference(try picture.makeTexture(device: renderer.device))
                referenceName = url.lastPathComponent
                status = "Saved \(url.lastPathComponent)"
            } catch {
                report(error)
            }
        }
    }

    private func cannotDisplay(_ item: SessionItem, isArriving: Bool = false) {
        // Nobody has asked for this photo, and an alert after every release would stop the work.
        if isArriving { return status = "Saved \(item.name). macOS cannot display it, so the picture before stays." }
        errorText = "macOS cannot display “\(item.name)”."
        errorTopic = nil
    }

    func useAsReference(_ item: SessionItem) {
        guard let url = item.url else { return }
        let turns = item.turns
        Task {
            let source = filmSource(item), developer = developer
            guard let picture = await Task.detached(priority: .userInitiated, operation: { () -> PixelFrame? in
                guard let source else { return PixelFrame.load(url, maxPixelSize: 4096, turns: turns) }
                guard let image = try? developer.load(source.url, turns: turns, maxPixelSize: 4096) else { return nil }
                let ready = FilmAnalyzer.prepare(source.recipe, image)
                return image.framed(ready.frame, mirrored: ready.isMirrored).developed(FilmModel(ready))
            }).value else {
                cannotDisplay(item)
                return
            }
            do {
                renderer.setReference(try picture.makeTexture(device: renderer.device))
                referenceName = item.name
                isComparing = true
            } catch {
                report(error)
            }
        }
    }

    /// Enough for a fitted picture on any screen. Full resolution takes several hundred megabytes, so it is only loaded for 1:1.
    private static let previewSize = 4096
    private static let fullSize = 16384

    private func loadFullPhotoIfNeeded() {
        guard viewer.zoom != .fit, case .item(let id) = viewing, let still, negative.map({ $0.item == id && !$0.isLarge }) ?? false || max(still.width, still.height) == Self.previewSize,
              let item = session.items.first(where: { $0.id == id }) else { return }
        load(item)
    }

    private static func load(_ url: URL, maxPixelSize: Int, turns: Int) async -> VideoFrame? {
        await Task.detached(priority: .userInitiated) { PixelFrame.load(url, maxPixelSize: maxPixelSize, turns: turns).flatMap { try? VideoFrame($0) } }.value
    }

    func present(still frame: VideoFrame, as kind: Viewing) {
        stillToken += 1
        still = frame
        viewing = kind
        pump.setPaused(true)
        renderStill()
    }

    /// Renders in the background. Changes made meanwhile lead to exactly one more pass.
    private func renderStill() {
        guard let frame = still else { return }
        guard !isRenderingStill else {
            stillIsOutdated = true
            return
        }
        isRenderingStill = true
        stillIsOutdated = false
        // A frozen live view is still a negative. Photos have been developed already.
        let token = stillToken, pump = pump, usesFilm = viewing == .frozen, options = measuring.applied(to: shownOptions), usesLUT = usesLUT
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try pump.render(still: frame, options: options, usesFilm: usesFilm, usesLUT: usesLUT) } }.value
            isRenderingStill = false
            if token == stillToken {
                switch result {
                case .success(let delivery): show(delivery)
                case .failure(let error): report(error)
                }
            }
            if stillIsOutdated || (token != stillToken && still != nil) { renderStill() }
        }
    }

    private func configurePump() {
        pump.configure(options: measuring.applied(to: options), waveformMode: waveformMode)
        renderStill()
    }

    // MARK: - Film

    /// The photo of film in the viewer, which the Film Scan tool works on.
    var filmShot: UUID? {
        guard case .item(let id) = viewing, let item = session.items.first(where: { $0.id == id }), item.film != nil else { return nil }
        return item.shot
    }

    /// What the viewer shows is not what the camera saw.
    var showsPositive: Bool {
        guard !film.showsOriginal else { return false }
        return filmShot != nil || film.settings.isOn && film.liveBase != nil && hasPicture && (viewing == .live || viewing == .frozen)
    }

    /// Recipe of the photo in the viewer, or else of the live view and new photos.
    var filmRecipe: FilmRecipe {
        guard let shot = filmShot else { return film.settings.roll }
        return session.items.first { $0.shot == shot }?.film ?? film.settings.roll
    }

    /// Changes the photo in the viewer, or else the live view and new photos.
    func changeFilm(_ change: (inout FilmRecipe) -> Void) {
        let old = filmRecipe
        var new = old
        change(&new)
        guard new != old else { return }
        // On another film, the same density is another exposure.
        if new.kind != old.kind { (new.stock, new.base, new.analysis) = (new.film.id, nil, nil) } else if new.stock != old.stock { new.analysis = nil }
        if let shot = filmShot {
            session.setFilm([shot]) { _ in new }
            developAgain()
        } else { film.settings.roll = new }
    }

    /// RAW if there is one, because a JPEG has lost most of what is in the dense parts of a negative.
    func filmSource(_ item: SessionItem) -> (url: URL, recipe: FilmRecipe)? { filmSource(item, among: session.items.filter { $0.shot == item.shot }) }

    /// For many photos, because it does not search the whole list for each.
    func filmSource(of shot: Shot) -> (url: URL, recipe: FilmRecipe)? { filmSource(shot.lead, among: shot.items) }

    private func filmSource(_ item: SessionItem, among items: [SessionItem]) -> (url: URL, recipe: FilmRecipe)? {
        let files = items.filter { $0.url != nil }
        guard let file = files.first(where: \.isRAW) ?? files.first(where: { $0.id == item.id }) ?? files.first, let url = file.url, let recipe = file.film ?? item.film else { return nil }
        return (url, recipe)
    }

    /// Fit is quick, and 1:1 shows the grain without needing a gigabyte.
    private static let filmPreviewSize = 2400, filmLargeSize = 6000

    private func showFilm(_ item: SessionItem, turns: Int, token: Int) async -> Bool {
        guard let source = filmSource(item) else { return false }
        let developer = developer, isLarge = viewer.zoom != .fit, size = isLarge ? Self.filmLargeSize : Self.filmPreviewSize
        guard let image = await Task.detached(priority: .userInitiated, operation: { try? developer.load(source.url, turns: turns, maxPixelSize: size) }).value else { return false }
        guard token == stillToken else { return true }
        negative = (item.shot, item.id, image, isLarge)
        guard let frame = await develop(image, item.shot), token == stillToken else { return true }
        present(still: frame, as: .item(item.id))
        return true
    }

    /// Measures what is missing, notes it with the photo and returns the picture for the viewer.
    private func develop(_ image: FilmImage, _ shot: UUID) async -> VideoFrame? {
        guard let recipe = session.items.first(where: { $0.shot == shot })?.film else { return nil }
        let isWhole = film.showsWholePhoto, isOriginal = film.showsOriginal
        let (ready, frame) = await Task.detached(priority: .userInitiated) { () -> (FilmRecipe, VideoFrame?) in
            let ready = FilmAnalyzer.prepare(recipe, image), frame = isWhole ? FilmFrame(angle: ready.frame.angle) : ready.frame
            let part = image.framed(frame, mirrored: ready.isMirrored)
            return (ready, try? VideoFrame(isOriginal ? part.original : part.developed(FilmModel(ready))))
        }.value
        // Only what was measured, and only if nobody has changed the recipe meanwhile.
        if ready != recipe { session.setFilm([shot]) { $0.film == recipe ? ready : $0.film } }
        return frame
    }

    /// Shows the photo with its new recipe. Changes made meanwhile lead to exactly one more pass.
    private func developAgain() {
        guard case .item(let id) = viewing, let negative, negative.item == id else { return }
        guard !isDeveloping else {
            filmIsOutdated = true
            return
        }
        isDeveloping = true
        filmIsOutdated = false
        Task {
            let frame = await develop(negative.image, negative.shot)
            isDeveloping = false
            if let frame, viewing == .item(id), self.negative?.item == id {
                still = frame
                renderStill()
            }
            if filmIsOutdated { developAgain() }
        }
    }

    private func filmViewChanged() {
        if film.isFraming, filmShot == nil { film.isFraming = false }
        developAgain()
        updateLiveFilm()
    }

    private func filmChanged(_ old: FilmSettings) {
        store(film.settings, "film")
        let new = film.settings
        if new.roll.kind != old.roll.kind || new.isOn != old.isOn { film.forgetLive() } else if new.roll.stock != old.roll.stock { film.liveAnalysis = nil }
        if new.isOn != old.isOn || new.roll.stock != old.roll.stock || new.roll.kind != old.roll.kind {
            Task {
                await putFilmInSimulator()
                measureLiveFilm()
            }
        } else { measureLiveFilm() }
        updateLiveFilm()
    }

    /// The simulator has a negative on its light table as soon as somebody wants to scan one.
    private func putFilmInSimulator() async {
        guard mode == .photo, let simulator = camera as? SimulatedCamera else { return }
        await simulator.setFilm(film.settings.isOn ? film.settings.roll.film.simulated : nil)
    }

    private func updateLiveFilm() {
        liveLookToken += 1
        let token = liveLookToken, settings = film.settings
        guard settings.isOn, !film.showsOriginal, let base = film.liveBase, let analysis = film.liveAnalysis else {
            try? processor.setFilm(nil)
            if viewing == .frozen { renderStill() }
            return
        }
        let recipe = settings.roll, lut = activeCube, strength = options.lutStrength, processor = processor
        Task {
            let look = await Task.detached(priority: .userInitiated) { LiveFilm.look(recipe, base: base, analysis: analysis, then: lut, strength: strength) }.value
            guard token == liveLookToken else { return }
            do { try processor.setFilm(look, measuresResult: settings.measuresPositive) } catch { report(error) }
            if viewing == .frozen { renderStill() }
        }
    }

    /// Follows the film on the table about once per second.
    private func measureLiveFilm() {
        guard film.settings.isOn, isLive, !isMeasuringFilm, viewing == .live || viewing == .frozen && film.liveBase == nil, !film.holdsLive || film.liveAnalysis == nil, let frame = pump.newestFrame else { return }
        isMeasuringFilm = true
        let recipe = film.settings.roll, base = film.liveBase, keeps = film.isLiveBasePicked, last = film.liveAnalysis, expands = options.expandsRange
        Task {
            let result = await Task.detached(priority: .utility) { LiveFilm.measure(frame, recipe, base: base, keepsBase: keeps, last: last, expandsRange: expands) }.value
            isMeasuringFilm = false
            guard let result, film.settings.isOn, film.settings.roll.stock == recipe.stock, film.settings.roll.kind == recipe.kind, film.isLiveBasePicked == keeps else { return }
            guard film.liveBase != result.base || film.liveAnalysis != result.analysis else { return }
            (film.liveBase, film.liveAnalysis) = (result.base, result.analysis)
            updateLiveFilm()
        }
    }

    /// A click in the viewer while a place is being picked. `x` and `y` run from 0 to 1 over the picture on the screen.
    func pickFilm(x: Double, y: Double) {
        guard let pick = film.pick else { return }
        let x = viewer.mirrored ? 1 - x : x, y = viewer.upsideDown ? 1 - y : y
        if let shot = filmShot, let negative, negative.shot == shot {
            let recipe = filmRecipe, image = negative.image.framed(pick == .base ? FilmFrame(angle: recipe.frame.angle) : recipe.frame, mirrored: recipe.isMirrored), light = image.average(x: x, y: y)
            film.pick = nil
            changeFilm { recipe in
                if pick == .base {
                    recipe.base = (0..<3).map { Double(max(1e-5, light[$0])) }
                    recipe.analysis = nil
                } else { (recipe.temperature, recipe.tint) = FilmAnalyzer.neutral(light, recipe) }
            }
            // The clear film of one frame counts for the whole roll.
            if pick == .base, film.settings.roll.stock == filmRecipe.stock { film.settings.roll.base = filmRecipe.base }
        } else if let sample = (still ?? pump.newestFrame)?.sample(maxPixelSize: 960, expandsRange: options.expandsRange) {
            let light = FilmImage(sample).average(x: film.settings.roll.isMirrored ? 1 - x : x, y: y)
            film.pick = nil
            if pick == .base {
                (film.liveBase, film.isLiveBasePicked, film.liveAnalysis) = ((0..<3).map { Double(max(1e-5, light[$0])) }, true, nil)
                updateLiveFilm()
                measureLiveFilm()
            } else {
                let white = FilmAnalyzer.neutral(light, film.settings.roll, base: film.liveBase, analysis: film.liveAnalysis)
                changeFilm { ($0.temperature, $0.tint) = white }
            }
        }
    }

    /// Treats ordinary photos as film, or makes them ordinary again.
    func setFilm(_ shots: Set<UUID>, isFilm: Bool) {
        let recipe = film.newPhoto
        session.setFilm(shots) { isFilm ? $0.film ?? recipe : nil }
        if case .item(let id) = viewing, let item = session.items.first(where: { $0.id == id }), shots.contains(item.shot) {
            film.isFraming = false
            negative = nil
            load(item)
        }
    }

    /// The settings of the photo in the viewer for all marked ones. What was measured in each photo stays.
    func applyFilmToMarked() {
        let recipe = filmRecipe, shown = filmShot, others = chosen.subtracting(shown.map { [$0] } ?? [])
        session.setFilm(others) { ($0.film ?? film.newPhoto).adjusted(like: recipe) }
        status = "Settings applied to \(others.count) photo\(others.count == 1 ? "" : "s")"
        developAgain()
    }

    func useFilmForNewPhotos() {
        var recipe = filmRecipe
        (recipe.frame, recipe.findsFrame) = (.full, false)
        film.settings.roll = recipe
        status = "The live view and new photos use these settings now"
    }

    /// Black, white and color from all marked frames together, so that they look like one roll.
    func analyzeRoll() {
        let shots = session.shots(chosen).filter { $0.lead.film != nil }
        guard shots.count > 1 else { return report(CameraError.deviceFailure("Mark at least two photos of the same roll first.")) }
        let sources = shots.compactMap { shot in filmSource(of: shot).map { (id: shot.id, url: $0.url, recipe: $0.recipe, turns: shot.lead.turns) } }, developer = developer, stock = filmRecipe.stock
        status = "Measuring \(sources.count) frames"
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> [(id: UUID, recipe: FilmRecipe)] in
                sources.compactMap { source in
                    guard source.recipe.stock == stock, let image = try? developer.load(source.url, turns: source.turns, maxPixelSize: 600) else { return nil }
                    return (source.id, FilmAnalyzer.prepare(source.recipe, image))
                }
            }.value
            guard found.count > 1, let roll = FilmAnalysis.roll(found.compactMap(\.recipe.analysis)) else { return report(CameraError.deviceFailure("Only photos on the same film can be measured together.")) }
            let ready = Dictionary(found.map { ($0.id, $0.recipe) }, uniquingKeysWith: { first, _ in first })
            session.setFilm(Set(ready.keys)) { item in
                guard var recipe = item.film else { return nil }
                (recipe.base, recipe.analysis) = (recipe.base ?? ready[item.shot]?.base, roll)
                return recipe
            }
            film.settings.roll.analysis = roll
            status = "\(found.count) frames share black, white and color now"
            developAgain()
        }
    }

    // MARK: - Saving film

    /// Saves finished pictures next to the photos. RAW files stay as they are.
    func saveFilm(_ shots: Set<UUID>) {
        let chosen = session.shots(shots).filter { $0.lead.film != nil && $0.lead.url != nil }
        guard !chosen.isEmpty else { return report(CameraError.deviceFailure("These photos are not marked as film, or they are not on this Mac.")) }
        let settings = film.settings
        do {
            var parts: [(url: URL, turns: Int, recipe: FilmRecipe, output: URL)] = []
            for shot in chosen {
                guard let source = filmSource(of: shot) else { continue }
                parts.append((source.url, shot.lead.turns, source.recipe, try session.destination(for: source.url.deletingPathExtension().lastPathComponent + "-Positive." + settings.export.format.fileExtension, in: source.url.deletingLastPathComponent(), sharing: SessionStore.mergedTypes + ["cube"])))
            }
            let release = { @MainActor [session] in for part in parts { session.release(part.output) } }
            if let first = parts.first, let free = freeSpace(first.output.deletingLastPathComponent()) {
                let size = Self.pixelSize(of: first.url), needed = Int64(size.width * size.height * parts.count) * (settings.export.format == .jpeg ? 2 : 8)
                guard free > needed + Self.reservedBytes else {
                    release()
                    return report(CameraError.deviceFailure("There is not enough space for \(parts.count) picture\(parts.count == 1 ? "" : "s"). Free some space, or save them as JPEG."))
                }
            }
            // Settings for Lightroom belong next to the RAW file, and nothing is ever written to a card.
            let cards = session.cards
            let developer = developer, work = parts, title = parts.count == 1 ? "Saving positive" : "Saving \(parts.count) positives", skipped = OSAllocatedUnfairLock(initialState: 0)
            let partial: @Sendable (URL) -> URL = { $0.deletingPathExtension().appendingPathExtension("part").appendingPathExtension($0.pathExtension) }
            merges.add(.init(title: title, photos: parts.map(\.url)) { progress in
                for (index, part) in work.enumerated() {
                    try Task.checkCancellation()
                    var recipe = part.recipe
                    if recipe.base == nil || recipe.analysis == nil || recipe.findsFrame { recipe = FilmAnalyzer.prepare(recipe, try developer.load(part.url, turns: part.turns, maxPixelSize: 2400)) }
                    try? FileManager.default.removeItem(at: partial(part.output))
                    do {
                        try developer.develop(part.url, turns: part.turns, recipe, to: partial(part.output), settings.export) { progress((Double(index) + $0) / Double(work.count)) }
                        try FileManager.default.moveItem(at: partial(part.output), to: part.output)
                    } catch {
                        try? FileManager.default.removeItem(at: partial(part.output))
                        throw error
                    }
                    if settings.writesLUT {
                        let lut = CubeLUT(size: 65, rgba: FilmModel(recipe).table(size: 65)), name = part.output.deletingPathExtension().lastPathComponent
                        try Data(lut.text(title: name, comments: ["R5C Remote, \(recipe.film.title)", "For the photo with 5500 K, tint 0 and no tone curve, in sRGB"]).utf8).write(to: part.output.deletingPathExtension().appendingPathExtension("cube"), options: .atomic)
                    }
                    if settings.writesCameraRaw, PhotoLibrary.rawTypes.contains(part.url.pathExtension.lowercased()) {
                        let url = Sidecar.url(for: part.url), known = Sidecar.read(url)
                        if !cards.contains(part.url.folderPath), Sidecar.isFree(url) { try Data(CameraRaw.sidecar(recipe, rating: known?.rating ?? 0, orientation: known?.orientation).utf8).write(to: url, options: .atomic) } else { skipped.withLock { $0 += 1 } }
                    }
                }
            } finish: { [weak self] result in
                release()
                self?.savedFilm(result, parts.map { ($0.output, $0.recipe) }, skipped: skipped.withLock { $0 })
            })
            status = title
            updateActivity()
        } catch { report(error) }
    }

    private func savedFilm(_ result: Result<Void, any Error>, _ outputs: [(url: URL, recipe: FilmRecipe)], skipped: Int) {
        defer { updateActivity() }
        // After an error or a stop, everything that is complete stays.
        let saved = outputs.filter { FileManager.default.fileExists(atPath: $0.url.filePath) }
        for output in saved { session.add(.merged, name: output.url.lastPathComponent, detail: "Positive from film · \(output.recipe.film.title)", state: .onMac(output.url)) }
        switch result {
        case .success: status = "Saved \(saved.count == 1 ? saved[0].url.lastPathComponent : "\(saved.count) positives")" + (skipped > 0 ? ". No Lightroom settings for \(skipped) photo\(skipped == 1 ? "" : "s"), because there is an XMP file of another program or the photo is on a card" : "")
        case .failure(is CancellationError): status = "Saving stopped after \(saved.count) of \(outputs.count)"
        case .failure(let error): report(error)
        }
    }

    func saveFilmRecipe(named name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var recipe = filmRecipe
        // Only what suits other photos too.
        (recipe.base, recipe.analysis, recipe.frame, recipe.findsFrame) = (nil, nil, .full, false)
        film.settings.saved.removeAll { $0.name == name }
        film.settings.saved.append(SavedFilmRecipe(name: name, recipe: recipe))
        status = "Saved the recipe “\(name)”"
    }

    func applyFilmRecipe(_ saved: SavedFilmRecipe) { changeFilm { $0 = $0.adjusted(like: saved.recipe) } }

    // MARK: - Recording on the Mac

    func toggleMacRecording() {
        if isRecordingOnMac {
            Task { await stopMacRecording() }
            return
        }
        guard isLive else { return }
        do {
            // The name stays reserved until the recording is saved, so the unfinished file is not shown.
            let url = try session.destination(for: "R5C_\(Self.timestamp).mov"), recorder: MovieRecorder
            do { recorder = try MovieRecorder(url: url, codec: session.codec, hasAudio: audioLevels != nil) } catch {
                session.release(url)
                throw error
            }
            macRecorder = recorder
            macRecordingStart = Date()
            updateActivity()
            status = "Recording on this Mac"
            pump.setRecorder(recorder) { [weak self] error in Task { @MainActor in await self?.stopMacRecording(because: error) } }
        } catch {
            report(error)
        }
    }

    private func stopMacRecording(because reason: (any Error)? = nil) async {
        guard let recorder = macRecorder else { return }
        macRecorder = nil
        pump.setRecorder(nil)
        macRecordingStart = nil
        updateActivity()
        let saving = Task { await save(recorder, reason: reason) }
        savingMovie = saving
        await saving.value
    }

    private func save(_ recorder: MovieRecorder, reason: (any Error)?) async {
        defer { session.release(recorder.url) }
        do {
            let summary = try await recorder.finish()
            let length = Duration.seconds(summary.duration).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
            let drops = summary.dropped > 0 ? " · \(summary.dropped) frames dropped" : ""
            session.add(.movie, name: recorder.url.lastPathComponent, detail: length + drops, state: .onMac(recorder.url))
            secondCopies.add(recorder.url)
            status = "Saved \(recorder.url.lastPathComponent)"
        } catch {
            report(reason ?? error)
            return
        }
        if let reason { report(reason) }
    }

    static var timestamp: String {
        Date().formatted(Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                                  timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }

    // MARK: - Camera commands

    /// Sends only the newest of several quick changes to the same setting.
    func set(_ setting: CameraSetting, to value: String) {
        guard let camera else { return }
        let key = setting.key, isSending = requested[key] != nil
        changes[key, default: 0] += 1
        // The new choice counts, not the one from before the burst.
        if key == .driveMode { originalDriveMode = nil }
        requested[key] = value
        guard !isSending else { return }
        Task {
            do {
                while isCurrent(camera), let value = requested[key] {
                    let check = exposureCheck(key, to: value), change = changes[key]
                    let updated = try await camera.set(key, to: value)
                    guard isCurrent(camera), requested[key] == value else { continue }
                    // One setting can change others, for example the mode changes which apertures are available.
                    let current = try await camera.settings()
                    guard isCurrent(camera), requested[key] == value else { continue }
                    update(current)
                    requested[key] = nil
                    var now = current.first { $0.key == key }
                    if mode == .photo, now?.value != value, updated.value != value {
                        // Some cameras confirm a change only after a while, so they get a second chance.
                        try await Task.sleep(for: Self.confirmationTime)
                        // A newer change of the same setting is checked by itself, and says nothing about this one.
                        guard isCurrent(camera), changes[key] == change else { return }
                        let later = try await camera.settings()
                        guard isCurrent(camera), changes[key] == change else { return }
                        update(later)
                        now = later.first { $0.key == key }
                    }
                    if mode == .photo, let now, now.value != value, updated.value != value {
                        refuse(value, of: now)
                    } else {
                        status = "\(updated.label): \((now ?? updated).displayValue)"
                        if let check { Task { await verifyLiveExposure(check) } }
                    }
                }
            } catch {
                guard isCurrent(camera) else { return }
                requested[key] = nil
                report(error)
            }
        }
    }

    /// The camera kept its old value. It says so, and the value is not offered again for now.
    private func refuse(_ value: String, of setting: CameraSetting) {
        refused[setting.key, default: []].insert(value)
        errorText = "The camera did not take \(setting.format.text(value)) for \(setting.label) and stays at \(setting.displayValue). It does not allow this value at the moment, for example because of its exposure mode or another setting."
        errorTopic = .settings
        status = "\(setting.label): \(setting.format.text(value)) not taken"
    }

    // MARK: - Live view and exposure

    struct ExposureCheck {
        /// How much brighter (positive) or darker the live view should get, in stops.
        let stops: Double
        let label: String
        let brightness: Double
    }

    /// A change that should make the live view brighter or darker by at least a stop, if the camera shows the exposure in it.
    /// In the automatic modes, the camera evens out the other values, so only exposure compensation counts there.
    private func exposureCheck(_ key: SettingKey, to value: String) -> ExposureCheck? {
        // What the camera has confirmed, because the chosen value is already shown.
        func confirmed(_ key: SettingKey) -> CameraSetting? { reported.first { $0.key == key } }
        guard mode == .photo, video == .backend, isLive, viewing == .live, let old = confirmed(key)?.value, let brightness = liveBrightness, (24...232).contains(brightness) else { return nil }
        let exposure = ExposureMode(confirmed(.exposureMode)?.value ?? confirmed(.modeDial)?.value), isFixedISO = confirmed(.iso).map { $0.value.lowercased() != "auto" } ?? false
        let stops: Double?
        switch key {
        case .shutterSpeed where exposure == .manual && isFixedISO:
            stops = ShutterSpeed.seconds(value).flatMap { new in ShutterSpeed.seconds(old).map { log2(new / $0) } }
        case .aperture where exposure == .manual && isFixedISO:
            stops = Double(value).flatMap { new in Double(old).map { 2 * log2($0 / new) } }
        case .iso where exposure == .manual:
            stops = Double(value).flatMap { new in Double(old).map { log2(new / $0) } }
        case .exposureCompensation where [.aperturePriority, .shutterPriority, .program, .flexible].contains(exposure):
            stops = Double(value).flatMap { new in Double(old).map { new - $0 } }
        default: stops = nil
        }
        guard let stops, abs(stops) >= 1 else { return nil }
        return ExposureCheck(stops: stops, label: setting(key)?.label ?? key.rawValue, brightness: brightness)
    }

    /// Average brightness of the live picture from 0 to 255, measured by the scopes.
    private var liveBrightness: Double? {
        guard let luma = scopes?.signal, case let total = luma.reduce(0, { $0 + Double($1) }), total > 0 else { return nil }
        return luma.enumerated().reduce(0) { $0 + Double($1.offset) * Double($1.element) } / total
    }

    /// Compares the live view before and after the change. Exposure simulation is a setting of the camera, and some settings switch it off.
    private func verifyLiveExposure(_ check: ExposureCheck) async {
        let camera = camera
        try? await Task.sleep(for: .milliseconds(1500))
        var samples: [Double] = []
        for _ in 0..<3 {
            guard camera != nil, isCurrent(camera!), viewing == .live, let brightness = liveBrightness else { return }
            samples.append(brightness)
            try? await Task.sleep(for: .milliseconds(250))
        }
        let after = samples.sorted()[1], measured = 2.2 * log2(max(1, after) / max(1, check.brightness))
        // A scene that has run into black or white cannot follow any further.
        guard after > 3, after < 252 || check.stops < 0 else { return }
        let ignores = abs(measured) < abs(check.stops) * 0.25
        connectionLog.add(String(format: "Live view after %@: brightness %.0f → %.0f of 255, about %+.1f stops, while the exposure changed by %+.1f stops", check.label, check.brightness, after, measured, check.stops))
        if isLiveViewUnexposed != ignores { isLiveViewUnexposed = ignores }
    }

    func refreshSettings() {
        perform { camera in
            try await camera.reload()
            let current = try await camera.settings()
            if self.isCurrent(camera) { self.update(current) }
        }
    }

    func capture() {
        guard isIdle, camera != nil else { return }
        // Focus bracketing was switched on at the camera, so one release becomes a whole series. Animations and film need single frames.
        if isStackSetOnCamera, !leftStackOn, !settings.isBulb, workflow != .stopMotion, workflow != .film { return startCameraStack(isSetOnCamera: true) }
        isCapturing = true
        if case .flipbook = viewing { showLive() }
        // Everything as it is at the click, because somebody may choose another job while the shutter is open.
        let exposure = photoExposure, job = workflow, series = animationForNewPhotos, isFilm = film.settings.isOn
        // A movie of an earlier day goes on in its own folder.
        if let folder = animation.flatMap({ session.shots(of: $0).last?.lead.url?.deletingLastPathComponent() }) { show(folder) } else { showNewPhotos() }
        perform { camera in
            defer { if self.isCurrent(camera) { self.isCapturing = false } }
            await self.restoreDriveMode(camera)
            // The release is only pressed for a moment then, and in a continuous mode that could make several photos.
            if exposure == .keepingFocus || self.isStackSetOnCamera { try await self.prepareSingleShots(camera) }
            await self.collectEarlierFiles(camera, in: self.lateSeries ?? series)
            let result: CaptureResult
            do { result = try await camera.capture(exposure) } catch {
                if self.isCurrent(camera) { await self.restoreDriveMode(camera) }
                throw error
            }
            guard self.isCurrent(camera) else { return }
            // The dials may have been turned since the last update, and the list should show the real exposure.
            if let current = try? await camera.settings(), self.isCurrent(camera) { self.update(current) }
            if self.workflow == job { (self.hasFocused, self.focusesNext) = (true, false) }
            self.status = "Captured \(result.fileName)"
            // While the camera is still writing a burst, nobody can tell which of the files is the new one.
            self.record(result.files, date: result.date, series: series ?? self.lateSeries, isFilm: isFilm)
            await self.restoreDriveMode(camera)
        }
    }

    /// Files that are already waiting belong to photos from before.
    private func collectEarlierFiles(_ camera: any CameraBackend, in series: PhotoSeries.ID?) async {
        if let files = try? await camera.newFiles(within: .zero), isCurrent(camera) { collect(files, in: series) }
    }

    // MARK: - Continuous shooting

    /// Presses the release. The camera shoots until `endBurst`, at the speed of its drive mode.
    func beginBurst() {
        guard let camera, isIdle, has(.burst) else { return }
        isBursting = true
        isReleaseDown = true
        burstCount = 0
        showNewPhotos()
        status = "Shooting"
        updateActivity()
        burst = Task {
            let series = session.begin(.burst)
            do {
                await collectEarlierFiles(camera, in: lateSeries)
                lateSeries = series
                try await prepareDriveMode(camera)
                try await camera.startBurst()
                let end = ContinuousClock.now + Self.burstLimit
                while isReleaseDown, isCurrent(camera), ContinuousClock.now < end { collect(try await camera.newFiles(within: .milliseconds(60)), in: series) }
                try await camera.endBurst()
            } catch {
                try? await camera.endBurst()
                if isCurrent(camera) { report(error) }
            }
            isReleaseDown = false
            guard isCurrent(camera) else { return }
            isBursting = false
            updateActivity()
            await collectLate(camera, series)
        }
    }

    func endBurst() { isReleaseDown = false }

    /// The camera announces each photo once it is on the card, which can take several seconds after a long burst.
    private func collectLate(_ camera: any CameraBackend, _ series: PhotoSeries.ID) async {
        let patience = connection.isHardware ? Duration.seconds(4) : .milliseconds(300)
        var last = ContinuousClock.now
        while isCurrent(camera), lateSeries == series, !isBursting {
            // A Mac that was busy has not listened, which is no silence. So the camera is asked once more before the burst is over.
            let isLast = ContinuousClock.now - last >= patience
            guard let files = try? await camera.newFiles(within: .milliseconds(200)) else { break }
            if !files.isEmpty, isCurrent(camera) {
                last = .now
                collect(files, in: series)
            } else if isLast { break }
        }
        guard isCurrent(camera), lateSeries == series, !isBursting else { return }
        lateSeries = nil
        if isIdle { await restoreDriveMode(camera) }
        let count = session.shots(of: series).count
        status = "Burst finished: \(count) photo\(count == 1 ? "" : "s")"
        if plan.burstMovie, count >= 2 { merge(series, .movie(plan.movie, .burst), isAutomatic: true) }
        tellUncopied()
    }

    /// Single shooting would only take one photo, however long the release is held.
    private func prepareDriveMode(_ camera: any CameraBackend) async throws {
        try await pauseCameraStack(camera)
        guard let drive = setting(.driveMode), !drive.isReadOnly else { return }
        let modes = DriveMode.burstModes(drive.choices)
        guard let wanted = modes.first(where: { $0 == plan.burstMode }) ?? (modes.contains(drive.value) ? drive.value : modes.first { $0 == "Continuous high speed" } ?? modes.first), wanted != drive.value else { return }
        if originalDriveMode == nil { originalDriveMode = drive.value }
        update(drive.with(value: try await camera.set(.driveMode, to: wanted).value))
    }

    /// In a continuous mode, or with focus bracketing by the camera, every step of a bracket could become several photos.
    private func prepareSingleShots(_ camera: any CameraBackend) async throws {
        try await pauseCameraStack(camera)
        guard let drive = setting(.driveMode), !drive.isReadOnly, DriveMode.burstModes(drive.choices).contains(drive.value), drive.choices.contains("Single") else { return }
        if originalDriveMode == nil { originalDriveMode = drive.value }
        if let updated = try? await camera.set(.driveMode, to: "Single"), isCurrent(camera) { update(drive.with(value: updated.value)) }
    }

    /// Somebody has switched focus bracketing on at the camera, but this series needs one photo for each release. Afterwards it is on again.
    private func pauseCameraStack(_ camera: any CameraBackend) async throws {
        guard isStackSetOnCamera, let bracketing = setting(.focusBracketing) else { return }
        // A camera that is still writing needs a moment.
        var value = "On"
        for attempt in 0..<8 where value != "Off" {
            if attempt > 0 { try await Task.sleep(for: .milliseconds(500)) }
            do { value = try await camera.set(.focusBracketing, to: "Off").value } catch let error as CameraError where error == .busy || error.isDeviceFailure {}
            guard isCurrent(camera) else { return }
        }
        update(bracketing.with(value: value))
        guard value == "Off" else {
            throw CameraError.deviceFailure("Focus bracketing is on in the camera and cannot be switched off at the moment. Every release would become a whole series, so nothing was taken. Switch it off in the menus of the camera, or try again when it has finished writing.")
        }
        // Left over from a series of the app, it does not come back.
        if leftStackOn { leftStackOn = false } else { pausedStack = true }
    }

    private func restoreDriveMode(_ camera: any CameraBackend) async {
        if pausedStack, let updated = try? await camera.set(.focusBracketing, to: "On"), isCurrent(camera) {
            if updated.value == "On" { pausedStack = false }
            if let bracketing = setting(.focusBracketing) { update(bracketing.with(value: updated.value)) }
        }
        guard let mode = originalDriveMode, let updated = try? await camera.set(.driveMode, to: mode), isCurrent(camera) else { return }
        if updated.value == mode { originalDriveMode = nil }
        if let drive = setting(.driveMode) { update(drive.with(value: updated.value)) }
    }

    private func update(_ setting: CameraSetting) { update(reported.map { $0.key == setting.key ? setting : $0 }) }

    /// Ends a burst and puts the drive mode back, before the camera is let go.
    private func stopBurst() async {
        if let burst, isBursting {
            endBurst()
            _ = await burst.finishes(within: .seconds(5), or: { !self.isBursting })
        }
        guard originalDriveMode != nil || pausedStack, let camera else { return }
        _ = await Task { await restoreDriveMode(camera) }.finishes(within: .seconds(5))
    }

    /// A clip does not begin while settings are still being sent. Stopping is always possible.
    var canToggleClip: Bool { !isSwitchingRecording && (isRecording || !isApplying) }

    func toggleRecording() {
        guard canToggleClip, camera != nil else { return }
        isSwitchingRecording = true
        let target = !isRecording, isFrame = target && modeOnCamera == .frame
        perform { camera in
            defer { if self.isCurrent(camera) { self.isSwitchingRecording = false } }
            try await camera.setRecording(target)
            // The camera may be ready again before it is asked, so the press counts and not what it shows.
            if isFrame, self.isCurrent(camera) {
                self.takes.begin(self.project, timecode: self.timecode, exposure: self.exposureSummary(), isFrame: true)
                self.lastPress = .now
            }
            // The take starts when the camera reports it, see `update(_ status:)`.
            let status = try await camera.status() ?? CameraStatus(recording: target ? .recording : .standby, recordingText: target ? "REC" : "STBY")
            if self.isCurrent(camera) { self.update(status) }
        }
    }

    // MARK: - Suggested settings

    /// Compares the camera with the project, for example the shutter angle that belongs to the frame rate.
    var studioChecks: [StudioCheck] { StudioCheck.all(for: project, settings: settings) }

    func apply(_ check: StudioCheck) {
        for change in check.changes { if let setting = setting(change.key) { set(setting, to: change.value) } }
    }

    /// Sends several settings. Nothing else starts until all of them are through.
    func applySettings(_ action: @escaping @MainActor (any CameraBackend) async throws -> Void) {
        guard isIdle, !isRecording, !isSwitchingRecording, camera != nil else { return }
        isApplying = true
        perform { camera in
            defer { self.isApplying = false }
            do { try await action(camera) } catch {
                await self.restoreAfterBurst(camera)
                throw error
            }
            await self.restoreAfterBurst(camera)
        }
    }

    /// The last photos of a burst may have come in the meantime. Then nobody else puts the drive mode back.
    private func restoreAfterBurst(_ camera: any CameraBackend) async {
        if isCurrent(camera), lateSeries == nil, originalDriveMode != nil || pausedStack { await restoreDriveMode(camera) }
    }

    /// Sets everything a list suggests, one after another, because a new mode brings a new list of values. A value that the camera refuses does not hold up the others.
    /// A camera that confirms late gets time after a new mode, because the mode decides which values follow.
    func settle(_ key: SettingKey, at value: String, on camera: any CameraBackend) async throws {
        guard [.exposureMode, .shutterMode, .isoMode, .whiteBalance].contains(key) else { return }
        let end = ContinuousClock.now + Self.confirmationTime
        while ContinuousClock.now < end, isCurrent(camera) {
            if try await camera.settings().first(where: { $0.key == key })?.value == value { return }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    func applyAll(done: String, _ checks: @escaping @MainActor (AppModel) -> [StudioCheck]) {
        applySettings { camera in
            var tried: Set<StudioCheck.Kind> = [], failure: (any Error)?
            while true {
                let current = try await camera.settings()
                guard self.isCurrent(camera) else { return }
                self.update(current)
                guard let check = checks(self).first(where: { !$0.changes.isEmpty && !tried.contains($0.kind) }) else { break }
                tried.insert(check.kind)
                do {
                    for change in check.changes {
                        if try await camera.set(change.key, to: change.value).value != change.value { try await self.settle(change.key, at: change.value, on: camera) }
                    }
                } catch let error as CameraError where !error.isConnectionLost && error != .notConnected { failure = error }
            }
            guard self.isCurrent(camera) else { return }
            // Some cameras confirm a change only after a while, so they get a second chance.
            if self.connection == .usbPhoto, checks(self).contains(where: { $0.state == .differs }) {
                try await Task.sleep(for: Self.confirmationTime)
                let current = try await camera.settings()
                guard self.isCurrent(camera) else { return }
                self.update(current)
            }
            let left = checks(self).filter { $0.state == .differs }
            self.status = left.isEmpty ? done : "Could not be set: " + left.map(\.title).joined(separator: ", ")
            if let failure, left.count == tried.count { throw failure }
        }
    }

    func askForTakes() { save("Camera Report \(Self.timestamp).csv") { self.exportTakes(to: $0) } }
    func askForReport() { save("R5C Connection Report \(Self.timestamp).txt") { self.exportConnectionReport(to: $0) } }

    func save(_ name: String, _ write: (URL) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if panel.runModal() == .OK, let url = panel.url { write(url) }
    }

    func exportTakes(to url: URL) {
        do {
            try Data(([0xEF, 0xBB, 0xBF] as [UInt8]) + Array(takes.report().utf8)).write(to: url)
            status = "Saved \(url.lastPathComponent)"
        } catch { report(error) }
    }

    func exportConnectionReport(to url: URL) {
        do {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
            let heading = "R5C Remote \(version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(Date().formatted(.iso8601.year().month().day()))"
            try Data(connectionLog.report(heading: heading).utf8).write(to: url)
            status = "Saved \(url.lastPathComponent)"
        } catch { report(error) }
    }

    /// For cameras that only know “one step up” and “one step down”.
    func step(_ setting: CameraSetting, up: Bool) {
        perform { camera in
            let updated = try await camera.step(setting.key, up: up), current = try await camera.settings()
            guard self.isCurrent(camera) else { return }
            self.update(current)
            self.status = "\(updated.label): \(updated.displayValue)"
        }
    }

    func driveFocus(_ direction: FocusDirection, _ size: FocusStepSize) {
        guard camera != nil else { return }
        pendingMoves += 1
        perform { camera in
            defer { self.pendingMoves -= 1 }
            try await camera.driveFocus(direction, size)
            guard self.isCurrent(camera) else { return }
            if size == self.plan.stepSize { self.focusMarks.position += direction == .far ? 1 : -1 } else if self.focusMarks.near != nil || self.focusMarks.far != nil {
                // Nobody knows how many fine moves a coarse one has, because that depends on the lens.
                self.focusMarks = FocusMarks()
                self.status = "The focus range was cleared, because the focus moved by another step size"
            }
        }
    }

    /// Only in the live view of the camera itself. The picture of a capture card has another shape than the sensor.
    var canFocusByClick: Bool { has(.touchFocus) && viewing == .live && video == .backend && isLive }

    /// Moves the focus point of the camera to a place in the live view and focuses there.
    func focus(at place: CGPoint) {
        guard canFocusByClick, isIdle, focusTarget == nil else { return }
        focusTarget = place
        status = "Focusing"
        perform { camera in
            defer { self.focusTarget = nil }
            try await camera.focus(at: place)
            guard self.isCurrent(camera) else { return }
            // Frames from before the click say nothing about the new place.
            self.focusFrames = []
            // From here on, photos wait for nobody.
            self.focusTarget = nil
            // Positions are counted in moves, and nobody knows how far the camera has moved now.
            let hadRange = self.focusMarks.near != nil || self.focusMarks.far != nil
            self.focusMarks = FocusMarks()
            // The camera reports with its next live pictures whether it has found something.
            let end = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < end, !self.focusFrames.contains(where: { $0.state != .area }) { try await Task.sleep(for: .milliseconds(100)) }
            guard self.isCurrent(camera) else { return }
            let isSharp = self.focusFrames.contains { $0.state != .area }
            // The next frame of an animation or of a roll of film keeps this focus, but only one that is right. A camera without frames has to be believed.
            // After a click that found nothing, the lens can be anywhere, so the next photo has to focus.
            if isSharp || !self.has(.focusFrames) { (self.hasFocused, self.focusesNext) = (true, false) } else { self.focusesNext = true }
            self.status = (isSharp ? "In focus" : self.has(.focusFrames) ? "The camera found nothing to focus on there. Click a place with more contrast" : "The focus point was moved") + (hadRange ? ". The focus range was cleared, mark it again" : "")
        }
    }

    func markFocus(_ end: FocusDirection) { if end == .near { focusMarks.near = focusMarks.position } else { focusMarks.far = focusMarks.position } }
    func clearFocusMarks() { focusMarks = FocusMarks() }

    func perform(_ action: @escaping @MainActor (any CameraBackend) async throws -> Void) {
        guard let camera else { return }
        Task {
            do { try await action(camera) } catch { if isCurrent(camera) { report(error) } }
            tellUncopied()
        }
    }

    // MARK: - Copying photos

    private func record(_ files: [CapturedFile], date: Date = Date(), series: PhotoSeries.ID? = nil, shutter: String? = nil, change: BracketPlan.Frame? = nil, isFilm: Bool? = nil) {
        for file in files {
            // Copying a movie over USB takes many minutes, no photo could be taken meanwhile, and a camera that is cut off in the middle can block.
            let isMovie = PhotoLibrary.movieTypes.contains((file.name as NSString).pathExtension.lowercased()), copies = file.isHandedOver || session.copiesPhotos && has(.fileTransfer) && !isMovie
            if let listed = knownFiles[file], Date().timeIntervalSince(listed) < nameLifetime { continue }
            knownFiles[file] = Date()
            // RAW and JPEG have the same name.
            let known = recentShots[file.stem].flatMap { abs($0.date.timeIntervalSince(date)) < nameLifetime ? $0 : nil }
            let id = session.add(isMovie ? .movie : .photo, name: file.name, date: date, detail: exposureSummary(shutter: shutter, change: change), file: file, shot: known?.shot, series: known?.series ?? series,
                                 state: copies ? .copying : .onCard)
            // A series that has begun as film or as ordinary photos stays that way.
            if known == nil, !isMovie, isFilm ?? (series != nil && series == runningSeries ? runsOnFilm : film.settings.isOn), mode == .photo { session.setFilm([session.items[0].shot]) { _ in film.newPhoto } }
            if known == nil { recentShots[file.stem] = (session.items[0].shot, series, date) }
            origins[id] = (connectionToken, info?.identity)
            if copies { copy(file, id: id) }
            if isMovie { status = "\(file.name) stays on the card. A card reader copies movies faster." }
        }
    }

    /// Files that were announced without a question.
    private func collect(_ files: [CapturedFile], in series: PhotoSeries.ID?) {
        guard !files.isEmpty else { return }
        record(files, series: series)
        if series != nil, series == lateSeries {
            burstCount = session.shots(of: series!).count
            status = "\(burstCount) photos"
        }
    }

    /// Tries again for a photo that is only on the card.
    func copyToMac(_ item: SessionItem) {
        guard let file = item.file, canCopy(item) else { return }
        session.update(item.id, .copying)
        copy(file, id: item.id, isAgain: true)
    }

    /// Another camera numbers its photos in the same way, so only the one that took a photo is asked for it.
    func canCopy(_ item: SessionItem) -> Bool {
        // It waits on this Mac already, whatever is connected.
        if let path = item.file?.localPath { return item.url == nil && item.state != .copying && FileManager.default.fileExists(atPath: path) }
        guard item.file != nil, item.kind != .movie, item.url == nil, item.state != .copying, has(.fileTransfer), let origin = origins[item.id] else { return false }
        return origin.connection == connectionToken || origin.identity != nil && origin.identity == info?.identity
    }

    /// Photos that should be on this Mac but could not be copied. Their originals are on the card.
    var uncopied: [SessionItem] { session.items.filter { if case .failed = $0.state { $0.url == nil && $0.file != nil } else { false } } }

    /// Stars, series and film recipes are kept in a small file next to the photos. Without it they are gone after quitting.
    private func tellUnsaved(_ folder: String) {
        guard toldFolders.insert(folder).inserted else { return }
        answer("Stars and series cannot be saved here", "The folder “\((folder as NSString).lastPathComponent)” is protected, or its disk is full. What you change in it is gone after you quit. Copy the photos to another folder first.")
    }

    /// Where photos are that did not get into their folder. Some cameras do not keep them, so those wait on this Mac.
    static func whereabouts(of missing: [SessionItem]) -> (title: String, text: String) {
        let count = missing.count, waiting = missing.count { $0.file?.localPath != nil }, unsaved = missing.count { $0.file?.isHandedOver == true } - waiting
        if waiting + unsaved == 0 { return (count == 1 ? "One photo is only on the card" : "\(count) photos are only on the card", "The originals are safe on the camera's card. Do not format it yet.") }
        return (count == 1 ? "One photo is not in its folder yet" : "\(count) photos are not in their folder yet",
                [waiting == 0 ? nil : "\(waiting == count ? (count == 1 ? "It is" : "They are") : "\(waiting) of them \(waiting == 1 ? "is" : "are")") safe in a waiting folder on this Mac, and the app fetches \(waiting == 1 ? "it" : "them") at its next start at the latest.",
                 unsaved == 0 ? nil : "\(unsaved == count ? (count == 1 ? "It" : "They") : "\(unsaved) of them") could not be saved when the camera handed \(unsaved == 1 ? "it" : "them") over. Leave the camera switched on and connected, and look at its card: whether \(unsaved == 1 ? "it is" : "they are") there depends on its settings.",
                 waiting + unsaved == count ? nil : "The others are on the camera's card, so do not format it yet."].compactMap(\.self).joined(separator: " "))
    }

    /// What happens to photos that are still on their way when the app ends.
    var copyingIsSafe: String {
        session.items.contains { $0.state == .copying && $0.file?.isHandedOver == true } ? "What is not finished waits on this Mac, and the app fetches it at its next start." : "The originals stay on the camera's card."
    }

    func copyMissing() {
        hasToldUncopied = false
        for item in uncopied.reversed() { copyToMac(item) }
    }

    /// Says once that photos are only on the card, and then again when all of them were copied in between. During a series it waits for the end.
    private func tellUncopied() {
        guard isIdle, waitingCopies == 0 else { return }
        let missing = uncopied
        guard let last = missing.first else { return hasToldUncopied = false }
        guard !hasToldUncopied, case .failed(let reason) = last.state else { return }
        hasToldUncopied = true
        let told = Self.whereabouts(of: missing)
        answer(told.title, "\(reason)\n\n\(told.text) When the reason is gone, click Copy Again above the filmstrip.")
    }

    /// One after another in the background. A file only gets its final name once it is complete.
    private func copy(_ file: CapturedFile, id: SessionItem.ID, isAgain: Bool = false) {
        let camera = camera
        guard camera != nil || file.localPath != nil else { return }
        let previous = copying
        copying = Task {
            await previous?.value
            do {
                let url = try session.items.first { $0.id == id }.map(session.destination) ?? session.destination(for: file.name)
                defer { session.release(url) }
                if let free = freeSpace(url.deletingLastPathComponent()), free < Self.reservedBytes + 200_000_000 {
                    throw CameraError.deviceFailure("There is not enough space on the disk." + (file.localPath != nil ? " The photo waits on this Mac." : file.isHandedOver ? "" : " The photo stays on the camera's card."))
                }
                if let path = file.localPath {
                    try await Task.detached(priority: .userInitiated) { try WaitingRoom.deliver(path, to: url) }.value
                } else {
                    let partial = url.appendingPathExtension("part")
                    try? FileManager.default.removeItem(at: partial)
                    do {
                        try await camera?.download(file, to: partial)
                        try FileManager.default.moveItem(at: partial, to: url)
                    } catch {
                        try? FileManager.default.removeItem(at: partial)
                        throw error
                    }
                }
                let (facts, print) = await Task.detached(priority: .userInitiated) {
                    let facts = PhotoFacts(url)
                    return (facts, FilePrint(url, facts))
                }.value
                if let taken = facts?.date, let released = session.items.first(where: { $0.id == id })?.date {
                    let offset = taken.timeIntervalSince(released)
                    // Only a card can be changed for another one. A photo that waited here is the right one, whatever its clock says, and may be the only copy.
                    if isAgain, !file.isHandedOver, abs(offset - (clockOffset ?? 0)) > (clockOffset == nil ? 26 : 4) * 3600 {
                        // The card was changed, and the numbers on it are the same. The photo that was meant is on the other card.
                        try? FileManager.default.removeItem(at: url)
                        throw CameraError.deviceFailure("The card in the camera has another photo named \(file.name), taken at another time. Put in the card that was in the camera then.")
                    }
                    if !isAgain, !file.isHandedOver { clockOffset = offset }
                }
                session.update(id, .onMac(url), facts: facts, print: print)
                secondCopies.add(url)
                followLastPhoto()
                // The first photo after turning the camera is corrected when the second one arrives.
                updateShownPhoto()
                // While somebody animates, the live view with its overlay has to stay.
                if session.showsNewPhotos, workflow != .stopMotion, let item = session.items.first(where: { $0.id == id }) { show(item, isArriving: true) }
            } catch {
                session.update(id, .failed(error.localizedDescription))
                if case CameraError.connectionLost = error, let camera, isCurrent(camera) {
                    // The message about the connection is enough. The photos stay in the list with their mark.
                    hasToldUncopied = true
                    report(error)
                }
            }
            tellUncopied()
        }
    }

    // MARK: - Bracketing and series

    func startBracket() {
        let bracket = plan.bracket
        let recipes: [MergeRecipe] = (plan.mergesExposures ? [.exposure(savesLight: plan.savesLight)] : []) + (plan.bracketMovie ? [.movie(plan.movie, .bracket)] : [])
        startSequence(named: "Exposure bracket", kind: .bracket, recipes: recipes) { camera, progress, _ in
            try await SequenceRunner.run(bracket, on: camera, progress: progress)
        }
    }

    /// Uses the marked range if there is one, otherwise starts where the focus is.
    var focusStack: FocusStackPlan {
        let direction = plan.focusesNear ? FocusDirection.near : .far
        var stack = FocusStackPlan(frameCount: plan.focusFrames, direction: direction, stepSize: plan.stepSize, drivesPerFrame: plan.focusMoves, settle: Self.span(plan.settleSeconds), returnToStart: plan.returnsFocus)
        if let range = focusMarks.range {
            stack.range = range.upperBound - range.lowerBound
            stack.approach = direction == .far ? focusMarks.position - range.lowerBound : range.upperBound - focusMarks.position
        }
        return stack
    }

    /// The camera lists its own focus bracketing and lets the app set it.
    var canStackInCamera: Bool { [SettingKey.focusBracketing, .focusBracketingShots, .focusBracketingIncrement].allSatisfy { setting($0).map { !$0.isReadOnly } ?? false } }
    var stacksInCamera: Bool { plan.stacksInCamera && canStackInCamera }
    /// Switched on in the menus of the camera, or in the Camera tool.
    var isStackSetOnCamera: Bool { setting(.focusBracketing)?.value == "On" }

    /// Why the camera cannot take a focus series by itself now.
    var cameraStackProblem: String? {
        if settings.isBulb { return "Focus bracketing by the camera does not work in BULB. Choose M." }
        do { try CameraStackPlan(frameCount: plan.focusFrames, increment: plan.focusIncrement).validate() } catch { return error.localizedDescription }
        return nil
    }

    /// The app has switched focus bracketing on in this camera, and nobody has seen yet that it is off again. Kept over a restart, because the camera keeps it too.
    private var leftStackOn: Bool {
        get { info.map { defaults.string(forKey: "leftStackOn") == $0.model } ?? false }
        set { if let info { defaults.set(newValue ? info.model : nil, forKey: "leftStackOn") } }
    }

    /// Quitting, a pulled cable or sleep can end a series before the camera is as it was. Then the next press of its release would begin another one.
    private func switchOffForgottenStack(_ camera: any CameraBackend) async {
        guard leftStackOn else { return }
        guard isStackSetOnCamera else { return leftStackOn = false }
        guard let updated = try? await camera.set(.focusBracketing, to: "Off"), isCurrent(camera), let bracketing = setting(.focusBracketing) else { return }
        update(bracketing.with(value: updated.value))
        guard updated.value == "Off" else { return }
        leftStackOn = false
        status = "Focus bracketing was still on in the camera after the last series. It is off now"
    }

    /// One release, and the camera takes all photos from its focus point towards infinity.
    func startCameraStack(isSetOnCamera: Bool = false) {
        // A long exposure keeps the camera silent for as long as it takes, and the noise reduction doubles it.
        let exposure = setting(.shutterSpeed).flatMap { ShutterSpeed.seconds($0.value) } ?? 1
        let shots = isSetOnCamera ? setting(.focusBracketingShots).flatMap { Int($0.value) } : nil, increment = isSetOnCamera ? setting(.focusBracketingIncrement).flatMap { Int($0.value) } : nil
        let stack = CameraStackPlan(frameCount: shots ?? plan.focusFrames, increment: increment ?? plan.focusIncrement, silence: isSimulated ? .seconds(1) : .seconds(5 + 2 * exposure), isSetOnCamera: isSetOnCamera)
        let recipes: [MergeRecipe] = (plan.mergesFocus ? [.focus] : []) + (plan.focusMovie ? [.movie(plan.movie, .focus)] : [])
        startSequence(named: "Focus bracket by the camera", kind: .focus, recipes: recipes, keepsCameraStack: isSetOnCamera) { camera, progress, _ in
            if !isSetOnCamera { await MainActor.run { self.leftStackOn = true } }
            return try await SequenceRunner.run(stack, on: camera, progress: progress)
        } ended: { isComplete, isCleanedUp in
            // The camera leaves the focus wherever it wants.
            self.focusMarks = FocusMarks()
            guard !isSetOnCamera else { return }
            if isComplete, isCleanedUp { return self.leftStackOn = false }
            // The camera may still be busy with writing for a while. A newer series looks after it itself.
            let token = self.sequenceToken
            Task {
                for _ in 0..<20 where self.leftStackOn && self.sequenceToken == token {
                    try? await Task.sleep(for: .seconds(3))
                    if self.isIdle, self.sequenceToken == token { await self.confirmStackIsOff() }
                }
            }
        }
    }

    private func confirmStackIsOff() async {
        guard let camera, let current = try? await camera.settings(), isCurrent(camera) else { return }
        update(current)
        await switchOffForgottenStack(camera)
    }

    func startFocusStack() {
        if stacksInCamera { return startCameraStack() }
        guard pendingMoves == 0 else { return }
        let control = SequenceControl(), stack = focusStack
        sequenceControl = control
        let recipes: [MergeRecipe] = (plan.mergesFocus ? [.focus] : []) + (plan.focusMovie ? [.movie(plan.movie, .focus)] : [])
        startSequence(named: "Focus bracket", kind: .focus, recipes: recipes) { camera, progress, _ in
            try await SequenceRunner.run(stack, on: camera, control: control, progress: progress)
        } ended: { isComplete, isCleanedUp in
            // Nobody knows where a focus that did not get all the way back is.
            guard isCleanedUp else { return self.focusMarks = FocusMarks() }
            guard !stack.returnToStart || control.wasSkipped else { return }
            if isComplete, !control.wasSkipped { self.focusMarks.position += (stack.position(of: stack.frameCount - 1) - stack.approach) * (stack.direction == .far ? 1 : -1) } else { self.focusMarks = FocusMarks() }
        }
    }

    /// How a long exposure is made. The camera's own speeds are the better way as long as they reach.
    var longExposure: (exposure: Exposure, speed: String?)? {
        if settings.isBulb { return has(.bulb) ? (.bulb(Self.span(plan.exposureSeconds)), nil) : nil }
        guard let shutter = setting(.shutterSpeed), !shutter.isReadOnly else { return nil }
        return ShutterSpeed.closest(to: plan.exposureSeconds, in: shutter.choices).map { (.standard, $0) }
    }

    func startLongExposure() {
        guard let long = longExposure else { return }
        startSeries("Long exposure", IntervalPlan(frameCount: 1, interval: .zero, isPause: true, exposure: long.exposure, shutterSpeed: long.speed, delay: Self.span(plan.delaySeconds), focus: seriesFocus), kind: nil)
    }

    func startInterval() {
        var interval = IntervalPlan(frameCount: plan.seriesFrames, interval: Self.span(plan.intervalSeconds), exposure: .standard, delay: Self.span(plan.delaySeconds), focus: seriesFocus)
        if plan.usesLongExposure {
            guard let long = longExposure else { return }
            interval = IntervalPlan(frameCount: plan.seriesFrames, interval: Self.span(plan.pauseSeconds), isPause: true, exposure: long.exposure, shutterSpeed: long.speed, delay: Self.span(plan.delaySeconds), focus: seriesFocus)
        }
        startSeries("Interval", interval, kind: .interval)
    }

    private func startSeries(_ name: String, _ interval: IntervalPlan, kind: PhotoSeries.Kind?) {
        let recipes: [MergeRecipe] = kind == nil ? [] : (plan.intervalMovie ? [.movie(plan.movie, .interval)] : []) + (plan.drawsTrails ? [.trails] : [])
        let shutter: String? = if case .bulb(let time) = interval.exposure { Self.seconds(time / .seconds(1)) } else { interval.shutterSpeed }
        let ramp = kind == .interval && followsLight ? RampControl(ExposureRamp(longest: longestInterval)) : nil
        let follow: @Sendable (any CameraBackend) async -> ExposureRamp.Change? = { camera in
            guard let ramp else { return nil }
            return await self.nextExposure(ramp, on: camera)
        }
        startSequence(named: name, kind: kind, recipes: recipes, shutter: shutter) { camera, progress, phase in
            try await SequenceRunner.run(interval, on: camera, progress: progress, phase: phase, adjust: ramp == nil ? nil : follow)
        }
    }

    /// A typing error with many zeros must not end the app.
    private static func span(_ seconds: Double) -> Duration { .seconds(min(1e8, max(-1, seconds.isFinite ? seconds : 0))) }

    private static func seconds(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))) + " s" }

    /// A second call also skips returning to the start.
    func cancelSequence() {
        guard isSequenceRunning else { return }
        if isCancelling { sequenceControl.skipReturn() }
        isCancelling = true
        sequence?.cancel()
    }

    /// What would end if the app quit now, for the question before.
    var runningWork: (title: String, text: String)? {
        if isSequenceRunning || isBursting {
            let done = progress.map { " \($0.completed) of \($0.total) photos are taken." } ?? ""
            return ("A series is still running", "Quitting ends it.\(done) The photos so far are saved.")
        }
        if isRecordingOnMac { return ("This Mac is still recording", "Quitting ends the recording and saves it.") }
        return nil
    }

    /// Gives the sequence time to clean up, but never lets a camera that hangs hold up the app.
    private func stopSequence() async {
        guard let sequence, isSequenceRunning else { return }
        cancelSequence()
        if await sequence.finishes(within: .seconds(8)) { return }
        sequenceControl.skipReturn()
        if await sequence.finishes(within: .seconds(2)) { return }
        // The task ends by itself when its camera is released. Until then its results are ignored.
        sequenceToken += 1
        isSequenceRunning = false
        isCancelling = false
        runningSeries = nil
        updateActivity()
    }

    private func startSequence(
        named name: String, kind: PhotoSeries.Kind?, recipes: [MergeRecipe] = [], shutter: String? = nil, keepsCameraStack: Bool = false,
        _ body: @escaping @Sendable (any CameraBackend, @escaping SequenceRunner.ProgressHandler, @escaping SequenceRunner.PhaseHandler) async throws -> [CaptureResult],
        ended: @escaping @MainActor (_ isComplete: Bool, _ isCleanedUp: Bool) -> Void = { _, _ in }
    ) {
        guard let camera, isIdle else { return }
        isSequenceRunning = true
        isCancelling = false
        runsOnFilm = film.settings.isOn
        updateActivity()
        progress = nil
        phase = nil
        status = "\(name) running"
        sequenceToken += 1
        showNewPhotos()
        let token = sequenceToken, series = kind.map(session.begin)
        runningSeries = series
        sequence = Task {
            var merges = false
            do {
                // A file of the last burst must not be taken for a frame of this series.
                while lateSeries != nil, isCurrent(camera) { try await Task.sleep(for: .milliseconds(50)) }
                await restoreDriveMode(camera)
                if !keepsCameraStack { try await prepareSingleShots(camera) }
                await collectEarlierFiles(camera, in: lateSeries)
                let shots: [CaptureResult]
                var unfinished: UnfinishedCleanUp?
                do {
                    shots = try await body(camera, { progress in
                        await self.sequenceAdvanced(progress, token: token, camera: camera, series: series, shutter: shutter)
                    }, { phase in
                        await MainActor.run { if token == self.sequenceToken { self.phase = phase } }
                    })
                } catch let error as UnfinishedCleanUp {
                    // Every photo was taken, so the series counts as complete and is merged.
                    shots = error.results
                    unfinished = error
                }
                // A second file of the last photo may come late, and merging prefers RAW.
                if let files = try? await camera.newFiles(within: .zero), token == sequenceToken { record(files, series: series, shutter: shutter) }
                guard token == sequenceToken else { return }
                let missed = (progress?.total ?? shots.count) - shots.count
                status = kind == nil ? "\(name) finished" : "\(name) finished: \(shots.count) frames" + (missed <= 0 ? "" : name.hasSuffix("by the camera") ? " of \(shots.count + missed) planned" : ", \(missed) failed")
                merges = true
                ended(true, unfinished == nil)
                if let unfinished {
                    connectionLog.add("After the series, the app could not \(unfinished.task): \(unfinished.reason)")
                    notice = ("\(name) finished", "All \(shots.count) photos were taken and are being copied. Afterwards the camera was still busy for a long time, probably writing to its card, so the app could not \(unfinished.task). Please check that on the camera.")
                }
            } catch is CancellationError {
                guard token == sequenceToken else { return }
                let count = progress?.completed ?? 0
                status = "\(name) canceled after \(count) frame\(count == 1 ? "" : "s")"
                // Stopping is the usual way to end a time-lapse, but half a bracket is of no use.
                merges = kind == .interval && count > 1
                ended(false, true)
            } catch {
                guard token == sequenceToken else { return }
                status = "\(name) failed"
                // Nobody may be there at night, and what was taken before still makes a movie.
                merges = kind == .interval && (progress?.completed ?? 0) > 1
                ended(false, true)
                if isCurrent(camera) { report(error) }
            }
            if isCurrent(camera) { await restoreDriveMode(camera) }
            guard token == sequenceToken else { return }
            isSequenceRunning = false
            isCancelling = false
            runningSeries = nil
            phase = nil
            updateActivity()
            if merges, let series { for recipe in recipes { merge(series, recipe, isAutomatic: true) } }
            tellUncopied()
        }
    }

    private func sequenceAdvanced(_ progress: SequenceProgress, token: Int, camera: any CameraBackend, series: PhotoSeries.ID?, shutter: String?) async {
        guard token == sequenceToken else { return }
        // Battery and dials also change during long sequences.
        if ContinuousClock.now - lastSettingsRead > Self.pollInterval, requested.isEmpty, let current = try? await camera.settings() {
            guard token == sequenceToken else { return }
            update(current)
        }
        self.progress = progress
        record(progress.last.files, date: progress.last.date, series: series, shutter: shutter, change: progress.change)
    }

    // MARK: - Merging

    enum MergeRecipe: Equatable {
        case exposure(savesLight: Bool), focus, trails
        /// A movie from the photos of a series of this kind.
        case movie(MovieSettings, PhotoSeries.Kind)

        /// Part of the file name, which also tells later what the file was made from.
        var name: String {
            switch self {
            case .exposure: "HDR"
            case .focus: "Focus"
            case .trails: "Trails"
            case .movie(_, let kind): Self.movieName(kind)
            }
        }

        static func movieName(_ kind: PhotoSeries.Kind) -> String {
            switch kind {
            case .interval: "Timelapse"
            case .focus: "FocusPull"
            case .burst: "StopMotion"
            case .animation: "Animation"
            case .bracket: "ExposureRamp"
            }
        }

        /// For people, for example “focus pull”.
        static func movieTitle(_ kind: PhotoSeries.Kind) -> String {
            switch kind {
            case .interval: "time-lapse"
            case .focus: "focus pull"
            case .burst: "stop-motion"
            case .animation: "stop-motion"
            case .bracket: "exposure ramp"
            }
        }

        var title: String {
            switch self {
            case .exposure: "Merging to HDR"
            case .focus: "Merging the focus bracket"
            case .trails: "Drawing star trails"
            case .movie(_, let kind): "Making the \(Self.movieTitle(kind)) movie"
            }
        }
    }

    /// A movie from photos that is being set up.
    struct MovieRequest: Identifiable {
        let series: PhotoSeries.ID
        let kind: PhotoSeries.Kind
        let photos: Int
        var settings: MovieSettings
        var id: PhotoSeries.ID { series }
    }

    /// Opens the choices for a movie from the photos of a series.
    func askForMovie(_ series: PhotoSeries.ID) {
        guard let kind = session.series[series]?.kind else { return }
        movieRequest = MovieRequest(series: series, kind: kind, photos: session.shots(of: series).count { $0.rating >= 0 }, settings: plan.movie)
    }

    /// The choices are kept for the next movie and for the movies made after series.
    func makeMovie(_ request: MovieRequest) {
        movieRequest = nil
        plan.movie = request.settings
        merge(request.series, .movie(request.settings, request.kind))
    }

    /// What can be made from a series, the most obvious one first.
    func recipes(for series: PhotoSeries) -> [(label: String, recipe: MergeRecipe)] {
        let movie = ("Make \(MergeRecipe.movieTitle(series.kind).capitalized) Movie", MergeRecipe.movie(plan.movie, series.kind)), trails = ("Draw Star Trails", MergeRecipe.trails)
        return switch series.kind {
        case .bracket: [("Merge to HDR", .exposure(savesLight: plan.savesLight)), movie]
        case .focus: [("Merge Focus", .focus), movie]
        case .interval: plan.drawsTrails && !plan.intervalMovie ? [trails, movie] : [movie, trails]
        case .burst, .animation: [movie]
        }
    }

    /// Waits for the copies, then merges in the background.
    func merge(_ series: PhotoSeries.ID, _ recipe: MergeRecipe, isAutomatic: Bool = false) {
        // A bracket needs all its photos, but a movie is better without the ones that were rejected.
        let isMovie = if case .movie = recipe { true } else { false }
        let shots = session.shots(of: series).filter { !isMovie || $0.rating >= 0 }, items = shots.map { shot in shot.items.first(where: \.isRAW) ?? shot.lead }
        guard items.count >= 2 else { return report(MergeError.tooFew) }
        for item in items { copyToMac(item) }
        let job = UUID(), kind = session.series[series]?.kind
        let task = Task {
            defer { preparing[job] = nil }
            var states: [SessionItem.State] = [], copies = 1
            while copies > 0 {
                // Another folder may be open by now, but files on this Mac stay where they are.
                let current = session.states(of: items.map(\.id))
                states = items.map { current[$0.id] ?? $0.state }
                copies = states.count { $0 == .copying }
                guard copies > 0 else { break }
                status = "\(recipe.title): waiting for \(copies) cop\(copies == 1 ? "y" : "ies")"
                guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            }
            let photos = states.compactMap { state in if case .onMac(let url) = state { url } else { nil } }
            // A gap in a movie is harmless, but a bracket needs all its frames.
            guard photos.count == items.count || (photos.count >= 2 && (kind == .interval || kind == .burst || kind == .animation)) else {
                return report(CameraError.deviceFailure("Not all photos of the series could be copied to this Mac, so they were not merged. The originals are on the card."))
            }
            let known = Dictionary(session.items.compactMap { item in item.url.map { ($0, item.turns) } }, uniquingKeysWith: { first, _ in first })
            let turns = Dictionary(items.compactMap { item in item.url.map { ($0, item.turns) } }, uniquingKeysWith: { first, _ in first }).merging(known) { $1 }
            enqueueMerge(photos, photos.map { turns[$0] ?? 0 }, series, recipe, shows: !isAutomatic || session.showsNewPhotos || viewing != .live || !isLive)
        }
        preparing[job] = (task, Set(shots.map(\.id)))
    }

    private func enqueueMerge(_ photos: [URL], _ turns: [Int], _ series: PhotoSeries.ID, _ recipe: MergeRecipe, shows: Bool) {
        let base = photos[0].deletingPathExtension().lastPathComponent + "-" + recipe.name, unaligned = OSAllocatedUnfairLock(initialState: 0), missing = OSAllocatedUnfairLock(initialState: [URL]())
        do {
            let kind: MergeKind? = switch recipe { case .exposure: .exposure; case .focus: .focus; case .trails: .lightest; case .movie: nil }
            // The result belongs to its photos, also if they are from another day.
            let folder = photos[0].deletingLastPathComponent(), url = try session.destination(for: base + (kind == nil ? ".mov" : session.mergesToJPEG ? ".jpg" : ".tif"), in: folder, sharing: kind == nil ? [] : SessionStore.mergedTypes)
            let light = recipe == .exposure(savesLight: true) ? try session.destination(for: url.deletingPathExtension().lastPathComponent + ".exr", in: url.deletingLastPathComponent()) : nil
            // Only complete files get their final name.
            let partial: @Sendable (URL) -> URL = { $0.deletingPathExtension().appendingPathExtension("part").appendingPathExtension($0.pathExtension) }
            let targets = [url, light].compactMap(\.self)
            // A movie or a picture that does not fit would fill the disk and fail at the end. The result may go to another disk than the photos, for example from a card.
            if let problem = spaceProblem(for: recipe, photos: photos, at: url.deletingLastPathComponent(), saving: url) {
                for target in targets { session.release(target) }
                return report(CameraError.deviceFailure(problem))
            }
            merges.add(.init(title: recipe.title, photos: photos) { progress in
                for target in targets { try? FileManager.default.removeItem(at: partial(target)) }
                if let kind {
                    let summary = try PhotoMerger().merge(MergeJob(kind: kind, frames: photos, turns: turns, output: partial(url), lightOutput: light.map(partial)), progress: progress)
                    unaligned.withLock { $0 = summary.unaligned }
                } else if case .movie(let settings, _) = recipe {
                    let left = try await TimeLapse.write(photos, turns: turns, to: partial(url), settings: settings, progress: progress)
                    missing.withLock { $0 = left }
                }
                for target in targets { try FileManager.default.moveItem(at: partial(target), to: target) }
            } finish: { [weak self] result in
                for target in targets { try? FileManager.default.removeItem(at: partial(target)) }
                self?.merged(result, targets, photos.count, series, recipe, unaligned: unaligned.withLock { $0 }, shows: shows)
                if case .success = result { self?.tellMissing(missing.withLock { $0 }) }
            })
            status = recipe.title
            updateActivity()
        } catch { report(error) }
    }

    private func tellMissing(_ photos: [URL]) {
        guard !photos.isEmpty else { return }
        let names = photos.prefix(5).map(\.lastPathComponent).joined(separator: ", ") + (photos.count > 5 ? " and \(photos.count - 5) more" : "")
        answer("The movie has gaps", "macOS cannot read \(names). The movie shows the photo before in \(photos.count == 1 ? "its" : "their") place. To leave a photo out instead, reject it with X and make the movie again.")
    }

    /// Bytes a picture of this size needs in each format, rather too many than too few.
    private func spaceProblem(for recipe: MergeRecipe, photos: [URL], at folder: URL, saving url: URL) -> String? {
        guard let free = freeSpace(folder) else { return nil }
        let size = Self.pixelSize(of: photos[0]), pixels = Int64(size.width * size.height)
        let needed: Int64 = switch recipe {
        case .movie(let settings, _): settings.estimatedBytes(frames: photos.count, photo: size)
        case .exposure(let savesLight): pixels * (url.pathExtension == "jpg" ? 2 : 8) + (savesLight ? pixels * 8 : 0)
        default: pixels * (url.pathExtension == "jpg" ? 2 : 8)
        }
        guard free < needed + Self.reservedBytes else { return nil }
        let volume = (try? folder.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? "the disk"
        func text(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US"))) }
        return "There is not enough space on “\(volume)”: this needs about \(text(needed)), and \(text(max(0, free - Self.reservedBytes))) are free after keeping \(text(Self.reservedBytes)) for the system. Free some space, or choose another folder in the Session tool."
    }

    private nonisolated static func pixelSize(of url: URL) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return (8192, 5464) }
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 8192, properties[kCGImagePropertyPixelHeight] as? Int ?? 5464)
    }

    private func merged(_ result: Result<Void, any Error>, _ targets: [URL], _ count: Int, _ series: PhotoSeries.ID, _ recipe: MergeRecipe, unaligned: Int, shows: Bool) {
        for target in targets { session.release(target) }
        defer { updateActivity() }
        switch result {
        case .success:
            let url = targets[0], isMovie = if case .movie = recipe { true } else { false }
            let detail: String = if case .movie(let settings, let kind) = recipe {
                "\(MergeRecipe.movieTitle(kind).capitalizedFirst) from \(count) photos · \(settings.framesPerSecond) fps · \(settings.format.rawValue)"
            } else { "\(recipe.name) from \(count) frames" }
            let id = session.add(isMovie ? .movie : .merged, name: url.lastPathComponent, detail: detail, series: series, state: .onMac(url))
            status = "Saved \(targets.map(\.lastPathComponent).joined(separator: " and "))" + (unaligned > 0 ? ". \(unaligned) frame\(unaligned == 1 ? "" : "s") could not be aligned" : "")
            if shows, !isMovie, isIdle, let item = session.items.first(where: { $0.id == id }) { show(item) }
        case .failure(is CancellationError): status = "\(recipe.title) canceled"
        case .failure(let error): report(error)
        }
    }

    // MARK: - LUTs

    /// Adds LUT files to the list and applies the last one. Files that cannot be read are reported and left out.
    func importLUTs(_ urls: [URL]) {
        Task {
            for url in urls {
                let file = LUTFile(path: url.path(percentEncoded: false))
                if await load(lut: file), !luts.contains(file) { luts.append(file) }
            }
        }
    }

    /// `nil` switches the LUT off.
    func apply(lut file: LUTFile?) {
        // Whatever somebody chooses counts from now on.
        hidLUT = false
        Task { await load(lut: file) }
    }

    /// Large files take a moment to read, so that happens in the background. The last choice wins.
    @discardableResult
    private func load(lut file: LUTFile?) async -> Bool {
        lutToken += 1
        let token = lutToken
        do {
            let lut = try await file.asyncMap(cube(for:))
            guard token == lutToken else { return true }
            try processor.setLUT(lut)
            activeLUT = file
            activeCube = lut
            updateLiveFilm()
            if let file { lastLUT = file }
            renderStill()
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func cube(for file: LUTFile) async throws -> CubeLUT {
        if let signal = file.builtIn {
            if let entry = lutCache[file] { return entry.lut }
            let lut = await Task.detached(priority: .userInitiated) { CubeLUT.viewing(signal.curve, signal.space) }.value
            lutCache[file] = (nil, lut)
            return lut
        }
        let url = URL(filePath: file.path), modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if let entry = lutCache[file], entry.modified == modified { return entry.lut }
        let lut = try await Task.detached(priority: .userInitiated) { try CubeLUT(parsing: Data(contentsOf: url)) }.value
        if lutCache.count >= 4 { lutCache.removeAll() }
        lutCache[file] = (modified, lut)
        return lut
    }

    func toggleLUT() {
        hidLUT = false
        if activeLUT != nil { apply(lut: nil) } else {
            let fitting = LUTFile.viewing(options.curve, options.space), last = lastLUT.flatMap { $0.isBuiltIn && $0 != fitting ? nil : $0 }
            if let file = last ?? fitting ?? luts.first { apply(lut: file) } else { isImportingLUT = true }
        }
    }

    func remove(lut file: LUTFile) {
        if activeLUT == file { apply(lut: nil) }
        if lastLUT == file { lastLUT = nil }
        lutCache[file] = nil
        luts.removeAll { $0 == file }
    }

    /// `choice` is the connection the error belongs to, if it is not the current one any more.
    func report(_ error: any Error, during choice: ConnectionChoice? = nil) {
        reports += 1
        errorText = error.localizedDescription
        errorTopic = HelpTopic(error)
        if errorTopic == .stopped || errorTopic == nil, (choice ?? connection) == .networkVideo { errorTopic = .network }
        if case CameraError.inUse = error, let names = appsUsingCameras { errorText = "\(names) may be using the camera. Quit it, then connect again." }
        if case CameraError.connectionLost = error, connection != .none { select(connection: .none) }
    }
}

extension AppModel {
    /// Running apps that are known to take over cameras, and Canon's services without a window.
    fileprivate var appsUsingCameras: String? {
        let known = ["Photos", "Image Capture", "Preview", "Capture One", "Adobe Lightroom", "Cascable"]
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.deletingPathExtension().lastPathComponent }
        let names = CameraTakers.canonTools(in: runningProcesses()) + known.filter { name in running.contains { $0.hasPrefix(name) } }
        return names.isEmpty ? nil : names.formatted(.list(type: .or).locale(Locale(identifier: "en_US")))
    }

    // MARK: - Updates

    /// Looks on GitHub once a day, only when the user has turned it on.
    var checksForUpdates: Bool {
        get { access(keyPath: \.checksForUpdates); return defaults.bool(forKey: "checksForUpdates") }
        set {
            withMutation(keyPath: \.checksForUpdates) { defaults.set(newValue, forKey: "checksForUpdates") }
            // Turned on, it looks at once, also when the last check was less than a day ago, so a known version is not hidden for a day.
            if newValue { checkForUpdates(manually: false) } else { remember(nil) }
        }
    }

    func checkForUpdatesIfDue() {
        guard checksForUpdates else { return }
        let elapsed = now().timeIntervalSince1970 - (defaults.object(forKey: "lastUpdateCheck") as? Double ?? 0)
        // A time in the future, from a clock that was wrong, must not stop the checks.
        guard elapsed >= Self.updateInterval || elapsed < 0 else { return }
        checkForUpdates(manually: false)
    }

    /// `manually` is the menu command, which always answers, also when nothing is new or GitHub cannot be reached.
    /// The automatic check never asks anything: it only shows the note in the top bar, or stays quiet.
    func checkForUpdates(manually: Bool) {
        guard !isCheckingForUpdates else { return }
        isCheckingForUpdates = true
        let fetch = fetchLatestVersion
        Task {
            defer { isCheckingForUpdates = false }
            let latest: AppVersion
            do { latest = try await fetch() } catch {
                // Without internet, for example on the camera's Wi-Fi, the next hour is worth a try. Other answers would not change that soon.
                if (error as? UpdateCheck.Failure) != .unreachable { noteUpdateCheck() }
                if manually { answer("Could not check for updates", error.localizedDescription) }
                return
            }
            // Turned off while GitHub was answering.
            guard manually || checksForUpdates else { return }
            noteUpdateCheck()
            guard let running = runningVersion else {
                if manually { answer("No version to compare", "This build of R5C Remote has no version number. The latest release is \(latest).") }
                return
            }
            guard latest > running else {
                remember(nil)
                if manually { answer("R5C Remote is up to date", "Version \(running) is the latest release.") }
                return
            }
            let update = AvailableUpdate(version: latest, running: running)
            // A skipped version stays out of the top bar. Asked for by the menu, it is still named.
            let skipped = isSkipped(latest)
            if !skipped { remember(update) }
            guard manually else { return }
            if !isAsking {
                updateNotice = update
            } else {
                // Over another question, the note in the top bar is enough.
                status = skipped ? "Version \(latest) is available. You skipped it; Help › Releases has it." : "Version \(latest) is available. Click the note at the top right of the window."
            }
        }
    }

    private func noteUpdateCheck() { defaults.set(now().timeIntervalSince1970, forKey: "lastUpdateCheck") }

    private func isSkipped(_ version: AppVersion) -> Bool {
        defaults.string(forKey: "skippedVersion").flatMap(AppVersion.init).map { version <= $0 } ?? false
    }

    /// Kept across launches, so a version found just before quitting is not forgotten for a day.
    /// Only while the daily check is on: nothing else keeps the note up to date.
    private func remember(_ update: AvailableUpdate?) {
        availableUpdate = update
        defaults.set(checksForUpdates ? update?.version.description : nil, forKey: "availableUpdate")
    }

    /// The note from the last launch, unless this version is already as new, the user skipped it, or the daily check is off.
    func restoreAvailableUpdate() {
        guard checksForUpdates, let version = defaults.string(forKey: "availableUpdate").flatMap(AppVersion.init), let running = runningVersion,
              version > running, !isSkipped(version) else { return remember(nil) }
        availableUpdate = AvailableUpdate(version: version, running: running)
    }

    /// The answer to the menu command waits in the status line if another question is open, so neither covers the other.
    private func answer(_ title: String, _ text: String) {
        if isAsking { status = "\(title). \(text)" } else { notice = (title, text) }
    }

    /// Another question or window of the app is open.
    private var isAsking: Bool {
        errorText != nil || notice != nil || updateNotice != nil || readyUpdate != nil || isConfirmingUSB || isConnectingNetwork || deletion != nil || movieRequest != nil || modeGuide != nil || exportRequest != nil || isImportingLUT
    }

    func showNews(of update: AvailableUpdate) { openExternally(update.page) }

    /// Loads the disk image of the new version into Downloads, checks it and opens it. Nobody but the user installs it.
    func download(_ update: AvailableUpdate) {
        guard updateProgress == nil else { return }
        updateProgress = 0
        status = "Downloading version \(update.version)"
        let load = loadUpdate
        Task {
            defer { updateProgress = nil }
            do {
                let ready = try await load(update.version) { share in Task { @MainActor in if let now = self.updateProgress, share > now { self.updateProgress = share } } }
                status = "Version \(ready.version) is in “\(ready.file.deletingLastPathComponent().lastPathComponent)”"
                openExternally(ready.file)
                // Never over another question: the disk image is open in any case.
                if !isAsking { readyUpdate = ready }
            } catch {
                status = "The update was not downloaded"
                answer("The update was not downloaded", error.localizedDescription)
            }
        }
    }

    /// Removes the note. The automatic check shows only newer versions again; the menu command still shows this one.
    func skip(_ update: AvailableUpdate) {
        defaults.set(update.version.description, forKey: "skippedVersion")
        if let availableUpdate, availableUpdate.version <= update.version { remember(nil) }
    }
}

/// Anchors in docs/help/index.html.
enum HelpTopic: String, CaseIterable {
    case notFound = "not-found", inUse = "in-use", stopped, access, usb, picture, network, modes, cinema, shooting, photos, settings = "camera-settings", liveView = "live-view"

    init?(_ error: any Error) {
        switch error {
        case CameraError.notFound: self = .notFound
        case CameraError.inUse: self = .inUse
        case CameraError.connectionLost: self = .stopped
        case CameraError.sessionTaken, CameraError.loginFailed, CameraError.unreachable: self = .network
        case MonitorError.accessDenied, MonitorError.audioAccessDenied: self = .access
        case MonitorError.deviceUnavailable: self = .picture
        case CameraError.invalidPlan, is MergeError: self = .shooting
        default: return nil
        }
    }
}

extension Task where Success == Void, Failure == Never {
    /// Waits for the task or until `isEnough`, but not longer than `limit`.
    @MainActor
    fileprivate func finishes(within limit: Duration, or isEnough: @escaping @MainActor () -> Bool) async -> Bool {
        let end = ContinuousClock.now + limit
        while ContinuousClock.now < end {
            if isEnough() { return true }
            if await finishes(within: .milliseconds(20)) { return true }
        }
        return false
    }

    /// Waits for the task, but not longer than `limit`.
    fileprivate func finishes(within limit: Duration) async -> Bool {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        Task<Void, Never> {
            await value
            continuation.yield(true)
        }
        let timer = Task<Void, Never> {
            try? await Task<Never, Never>.sleep(for: limit)
            continuation.yield(false)
        }
        defer { timer.cancel() }
        return await stream.first { _ in true } ?? false
    }
}

extension Optional where Wrapped: Sendable {
    fileprivate func asyncMap<Value>(_ transform: (Wrapped) async throws -> Value) async rethrows -> Value? {
        guard let self else { return nil }
        return try await transform(self)
    }
}

extension String {
    /// “focus pull” becomes “Focus pull”.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
