import CameraCore
import SwiftUI

/// “What are you shooting?” The two sides of the camera with the jobs that each of them is made for.
struct HomeView: View {
    @Bindable var model: AppModel

    var body: some View {
        GeometryReader { area in
            // Three cards in a row need some room. Below that, two are easier to read than three narrow ones.
            let isWide = area.size.width >= 1240
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("What are you shooting?").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text)
                        Spacer()
                        Button { model.showsPalette = true } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "magnifyingglass")
                                Text("Find a function")
                                Text("⌘K").foregroundStyle(Theme.dim)
                            }
                            .font(.system(size: 11.5)).foregroundStyle(Theme.text).padding(.horizontal, 11).frame(height: 28).background(Theme.raised, in: .rect(cornerRadius: 6)).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    HStack(alignment: .top, spacing: 16) {
                        side(.photo, "Photos, series and film over USB-C", Workflow.photo, columns: isWide ? 3 : 2)
                        VStack(spacing: 16) {
                            side(.video, "Cinema EOS over the WFT-R10", Workflow.video, columns: 2)
                            others
                        }
                        .frame(width: (area.size.width - 72) * (isWide ? 0.4 : 0.46))
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        Toggle("Open with the last workflow next time", isOn: $model.skipsHome).toggleStyle(.checkbox).font(Theme.label).foregroundStyle(Theme.dim).disabled(model.workflow == nil)
                        Spacer()
                        Text("Every workflow also runs with the simulator, without a camera.").font(Theme.label).foregroundStyle(Theme.dim)
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, 24)
                .frame(minHeight: area.size.height, alignment: .center)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Theme.window)
    }

    /// Without a side of their own.
    private var others: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("With both, or without a camera").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.text).padding(.leading, 9).padding(.bottom, 3)
            ForEach(Workflow.both) { OtherRow(model: model, workflow: $0) }
        }
        .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Theme.panel, in: .rect(cornerRadius: 10))
    }

    private func side(_ mode: CameraMode, _ text: String, _ workflows: [Workflow], columns: Int) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 14) {
                PowerSwitch(target: mode, showsNames: false).frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.title).font(.system(size: 19, weight: .bold)).foregroundStyle(mode.color)
                    Text(text).font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Spacer()
                if model.mode == mode, model.info != nil {
                    HStack(spacing: 5) { Circle().fill(Theme.good).frame(width: 6, height: 6); Text(model.isSimulated ? "Simulator" : "Connected").font(Theme.label).foregroundStyle(Theme.text) }
                } else {
                    Button("How to switch") { model.modeGuide = mode }.buttonStyle(.plain).font(Theme.label).foregroundStyle(mode.color)
                }
            }
            // The rows share the height, so that both columns end together.
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(Array(stride(from: 0, to: workflows.count, by: columns)), id: \.self) { row in
                    GridRow { ForEach(workflows[row..<min(workflows.count, row + columns)]) { WorkflowCard(model: model, workflow: $0) } }
                }
            }
        }
        .padding(15).frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.panel, in: .rect(cornerRadius: 10))
        .overlay(alignment: .top) { UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10).fill(mode.color).frame(height: 3) }
    }
}

private struct OtherRow: View {
    let model: AppModel
    let workflow: Workflow
    @State private var isPointedAt = false

    var body: some View {
        Button { model.begin(workflow) } label: {
            HStack(spacing: 11) {
                Image(systemName: workflow.symbol).font(.system(size: 15)).foregroundStyle(Theme.text).frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(workflow.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.text)
                    Text(workflow.promise).font(.system(size: 11)).foregroundStyle(Theme.text.opacity(0.72)).lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
                if model.workflow == workflow { Text("Last used").font(.system(size: 9.5, weight: .medium)).foregroundStyle(Theme.dim) }
                Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 9).frame(height: 44).background(isPointedAt ? Theme.raised : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { isPointedAt = $0 }.accessibilityLabel("\(workflow.title). \(workflow.promise)")
    }
}

private struct WorkflowCard: View {
    let model: AppModel
    let workflow: Workflow
    @State private var isPointedAt = false

    private var isLast: Bool { model.workflow == workflow }

    var body: some View {
        Button { model.begin(workflow) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: workflow.symbol).font(.system(size: 17, weight: .regular)).foregroundStyle(workflow.color).frame(width: 26, height: 22, alignment: .leading)
                    Spacer(minLength: 0)
                    if isLast { Text("Last used").font(.system(size: 9.5, weight: .medium)).foregroundStyle(Theme.dim) }
                    if let program = workflow.program { ProgramTag(text: program) }
                }
                Text(workflow.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.85)
                Text(workflow.promise).font(.system(size: 11)).foregroundStyle(Theme.text.opacity(0.72)).lineLimit(2).multilineTextAlignment(.leading).frame(height: 28, alignment: .topLeading)
                Text(workflow.needs.joined(separator: " · ")).font(.system(size: 10)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.85)
            }
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isPointedAt ? Theme.raised : Theme.card, in: .rect(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(isLast ? workflow.color.opacity(0.8) : .white.opacity(isPointedAt ? 0.14 : 0.05), lineWidth: 1) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { isPointedAt = $0 }
        .accessibilityLabel("\(workflow.title). \(workflow.promise)")
    }
}
