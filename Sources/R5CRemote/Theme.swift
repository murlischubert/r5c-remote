import SwiftUI

/// Neutral greys, so the interface does not influence how colours in the picture are judged.
enum Theme {
    static let window = Color(white: 0.085)
    static let panel = Color(white: 0.125)
    static let raised = Color(white: 0.195)
    static let line = Color(white: 0.03)
    static let text = Color(white: 0.87)
    static let dim = Color(white: 0.58)
    static let accent = Color(red: 0.96, green: 0.62, blue: 0.18)
    static let record = Color(red: 0.92, green: 0.18, blue: 0.17)
    /// Sides of the camera. Blue and orange can also be told apart with colour blindness.
    static let photo = Color(red: 0.45, green: 0.69, blue: 0.97)
    static let video = accent
    static let good = Color(red: 0.35, green: 0.78, blue: 0.42)

    static let label = Font.system(size: 11)
    static let value = Font.system(size: 11).monospacedDigit()
    static let caption = Font.system(size: 9.5, weight: .semibold)
}

/// Collapsible tool with a title bar, as in raw converters.
struct ToolSection<Content: View>: View {
    let title: String
    /// What the section is for, behind an (i) in its title bar.
    var info: String? = nil
    @ViewBuilder let content: Content
    @State private var isExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(title).font(.system(size: 11, weight: .semibold))
                    if let info { InfoButton(text: info) }
                    Spacer()
                }
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Theme.raised.opacity(0.55))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

/// A small (i) that explains a function. Hovering shows the text, a click keeps it open.
struct InfoButton: View {
    let text: String
    @State private var isShown = false

    var body: some View {
        Button { isShown.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 9.5)).foregroundStyle(Theme.dim.opacity(0.75)).frame(width: 14, height: 16).contentShape(.rect)
        }
        .buttonStyle(.plain).help(text).accessibilityLabel("About this").accessibilityHint(text)
        .popover(isPresented: $isShown, arrowEdge: .trailing) {
            Text(text).font(.system(size: 11.5)).frame(width: 260, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(12)
        }
    }
}

struct Row<Control: View>: View {
    let label: String
    var info: String? = nil
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Text(label).font(Theme.label).foregroundStyle(Theme.dim).lineLimit(1)
                if let info { InfoButton(text: info) }
            }
            Spacer(minLength: 4)
            control
        }
        .frame(minHeight: 20)
    }
}

/// Slider with a numeric read-out. Double-click the label to reset.
struct SliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let standard: Double
    var info: String? = nil
    let format: (Double) -> String

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                Text(label).font(Theme.label).foregroundStyle(Theme.dim)
                    .onTapGesture(count: 2) { value = standard }
                    .help("Double-click to reset")
                if let info { InfoButton(text: info) }
                Spacer()
                Text(format(value)).font(Theme.value).foregroundStyle(Theme.text)
            }
            Slider(value: $value, in: range) { Text(label) }.labelsHidden().controlSize(.mini)
        }
    }
}

struct NumberField<Value, Format: ParseableFormatStyle>: View where Format.FormatInput == Value, Format.FormatOutput == String {
    let label: String
    @Binding var value: Value
    let format: Format
    var info: String? = nil

    var body: some View {
        Row(label: label, info: info) {
            TextField(label, value: $value, format: format)
                .labelsHidden().textFieldStyle(.plain).font(Theme.value).multilineTextAlignment(.trailing)
                .padding(.horizontal, 6).frame(width: 72, height: 20)
                .background(Theme.window, in: .rect(cornerRadius: 3))
        }
    }
}

/// Icon button that lights up while its function is on.
struct IconToggle: View {
    let title: String
    let symbol: String
    var shortcut = ""
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: symbol).font(.system(size: 13))
                .frame(width: 30, height: 26)
                .foregroundStyle(isOn ? Theme.accent : Theme.dim)
                .background(isOn ? Theme.raised : .clear, in: .rect(cornerRadius: 4))
                .opacity(isEnabled ? 1 : 0.35)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(shortcut.isEmpty ? title : "\(title) (\(shortcut))")
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A switch at the end of a row.
struct SwitchRow: View {
    let title: String
    let info: String?
    @Binding var isOn: Bool

    init(_ title: String, info: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.info = info
        _isOn = isOn
    }

    var body: some View {
        Row(label: title, info: info) { Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini) }
    }
}

struct FlatButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(prominent ? Color.black : Theme.text)
            .padding(.horizontal, 10)
            .frame(minHeight: 24)
            .background(prominent ? Theme.accent : Theme.raised, in: .rect(cornerRadius: 4))
            .brightness(configuration.isPressed ? 0.12 : 0)
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(.rect)
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}
