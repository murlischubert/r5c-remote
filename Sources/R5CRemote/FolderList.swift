import SwiftUI

extension SessionStore {
    /// Days are easier to read than folder names.
    static func title(of folder: URL) -> String {
        let name = folder.lastPathComponent
        guard let day = try? Date(name, strategy: Date.ISO8601FormatStyle(timeZone: .current).year().month().day()), name.count == 10 else { return name }
        return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().locale(Locale(identifier: "en_US")))
    }

    var placeTitle: String {
        switch place {
        case .session: "This Session"
        case .today: "Today"
        case .folder(let url): Self.title(of: url)
        case .all: "All of \(root.lastPathComponent)"
        }
    }
}

/// Days and other folders with photos, next to the grid.
struct FolderList: View {
    let model: AppModel

    private var session: SessionStore { model.session }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(session.root.lastPathComponent).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Spacer()
                Menu { FolderMenuItems(model: model) } label: { Image(systemName: "ellipsis.circle").font(.system(size: 12)).foregroundStyle(Theme.dim) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Folder options")
            }
            .padding(.horizontal, 12).frame(height: 34).help(session.root.filePath)
            ScrollView {
                LazyVStack(spacing: 1) {
                    if session.browsed == nil { row("Today", "sun.max", .today, session.todayCount) }
                    row("This Session", "camera", .session, nil)
                    if session.folders.count > 1 { row("All Folders", "photo.on.rectangle.angled", .all, session.folders.reduce(0) { $0 + $1.count }) }
                    if !others.isEmpty { Hairline().padding(.vertical, 5) }
                    ForEach(others) { row(SessionStore.title(of: $0.url), "folder", .folder($0.url), $0.count) }
                }
                .padding(.horizontal, 6)
            }
            if let reading = session.reading {
                ProgressView(value: Double(reading.done), total: Double(max(1, reading.total))) { Text("Reading \(reading.done) of \(reading.total)").font(Theme.value).foregroundStyle(Theme.dim) }
                    .controlSize(.small).tint(Theme.accent).padding(12)
            }
        }
        .frame(width: 190).background(Theme.panel)
    }

    private var others: [PhotoFolder] { session.folders.filter { !session.isToday($0.url) } }

    private func row(_ title: String, _ symbol: String, _ place: Place, _ count: Int?) -> some View {
        let isOpen = session.place == place
        return Button { model.open(place) } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 10.5)).frame(width: 15)
                Text(title).font(Theme.label).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let count { Text("\(count)").font(Theme.value).foregroundStyle(Theme.dim) }
            }
            .foregroundStyle(isOpen ? Theme.accent : Theme.text)
            .padding(.horizontal, 7).frame(height: 24).background(isOpen ? Theme.raised : .clear, in: .rect(cornerRadius: 4)).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOpen ? .isSelected : [])
    }
}

/// The same choice as a menu, for the filmstrip.
struct PlaceMenu: View {
    let model: AppModel

    var body: some View {
        let session = model.session
        Menu {
            Picker("Show", selection: Binding(get: { session.place }, set: { model.open($0) })) {
                if session.browsed == nil { Text("Today").tag(Place.today) }
                Text("This Session").tag(Place.session)
                if session.folders.count > 1 { Text("All Folders").tag(Place.all) }
                // The grid lists every folder.
                ForEach(session.folders.filter { !session.isToday($0.url) || session.browsed != nil }.prefix(15)) { Text(SessionStore.title(of: $0.url)).tag(Place.folder($0.url)) }
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            FolderMenuItems(model: model)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder").font(.system(size: 10))
                Text(session.placeTitle).font(Theme.label).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(Theme.text)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("Photos from: \(session.placeTitle)")
    }
}

private struct FolderMenuItems: View {
    let model: AppModel

    var body: some View {
        Button("Open Another Folder…") { model.chooseFolder() }
        if model.session.browsed != nil { Button("Back to “\(model.session.folder.lastPathComponent)”") { model.open(.today) } }
        Button("Find Series by Capture Time") { model.findSeries() }
        Button("Show in Finder") { model.session.openFolder() }
    }
}

/// What can be done with the marked photos. Used by the menu bar and the context menu.
struct PhotoActions: View {
    let model: AppModel
    let shots: Set<UUID>

    var body: some View {
        let chosen = model.session.shots(shots), count = chosen.count
        Menu("Rating") { RatingItems(rating: Set(chosen.map(\.rating)).count == 1 ? chosen[0].rating : nil) { model.rate(shots, $0) } }
        Button("Rotate Left") { model.rotate(shots, by: -1) }.keyboardShortcut("[", modifiers: [.command, .shift])
        Button("Rotate Right") { model.rotate(shots, by: 1) }.keyboardShortcut("]", modifiers: [.command, .shift])
        Divider()
        Menu("Group as Series") { ForEach(PhotoSeries.Kind.allCases, id: \.self) { kind in Button(kind.rawValue) { model.group(shots, as: kind) } } }
            .disabled(chosen.count { $0.lead.kind == .photo } < 2)
        if Set(chosen.map(\.lead.series)).count == 1, let id = chosen.first?.lead.series, let series = model.session.series[id] { SeriesActions(model: model, series: series) }
        Divider()
        Button(count > 1 ? "Move \(count) Photos to Trash…" : "Move to Trash…") {
            // While typing, ⌘⌫ belongs to the text.
            if let text = NSApp.keyWindow?.firstResponder as? NSTextView { text.deleteToBeginningOfLine(nil) } else { once { model.askToDelete(shots) } }
        }
        .keyboardShortcut(.delete)
    }
}

struct SeriesActions: View {
    let model: AppModel
    let series: PhotoSeries

    var body: some View {
        Menu("Kind of Series") {
            ForEach(PhotoSeries.Kind.allCases, id: \.self) { kind in Toggle(kind.rawValue, isOn: Binding(get: { series.kind == kind }, set: { _ in model.session.change(series.id, to: kind) })) }
        }
        Button("Make Movie…") { model.askForMovie(series.id) }.disabled(model.session.shots(of: series.id).count < 2)
        Button("Break Up Series") { model.ungroup(series.id) }
        Button("Delete Series…") { model.askToDelete(model.visibleShots(of: series.id)) }
    }
}
