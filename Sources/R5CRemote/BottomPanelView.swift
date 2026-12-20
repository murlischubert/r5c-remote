import CameraCore
import Monitoring
import SwiftUI

/// Scopes or browser below the picture. Drag the upper edge to resize.
struct BottomPanelView: View {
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
                ForEach([BottomPanel.scopes, .browser]) { panel in
                    Button { model.bottomPanel = panel } label: {
                        Text(panel == .browser && !model.session.items.isEmpty ? "\(panel.rawValue) (\(model.session.items.count))" : panel.rawValue)
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(model.bottomPanel == panel ? Theme.accent : Theme.dim).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(model.bottomPanel == panel ? .isSelected : [])
                }
                Spacer()
                if model.bottomPanel == .scopes {
                    Picker("Waveform", selection: $model.waveformMode) { ForEach(WaveformMode.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
                } else {
                    Button("Open Folder") { model.session.openFolder() }
                        .buttonStyle(.plain).font(Theme.label).foregroundStyle(Theme.dim)
                }
            }
            .padding(.horizontal, 12).frame(height: 28).background(Theme.panel)
            switch model.bottomPanel {
            case .scopes: LiveScopes(model: model)
            case .browser: Browser(model: model)
            case .hidden: EmptyView()
            }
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

private struct Browser: View {
    let model: AppModel

    var body: some View {
        if model.session.items.isEmpty {
            Text("Photos, stills and recordings from this session appear here.")
                .font(Theme.label).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.window)
        } else {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(model.session.items) { item in BrowserCell(model: model, item: item) }
                }
                .padding(10)
            }
            .background(Theme.window)
        }
    }
}

private struct BrowserCell: View {
    let model: AppModel
    let item: SessionItem
    @State private var image: CGImage?

    private var isShown: Bool { model.viewing == .item(item.id) }
    private var isReference: Bool { item.url != nil && model.referenceName == item.name }

    var body: some View {
        Button { model.show(item) } label: {
            VStack(alignment: .leading, spacing: 3) {
                ZStack {
                    Theme.panel
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    } else {
                        Image(systemName: symbol).font(.system(size: 20, weight: .light)).foregroundStyle(Theme.dim)
                    }
                }
                .aspectRatio(1.5, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 3))
                .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(isShown ? Theme.accent : .clear, lineWidth: 2) }
                .overlay(alignment: .topTrailing) { badge }
                Text(item.name).font(Theme.value).foregroundStyle(isShown ? Theme.accent : Theme.text).lineLimit(1).truncationMode(.middle)
                Text(item.detail).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .frame(width: max(90, (model.bottomHeight - 92) * 1.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .contextMenu {
            if item.url != nil { Button(item.kind == .movie ? "Play" : "Show in Viewer") { model.show(item) } }
            if item.url != nil, item.kind != .movie { Button("Compare with Live Picture") { model.useAsReference(item) } }
            if let url = item.url { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
            if item.url == nil { Button("Copy to This Mac") { model.copyToMac(item) }.disabled(item.state == .copying || !model.has(.fileTransfer)) }
            Divider()
            Button("Remove from List") { model.session.remove(item.id) }
        }
        .task(id: item.url) { image = await Thumbnails.shared.image(for: item) }
    }

    private var symbol: String {
        switch item.kind {
        case .movie: "film"
        case .still: "photo"
        case .photo: "camera"
        }
    }

    @ViewBuilder private var badge: some View {
        switch item.state {
        case .copying: ProgressView().controlSize(.mini).padding(5)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.accent).font(.system(size: 11)).padding(5)
        case .onCard: Image(systemName: "sdcard").foregroundStyle(Theme.dim).font(.system(size: 11)).padding(5)
        case .onMac:
            if isReference { Text("REF").font(Theme.caption).foregroundStyle(.black).padding(.horizontal, 4).background(Theme.accent, in: .rect(cornerRadius: 2)).padding(5) }
        }
    }

    private var help: String {
        switch item.state {
        case .onCard: "On the camera's card only"
        case .copying: "Copying to this Mac"
        case .failed(let reason): "Not copied: \(reason)"
        case .onMac(let url): url.path(percentEncoded: false)
        }
    }
}
