import CameraCore
import Foundation
import Merging

/// A job that somebody comes with, for example a time-lapse. It decides which tools are on the screen, what the main button does and which steps the guide lists.
/// Nothing is locked away: every other tool can still be opened.
enum Workflow: String, CaseIterable, Codable, Identifiable {
    // Switch on PHOTO
    case studio, action, macro, hdr, night, timeLapse, stopMotion, film, liveMovie
    // Switch on VIDEO (Cinema)
    case scene, interview, slowMotion, event
    // On both sides
    case monitor, review, everything

    var id: Self { self }

    static let photo: [Workflow] = [.studio, .action, .macro, .hdr, .night, .timeLapse, .stopMotion, .film, .liveMovie]
    static let video: [Workflow] = [.scene, .interview, .slowMotion, .event]
    static let both: [Workflow] = [.monitor, .review, .everything]

    /// Side of the camera that this job needs, `nil` if it works on both or without a camera.
    var mode: CameraMode? { Self.photo.contains(self) ? .photo : Self.video.contains(self) ? .video : nil }

    var title: String {
        switch self {
        case .studio: "Studio & Portrait"
        case .action: "Action"
        case .macro: "Macro & Product"
        case .hdr: "Rooms & Landscapes"
        case .night: "Night & Long Exposure"
        case .timeLapse: "Time-Lapse"
        case .stopMotion: "Stop Motion"
        case .film: "Scan Film"
        case .liveMovie: "Record the Live View"
        case .scene: "Scenes & Takes"
        case .interview: "Interview"
        case .slowMotion: "Slow & Fast Motion"
        case .event: "Events & Streams"
        case .monitor: "Monitor"
        case .review: "Review & Deliver"
        case .everything: "All Tools"
        }
    }

    /// Words people search for that are not in the title or the promise.
    var otherWords: String { self == .slowMotion ? "s&f slow motion 120 fps overcrank undercrank high speed time-lapse interval frame recording pre-recording continuous relay" : "" }

    /// What you go home with.
    var promise: String {
        switch self {
        case .studio: "Every photo large on the Mac, seconds after the release"
        case .action: "Bursts of up to 12 photos per second, and you pick the best one"
        case .macro: "One picture that is sharp from front to back"
        case .hdr: "Detail in the window and in the darkest corner"
        case .night: "Stars as points or trails, silky water, light trails"
        case .timeLapse: "From the length of the event to the finished movie"
        case .stopMotion: "Frame by frame, with onion skin of the last one"
        case .film: "Negatives and slides as finished pictures"
        case .liveMovie: "A recording on this Mac while you take photos"
        case .scene: "Slate, take list and settings that match from take to take"
        case .interview: "Steady skin tones, sound and card time in view"
        case .slowMotion: "Up to 120 frames per second, or hours in seconds"
        case .event: "A clean picture for the audience, and no gap in the recording"
        case .monitor: "Scopes, false color, LUT and framing for any picture"
        case .review: "Choose, rate, merge and deliver, also without a camera"
        case .everything: "The whole app, every tool in one bar"
        }
    }

    var symbol: String {
        switch self {
        case .studio: "person.crop.rectangle"
        case .action: "figure.run"
        case .macro: "camera.macro"
        case .hdr: "mountain.2"
        case .night: "moon.stars"
        case .timeLapse: "timelapse"
        case .stopMotion: "figure.stand"
        case .film: "film"
        case .liveMovie: "record.circle"
        case .scene: "movieclapper"
        case .interview: "person.wave.2"
        case .slowMotion: "tortoise"
        case .event: "dot.radiowaves.left.and.right"
        case .monitor: "waveform.badge.magnifyingglass"
        case .review: "checkmark.rectangle.stack"
        case .everything: "square.grid.2x2"
        }
    }

    /// The program that suits this job best, as written on the camera.
    var program: String? {
        switch self {
        case .studio, .macro, .hdr, .timeLapse, .stopMotion, .film, .liveMovie: "M"
        case .action: "Tv"
        case .night: "M · BULB"
        case .scene, .interview, .slowMotion, .event, .monitor, .review, .everything: nil
        }
    }

    /// What has to be on the table, apart from the camera.
    var needs: [String] {
        switch self {
        case .studio: ["USB-C cable"]
        case .action: ["USB-C cable", "Fast card"]
        case .macro: ["USB-C cable", "Tripod", "AF lens"]
        case .hdr, .night: ["USB-C cable", "Tripod"]
        case .timeLapse: ["USB-C cable", "Tripod", "Mains power (DR-E6C)"]
        case .stopMotion: ["USB-C cable", "Tripod", "Steady light"]
        case .film: ["USB-C cable", "Copy stand", "Light table"]
        case .liveMovie: ["USB-C cable"]
        case .scene, .slowMotion: ["WFT-R10"]
        case .interview: ["WFT-R10", "Microphone", "Capture card"]
        case .event: ["WFT-R10", "Capture card", "Mains power"]
        case .monitor: ["HDMI capture card"]
        case .review, .everything: []
        }
    }

    /// In the bar at the left, in the order they are needed. The guide always comes first.
    var tools: [Tool] {
        switch self {
        case .studio: [.guide, .camera, .framing, .exposure, .look, .session]
        case .action: [.guide, .camera, .session]
        case .macro, .hdr, .night, .timeLapse: [.guide, .camera, .shooting, .session]
        case .stopMotion: [.guide, .camera, .framing, .session]
        case .film: [.guide, .film, .camera, .session]
        case .liveMovie: [.guide, .camera, .exposure, .framing, .session]
        case .scene: [.guide, .cinema, .camera, .exposure, .look, .framing]
        case .interview, .slowMotion: [.guide, .cinema, .camera, .exposure, .framing]
        case .event: [.guide, .camera, .exposure, .look, .framing]
        case .monitor: [.guide, .exposure, .look, .framing, .session]
        case .review: [.guide, .shooting, .film, .session]
        case .everything: Tool.allCases.filter { $0 != .guide }
        }
    }

    /// Switches below the picture.
    var aids: [Aid] {
        switch self {
        case .studio: [.focus, .zebra, .peaking, .spot, .overlay, .freeze, .compare]
        case .action: [.focus, .zebra, .peaking, .freeze]
        case .macro: [.focus, .peaking, .zebra, .freeze]
        // In the dark, a click finds nothing either.
        case .night: [.peaking, .zebra, .freeze]
        case .hdr: [.focus, .zebra, .peaking, .freeze]
        case .timeLapse: [.focus, .zebra, .peaking, .freeze]
        case .stopMotion: [.overlay, .focus, .peaking, .freeze]
        case .film: [.focus, .peaking, .freeze]
        case .liveMovie: [.focus, .zebra, .peaking, .spot, .freeze, .still]
        case .scene: [.falseColor, .spot, .peaking, .lut, .still, .compare]
        case .interview: [.skin, .falseColor, .spot, .peaking, .lut]
        case .slowMotion: [.falseColor, .spot, .peaking, .lut, .freeze]
        case .event: [.zebra, .skin, .peaking, .lut]
        case .monitor: Aid.allCases.filter { $0 != .focus }
        case .everything: Aid.allCases
        case .review: []
        }
    }

    var steps: [GuideStep] {
        switch self {
        case .studio: [.connect, .settings, .frame, .focus, .shoot, .choose, .deliver]
        case .action: [.connect, .settings, .shoot, .choose, .deliver]
        case .macro: [.connect, .settings, .plan, .shoot, .deliver]
        case .hdr: [.connect, .settings, .focus, .plan, .shoot, .deliver]
        case .night: [.connect, .plan, .settings, .focus, .shoot, .deliver]
        case .timeLapse: [.connect, .plan, .settings, .focus, .shoot, .result]
        case .stopMotion: [.connect, .settings, .frame, .focus, .shoot, .result]
        case .film: [.connect, .plan, .settings, .focus, .measure, .shoot, .result]
        case .liveMovie: [.connect, .settings, .sound, .shoot]
        case .scene: [.connect, .plan, .body, .settings, .look, .measure, .frame, .shoot, .wrap]
        case .interview: [.connect, .plan, .body, .settings, .frame, .measure, .sound, .shoot, .wrap]
        case .slowMotion: [.connect, .plan, .body, .settings, .measure, .focus, .shoot, .wrap]
        case .event: [.connect, .plan, .body, .settings, .measure, .sound, .output, .shoot, .wrap]
        case .monitor: [.picture, .measure, .look, .frame]
        case .review: [.folder, .choose, .result, .deliver]
        case .everything: []
        }
    }

    /// What is on the screen the first time. Afterwards, everybody finds it as they left it.
    var layout: WorkflowLayout {
        switch self {
        case .studio, .film: WorkflowLayout(showsScopes: false, showsFilmstrip: true)
        case .action: WorkflowLayout(showsScopes: false, showsFilmstrip: true, zebra: true)
        case .macro, .night: WorkflowLayout(showsScopes: false, showsFilmstrip: true, peaking: true)
        case .hdr: WorkflowLayout(showsScopes: false, showsFilmstrip: true, zebra: true)
        case .timeLapse: WorkflowLayout(showsScopes: false, showsFilmstrip: true)
        case .stopMotion: WorkflowLayout(showsScopes: false, showsFilmstrip: true)
        case .liveMovie: WorkflowLayout(showsScopes: true, showsFilmstrip: false, peaking: true)
        case .scene, .event, .monitor: WorkflowLayout(showsScopes: true, showsFilmstrip: false)
        case .interview: WorkflowLayout(showsScopes: true, showsFilmstrip: false, zebraBand: true)
        case .slowMotion: WorkflowLayout(showsScopes: true, showsFilmstrip: false)
        case .review: WorkflowLayout(showsScopes: false, showsFilmstrip: true, workspace: .grid)
        case .everything: WorkflowLayout(showsScopes: true, showsFilmstrip: true)
        }
    }

    func title(of step: GuideStep) -> String {
        switch step {
        case .connect: "Connect"
        case .picture: "Picture and signal"
        case .folder: "Open your photos"
        case .plan:
            switch self {
            case .macro: "Plan the stack"
            case .hdr: "Choose the bracket"
            case .night: "Choose the subject"
            case .timeLapse: "Plan the movie"
            case .film: "Choose the film"
            case .slowMotion: "What should time do?"
            default: "The project"
            }
        case .body: "Camera menus"
        case .settings: "Camera settings"
        case .frame:
            switch self {
            case .stopMotion: "Set up the stage"
            case .scene, .interview: "Frame and focus"
            default: "Frame"
            }
        case .focus: "Focus"
        case .measure:
            switch self {
            case .film: "Expose the light table"
            case .interview: "Expose the skin"
            default: "Expose"
            }
        case .look: "Look"
        case .sound: "Sound"
        case .output: "Picture for the audience"
        case .shoot:
            switch self {
            case .stopMotion: "Animate"
            case .scene, .interview, .slowMotion, .event: "Record"
            case .liveMovie: "Record"
            default: "Shoot"
            }
        case .choose: "Choose"
        case .result:
            switch self {
            case .timeLapse, .stopMotion: "Make the movie"
            case .film: "Develop and save"
            default: "Merge"
            }
        case .deliver: "Deliver"
        case .wrap: "Wrap"
        }
    }

    /// What to do, in one or two sentences.
    func text(of step: GuideStep) -> String {
        switch step {
        case .connect: mode == .video ? "Turn the switch to VIDEO (Cinema) and connect over the WFT-R10." : "Turn the switch to PHOTO and connect the USB cable."
        case .picture: "Choose the capture card, and tell the app what the camera sends. Scopes and false color only tell the truth if this is right."
        case .folder: "Photos of today are there already. Any other folder works too, also on a card."
        case .settings:
            switch self {
            case .studio: "Which light do you use? The suggestions follow it."
            case .action: "A short shutter speed freezes the motion, and focus has to follow it. Tell the camera what kind of subject to look for."
            case .macro: "The stack gives you depth, so the lens can stay at its sharpest aperture."
            case .hdr: "Only the shutter speed may change between the photos."
            case .night: "Dark places need everything the lens and the sensor can give."
            case .timeLapse: "Whatever the camera chooses by itself flickers in the movie. So lock everything."
            case .stopMotion: "Every frame has to look the same, for hours."
            case .film: "The film does not move, so take the best quality."
            case .liveMovie: "The recording has what the live view shows. A slower shutter speed makes motion smooth."
            default: "Common practice for this project. Click Set to use a value, or Keep to leave yours."
            }
        case .plan:
            switch self {
            case .macro: "Say who moves the focus: the app from one marked end to the other, or the camera by itself."
            case .hdr: "Zebra marks what is too bright. The darkest photo has to be without it, the brightest has to show the shadows."
            case .night: "Stars, trails or water: each needs another exposure."
            case .timeLapse: "Say how long it lasts and how long the movie should be. The app works out the rest."
            case .film: "Its name is usually printed along the edge."
            case .slowMotion: "The special recording modes of the R5 C. Say what you want, and the app works out the values for the menus of the camera."
            case .event: "The camera does not tell the app these values, so enter here what is set there. Live without grading: BT.709. HLG only for an HDR broadcast."
            default: "The camera does not tell the app these values, so enter here what is set there."
            }
        case .body: "Neither the app nor Canon's Browser Remote can change these. Tick off what is done."
        case .frame:
            switch self {
            case .studio: "Put a layout over the live view if there is one, or a guide for the format."
            case .stopMotion: "The last frame shines through the live view, so you see how far something has moved."
            case .scene, .interview: "Show the format of the finished picture. Then check the focus on the eyes, at 1:1."
            default: "Show the format of the finished picture, and what has to stay inside."
            }
        case .focus:
            switch self {
            case .night: "Autofocus finds nothing in the dark. Aim at a bright star or a far light, zoom in and make it as small as possible. The app then takes the photos without focusing again."
            case .timeLapse: "Click where it matters, and check it at 1:1. The first photo may still focus, the others keep it."
            case .stopMotion: "Click the figure, and check it at 1:1. After a click, all frames keep this focus."
            case .film: "Click a detailed part of the film. Then check the grain at 1:1, at the aperture you shoot with."
            case .slowMotion: "Slow motion shows every mistake, so check the focus at 1:1. Above 60 frames per second, the magnification of the camera itself does not work."
            default: "Click in the picture to focus there. Zoom in to 1:1 to check it. Peaking colors the edges that are sharp."
            }
        case .measure:
            switch self {
            case .film: "Expose once, and keep it for the whole roll."
            case .interview: "Click the cheek on the side of the main light, not a shiny spot. The light zebra shows everything as bright as this skin should be."
            case .slowMotion: "Slow motion needs more light than normal speed, fast motion less. At 100 frames per second it is two stops more than at 25."
            default: "The spot meter reads any place in percent and in stops from middle gray."
            }
        case .look: "A LUT shows log the way it will be graded. It never changes the recording."
        case .sound:
            switch self {
            case .liveMovie: "The live view has no sound. A microphone of this Mac can be recorded along with it."
            default: "Peaks may reach yellow now and then, but never red. The meters need a capture card with sound."
            }
        case .output: "A second window shows only the picture, with the LUT and without any aids. Put it on another screen or share it in your stream."
        case .shoot:
            switch self {
            case .studio: "Press the release, here or on the camera. Every photo appears on the Mac."
            case .action: "Hold the release, for at most 30 seconds. Let go to stop."
            case .macro: "Do not touch the table. The app moves the focus, takes the photos and merges them."
            case .hdr: "Hands off the tripod. The app takes the photos and merges them to one picture."
            case .night: "The app waits a moment after the click, so that nothing shakes."
            case .timeLapse: "Everything runs by itself. You can stop at any time, and the movie is made from what is there."
            case .stopMotion: "Move, step out of the picture, take the frame. Play shows how it looks."
            case .film: "One release for each frame. The picture is cropped and developed by itself."
            case .liveMovie: "The camera keeps working: you can take photos while the Mac records."
            case .event: "Start the clip early, and keep an eye on card and battery."
            case .scene: "Every clip becomes a take by itself, also if it is started on the camera."
            default: "Record a clip in the camera. The frame turns red while it runs."
            }
        case .choose:
            switch self {
            case .review: "Arrows step through, 1 to 5 give stars, X rejects. Filter by stars at the end."
            default: "Arrows step through, 1 to 5 give stars, X rejects."
            }
        case .result:
            switch self {
            case .timeLapse, .stopMotion: "Every photo is one frame. Photos you reject with X are left out."
            case .film: "Set one frame the way you like it, then give the others the same settings."
            default: "Click the wand above a series for HDR, full sharpness or a movie."
            }
        case .deliver: "Copy the originals or JPEGs of your choice to a folder for the client."
        case .wrap: "Export the camera report, and back up both cards before anybody formats them."
        }
    }
}

/// One thing to do in a workflow.
enum GuideStep: String, Codable, CaseIterable, Identifiable {
    case connect, picture, folder, plan, body, settings, frame, focus, measure, look, sound, output, shoot, choose, result, deliver, wrap
    var id: Self { self }

    enum State: Equatable {
        case open, done
        /// So many suggestions are waiting for a decision.
        case attention(Int)
    }
}

/// Switches below the picture.
enum Aid: String, CaseIterable, Identifiable {
    case zebra, skin, peaking, focus, falseColor, spot, lut, overlay, freeze, still, compare
    var id: Self { self }
}

/// What the round button does.
enum PrimaryAction: Equatable {
    case photo, burst, bracket, stack, longExposure, interval, clip, macRecording, none
}

/// Kept for each workflow, so that everybody finds the window as they left it.
struct WorkflowLayout: Codable, Equatable {
    var showsScopes: Bool
    var showsFilmstrip: Bool
    var zebra = false
    var zebraBand = false
    var peaking = false
    var falseColor = false
    var workspace = Workspace.viewer
    var showsTools = true
}

/// Choices that belong to a workflow and not to the camera.
struct WorkflowSettings: Codable, Equatable {
    enum Light: String, CaseIterable, Codable, Identifiable {
        case flash = "Flash", lamps = "Lamps", window = "Window"
        var id: Self { self }
    }

    enum Night: String, CaseIterable, Codable, Identifiable {
        case stars = "Stars", trails = "Star trails", light = "Water & light"
        var id: Self { self }
    }

    /// How bright skin should be, in stops from middle grey. There is no level that suits everybody.
    enum Skin: String, CaseIterable, Codable, Identifiable {
        case light = "Light", medium = "Medium", dark = "Dark"
        var id: Self { self }
        var stops: Double { switch self { case .light: 1.25; case .medium: 0.65; case .dark: -0.5 } }

        /// In percent of the signal.
        func level(in curve: SignalCurve) -> Double { (curve.level(ofLight: 0.18 * pow(2, stops)) * 100).rounded() }
    }

    var light = Light.flash
    var skin = Skin.light
    var night = Night.stars
    /// In millimeters, for the exposure of stars.
    var focalLength = 24.0
    /// For water and light: the exposure without the filter, in seconds.
    var bareSeconds = 1.0 / 30
    var filter = NDFilter.none
    /// How long the stars draw their trails.
    var trailMinutes = 60.0
    /// The camera focuses for the first photo and then keeps it.
    var keepsFocus = true
    var timeLapse = TimeLapsePlan()
    var macro = MacroPlan()
    var layouts: [String: WorkflowLayout] = [:]
    /// Every job has its own series, or a time-lapse would begin with the plan for the stars.
    var plans: [String: ShootingPlan] = [:]
    /// Values that somebody wants to keep although the app suggests others, by workflow and kind of setting.
    var kept: [String: String] = [:]
    /// Speed of Slow & Fast Motion in each job that films, 0 for normal speed.
    var captureRates: [String: Int] = [:]
    /// The other special recording modes of the camera, in the same way.
    var specials: [String: RecordingMode] = [:]
    /// What a capture card delivers, for the jobs that work on both sides: color space and gamma.
    var signals: [String: String] = [:]
    /// What the app has worked out last. If the plan still says the same, it may be worked out again.
    var plannedSeconds: Double?
    var plannedFrames: Int?

    init() {}

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ standard: Value) -> Value { (try? values.decodeIfPresent(Value.self, forKey: key)) ?? standard }
        (light, night, focalLength) = (read(.light, light), read(.night, night), read(.focalLength, focalLength))
        (timeLapse, macro, layouts) = (read(.timeLapse, timeLapse), read(.macro, macro), read(.layouts, layouts))
        (skin, bareSeconds, filter) = (read(.skin, skin), read(.bareSeconds, bareSeconds), read(.filter, filter))
        (trailMinutes, keepsFocus) = (read(.trailMinutes, trailMinutes), read(.keepsFocus, keepsFocus))
        (plans, kept) = (read(.plans, plans), read(.kept, kept))
        (captureRates, specials, signals) = (read(.captureRates, captureRates), read(.specials, specials), read(.signals, signals))
        // Version 0.8.0 only remembered the one of Slow Motion.
        if captureRates.isEmpty, let old = try? decoder.container(keyedBy: Old.self), let rate = try? old.decodeIfPresent(Int.self, forKey: .captureRate) { captureRates[Workflow.slowMotion.rawValue] = rate }
        plannedSeconds = try? values.decodeIfPresent(Double.self, forKey: .plannedSeconds)
        plannedFrames = try? values.decodeIfPresent(Int.self, forKey: .plannedFrames)
    }

    private enum Old: String, CodingKey { case captureRate }
}
