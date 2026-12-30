import FilmScan
import Merging
import SwiftUI

/// Photographing film on a light table, and developing it.
struct FilmPanel: View {
    @Bindable var model: AppModel
    @State private var recipeName = ""

    private var film: FilmDesk { model.film }
    private var recipe: FilmRecipe { model.filmRecipe }
    private var isPhoto: Bool { model.filmShot != nil }
    /// The photo in the viewer is an ordinary one so far.
    private var plainShot: UUID? {
        guard !isPhoto, case .item(let id) = model.viewing, let item = model.session.items.first(where: { $0.id == id }), item.kind != .movie else { return nil }
        return item.shot
    }

    /// A place can be measured in a photo of film, or in the live view while film is being scanned.
    private var canPick: Bool { model.hasPicture && (isPhoto || film.settings.isOn && (model.viewing == .live || model.viewing == .frozen)) }

    private func value(_ path: WritableKeyPath<FilmRecipe, Double>) -> Binding<Double> {
        Binding(get: { model.filmRecipe[keyPath: path] }, set: { new in model.changeFilm { $0[keyPath: path] = new } })
    }

    private func choice<Value: Equatable>(_ path: WritableKeyPath<FilmRecipe, Value>) -> Binding<Value> {
        Binding(get: { model.filmRecipe[keyPath: path] }, set: { new in model.changeFilm { $0[keyPath: path] = new } })
    }

    private func slider(_ label: String, _ path: WritableKeyPath<FilmRecipe, Double>, in range: ClosedRange<Double> = -100...100, _ info: String) -> some View {
        SliderRow(label: label, value: value(path), range: range, standard: 0, info: info) { Self.signed($0, always: range.lowerBound < 0) }
    }

    private static let zones: [(name: String, path: WritableKeyPath<FilmRecipe, FilmRecipe.Tint>)] = [("Shadows", \.shadowColor), ("Middle", \.midColor), ("Highlights", \.highlightColor)]

    private static func signed(_ value: Double, always: Bool = true) -> String {
        let number = Int(value.rounded())
        return number > 0 && always ? "+\(number)" : number < 0 ? "−\(-number)" : "\(number)"
    }

    var body: some View {
        @Bindable var film = model.film
        ToolSection(title: "Film on the Light Table", info: "Photograph negatives and slides on a light table. The live view shows a negative as a positive, and every new photo is developed with the recipe below. The RAW file is never changed.") {
            SwitchRow("Scan film", info: "Shows the live view as a finished picture and gives every new photo the recipe. The photo itself, on the card and on this Mac, stays the original.", isOn: $film.settings.isOn)
            FilmChoice(model: model)
            SwitchRow("Show the original", info: "Shows the photo or the live view as the camera sees it, for example to check the focus on the grain.", isOn: $film.showsOriginal)
            if film.settings.isOn, !isPhoto {
                SwitchRow("Hold brightness and color", info: "The live view is measured about once per second. Hold keeps the last values while you move the film or turn the lights on.", isOn: $film.holdsLive)
                SwitchRow("Scopes show the positive", info: "Off: scopes, zebra and false color show the light on the sensor. That is right for setting the exposure. On: they show the finished picture.", isOn: $film.settings.measuresPositive)
            }
            Note(isPhoto ? "These settings belong to the photo in the viewer." : "These settings are for the live view and for new photos.")
            if let shot = plainShot {
                let shots = model.chosen.contains(shot) ? model.chosen : [shot]
                Button(shots.count > 1 ? "Develop \(shots.count) Photos as Film" : "Develop This Photo as Film") { model.setFilm(shots, isFilm: true) }.buttonStyle(FlatButtonStyle(prominent: true))
            }
        }
        ToolSection(title: "Film Base and Frame", info: recipe.kind.isNegative ? "The film base is the clear film between or beside the frames. It holds the orange mask and the color of your light, and both are removed with it. Measure it once per roll." : "On slides, the bare light table becomes white. The edge of the film is no use here, because unexposed slide film is black.") {
            HStack(spacing: 6) {
                Button(film.pick == .base ? "Click Clear Film…" : "Pick Film Base") { film.pick = film.pick == .base ? nil : .base }.buttonStyle(FlatButtonStyle(prominent: film.pick == .base)).disabled(!canPick)
                Button("Automatic") { automaticBase() }.buttonStyle(FlatButtonStyle())
            }
            FilmBaseReading(model: model)
            SwitchRow("Crop to the frame", info: "Finds the picture between the clear edges and the holder when a photo is opened for the first time. You can change the crop at any time.", isOn: $film.settings.cropsNewPhotos)
            HStack(spacing: 6) {
                Button(film.isFraming ? "Done" : "Adjust Crop") { endOrBeginFraming() }.buttonStyle(FlatButtonStyle(prominent: film.isFraming)).disabled(!isPhoto)
                Button("Whole Photo") { model.changeFilm { $0.frame = FilmFrame(angle: $0.frame.angle); $0.analysis = nil } }.buttonStyle(FlatButtonStyle()).disabled(!isPhoto)
            }
            SliderRow(label: "Straighten", value: value(\.frame.angle), range: -10...10, standard: 0, info: "Turns the photo in degrees, clockwise with positive values.") { $0 == 0 ? "0.0°" : String(format: "%+.1f°", $0) }.disabled(!isPhoto)
            SwitchRow("Photographed from the back", info: "The side with the emulsion is dull, and photographed from there the picture is mirrored. This turns it around again.", isOn: choice(\.isMirrored))
        }
        ToolSection(title: "Tone", info: "Works on the positive: more exposure makes the picture brighter, also for a negative.") {
            Picker("Contrast curve", selection: choice(\.profile)) { ForEach(ToneProfile.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().controlSize(.mini)
            SliderRow(label: "Exposure", value: value(\.exposure), range: -3...3, standard: 0, info: "In stops (EV) of light in the scene, as if the film had been exposed differently.") { $0 == 0 ? "0 EV" : String(format: "%+.2f EV", $0) }
            slider("Brightness", \.brightness, "Lifts or lowers the middle. Black and white stay where they are.")
            slider("Contrast", \.contrast, "Added to the contrast curve above.")
            slider("Lights", \.lights, "The brighter part of the picture.")
            slider("Darks", \.darks, "The darker part of the picture.")
            slider("Whites", \.whites, "Where white begins. More makes the brightest places clip earlier.")
            slider("Blacks", \.blacks, "Where black begins. Less makes the shadows deeper.")
            slider("Soft highlights", \.softHighlights, in: 0...100, "Lets bright places run out gently instead of clipping, from 0 to 100.")
            slider("Soft shadows", \.softShadows, in: 0...100, "Lets dark places run out gently, from 0 to 100. This also hides grain in thin shadows.")
        }
        if recipe.kind != .blackAndWhite {
            ToolSection(title: "Color", info: "The film's data sheet already makes a neutral gray neutral in daylight. These settings are for the light of the scene and your taste.") {
                Row(label: "Balance", info: "Film: only the data sheet, so a sunset stays warm. Auto: the average of the picture becomes gray. Mixed: halfway between them.") {
                    Picker("Balance", selection: choice(\.balance)) { ForEach(FilmBalance.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
                }
                Button(film.pick == .neutral ? "Click a Gray Place…" : "Pick Neutral Gray") { film.pick = film.pick == .neutral ? nil : .neutral }.buttonStyle(FlatButtonStyle(prominent: film.pick == .neutral)).disabled(!canPick)
                slider("Temperature", \.temperature, "Blue to the left, yellow to the right.")
                slider("Tint", \.tint, "Green to the left, magenta to the right.")
                slider("Saturation", \.saturation, "Minus 100 is without color.")
                slider("Color separation", \.separation, in: 0...100, "The color filters of the camera overlap, so dyes of the film mix a little. This pulls them apart before the tone curve, from 0 to 100. Useful with white light and pale colors.")
            }
        }
        ToolSection(title: recipe.kind == .blackAndWhite ? "Toning" : "Color by Brightness", info: "Tints only the shadows, the middle or the highlights. Yellow and magenta to the right, blue and green to the left.") {
            ForEach(Self.zones, id: \.name) { name, path in
                slider("\(name): blue – yellow", path.appending(path: \.warmth), "Only for this part of the brightness range, from -100 to 100.")
                slider("\(name): green – magenta", path.appending(path: \.magenta), "Only for this part of the brightness range, from -100 to 100.")
            }
        }
        ToolSection(title: "Roll and Recipes", info: "Mark several photos in the filmstrip with ⌘ or ⇧ to work on them together.") {
            HStack(spacing: 6) {
                Button("Apply to Marked") { model.applyFilmToMarked() }.buttonStyle(FlatButtonStyle()).disabled(!isPhoto || model.chosen.count < 2).help("Gives all marked photos these settings. Each one keeps its own film base, black, white and crop.")
                Button("Use for New") { model.useFilmForNewPhotos() }.buttonStyle(FlatButtonStyle()).disabled(!isPhoto).help("The live view and new photos get these settings.")
            }
            Button("Measure Marked as One Roll") { model.analyzeRoll() }.buttonStyle(FlatButtonStyle()).disabled(model.chosen.count < 2)
                .help("Black, white and color come from all marked frames together, so a dark scene stays dark next to a bright one.")
            SwitchRow("New photos share the roll", info: "New photos get black, white and color of the roll that was measured last, instead of their own.", isOn: $film.settings.sharesAnalysis)
            ForEach(film.settings.saved) { saved in
                Button { model.applyFilmRecipe(saved) } label: {
                    HStack { Image(systemName: "list.bullet.rectangle").font(.system(size: 10)); Text(saved.name).font(Theme.label).lineLimit(1); Spacer(); Text(saved.recipe.film.name).font(.system(size: 10)).foregroundStyle(Theme.dim) }.foregroundStyle(Theme.text).frame(height: 20).contentShape(.rect)
                }
                .buttonStyle(.plain).contextMenu { Button("Remove Recipe") { film.settings.saved.removeAll { $0.id == saved.id } } }
            }
            HStack(spacing: 6) {
                TextField("Name of the recipe", text: $recipeName).textFieldStyle(.plain).font(Theme.label).padding(.horizontal, 6).frame(height: 22).background(Theme.window, in: .rect(cornerRadius: 3)).onSubmit(saveRecipe)
                Button("Save", action: saveRecipe).buttonStyle(FlatButtonStyle()).disabled(recipeName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Button("Reset Adjustments") { model.changeFilm { old in
                var new = FilmRecipe(kind: old.kind, stock: old.stock)
                (new.base, new.analysis, new.frame, new.isMirrored) = (old.base, old.analysis, old.frame, old.isMirrored)
                old = new
            } }.buttonStyle(FlatButtonStyle())
        }
        ToolSection(title: "Save the Positive", info: "The finished picture is saved next to the photo, with “-Positive” in its name. The original is never changed.") {
            Picker("Format", selection: $film.settings.export.format) { ForEach(FilmExport.Format.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
            Row(label: "Color space", info: "sRGB for screens and the internet, Display P3 for Apple devices, Adobe RGB for print shops that ask for it.") {
                Picker("Color space", selection: $film.settings.export.space) { ForEach(FilmModel.Space.allCases) { Text($0.rawValue).tag($0) } }.labelsHidden().controlSize(.small).fixedSize()
            }
            SliderRow(label: "Sharpening", value: $film.settings.export.sharpening, range: 0...100, standard: 0, info: "Only for the saved picture, from 0 to 100. The viewer does not show it.") { "\(Int($0.rounded()))" }
            SwitchRow("LUT for other apps (.cube)", info: "The recipe as a 3D LUT, for programs that open the photo without a tone curve in sRGB. The crop is not part of it.", isOn: $film.settings.writesLUT)
            SwitchRow("Lightroom settings (.xmp)", info: "The recipe as one tone curve per color next to the RAW file, for Lightroom and Camera Raw. This is only close to the picture here, because those programs convert colors differently. A file of another program is never replaced.", isOn: $film.settings.writesCameraRaw)
            if film.settings.writesCameraRaw { Note("Lightroom comes close, but converts colors in its own way. The JPEG or TIFF is exact.") }
            Button(model.chosen.count > 1 ? "Save \(model.chosen.count) Marked Photos" : "Save Positive") { model.saveFilm(model.chosen) }.buttonStyle(FlatButtonStyle(prominent: true)).disabled(model.chosen.isEmpty)
            if isPhoto, let shot = model.filmShot { Button("Not a Film Photo") { model.setFilm(model.chosen.contains(shot) ? model.chosen : [shot], isFilm: false) }.buttonStyle(FlatButtonStyle()) }
        }
    }

    static func groups(_ kind: FilmKind) -> [(maker: String, films: [FilmStock])] {
        let films = FilmStock.all.filter { $0.kind == kind }
        return films.reduce(into: [String]()) { if !$0.contains($1.maker) { $0.append($1.maker) } }.map { maker in (maker, films.filter { $0.maker == maker }) }
    }

    static func exposureWarning(_ base: [Double]) -> String? {
        let most = base.max() ?? 0
        return most > 0.95 ? "The clearest place is almost white. Expose shorter, or its color gets lost." : most < 0.12 ? "The clearest place is dark. Expose longer: the brightest color should reach 50 to 90%." : nil
    }

    private func automaticBase() {
        if isPhoto { model.changeFilm { ($0.base, $0.analysis) = (nil, nil) } } else {
            film.settings.roll.base = nil
            film.forgetLive()
        }
    }

    private func endOrBeginFraming() {
        if film.isFraming { model.changeFilm { $0.analysis = nil } }
        film.isFraming.toggle()
    }

    private func saveRecipe() {
        model.saveFilmRecipe(named: recipeName)
        recipeName = ""
    }
}

/// Kind and name of the film.
struct FilmChoice: View {
    let model: AppModel

    private func choice<Value: Equatable>(_ path: WritableKeyPath<FilmRecipe, Value>) -> Binding<Value> {
        Binding(get: { model.filmRecipe[keyPath: path] }, set: { new in model.changeFilm { $0[keyPath: path] = new } })
    }

    var body: some View {
        Picker("Film type", selection: choice(\.kind)) { ForEach(FilmKind.allCases) { Text($0.rawValue).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
        Row(label: "Film", info: "The film sets how each color layer answers to light. The numbers are read from the makers' data sheets. If your film is not in the list, choose the general profile or a film of the same maker.") {
            Picker("Film", selection: choice(\.stock)) {
                ForEach(FilmPanel.groups(model.filmRecipe.kind), id: \.maker) { group in
                    if group.maker.isEmpty { ForEach(group.films) { Text($0.name).tag($0.id) } } else { Section(group.maker) { ForEach(group.films) { Text($0.title).tag($0.id) } } }
                }
            }
            .labelsHidden().controlSize(.small).fixedSize()
        }
    }
}

/// The light through the clear film, which decides about the exposure.
struct FilmBaseReading: View {
    let model: AppModel

    var body: some View {
        if let base = model.filmShot != nil ? model.filmRecipe.base : model.film.liveBase {
            Row(label: "Measured", info: "Light through the clear film in percent of full brightness: red, green and blue. Expose so that the brightest one stays below 90%.") {
                HStack(spacing: 6) { ForEach(0..<3, id: \.self) { c in Text("\(Int((base[c] * 100).rounded()))%").foregroundStyle([Color(red: 1, green: 0.45, blue: 0.4), Color(red: 0.45, green: 0.85, blue: 0.5), Color(red: 0.5, green: 0.65, blue: 1)][c]) } }.font(Theme.value)
            }
            if let warning = FilmPanel.exposureWarning(base) { WarningNote(warning) }
        } else { Note("Measured as soon as film is in the live view.") }
        if model.filmShot == nil {
            Note(model.film.settings.roll.kind.isNegative ? "Point the camera at the clear film between or beside the pictures. The brightest color should reach 50 to 90%."
                : "Point the camera at the bare light table, because unexposed slide film is black. The brightest color should reach 80 to 90%, without clipping.")
        }
    }
}

/// Over the picture: a click that measures a place, or the frame of the crop.
struct FilmOverlay: View {
    let model: AppModel
    /// The picture in the viewer, in points.
    let picture: CGRect
    @State private var start: FilmFrame?

    var body: some View {
        if model.film.pick != nil {
            Color.clear.contentShape(.rect).pointerStyle(.rectSelection)
                .gesture(DragGesture(minimumDistance: 0).onEnded { value in
                    let place = value.location
                    guard !value.isDrag, picture.contains(place), picture.width > 0, picture.height > 0 else { return }
                    model.pickFilm(x: (place.x - picture.minX) / picture.width, y: (place.y - picture.minY) / picture.height)
                })
                .accessibilityLabel("Click a place in the picture to measure it")
        } else if model.film.isFraming, model.filmShot != nil { crop }
    }

    /// The photo may be shown mirrored or upside down.
    private var flips: (x: Bool, y: Bool) { (model.filmRecipe.isMirrored != model.viewer.mirrored, model.viewer.upsideDown) }

    private var rect: CGRect {
        let frame = model.filmRecipe.frame, x = flips.x ? 1 - frame.x - frame.width : frame.x, y = flips.y ? 1 - frame.y - frame.height : frame.y
        return CGRect(x: picture.minX + x * picture.width, y: picture.minY + y * picture.height, width: frame.width * picture.width, height: frame.height * picture.height)
    }

    private var crop: some View {
        let rect = rect
        return ZStack {
            Canvas { context, _ in
                var outside = Path(picture)
                outside.addRect(rect)
                context.fill(outside, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
                context.stroke(Path(rect), with: .color(Theme.accent), lineWidth: 1.5)
                for part in [1.0 / 3, 2.0 / 3] {
                    context.stroke(Path { $0.move(to: CGPoint(x: rect.minX + rect.width * part, y: rect.minY)); $0.addLine(to: CGPoint(x: rect.minX + rect.width * part, y: rect.maxY)) }, with: .color(.white.opacity(0.3)), lineWidth: 1)
                    context.stroke(Path { $0.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * part)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * part)) }, with: .color(.white.opacity(0.3)), lineWidth: 1)
                }
            }
            .allowsHitTesting(false)
            Color.clear.contentShape(.rect).frame(width: max(1, rect.width), height: max(1, rect.height)).position(x: rect.midX, y: rect.midY).pointerStyle(.grabIdle)
                .gesture(drag { frame, dx, dy in FilmFrame(x: frame.x + dx, y: frame.y + dy, width: frame.width, height: frame.height, angle: frame.angle) })
                .accessibilityLabel("Crop frame")
            ForEach(0..<4, id: \.self) { corner in
                let isRight = corner % 2 == 1, isBottom = corner >= 2
                RoundedRectangle(cornerRadius: 2).fill(Theme.accent).frame(width: 11, height: 11).padding(7).contentShape(.rect)
                    .position(x: isRight ? rect.maxX : rect.minX, y: isBottom ? rect.maxY : rect.minY).pointerStyle(.frameResize(position: isRight ? (isBottom ? .bottomTrailing : .topTrailing) : (isBottom ? .bottomLeading : .topLeading)))
                    .gesture(drag { Self.resized($0, dx: $1, dy: $2, movesRight: isRight != flips.x, movesBottom: isBottom != flips.y) })
                    .accessibilityLabel("Corner of the crop frame")
            }
        }
    }

    /// Moves one corner. The opposite one stays, and the frame never gets smaller than a twentieth of the photo.
    static func resized(_ frame: FilmFrame, dx: Double, dy: Double, movesRight: Bool, movesBottom: Bool) -> FilmFrame {
        var (left, right, top, bottom) = (frame.x, frame.x + frame.width, frame.y, frame.y + frame.height)
        if movesRight { right = min(1, max(left + 0.05, right + dx)) } else { left = max(0, min(right - 0.05, left + dx)) }
        if movesBottom { bottom = min(1, max(top + 0.05, bottom + dy)) } else { top = max(0, min(bottom - 0.05, top + dy)) }
        return FilmFrame(x: left, y: top, width: right - left, height: bottom - top, angle: frame.angle)
    }

    private func drag(_ change: @escaping (FilmFrame, Double, Double) -> FilmFrame) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named("film")).onChanged { drag in
            let from = start ?? model.filmRecipe.frame
            start = from
            let dx = drag.translation.width / max(1, picture.width) * (flips.x ? -1 : 1), dy = drag.translation.height / max(1, picture.height) * (flips.y ? -1 : 1)
            model.changeFilm { $0.frame = change(from, dx, dy).valid }
        }.onEnded { _ in start = nil }
    }
}
