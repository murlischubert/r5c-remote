import CameraCore
import FilmScan
import Merging
import Monitoring
import SwiftUI

/// The steps of a workflow in the order of the work. The open one has everything it needs, so nobody has to look for a tool.
struct GuidePanel: View {
    @Bindable var model: AppModel

    var body: some View {
        if let workflow = model.workflow, !workflow.steps.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Image(systemName: workflow.symbol).font(.system(size: 15)).foregroundStyle(workflow.color)
                    Text(workflow.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Theme.text)
                    Spacer()
                    if let program = workflow.program { ProgramTag(text: program) }
                }
                Text(workflow.promise).font(Theme.label).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            Hairline()
            ForEach(Array(workflow.steps.enumerated()), id: \.element) { index, step in StepRow(model: model, workflow: workflow, step: step, number: index + 1) }
        } else {
            ToolSection(title: "No workflow") {
                Note("A workflow shows the steps of a job, one after another, with everything they need.")
                Button("Choose a Workflow…") { model.goHome() }.buttonStyle(FlatButtonStyle(prominent: true))
            }
        }
    }
}

extension Workflow {
    /// Blue and orange stand for the two sides of the camera, as everywhere in the app.
    var color: Color { mode?.color ?? Theme.text }
}

/// The program on the camera, like the letter on a mode dial.
struct ProgramTag: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.text).padding(.horizontal, 6).frame(height: 16)
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.dim.opacity(0.7), lineWidth: 1) }
            .help("The program that suits this job, as on the camera").accessibilityLabel("Program \(text)")
    }
}

private struct StepRow: View {
    let model: AppModel
    let workflow: Workflow
    let step: GuideStep
    let number: Int

    private var isOpen: Bool { model.openStep == step }
    private var next: GuideStep? { workflow.steps.firstIndex(of: step).flatMap { $0 + 1 < workflow.steps.count ? workflow.steps[$0 + 1] : nil } }

    var body: some View {
        let state = model.state(of: step)
        VStack(spacing: 0) {
            Button { model.openStep = isOpen ? nil : step } label: {
                HStack(spacing: 9) {
                    marker(state)
                    Text(workflow.title(of: step)).font(.system(size: 12, weight: isOpen ? .semibold : .regular)).foregroundStyle(state == .done && !isOpen ? Theme.dim : Theme.text)
                    Spacer()
                    if case .attention(let count) = state {
                        // Words, because a number in a circle looks like the number of a step.
                        Text("\(count) open").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.accent).help("\(count) suggestion\(count == 1 ? "" : "s") for the camera").accessibilityLabel("\(count) suggestions")
                    }
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.dim).rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .padding(.horizontal, 12).frame(height: 34).background(isOpen ? Theme.raised.opacity(0.55) : .clear).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityAddTraits(isOpen ? .isSelected : [])
            if isOpen {
                VStack(alignment: .leading, spacing: 10) {
                    Text(workflow.text(of: step)).font(.system(size: 11.5)).foregroundStyle(Theme.text.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                    StepContent(model: model, workflow: workflow, step: step)
                    if let next {
                        Button { model.finish(step) } label: {
                            HStack(spacing: 5) {
                                Text("Next: \(workflow.title(of: next))").lineLimit(1)
                                Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold))
                            }
                        }
                        // The one thing to do next stands out, unless the step has a more important button of its own.
                        .buttonStyle(FlatButtonStyle(prominent: state == .done || !hasOwnButton)).padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 12)
                .overlay(alignment: .leading) { Rectangle().fill(workflow.color).frame(width: 2) }
            }
            Hairline()
        }
    }

    private var hasOwnButton: Bool {
        switch step {
        case .connect, .shoot, .settings: true
        default: false
        }
    }

    @ViewBuilder private func marker(_ state: GuideStep.State) -> some View {
        ZStack {
            if state == .done {
                Circle().fill(Theme.good)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.black)
            } else {
                Circle().fill(isOpen ? workflow.color : Theme.raised)
                Text("\(number)").font(.system(size: 10.5, weight: .bold)).foregroundStyle(isOpen ? .black : Theme.text)
            }
        }
        .frame(width: 19, height: 19).accessibilityLabel(state == .done ? "Done" : "Step \(number)")
    }
}

// MARK: - Steps

private struct StepContent: View {
    @Bindable var model: AppModel
    let workflow: Workflow
    let step: GuideStep

    var body: some View {
        switch step {
        case .connect: ConnectStep(model: model, workflow: workflow)
        case .picture: PictureStep(model: model)
        case .folder: FolderStep(model: model)
        case .plan: plan
        case .body:
            BodyChecklist(steps: model.bodySteps, project: $model.project)
            ModeOnCamera(model: model)
        case .settings: SettingsStep(model: model, workflow: workflow)
        case .frame: frame
        case .focus:
            if workflow == .film { SwitchRow("Show the original", info: "Shows the live view as the camera sees it, because grain is easier to judge on the negative itself.", isOn: Binding(get: { model.film.showsOriginal }, set: { model.film.showsOriginal = $0 })) }
            FocusStep(model: model)
        case .measure: MeasureStep(model: model, workflow: workflow)
        case .look: LookStep(model: model)
        case .sound: SoundStep(model: model)
        case .output: OutputStep(model: model)
        case .shoot: ShootStep(model: model, workflow: workflow)
        case .choose: ChooseStep(model: model, session: model.session)
        case .result: result
        case .deliver: DeliverStep(model: model)
        case .wrap:
            TakeReport(model: model, takes: model.takes)
            CardTime(model: model)
        }
    }

    @ViewBuilder private var plan: some View {
        switch workflow {
        case .macro: MacroStep(model: model)
        case .hdr:
            BracketControls(model: model)
            if model.exposureHint != nil { ExposureHintRow(model: model) }
        case .night: NightStep(model: model)
        case .timeLapse: TimeLapseStep(model: model)
        case .film: FilmChoice(model: model)
        case .slowMotion: SlowMotionStep(model: model)
        default:
            ProjectControls(model: model)
            RecordingModeRow(model: model, choices: [.normal, .preRecording, .continuous])
        }
    }

    @ViewBuilder private var frame: some View {
        if workflow == .studio || workflow == .stopMotion { OverlayControls(model: model) }
        if workflow != .stopMotion {
            FrameGuideGrid(viewer: $model.viewer, mode: workflow.mode)
            SwitchRow("Rule of thirds", info: "Divides the frame into thirds as a help for composition.", isOn: $model.viewer.thirds)
            if workflow == .scene || workflow == .interview { FocusStep(model: model) }
            if workflow == .monitor { SwitchRow("Safe areas (93% / 90%)", info: "Lines at 93% and 90% of the frame. Keep titles and important action inside them.", isOn: $model.viewer.safeAreas) }
        }
    }

    @ViewBuilder private var result: some View {
        switch workflow {
        case .timeLapse, .stopMotion: MovieStep(model: model)
        case .film: FilmResult(model: model)
        default: MergeStep(model: model)
        }
    }
}

/// On its own, because its switches change the options that many views depend on.
private struct MeasureStep: View {
    @Bindable var model: AppModel
    let workflow: Workflow

    var body: some View {
        if workflow == .film {
            FilmBaseReading(model: model)
        } else {
            SpotControls(model: model)
            if workflow == .interview {
                Row(label: "Skin", info: "Skin has no level that suits everybody. Light skin sits 1 to 1½ stops above middle gray, medium skin ⅓ to 1 stop above it, and dark skin at middle gray or up to a stop below. The zebra follows this choice and the gamma.") {
                    Picker("Skin", selection: Binding(get: { model.workflowSettings.skin }, set: { model.workflowSettings.skin = $0; model.options.zebraBandLevel = model.skinLevel })) { ForEach(WorkflowSettings.Skin.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                }
                SwitchRow("Skin zebra", info: "Light stripes over everything within 5% of this level.", isOn: $model.options.zebraBand)
                SliderRow(label: "Level", value: $model.options.zebraBandLevel, range: 20...95, standard: model.skinLevel, info: "In percent of the signal. Double-click the label for the level that fits your gamma.") { "\(Int($0))%" }
            }
            SwitchRow("False color", info: "Replaces the picture with colors for brightness levels, so exposure can be judged by numbers.", isOn: $model.options.falseColor)
            if model.options.falseColor {
                if model.shownOptions.curve.isKnown { SwitchRow("In stops", info: "One color for each stop from middle gray, instead of a few important levels.", isOn: $model.options.falseColorInStops) }
                FalseColorLegend(options: model.shownOptions)
            }
            SwitchRow("Highlight zebra", info: "Dark stripes over everything above \(Int(model.options.zebraThreshold))% of the signal.", isOn: $model.options.zebra)
        }
    }
}

// MARK: - Connecting

private struct ConnectStep: View {
    let model: AppModel
    let workflow: Workflow

    private var side: CameraMode { workflow.mode ?? .photo }
    private var isWrongSide: Bool { model.mode != nil && workflow.mode != nil && model.mode != workflow.mode }

    var body: some View {
        if model.info != nil, !isWrongSide {
            HStack(spacing: 7) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.good)
                Text(model.info?.model ?? "").font(Theme.label).foregroundStyle(Theme.text).lineLimit(1)
                Spacer()
                Button("Disconnect") { model.select(connection: .none) }.buttonStyle(.plain).font(Theme.label).foregroundStyle(Theme.dim)
            }
            if let brand = model.experimentalBrand {
                TipNote("\(brand.rawValue) is experimental: settings, release, copying photos\(model.has(.liveView) ? " and live view" : ""), and the series that need no more than that. Bursts, BULB, focus series and focusing by a click need a Canon EOS. Numbers in the suggestions, for example for flash and stars, are those of the R5 C.")
                Link("Tell us what works", destination: URL(string: "https://github.com/murlischubert/r5c-remote/issues/new?template=new-camera.yml")!).font(Theme.label)
            }
            if side == .video { PictureRow(model: model) } else if model.has(.liveView), model.video == .none {
                Button("Show the Live View") { model.select(video: .backend) }.buttonStyle(FlatButtonStyle(prominent: true))
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                PowerSwitch(target: side).frame(width: 128, height: 88).background(Theme.window, in: .rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(workflow.needs, id: \.self) { item in
                        HStack(spacing: 6) {
                            Circle().fill(workflow.color).frame(width: 4, height: 4)
                            Text(item).font(Theme.label).foregroundStyle(Theme.text)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if isWrongSide { WarningNote("The camera is connected with its switch on \(model.mode?.title ?? ""). This job needs \(side.title).") }
            HStack(spacing: 6) {
                Button(side == .photo ? "Connect over USB…" : "Connect over Network…") {
                    if isWrongSide, !model.isSimulated { model.modeGuide = side } else { model.select(connection: side == .photo ? .usbPhoto : .networkVideo) }
                }
                .buttonStyle(FlatButtonStyle(prominent: true)).disabled(model.connection.isHardware && model.info == nil)
                Button("Simulator") { model.select(connection: side == .photo ? .simulatedPhoto : .simulatedVideo) }.buttonStyle(FlatButtonStyle())
                    .help("Try everything without a camera")
            }
            if side == .video {
                PictureRow(model: model)
                Note("Without the WFT-R10, the app still shows and measures the picture of a capture card. Record on the camera itself then.")
            }
            Button("How to turn the switch") { model.modeGuide = side }.buttonStyle(.plain).font(Theme.label).foregroundStyle(side.color)
        }
    }
}

/// Where the picture in the viewer comes from.
private struct PictureRow: View {
    let model: AppModel

    var body: some View {
        Row(label: "Picture", info: "An HDMI capture card, or the live view of a connected camera. A capture card has the better picture, and the sound.") {
            Menu {
                Button("No picture") { model.select(video: .none) }
                if model.has(.liveView) { Button("Camera live view") { model.select(video: .backend) } }
                ForEach(model.devices) { device in Button(device.name) { model.select(video: .device(device)) } }
            } label: { Text(model.videoName).font(Theme.value).lineLimit(1) }
                .menuStyle(.button).controlSize(.small).fixedSize()
        }
    }
}

private struct PictureStep: View {
    @Bindable var model: AppModel

    var body: some View {
        PictureRow(model: model)
        if model.devices.isEmpty { Note("No capture card found. Plug it in, and it appears here. The simulator works too: choose it at the top left.") }
        SignalControls(model: model)
    }
}

private struct FolderStep: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "folder").foregroundStyle(Theme.dim)
            Text(model.session.placeTitle).font(Theme.label).foregroundStyle(Theme.text).lineLimit(1)
            Spacer()
            Text("\(model.session.groups.reduce(0) { $0 + $1.shots.count }) photos").font(Theme.value).foregroundStyle(Theme.dim)
        }
        HStack(spacing: 6) {
            Button("Open Folder…") { model.chooseFolder() }.buttonStyle(FlatButtonStyle(prominent: model.session.groups.isEmpty))
            Button("Find Series") { model.findSeries() }.buttonStyle(FlatButtonStyle()).disabled(model.session.groups.isEmpty).help("Looks for brackets, bursts and time-lapses by the time the photos were taken")
        }
    }
}

// MARK: - Planning

private struct TimeLapseStep: View {
    @Bindable var model: AppModel
    private static let english = Locale(identifier: "en_US")

    var body: some View {
        let lapse = model.workflowSettings.timeLapse
        Group {
            NumberField(label: "The event takes (min)", value: $model.workflowSettings.timeLapse.eventMinutes, info: "How long you want to photograph, in minutes: a sunset takes about 45, a building site a day has 480.")
            NumberField(label: "The movie takes (s)", value: $model.workflowSettings.timeLapse.movieSeconds, info: "Length of the finished movie in seconds. 5 to 10 seconds are a usual shot.")
            Row(label: "Motion", info: "Crisp: short exposures, everything is sharp, and people hop from place to place. Smooth: exposures of about half the interval blur everything that moves. By day, that needs a dark filter (ND).") {
                Picker("Motion", selection: $model.workflowSettings.timeLapse.isSmooth) { Text("Crisp").tag(false); Text("Smooth").tag(true) }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Light", info: "Steady: one exposure for the whole series. Changing, for sunset and sunrise: the app measures the photos and follows the light in steps of ⅓ EV, first with the shutter speed, then with the ISO up to 3200. The night still becomes a little darker than the day.") {
                Picker("Light", selection: $model.workflowSettings.timeLapse.followsLight) { Text("Steady").tag(false); Text("Changing").tag(true) }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Movie", info: "Frames per second of the movie. Every frame is one photo.") {
                Picker("Frames per second", selection: $model.workflowSettings.timeLapse.framesPerSecond) { ForEach([24, 25, 30, 50, 60], id: \.self) { Text("\($0) fps").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
            }
        }
        // The other choices say nothing about the number of photos, so numbers that somebody has typed stay.
        .onChange(of: [lapse.eventMinutes, lapse.movieSeconds, Double(lapse.framesPerSecond)]) { model.planTimeLapse() }
        VStack(spacing: 6) {
            fact("Photos", "\(model.plan.seriesFrames)")
            fact("One every", AppModel.length(model.plan.intervalSeconds))
            fact("Speed-up", "\(Int(min(1e9, lapse.speedUp.rounded())))×")
            fact(lapse.isSmooth ? "Exposure" : "Longest exposure", AppModel.length(lapse.isSmooth ? min(lapse.longestExposure, lapse.naturalExposure) : lapse.longestExposure))
        }
        .padding(9).background(Theme.window, in: .rect(cornerRadius: 5))
        if !lapse.isPossible(exposure: 0.01) { WarningNote("The camera cannot take photos this quickly. Make the movie shorter, or photograph for longer.") }
        if lapse.followsLight {
            if !model.session.copiesPhotos { WarningNote("To follow the light, the app has to see the photos. Switch on copying to this Mac in the Session tool.") } else { TipNote("Begin with an exposure that suits the light of now, in M with a fixed ISO. The app does the rest, and the movie evens out the small steps.") }
        }
        ForEach(model.has(.stillCapture) ? model.seriesWarnings : [], id: \.self) { WarningNote($0) }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack { Text(title).font(Theme.label).foregroundStyle(Theme.dim); Spacer(); Text(value).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text) }
    }
}

private struct NightStep: View {
    @Bindable var model: AppModel
    private static let english = Locale(identifier: "en_US")

    var body: some View {
        Picker("Subject", selection: $model.workflowSettings.night) { ForEach(WorkflowSettings.Night.allCases) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .onChange(of: model.workflowSettings.night) { model.planNight(isNew: true) }
        switch model.workflowSettings.night {
        case .stars:
            NumberField(label: "Focal length (mm)", value: $model.workflowSettings.focalLength, info: "Of the lens as it is set now, in millimeters. The longer it is, the sooner stars turn into short lines.")
                .onChange(of: model.workflowSettings.focalLength) { model.planNight() }
            if let seconds = model.starSeconds {
                TipNote("Stars stay points for up to \(AppModel.length(seconds)) at f/\(model.starAperture.formatted(.number.locale(Self.english))), by the NPF rule for the pixels of the R5 C.")
            }
            if model.plan.exposureSeconds != model.workflowSettings.plannedSeconds { Button("Use the Longest Exposure") { model.planNight() }.buttonStyle(FlatButtonStyle()) }
            ExposureTimeControls(model: model)
            NumberField(label: "Photos", value: $model.plan.seriesFrames, info: "Several photos of the same sky can be combined in an astro program against the noise. The app keeps them together as a series.")
        case .trails:
            ExposureTimeControls(model: model)
            NumberField(label: "How long (min)", value: $model.workflowSettings.trailMinutes, info: "In minutes. The sky turns by 15 degrees per hour, so an hour or more gives long trails.")
                .onChange(of: model.workflowSettings.trailMinutes) { model.planTrails() }
                .onChange(of: model.plan.exposureSeconds) { model.planTrails() }
            Row(label: "Trails") { Text("\(Int(min(360, model.seriesSeconds / 240).rounded()))° from \(model.plan.seriesFrames) photos").font(Theme.value).foregroundStyle(Theme.text) }
            SwitchRow("Draw the trails", info: "Keeps the brightest value of every pixel from all photos, and saves one picture on this Mac.", isOn: $model.plan.drawsTrails)
            SeriesLength(model: model)
            TipNote("Turn off Long exp. noise reduction in the menu of the camera. Otherwise it is busy for as long again after each photo, and the trails get gaps.")
        case .light:
            Row(label: "Without a filter", info: "The exposure that the camera measures without the dark filter, in seconds. Take it in Av, before the filter is on the lens.") {
                Picker("Exposure without a filter", selection: $model.workflowSettings.bareSeconds) { ForEach(Self.bareSpeeds, id: \.self) { Text(AppModel.length($0)).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
            }
            Row(label: "Dark filter (ND)", info: "How much less light comes through: ND8 takes 3 stops, ND64 6 and ND1000 10. By night, none is needed.") {
                Picker("Filter", selection: $model.workflowSettings.filter) { ForEach(NDFilter.allCases) { Text($0.name).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
            }
            .onChange(of: [model.workflowSettings.bareSeconds, Double(model.workflowSettings.filter.rawValue)]) { model.planNight() }
            ExposureTimeControls(model: model)
            TipNote("Waves turn silky after about 1 s and to mist after 30 s. Car lights need 10 s or more.")
        }
        DelayControl(model: model)
    }

    private static let bareSpeeds: [Double] = [30, 15, 8, 4, 2, 1, 0.5, 1.0 / 4, 1.0 / 8, 1.0 / 15, 1.0 / 30, 1.0 / 60, 1.0 / 125, 1.0 / 250, 1.0 / 500]
}

private struct MacroStep: View {
    @Bindable var model: AppModel
    @State private var showsMore = false
    private static let english = Locale(identifier: "en_US")
    private static let sizes: [(name: String, value: Double)] = [("1:10", 0.1), ("1:5", 0.2), ("1:4", 0.25), ("1:3", 1.0 / 3), ("1:2", 0.5), ("1:1.4", 0.71), ("1:1", 1), ("1.4:1", 1.4), ("2:1", 2), ("5:1", 5)]

    var body: some View {
        StackChoice(model: model)
        if model.stacksInCamera { ClickFocusRows(model: model) } else { FocusRangeControls(model: model) }
        let macro = model.workflowSettings.macro, aperture = model.setting(.aperture).flatMap { Double($0.value) } ?? 5.6
        // On a row that is always there, so that no change is missed while a number is typed.
        Row(label: "Scale", info: "Size on the sensor to real size, as written on macro lenses. At 1:1, something 36 mm wide fills the picture; at 1:2 it is 72 mm.") {
            Picker("Scale", selection: $model.workflowSettings.macro.magnification) { ForEach(Self.sizes, id: \.value) { Text($0.name).tag($0.value) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        .onChange(of: model.workflowSettings.macro) { model.followPlan() }
        NumberField(label: "Depth of the subject (mm)", value: $model.workflowSettings.macro.depth, info: "From the nearest to the farthest point that has to be sharp, in millimeters.")
        if model.stacksInCamera {
            CameraStackControls(model: model)
        } else if let sharp = macro.depthOfField(aperture: aperture), let photos = model.stackPhotos {
            let one = sharp.formatted(.number.precision(.significantDigits(2)).locale(Self.english))
            VStack(alignment: .leading, spacing: 6) {
                Text("\(photos.possible) photos").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
                Note("At f/\(aperture.formatted(.number.locale(Self.english))), one photo is sharp over \(one) mm. Neighbors overlap by a third.")
                if photos.possible < photos.needed {
                    WarningNote("For \(macro.depth.formatted(.number.locale(Self.english))) mm, \(photos.needed) photos would be right, but the marked range has only \(photos.possible - 1) steps. Choose a finer step size and mark the ends again, or check that both marks are where they should be.")
                }
                if model.plan.focusFrames != photos.possible { Button("Use \(photos.possible) Photos Instead of \(model.plan.focusFrames)") { model.workflowSettings.plannedFrames = photos.possible; model.plan.focusFrames = photos.possible }.buttonStyle(FlatButtonStyle()) }
            }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading).background(Theme.window, in: .rect(cornerRadius: 5))
        }
        if !model.stacksInCamera { Button { showsMore.toggle() } label: { Label(showsMore ? "Fewer options" : "More options", systemImage: showsMore ? "chevron.up" : "chevron.down").font(Theme.label).foregroundStyle(Theme.dim).contentShape(.rect) }.buttonStyle(.plain)
            if showsMore { FocusStackControls(model: model) } else { AdviceNotes(model: model, advice: model.advice(.focusBracket)) }
        }
    }
}

private struct SlowMotionStep: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 2) {
            ForEach(ShootProject.Pace.allCases) { pace in
                let isChosen = model.project.pace == pace
                Button { model.project.choose(pace) } label: {
                    HStack(spacing: 9) {
                        Image(systemName: pace.symbol).font(.system(size: 12)).frame(width: 18).foregroundStyle(isChosen ? Theme.accent : Theme.dim)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pace.rawValue).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(isChosen ? Theme.text : Theme.dim)
                            Text(pace.promise).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5).background(isChosen ? Theme.raised : .clear, in: .rect(cornerRadius: 5)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
        .disabled(model.isRecording)
        Row(label: "Plays at", info: "The frame rate of the project, in frames per second.") {
            Picker("Frame rate", selection: $model.project.frameRate) { ForEach(ShootProject.frameRates, id: \.self) { Text("\($0)P").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        Row(label: "Format", info: "Main Rec Format in the menu Recording/Media Setup.") {
            Picker("Format", selection: $model.project.format) { ForEach(ShootProject.formats, id: \.self) { Text($0).tag($0) } }.labelsHidden().controlSize(.small).frame(maxWidth: 170, alignment: .trailing)
        }
        if let problem = model.project.modeProblem { WarningNote(problem) }
        if let pace = model.project.pace { PaceControls(model: model, pace: pace) }
        PictureChoice(model: model)
        Row(label: "Light", info: "Lamps on the mains flicker, and slow motion shows every flash. The suggested shutter angle takes care of it.") {
            Picker("Light", selection: $model.project.light) { ForEach(ShootProject.Light.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        BaseISOChoice(model: model)
        KelvinChoice(model: model)
        if model.project.flickersAtAnyAngle { WarningNote("At this speed, no shutter angle hides lamps on \(model.project.light.rawValue). Record at 100 frames per second or slower, or use daylight or flicker-free lamps.") }
    }
}

/// How long the clip already is, because in these modes it grows faster or slower than the clock.
private struct ClipLength: View {
    let model: AppModel

    var body: some View {
        if let pace = model.project.clipPace, pace != 1 {
            if let start = model.recordingStart {
                Ticker(from: start, every: 1) { now in
                    HStack {
                        Text("Length of the clip").font(Theme.label).foregroundStyle(Theme.dim)
                        Spacer()
                        Text(AppModel.length(max(0, now.timeIntervalSince(start)) * pace)).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.record)
                    }
                }
            } else { Note("A minute of recording becomes \(AppModel.length(60 * pace)) of the clip.") }
        }
    }
}

// MARK: - Settings

private struct SettingsStep: View {
    @Bindable var model: AppModel
    let workflow: Workflow

    /// Always on the screen, because every exposure needs them. Everything a suggestion is about comes on top.
    private static let photoKeys: [SettingKey] = [.exposureMode, .shutterSpeed, .aperture, .iso, .exposureCompensation, .whiteBalance, SettingKey(rawValue: "imageformat")]
    private static let videoKeys: [SettingKey] = [.shutterSpeed, .aperture, .iso, .whiteBalance, .colorTemperature]

    private var rows: [CameraSetting] {
        let wanted = (workflow.mode == .video ? Self.videoKeys : Self.photoKeys), suggested = model.checks.map(\.key)
        // Suggestions for a value that fits already, such as the shutter mode, are left to the Camera tool.
        let extra = model.checks.filter { $0.state == .differs && !wanted.contains($0.key) }.map(\.key)
        return (extra + wanted).compactMap { key in model.settings.first { $0.key == key } }.filter { suggested.contains($0.key) || $0.reason == nil && !$0.isReadOnly }
    }

    var body: some View {
        if workflow == .studio {
            Picker("Light", selection: $model.workflowSettings.light) { ForEach(WorkflowSettings.Light.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
        }
        if model.info == nil || workflow.mode != nil && model.mode != workflow.mode {
            Note("Connect the camera first. The suggestions compare its settings with what works best.")
        } else {
            let checks = model.checks, open = checks.count { !$0.changes.isEmpty }
            VStack(spacing: 9) {
                ForEach(rows) { setting in SuggestedRow(model: model, setting: setting, check: checks.first { $0.key == setting.key }) }
            }
            .disabled(!model.isIdle)
            if open > 0 {
                // One suggestion has a button of its own already.
                if open > 1 { Button("Apply All \(open)") { model.applyChecks() }.buttonStyle(FlatButtonStyle(prominent: true)).disabled(!model.isIdle || model.isRecording) }
            }
            if model.isRecording { Note("Change settings between takes. The camera's manual advises against new ISO values during a clip.") } else { ExposureHintRow(model: model) }
            if workflow == .action { ClickFocusRows(model: model, shown: Set(rows.map(\.key))) }
            if workflow == .studio, model.workflowSettings.light == .flash { TipNote("Is the live view too dark? Set Expo. simulation to Disable in the shooting menu of the camera. And use the mechanical shutter or the electronic first curtain: with the electronic shutter, flash does not fire.") }
            // A camera that reports its shutter mode gets a suggestion instead.
            if model.setting(ShutterType.key) == nil, workflow == .night || workflow == .macro { TipNote("Use the mechanical shutter or the electronic first curtain. The electronic shutter ends at 0.5 s and shows stripes under many lamps.") }
            if workflow == .studio, model.workflowSettings.light == .lamps { TipNote("LED lamps can leave stripes. Use 1/50 or 1/100 s where the mains has 50 Hz, and 1/60 or 1/120 s at 60 Hz.") }
            if workflow == .action { TipNote("cRAW files are smaller, so the camera can keep its speed for longer. High speed + also needs Wi-Fi switched off in the camera, and does not work with the WFT-R10 attached.") }
            if workflow == .stopMotion { TipNote("If the brightness still flickers, the iris is the reason: it closes a little differently each time. Use the largest opening, or a lens with a manual iris.") }
            PresetMenu(model: model)
        }
    }
}

/// A setting of the camera with its control. If something else would suit the job better, that is the line below.
private struct SuggestedRow: View {
    let model: AppModel
    let setting: CameraSetting
    let check: StudioCheck?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                marker
                SettingRow(setting: setting, refused: model.refused[setting.key] ?? [], step: { model.step($0, up: $1) }) { model.set($0, to: $1) }
            }
            if let check, check.state == .differs {
                HStack(spacing: 6) {
                    Text("Better: \(check.target)").font(Theme.label).foregroundStyle(Theme.accent).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Keep") { model.keep(check) }.buttonStyle(.plain).font(Theme.label).foregroundStyle(Theme.dim).help("Leave \(check.title) at \(check.current). The app asks again when it changes.")
                    Button("Set") { model.apply(check) }.buttonStyle(FlatButtonStyle()).disabled(check.changes.isEmpty || model.isRecording)
                        .help(check.changes.isEmpty ? "The camera does not offer this value with its current settings" : "Set \(check.title) to \(check.changes.first?.value ?? check.target)")
                }
                .padding(.leading, 19)
                // The reason teaches more than the value, so nobody has to look for it.
                Note(check.reason).padding(.leading, 19)
            }
        }
        .help(check.map { $0.state == .kept ? "Kept on purpose. Common practice: \($0.target). \($0.reason)" : $0.state == .fits ? $0.reason : "" } ?? "")
        .accessibilityElement(children: .contain).accessibilityHint(check.map { $0.state == .differs ? "Suggestion: \($0.target). \($0.reason)" : $0.state == .kept ? "Kept on purpose. Common practice: \($0.target)" : "Fits this job" } ?? "")
    }

    @ViewBuilder private var marker: some View {
        switch check?.state {
        case .fits: Image(systemName: "checkmark.circle.fill").font(.system(size: 10.5)).foregroundStyle(Theme.good).frame(width: 12)
        case .kept:
            Button { if let check { model.keep(check, false) } } label: { Image(systemName: "minus.circle").font(.system(size: 10.5)).foregroundStyle(Theme.dim).frame(width: 12) }
                .buttonStyle(.plain).help("Kept on purpose. Click to see the suggestion again.").accessibilityLabel("Show the suggestion for \(setting.label) again")
        case .differs, .unknown: Image(systemName: "arrow.turn.right.down").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.accent).frame(width: 12)
        case nil: Color.clear.frame(width: 12, height: 12)
        }
    }
}

/// Reads the brightness of the live view and says what would use the sensor better.
private struct ExposureHintRow: View {
    let model: AppModel

    var body: some View {
        if let hint = model.exposureHint {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "sun.max").font(.system(size: 11)).foregroundStyle(Theme.accent).frame(width: 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Exposure").font(Theme.label).foregroundStyle(Theme.text)
                    Note(hint.text + (hint.change.map { " Better: \(model.setting($0.key)?.format.text($0.value) ?? $0.value)." } ?? " Change the light, the aperture or the ISO."))
                }
                Spacer(minLength: 4)
                if let change = hint.change { Button("Set") { if let setting = model.setting(change.key) { model.set(setting, to: change.value) } }.buttonStyle(FlatButtonStyle()).disabled(!model.isIdle) }
            }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading).background(Theme.window, in: .rect(cornerRadius: 5))
            .help("From the histogram of the live view. As bright as possible without clipping keeps the most detail and the least noise. If the picture should be darker, leave it.")
        }
    }
}

/// Settings of the camera with a name, for coming back to the same light.
struct PresetMenu: View {
    @Bindable var model: AppModel
    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        Row(label: "Presets", info: "Keeps the settings of the camera under a name: program, ISO, shutter, aperture, white balance, format and more. One click brings them back.") {
            Menu {
                ForEach(model.fittingPresets) { preset in
                    Button { model.apply(preset) } label: {
                        Text(preset.name)
                        Text(preset.summary(model.settings))
                    }
                }
                if !model.fittingPresets.isEmpty { Divider() }
                Button("Save Current Settings…") { isNaming = true }
                if !model.fittingPresets.isEmpty { Menu("Remove") { ForEach(model.fittingPresets) { preset in Button(preset.name, role: .destructive) { model.presets.removeAll { $0.id == preset.id } } } } }
            } label: { Text(model.fittingPresets.isEmpty ? "None" : "\(model.fittingPresets.count) saved").font(Theme.value) }
                .menuStyle(.button).controlSize(.small).fixedSize().disabled(model.info == nil || !model.isIdle || model.isRecording)
        }
        .alert("Save these camera settings", isPresented: $isNaming) {
            TextField("Name, for example Studio left", text: $name)
            Button("Save") {
                model.savePreset(named: name)
                name = ""
            }
            Button("Cancel", role: .cancel) { name = "" }
        } message: { Text("A preset with the same name is replaced.") }
    }
}

// MARK: - Picture

private struct FocusStep: View {
    @Bindable var model: AppModel

    var body: some View {
        Row(label: "Zoom", info: "1:1 shows every pixel of the live view. Drag the picture to move it.") {
            Picker("Zoom", selection: $model.viewer.zoom) { ForEach(ViewerZoom.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
        }
        SwitchRow("Focus peaking", info: "Colors the edges that are in focus.", isOn: $model.options.peaking)
        ClickFocusRows(model: model)
        if model.has(.focusDrive) {
            Row(label: "Move focus", info: "Nearer to the left, farther to the right, in three sizes. The switch on the lens has to be on AF.") { FocusButtons(model: model) }
        }
    }
}

/// Focusing by a click, and what the camera looks for. Only for cameras that offer it.
struct ClickFocusRows: View {
    @Bindable var model: AppModel
    /// Settings that are on the screen already.
    var shown: Set<SettingKey> = []
    private static let keys = [SettingKey.focusMode, SettingKey(rawValue: "afmethod"), SettingKey(rawValue: "subjectdetection"), SettingKey(rawValue: "eyedetection")]

    var body: some View {
        if model.has(.touchFocus) {
            SwitchRow("Focus where I click", info: "A click in the live view moves the focus point of the camera there and focuses, like a finger on its screen. The switch on the lens has to be on AF. In Stop Motion and Scan Film, the next photos keep this focus.", isOn: $model.focusesByClick)
                .disabled(!model.isAvailable(.focus))
        }
        if model.has(.focusFrames) {
            SwitchRow("Show focus frames", info: "Shows where the camera focuses, in the colors of its own screen: white where it looks or what it has found, green when it is sharp, blue while it follows something. Photos and recordings do not contain them.", isOn: $model.showsFocusFrames)
        }
        ForEach(Self.keys.filter { !shown.contains($0) }, id: \.self) { key in
            if let setting = model.setting(key), !setting.isReadOnly { SettingRow(setting: setting, refused: model.refused[key] ?? [], step: { model.step($0, up: $1) }) { model.set($0, to: $1) }.disabled(!model.isIdle) }
        }
    }
}

/// Who moves the focus for a stack. Only for cameras that can do it themselves.
struct StackChoice: View {
    @Bindable var model: AppModel

    var body: some View {
        if model.canStackInCamera {
            Row(label: "Focus moved by", info: "The app: moves the focus over USB between two ends that you mark, with a pause for vibrations. The camera: takes the whole series after one release, much faster. It focuses first, at its focus point, and goes from there toward infinity. It cannot be stopped from the Mac, and flash does not fire.") {
                Picker("Focus moved by", selection: $model.plan.stacksInCamera) {
                    Text("App").tag(false)
                    Text("Camera").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
        }
    }
}

/// The focus bracketing of the camera itself.
struct CameraStackControls: View {
    @Bindable var model: AppModel

    var body: some View {
        NumberField(label: "Photos", value: $model.plan.focusFrames, info: "From 2 to 999. The camera ends earlier when it reaches the far end of the focus.")
        Row(label: "Increment", info: "How far the focus moves between two photos, from 1 (narrow) to 10 (wide), without a unit. The camera adjusts it to the aperture. Canon does not say how far that is, so make a short test first.") {
            Picker("Increment", selection: $model.plan.focusIncrement) { ForEach(1...10, id: \.self) { Text("\($0)").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        if let smoothing = model.setting(SettingKey(rawValue: "focusbracketingsmoothing")), !smoothing.isReadOnly {
            SettingRow(setting: smoothing, refused: [], step: { model.step($0, up: $1) }) { model.set($0, to: $1) }.disabled(!model.isIdle)
        }
        SwitchRow("Merge for full sharpness", info: "Merges the photos on the Mac to one picture that is sharp everywhere.", isOn: $model.plan.mergesFocus)
        MovieSwitch(isOn: $model.plan.focusMovie, kind: .focus)
        if let problem = model.cameraStackProblem { WarningNote(problem) }
        TipNote("Put the focus point on the nearest part, for example with a click in the picture. The camera focuses there and goes on toward infinity. Canon recommends f/5.6 to f/11 and a tripod.")
    }
}

struct OverlayControls: View {
    @Bindable var model: AppModel

    var body: some View {
        SwitchRow("Overlay", info: "Lays a picture over the live view, so that something can be put in exactly the same place: a layout, an older photo, or the last frame of an animation. Photos and recordings do not contain it.", isOn: $model.showsOverlay)
        Row(label: "Shows") {
            Menu(sourceName) {
                Button("Last photo") { model.overlaySource = .lastPhoto }
                Button("Picture from a File…") { model.chooseOverlay() }
            }
            .menuStyle(.button).controlSize(.small).fixedSize()
        }
        SliderRow(label: "Strength", value: $model.overlayStrength, range: 0...1, standard: 0.4, info: "In percent: 0% shows only the live view, 100% only the overlay.") { "\(Int(($0 * 100).rounded()))%" }.disabled(!model.showsOverlay)
        if model.showsOverlay, !model.hasOverlay { Note(model.overlaySource == .lastPhoto ? "Appears after the first photo." : "The picture could not be read.") }
        if model.showsOverlay, model.overlaySource == .lastPhoto, !model.session.copiesPhotos { WarningNote("Photos are not copied to this Mac, so there is nothing to show. Switch it on in the Session tool.") }
    }

    private var sourceName: String {
        switch model.overlaySource {
        case .lastPhoto: "Last photo"
        case .file(let url): url.lastPathComponent
        }
    }
}

struct SpotControls: View {
    @Bindable var model: AppModel

    var body: some View {
        SwitchRow("Spot meter", info: "Reads one place of the picture: percent of the signal, stops from middle gray, and for HDR the brightness in cd/m² (nits). Click in the picture to move it. For skin it also says how far the color is from the skin line of the vectorscope.",
                  isOn: Binding(get: { model.spot != nil }, set: { model.spot = $0 ? CGPoint(x: 0.5, y: 0.5) : nil }))
        if let reading = model.spotReading {
            VStack(alignment: .leading, spacing: 3) {
                Text(reading.text).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                Note(["R \(percent(reading.level.x)) · G \(percent(reading.level.y)) · B \(percent(reading.level.z))", reading.skin.map { "Color: \($0)" }].compactMap(\.self).joined(separator: "\n"))
            }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading).background(Theme.window, in: .rect(cornerRadius: 5))
        }
    }

    private func percent(_ level: Double) -> String { "\(Int((level * 100).rounded()))%" }
}

private struct LookStep: View {
    @Bindable var model: AppModel

    var body: some View {
        LUTList(model: model)
        Divider().overlay(Theme.line)
        ReferenceControls(model: model)
    }
}

private struct SoundStep: View {
    let model: AppModel

    var body: some View {
        Row(label: "Sound", info: "An input of this Mac. Capture cards usually appear here under the same name as their picture.") { SoundMenu(model: model) }
        if let levels = model.audioLevels {
            LevelBars(levels: levels)
        } else {
            Note(model.audio == nil ? "No sound input chosen. The camera records its own sound in any case." : "Waiting for sound. It starts with the picture.")
        }
    }
}

/// Peak meters lying on their side, for the guide.
private struct LevelBars: View {
    let levels: AudioLevels

    var body: some View {
        VStack(spacing: 3) { bar(levels.left); bar(levels.right) }
            .accessibilityElement().accessibilityLabel("Sound level").accessibilityValue("\(Int(max(levels.left, levels.right))) decibels")
        Note("Left and right in dB below full scale. Speech usually peaks between −20 and −10.")
    }

    private func bar(_ level: Float) -> some View {
        GeometryReader { area in
            let share = Double(1 - level / AudioLevels.floor)
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.window)
                LinearGradient(stops: [.init(color: Theme.good, location: 0), .init(color: Theme.good, location: 0.66), .init(color: Theme.accent, location: 0.67), .init(color: Theme.accent, location: 0.9), .init(color: Theme.record, location: 0.91)], startPoint: .leading, endPoint: .trailing)
                    .mask(alignment: .leading) { Rectangle().frame(width: area.size.width * min(1, max(0, share))) }
            }
        }
        .frame(height: 8).clipShape(.rect(cornerRadius: 2))
    }
}

struct SoundMenu: View {
    let model: AppModel

    var body: some View {
        Picker("Sound", selection: Binding(get: { model.audio }, set: { model.select(audio: $0) })) {
            Text("Off").tag(CaptureDeviceSource.Device?.none)
            ForEach(model.audioDevices) { Text($0.name).tag(CaptureDeviceSource.Device?.some($0)) }
        }
        .labelsHidden().controlSize(.small).frame(maxWidth: 170, alignment: .trailing)
    }
}

private struct OutputStep: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.showsCleanOutput ? "The Window Is Open" : "Open Clean Output") { openWindow(id: "output") }.buttonStyle(FlatButtonStyle(prominent: !model.showsCleanOutput)).disabled(model.showsCleanOutput)
        Note("Drag it to the other screen and make it full screen with ⌃⌘F. In a streaming program, choose the window “Clean Output” as the source.")
        if model.video == .none { WarningNote("There is no picture yet. A capture card gives the best one.") }
    }
}

// MARK: - Working

private struct ShootStep: View {
    @Bindable var model: AppModel
    let workflow: Workflow

    private var actionTitle: String {
        switch model.primary {
        case .bracket: "Start the Bracket"
        case .stack: "Start the Stack"
        case .longExposure: "Start the Exposure"
        case .interval: "Start the Series"
        case .photo: workflow == .stopMotion ? "Take Frame \(model.animationFrames + 1)" : workflow == .film ? "Scan This Frame" : "Take a Photo"
        case .burst: "Hold to Shoot"
        case .clip: model.isRecording ? "Stop the Clip" : "Record a Clip"
        case .macRecording: model.isRecordingOnMac ? "Stop Recording" : "Record on This Mac"
        case .none: "Connect First"
        }
    }

    private var isPossible: Bool {
        switch model.primary {
        case .none: false
        case .clip: model.canToggleClip
        case .macRecording: model.isLive
        case .photo, .burst: model.isIdle
        default: model.isIdle && model.primaryProblem == nil
        }
    }

    var body: some View {
        if model.isSequenceRunning {
            SequenceProgressView(model: model)
        } else {
            if model.primary == .burst {
                HoldButton(isEnabled: model.isIdle || model.isBursting, delay: .zero, tap: {}, press: { model.beginBurst() }, release: { model.endBurst() }) { isPressed in
                    Text(model.isBursting ? "\(model.burstCount) photos" : "Hold to Shoot").font(.system(size: 12.5, weight: .semibold).monospacedDigit()).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).frame(height: 34).background(Theme.accent, in: .rect(cornerRadius: 4)).brightness(isPressed ? 0.12 : 0).contentShape(.rect)
                }
                .accessibilityLabel(model.isBursting ? "Stop continuous shooting" : "Start continuous shooting").accessibilityAddTraits(.isButton)
                .accessibilityAction { if model.isBursting { model.endBurst() } else { model.beginBurst() } }
            } else {
                Button { model.startPrimary() } label: { Text(actionTitle).font(.system(size: 12.5, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 5) }
                    .buttonStyle(FlatButtonStyle(prominent: true)).disabled(!isPossible)
            }
            if let caption = model.primaryCaption, !caption.detail.isEmpty, model.primary != .clip, model.primary != .macRecording { Note(caption.detail) }
            if let problem = model.primaryProblem { WarningNote(problem) }
            if model.primary == .interval { ForEach(model.seriesWarnings, id: \.self) { WarningNote($0) } }
            if model.primary == .stack, !model.stacksInCamera, model.focusMarks.range == nil, model.primaryProblem == nil { TipNote("No range is marked, so the stack begins where the focus is now.") }
        }
        switch workflow {
        case .action: BurstControls(model: model)
        case .stopMotion:
            AnimationControls(model: model)
            KeepFocusRow(model: model)
        case .timeLapse, .night: KeepFocusRow(model: model)
        case .studio, .film:
            if workflow == .film { KeepFocusRow(model: model) }
            SwitchRow("Show new photos in the viewer", info: "Opens every photo in the viewer as soon as it has arrived. Back to the live picture with ⌘L.", isOn: Binding(get: { model.session.showsNewPhotos }, set: { model.session.showsNewPhotos = $0 }))
        case .liveMovie: RecordingFormat(session: model.session)
        case .scene:
            ModeOnCamera(model: model)
            CardTime(model: model)
            SlateView(model: model, takes: model.takes)
        case .slowMotion:
            ModeOnCamera(model: model)
            if model.project.pace == .frame { PaceControls(model: model, pace: .frame) } else { ClipLength(model: model) }
            CardTime(model: model)
        case .interview, .event:
            ModeOnCamera(model: model)
            CardTime(model: model)
        default: EmptyView()
        }
    }
}

struct KeepFocusRow: View {
    @Bindable var model: AppModel

    var body: some View {
        if let brand = model.experimentalBrand, brand != .nikon {
            Note("The app cannot switch off the autofocus of a \(brand.rawValue). Set it to manual focus (MF), so that photos that belong together keep their focus.")
        } else { choice }
    }

    @ViewBuilder private var choice: some View {
        SwitchRow("Keep the focus", info: "Photos that belong together are taken without autofocus: from the second one on, and for stars from the first. The focus buttons still work. Switch it off if the subject moves nearer or farther.", isOn: $model.workflowSettings.keepsFocus)
        if model.workflowSettings.keepsFocus, model.workflow == .film || model.workflow == .stopMotion, model.hasFocused || model.focusesNext || model.animationFrames > 0 {
            Button(model.focusesNext ? "The Next Photo Focuses" : "Focus Again with the Next Photo") { model.focusesNext.toggle() }.buttonStyle(FlatButtonStyle())
                .help("For another roll of film, or after the camera was moved. The photos after it keep the new focus.")
        }
    }
}

private struct AnimationControls: View {
    @Bindable var model: AppModel

    var body: some View {
        let isPlaying = if case .flipbook = model.viewing { true } else { false }
        HStack(spacing: 6) {
            Button { if isPlaying { model.showLive() } else if let series = model.animation { model.playFrames(of: series) } } label: { Label(isPlaying ? "Stop" : "Play", systemImage: isPlaying ? "stop.fill" : "play.fill") }
                .buttonStyle(FlatButtonStyle()).disabled(model.animationFrames < 2)
            Button("Reject Last Frame") { model.rejectLastFrame() }.buttonStyle(FlatButtonStyle()).disabled(model.animationFrames == 0).help("Marks the last frame as rejected, so the movie goes on without it. The photo stays.")
        }
        // Going back and forth between the two shows a movement better than any mixture.
        HoldButton(isEnabled: model.hasOverlay && model.overlaySource == .lastPhoto, delay: .zero, tap: {}, press: { model.peeksAtOverlay = true }, release: { model.peeksAtOverlay = false }) { isPressed in
            Text("Hold to See the Last Frame").font(Theme.label).foregroundStyle(Theme.text).frame(maxWidth: .infinity).frame(height: 24)
                .background(Theme.raised, in: .rect(cornerRadius: 4)).brightness(isPressed ? 0.15 : 0).contentShape(.rect)
        }
        .accessibilityLabel("Show the last frame").accessibilityAddTraits(.isButton).accessibilityAction { model.peeksAtOverlay.toggle() }
        SliderRow(label: "Overlay", value: $model.overlayStrength, range: 0...1, standard: 0.4, info: "How strongly the last frame shines through the live view, in percent.") { "\(Int(($0 * 100).rounded()))%" }
        Row(label: "Speed", info: "Frames per second of the movie. 12 is the classic speed of stop motion: a second of movie takes 12 photos.") {
            Picker("Frames per second", selection: $model.plan.movie.framesPerSecond) { ForEach([6, 8, 10, 12, 15, 24, 25], id: \.self) { Text("\($0) fps").tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        Row(label: "So far") { Text("\(model.animationFrames) frames · \(AppModel.duration(Double(model.animationFrames) / Double(max(1, model.plan.movie.framesPerSecond))))").font(Theme.value).foregroundStyle(Theme.text) }
        Button("Begin a New Movie") {
            model.animation = nil
            model.hasFocused = false
            model.refreshOverlay()
        }
        .buttonStyle(FlatButtonStyle()).disabled(model.animationFrames == 0)
        let others = model.session.groups.compactMap(\.series).filter { $0.kind == .animation && $0.id != model.animation }
        if model.animationFrames == 0, let last = others.last {
            Button("Continue the Last One") {
                model.animation = last.id
                model.refreshOverlay()
            }
            .buttonStyle(FlatButtonStyle())
        }
    }
}

struct RecordingFormat: View {
    @Bindable var session: SessionStore

    var body: some View {
        Row(label: "Format", info: "Format of recordings on this Mac. HEVC makes small files. ProRes 422 LT is easier to edit, but takes about ten times the space.") {
            Picker("Format", selection: $session.codec) { ForEach(MovieRecorder.Codec.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
    }
}

/// How long the cards and the battery last, and what the camera is set to.
private struct CardTime: View {
    let model: AppModel

    var body: some View {
        if let status = model.cameraStatus {
            VStack(spacing: 6) {
                ForEach(status.slots) { slot in
                    HStack {
                        Text("Card \(slot.name)\(slot.isSelected ? ", in use" : "")").font(Theme.label).foregroundStyle(Theme.dim)
                        Spacer()
                        Text(slot.state == .ready ? slot.minutes.map { AppModel.length(Double($0) * 60) } ?? "ready" : slot.state == .empty ? "no card" : slot.state == .protected ? "locked" : "?")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle((slot.minutes ?? 99) < 6 && slot.state == .ready ? Theme.accent : Theme.text)
                    }
                }
                if status.slots.count > 1, status.slots.contains(where: { $0.state == .ready }), let empty = status.slots.first(where: { $0.state == .empty }), let left = status.slots.compactMap(\.minutes).max(), model.workflow == .event || model.workflow == .interview {
                    WarningNote("No card in slot \(empty.name): the recording ends after \(AppModel.duration(Double(left) * 60)).")
                }
                if let battery = model.setting(.battery) {
                    HStack { Text("Battery").font(Theme.label).foregroundStyle(Theme.dim); Spacer(); Text(battery.value).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text) }
                }
            }
            .padding(9).background(Theme.window, in: .rect(cornerRadius: 5))
        }
    }
}

// MARK: - Afterwards

private struct ChooseStep: View {
    let model: AppModel
    @Bindable var session: SessionStore

    var body: some View {
        let shots = session.groups.flatMap(\.shots), stars = shots.count { $0.rating > 0 }, rejected = shots.count { $0.rating < 0 }
        HStack(spacing: 14) {
            count("\(shots.count)", "photos")
            count("\(stars)", "with stars")
            count("\(rejected)", "rejected")
        }
        Row(label: "Show", info: "Shows only the photos that match. The others stay where they are.") {
            Picker("Show", selection: $session.filter) { ForEach(ShotFilter.allCases, id: \.self) { Text($0.label).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
        }
        HStack(spacing: 6) {
            Button(model.workspace == .grid ? "Viewer" : "Grid") { model.workspace = model.workspace == .grid ? .viewer : .grid }.buttonStyle(FlatButtonStyle())
            Button("Delete Rejected…") { model.askToDelete(model.rejected) }.buttonStyle(FlatButtonStyle()).disabled(rejected == 0)
        }
    }

    private func count(_ value: String, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 16, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
            Text(name).font(Theme.note).foregroundStyle(Theme.dim)
        }
    }
}

private struct MovieStep: View {
    @Bindable var model: AppModel

    private var series: PhotoSeries? {
        let wanted: PhotoSeries.Kind = model.workflow == .stopMotion ? .animation : .interval
        if model.workflow == .stopMotion, let id = model.animation { return model.session.series[id] }
        return model.selectedSeries.flatMap { $0.kind == wanted ? $0 : nil } ?? model.session.groups.last { $0.series?.kind == wanted }?.series
    }

    var body: some View {
        MovieChoices(settings: $model.plan.movie)
        if model.workflow == .timeLapse { SwitchRow("By itself after the series", info: "Makes the movie as soon as the last photo is on this Mac.", isOn: $model.plan.intervalMovie) }
        let count = series.map { model.session.shots(of: $0.id).count { $0.rating >= 0 } } ?? 0
        HStack(spacing: 6) {
            Button("Make Movie") { if let series { model.merge(series.id, .movie(model.plan.movie, series.kind)) } }.buttonStyle(FlatButtonStyle(prominent: true)).disabled(count < 2)
            Button { if let series { model.playFrames(of: series.id) } } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(FlatButtonStyle()).disabled(count < 2).help("Shows the photos at this speed, before the movie is made")
        }
        Note(series == nil ? "Take the photos first, or mark an older series in the filmstrip." : "\(count) photos, a movie of \(AppModel.duration(Double(count) / Double(max(1, model.plan.movie.framesPerSecond)))). Saved next to the photos.")
    }
}

private struct MergeStep: View {
    let model: AppModel

    var body: some View {
        if let series = model.selectedSeries {
            Text(series.kind.rawValue).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text)
            ForEach(Array(model.recipes(for: series).enumerated()), id: \.element.label) { index, item in
                Button(item.label) { model.merge(series.id, item.recipe) }.buttonStyle(FlatButtonStyle(prominent: index == 0)).disabled(model.session.shots(of: series.id).count < 2)
            }
        } else { Note("Mark a photo of a series to see what can be made from it.") }
        MergedFormat(session: model.session)
    }
}

private struct DeliverStep: View {
    let model: AppModel

    var body: some View {
        let count = model.deliverable.count
        Button(count == 0 ? "Deliver…" : "Deliver \(count) Photo\(count == 1 ? "" : "s")…") { model.askForExport() }.buttonStyle(FlatButtonStyle(prominent: true)).disabled(count == 0)
        Note(model.chosen.count > 1 ? "The photos you have marked." : model.session.filter != .all ? "Everything that matches the filter: \(model.session.filter.label)." : model.deliversStars ? "The photos with stars. Mark photos or choose a filter for others." : "Everything on the screen that is not rejected. Give stars, mark photos or choose a filter for fewer.")
    }
}

private struct FilmResult: View {
    let model: AppModel

    var body: some View {
        Button("Open the Film Tool") { model.tool = .film }.buttonStyle(FlatButtonStyle(prominent: true))
        Note("Tone, color, crop and recipes for the photo in the viewer. Mark the others with ⇧ or ⌘ and click Apply to Marked.")
        let films = model.session.groups.flatMap(\.shots).filter { $0.lead.film != nil && $0.lead.url != nil }
        // Asked once: it goes through all photos itself.
        let chosen = model.chosen, marked = films.filter { chosen.contains($0.id) }, count = marked.count > 1 ? marked.count : films.count
        Button("Save \(count) Positive\(count == 1 ? "" : "s")") { model.saveFilm(Set((marked.count > 1 ? marked : films).map(\.id))) }.buttonStyle(FlatButtonStyle()).disabled(count == 0)
        Note("As \(model.film.settings.export.format.rawValue), next to the originals. The Film tool has more choices.")
    }
}
