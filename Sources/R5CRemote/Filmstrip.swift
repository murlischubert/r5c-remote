import CameraCore
import Monitoring
import SwiftUI

/// Scopes below the picture. Drag the upper edge to resize.
struct ScopesArea: View {
    @Bindable var model: AppModel
    @State private var startHeight: Double?

    private static let heights = 150.0...420.0

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
                .overlay {
                    Color.clear.frame(height: 9).contentShape(.rect).pointerStyle(.rowResize)
                        .gesture(DragGesture(coordinateSpace: .global).onChanged { drag in
                            let start = startHeight ?? model.bottomHeight
                            startHeight = start
                            model.bottomHeight = min(Self.heights.upperBound, max(Self.heights.lowerBound, start - drag.translation.height))
                        }.onEnded { _ in startHeight = nil })
                }
                .zIndex(1)
            HStack(spacing: 14) {
                Text("Scopes").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.dim)
                Spacer()
                Picker("Waveform", selection: $model.waveformMode) { ForEach(WaveformMode.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
            }
            .padding(.horizontal, 12).frame(height: 28).background(Theme.panel)
            LiveScopes(model: model)
        }
        .frame(height: model.bottomHeight)
    }
}

/// Reads the scopes in its own body, so twelve updates per second do not redraw the whole window.
private struct LiveScopes: View {
    let model: AppModel
    var body: some View {
        HStack(spacing: 1) {
            ScopesPanel(scopes: model.scopes, mode: model.waveformMode, curve: model.options.curve)
            if let levels = model.audioLevels { AudioMeter(levels: levels) }
        }
        .background(Theme.line)
    }
}

// MARK: - Filmstrip

/// All photos of the session in one row, with series kept together, and the switch between the views.
struct Filmstrip: View {
    @Bindable var model: AppModel

    private static let cellWidth = 111.0

    var body: some View {
        @Bindable var session = model.session
        VStack(spacing: 0) {
            Hairline()
            HStack(spacing: 12) {
                WorkspaceSwitch(workspace: $model.workspace)
                Text(summary).font(Theme.label).foregroundStyle(Theme.dim).lineLimit(1)
                if let shot = model.selectedShot { StarRow(rating: shot.rating) { model.session.rate(shot: shot.id, $0) } }
                Spacer()
                MergeStatus(merges: model.merges)
                if model.workspace == .grid {
                    Slider(value: $model.thumbnailWidth, in: 130...480) { Text("Thumbnail size") }.labelsHidden().controlSize(.mini).frame(width: 90).help("Size of the thumbnails")
                }
                Menu {
                    Picker("Show", selection: $session.filter) { ForEach(ShotFilter.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.inline).labelsHidden()
                } label: {
                    Label(session.filter == .all ? "Filter" : session.filter.label, systemImage: "line.3.horizontal.decrease").font(Theme.label)
                        .foregroundStyle(session.filter == .all ? Theme.dim : Theme.accent)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Button("Open Folder") { session.openFolder() }.buttonStyle(.plain).font(Theme.label).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 12).frame(height: 28).background(Theme.panel)
            if session.groups.isEmpty {
                Text(session.items.isEmpty ? "Photos, stills and recordings from this session appear here." : "No photo matches the filter.")
                    .font(Theme.label).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.window)
            } else {
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 8) {
                            ForEach(session.groups) { group in
                                if group.series == nil, let shot = group.shots.first { ShotCell(model: model, shot: shot, width: Self.cellWidth).padding(.top, 19) } else { strip(group) }
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                    }
                    .defaultScrollAnchor(.trailing)
                    .onChange(of: session.items.first?.shot) { _, new in scroll(reader, to: new) }
                    .onChange(of: model.selection) { _, new in scroll(reader, to: new) }
                }
                .background(Theme.window)
            }
        }
        .frame(height: 148)
        .modifier(PhotoKeys(model: model))
    }

    private var summary: String {
        let photos = model.session.groups.reduce(0) { $0 + $1.shots.count }, series = model.session.groups.count { $0.series != nil }
        return "\(photos) item\(photos == 1 ? "" : "s")" + (series > 0 ? " · \(series) series" : "")
    }

    private func strip(_ group: ShotGroup) -> some View {
        let isCollapsed = model.session.collapsed.contains(group.id)
        return VStack(alignment: .leading, spacing: 3) {
            if let series = group.series { SeriesHeader(model: model, series: series, count: group.shots.count { $0.lead.kind == .photo }, isCollapsed: isCollapsed) }
            LazyHStack(alignment: .top, spacing: 4) {
                ForEach(isCollapsed ? Array(group.shots.prefix(1)) : group.shots) { shot in
                    ShotCell(model: model, shot: shot, width: Self.cellWidth, number: isCollapsed ? nil : number(of: shot, in: group), stack: isCollapsed ? group.shots.count : nil)
                }
            }
        }
        .padding(.horizontal, 5).padding(.bottom, 3)
        .background(Theme.panel, in: .rect(cornerRadius: 5))
    }

    /// Frames that are out of sight do not exist yet, so this aims at their share of the series.
    private func scroll(_ reader: ScrollViewProxy, to shot: UUID?) {
        guard let shot, let group = model.session.groups.first(where: { $0.shots.contains { $0.id == shot } }), let index = group.shots.firstIndex(where: { $0.id == shot }) else { return }
        let share = model.session.collapsed.contains(group.id) || group.shots.count < 2 ? 1 : Double(index) / Double(group.shots.count - 1)
        withAnimation(.easeOut(duration: 0.2)) { reader.scrollTo(group.id, anchor: UnitPoint(x: share, y: 0.5)) }
    }

    private func number(of shot: Shot, in group: ShotGroup) -> Int? { shot.lead.kind == .photo ? group.shots.firstIndex(of: shot).map { $0 + 1 } : nil }
}

/// Name of a series with what can be made from it.
private struct SeriesHeader: View {
    let model: AppModel
    let series: PhotoSeries
    let count: Int
    var isCollapsed: Bool?

    var body: some View {
        HStack(spacing: 6) {
            if let isCollapsed {
                Button { if isCollapsed { model.session.collapsed.remove(series.id) } else { model.session.collapsed.insert(series.id) } } label: {
                    Image(systemName: "chevron.right").font(.system(size: 7, weight: .bold)).rotationEffect(.degrees(isCollapsed ? 0 : 90)).frame(width: 12, height: 14).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel(isCollapsed ? "Show all photos" : "Show only the first photo")
            }
            Text("\(series.kind.rawValue.uppercased()) · \(count)").font(Theme.caption).lineLimit(1).fixedSize()
            if count > 1, isCollapsed != true, let first = model.recipes(for: series).first {
                Menu {
                    ForEach(model.recipes(for: series), id: \.label) { item in Button(item.label) { model.merge(series.id, item.recipe) } }
                } label: {
                    Image(systemName: "wand.and.sparkles").font(.system(size: 9.5)).foregroundStyle(Theme.accent)
                } primaryAction: { model.merge(series.id, first.recipe) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help(first.label)
                .accessibilityLabel(first.label)
            }
        }
        .foregroundStyle(Theme.dim).frame(height: 16)
    }
}

/// One photo with its files, rating and state.
struct ShotCell: View {
    let model: AppModel
    let shot: Shot
    let width: Double
    var number: Int?
    /// Number of photos behind this one, if the series is collapsed.
    var stack: Int?
    var showsDetail = false
    @State private var image: CGImage?

    private var item: SessionItem { shot.lead }
    private var isSelected: Bool { model.selection == shot.id }
    private var isShown: Bool { if case .item(let id) = model.viewing { shot.items.contains { $0.id == id } } else { false } }
    private var isReference: Bool { item.url != nil && model.referenceName == item.name }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack {
                Theme.raised.opacity(0.5)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: symbol).font(.system(size: 18, weight: .light)).foregroundStyle(Theme.dim)
                }
            }
            .frame(width: width, height: width / 1.5)
            .clipShape(.rect(cornerRadius: 3))
            .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(isSelected ? Theme.accent : isShown ? Theme.text.opacity(0.6) : .clear, lineWidth: 2) }
            .overlay(alignment: .topTrailing) { badge }
            .overlay(alignment: .topLeading) { if let number { tag("\(number)", Theme.text, .black.opacity(0.55)) } else if let stack { tag("\(stack)×", .black, Theme.accent) } }
            .overlay(alignment: .bottomLeading) { if shot.rating > 0 { stars } }
            .overlay(alignment: .bottomTrailing) { if let label = product { tag(label, .black, Theme.accent) } }
            .opacity(shot.rating < 0 ? 0.3 : 1)
            Text(title).font(.system(size: showsDetail ? 11 : 9.5).monospacedDigit()).foregroundStyle(isSelected ? Theme.accent : Theme.text).lineLimit(1).truncationMode(.middle)
            if showsDetail { Text(item.detail).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(1) }
        }
        .frame(width: width)
        .contentShape(.rect)
        .gesture(TapGesture(count: 2).onEnded { model.open(shot) })
        .simultaneousGesture(TapGesture().onEnded { model.select(shot) })
        .help(help)
        .contextMenu { menu }
        .task(id: item.url) { image = await Thumbnails.shared.image(for: item) }
        .accessibilityElement().accessibilityLabel("\(title), \(item.detail)").accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.select(shot) }
        .id(shot.id)
    }

    @ViewBuilder private var menu: some View {
        if item.url != nil { Button(item.kind == .movie ? "Play" : "Open in Viewer") { if item.kind == .movie { model.show(item) } else { model.open(shot) } } }
        if item.url != nil, item.kind != .movie { Button("Compare with Live Picture") { model.useAsReference(item) } }
        if let id = item.series, let series = model.session.series[id] {
            Button("Show Series") {
                model.selection = shot.id
                model.workspace = .series
            }
            if model.session.shots(of: id).count > 1 { ForEach(model.recipes(for: series), id: \.label) { entry in Button(entry.label) { model.merge(id, entry.recipe) } } }
        }
        let urls = shot.items.compactMap(\.url)
        if !urls.isEmpty { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) } }
        ForEach(shot.items.filter { $0.url == nil }) { file in
            Button("Copy \(file.name) to This Mac") { model.copyToMac(file) }.disabled(file.state == .copying || !model.has(.fileTransfer))
        }
        Divider()
        Menu("Rating") { RatingItems(rating: shot.rating) { model.session.rate(shot: shot.id, $0) } }
        Button("Remove from List") { model.session.remove(shot: shot.id) }
    }

    /// “IMG_0001 RAW+JPG” says more than two entries.
    private var title: String { shot.items.count > 1 ? "\((item.name as NSString).deletingPathExtension) \(Set(shot.items.map { ($0.name as NSString).pathExtension.uppercased() }).sorted().joined(separator: "+"))" : item.name }

    private var product: String? {
        switch item.kind {
        case .merged: item.detail.split(separator: " ").first.map { $0.uppercased() }
        case .movie: "MOVIE"
        case .still: "STILL"
        case .photo: nil
        }
    }

    private var symbol: String {
        switch item.kind {
        case .movie: "film"
        case .still, .merged: "photo"
        case .photo: "camera"
        }
    }

    private func tag(_ text: String, _ color: Color, _ background: Color) -> some View {
        Text(text).font(.system(size: 8.5, weight: .bold).monospacedDigit()).foregroundStyle(color).padding(.horizontal, 4).padding(.vertical, 1).background(background, in: .rect(cornerRadius: 2)).padding(4)
    }

    private var stars: some View {
        Text(String(repeating: "★", count: shot.rating)).font(.system(size: 9)).foregroundStyle(Theme.accent)
            .padding(.horizontal, 3).background(.black.opacity(0.55), in: .rect(cornerRadius: 2)).padding(4)
    }

    @ViewBuilder private var badge: some View {
        if shot.items.contains(where: { $0.state == .copying }) {
            ProgressView().controlSize(.mini).padding(5)
        } else if shot.items.contains(where: { if case .failed = $0.state { true } else { false } }) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.accent).font(.system(size: 11)).padding(5)
        } else if item.state == .onCard {
            Image(systemName: "sdcard").foregroundStyle(Theme.dim).font(.system(size: 11)).padding(5)
        } else if isReference { tag("REF", .black, Theme.accent) }
    }

    private var help: String {
        shot.items.map { file in
            switch file.state {
            case .onCard: "\(file.name): on the camera's card only"
            case .copying: "\(file.name): copying to this Mac"
            case .failed(let reason): "\(file.name): not copied. \(reason)"
            case .onMac(let url): url.path(percentEncoded: false)
            }
        }.joined(separator: "\n") + "\n" + item.detail
    }
}

// MARK: - Views

struct WorkspaceSwitch: View {
    @Binding var workspace: Workspace

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Array(zip(Workspace.allCases, ["⌥⌘1", "⌥⌘2", "⌥⌘3"])), id: \.0) { item, shortcut in
                Button { workspace = item } label: {
                    Image(systemName: item.symbol).font(.system(size: 10.5)).frame(width: 28, height: 18)
                        .foregroundStyle(workspace == item ? Color.black : Theme.dim)
                        .background(workspace == item ? Theme.accent : Theme.raised).contentShape(.rect)
                }
                .buttonStyle(.plain).help("\(item.rawValue) (\(shortcut))").accessibilityLabel(item.rawValue).accessibilityAddTraits(workspace == item ? .isSelected : [])
            }
        }
        .clipShape(.rect(cornerRadius: 4))
    }
}

/// All photos at once, for choosing.
struct GridPane: View {
    let model: AppModel

    var body: some View {
        let sections = model.session.sections
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(sections, id: \.id) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            if let series = section.series { SeriesHeader(model: model, series: series, count: section.shots.count { $0.lead.kind == .photo }) }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: model.thumbnailWidth, maximum: model.thumbnailWidth), spacing: 10, alignment: .top)], alignment: .leading, spacing: 12) {
                                ForEach(section.shots) { ShotCell(model: model, shot: $0, width: model.thumbnailWidth, showsDetail: true) }
                            }
                        }
                        .padding(section.series == nil ? 0 : 8)
                        .background(section.series == nil ? .clear : Theme.panel, in: .rect(cornerRadius: 6))
                    }
                }
                .padding(14)
            }
            .onAppear { if let selection = model.selection { reader.scrollTo(selection, anchor: .center) } }
            .onChange(of: model.selection) { _, new in if let new { reader.scrollTo(new) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.window)
        .overlay { if sections.isEmpty { EmptyPhotos(text: "Photos you take appear here.") } }
        .modifier(PhotoKeys(model: model))
    }
}

/// All frames of one series side by side, as large as the window allows.
struct SeriesPane: View {
    let model: AppModel

    private var group: ShotGroup? { model.selectedSeries.flatMap { series in model.session.groups.first { $0.id == series.id } } }

    var body: some View {
        if let group, let series = group.series {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text(series.kind.rawValue).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                    Text("\(group.shots.count { $0.lead.kind == .photo }) photos · \(series.start.formatted(.dateTime.hour().minute().second().locale(Locale(identifier: "en_US"))))").font(Theme.value).foregroundStyle(Theme.dim)
                    Spacer()
                    ForEach(Array(model.recipes(for: series).enumerated()), id: \.element.label) { index, item in
                        Button(item.label) { model.merge(series.id, item.recipe) }.buttonStyle(FlatButtonStyle(prominent: index == 0)).disabled(model.session.shots(of: series.id).count < 2)
                    }
                }
                .padding(.horizontal, 14).frame(height: 40).background(Theme.panel)
                GeometryReader { area in
                    let width = Self.cellWidth(count: group.shots.count, in: area.size)
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: 10, alignment: .top)], spacing: 10) {
                            ForEach(group.shots) { ShotCell(model: model, shot: $0, width: width, showsDetail: true) }
                        }
                        .padding(12)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .background(Theme.window)
            .modifier(PhotoKeys(model: model))
        } else {
            EmptyPhotos(text: "Take a burst, a bracket or an interval series to see its frames side by side.").background(Theme.window)
        }
    }

    /// The largest size at which all frames fit, but never too small to judge them.
    static func cellWidth(count: Int, in size: CGSize) -> Double {
        let gap = 10.0, text = 34.0
        let widths = (1...max(1, count)).map { columns in
            let rows = (Double(count) / Double(columns)).rounded(.up), width = (size.width - 24 - gap * Double(columns - 1)) / Double(columns)
            return min(width, ((size.height - 24 - gap * (rows - 1)) / rows - text) * 1.5)
        }
        return max(170, (widths.max() ?? 170).rounded(.down) - 1)
    }
}

private struct EmptyPhotos: View {
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.stack").font(.system(size: 30, weight: .light))
            Text(text).font(.system(size: 12))
        }
        .foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Choosing photos

struct StarRow: View {
    let rating: Int
    let rate: (Int) -> Void

    var body: some View {
        HStack(spacing: 1) {
            Button { rate(rating == -1 ? 0 : -1) } label: { Image(systemName: rating < 0 ? "xmark.circle.fill" : "xmark.circle").foregroundStyle(rating < 0 ? Theme.record : Theme.dim).frame(width: 16, height: 18).contentShape(.rect) }
                .help("Reject (X)").accessibilityLabel("Reject")
            ForEach(1...5, id: \.self) { star in
                Button { rate(rating == star ? 0 : star) } label: { Image(systemName: star <= rating ? "star.fill" : "star").foregroundStyle(star <= rating ? Theme.accent : Theme.dim).frame(width: 14, height: 18).contentShape(.rect) }
                    .help("\(star) star\(star == 1 ? "" : "s") (\(star))").accessibilityLabel("\(star) stars")
            }
        }
        .font(.system(size: 10)).buttonStyle(.plain)
    }
}

struct RatingItems: View {
    let rating: Int
    let rate: (Int) -> Void

    var body: some View {
        ForEach([5, 4, 3, 2, 1, 0, -1], id: \.self) { value in
            Toggle(value > 0 ? String(repeating: "★", count: value) : value == 0 ? "None" : "Rejected", isOn: Binding(get: { rating == value }, set: { _ in rate(value) }))
        }
    }
}

/// Arrow keys, 1 to 5 for stars, 0 to clear and X to reject, as in other photo apps. Only works after clicking on a photo,
/// so it never gets in the way of typing.
private struct PhotoKeys: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content.focusable().focusEffectDisabled()
            .onKeyPress(.leftArrow) { move(-1) }
            .onKeyPress(.rightArrow) { move(1) }
            .onKeyPress(.return) {
                guard let shot = model.selectedShot else { return .ignored }
                model.open(shot)
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "012345xX"), phases: .down) { press in
                guard model.selection != nil, press.modifiers.subtracting([.shift, .numericPad]).isEmpty else { return .ignored }
                model.rate(Int(press.characters) ?? -1)
                return .handled
            }
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        model.selectNeighbor(offset)
        return .handled
    }
}

/// Progress of the merge that is running.
struct MergeStatus: View {
    let merges: MergeQueue

    var body: some View {
        if let title = merges.title {
            HStack(spacing: 7) {
                Text(title + (merges.waiting > 0 ? " (+\(merges.waiting))" : "")).font(Theme.label).foregroundStyle(Theme.text).lineLimit(1)
                ProgressView(value: merges.progress).tint(Theme.accent).controlSize(.small).frame(width: 80)
                Button { merges.cancel() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.dim) }.buttonStyle(.plain).help("Cancel").accessibilityLabel("Cancel merging")
            }
        }
    }
}
