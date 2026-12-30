import SwiftUI

/// Neutral greys, so the interface does not influence how colours in the picture are judged.
enum Theme {
    static let window = Color(white: 0.085)
    static let panel = Color(white: 0.125)
    static let raised = Color(white: 0.195)
    static let card = Color(white: 0.158)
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
    static let note = Font.system(size: 10.5)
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

/// A shortcut that is held down sends its command again and again. What releases, starts, stops or deletes something must only happen once.
@MainActor
func once(for event: NSEvent? = NSApp?.currentEvent, _ action: () -> Void) {
    if let event, event.type == .keyDown, event.isARepeat { return }
    action()
}

/// A number that somebody types.
protocol TypedNumber: Sendable {
    init?(typed: String)
    var typed: String { get }
}

extension String {
    /// Digits without the marks between thousands, for example “1,000” or “1 000”. `nil` if they are no such groups.
    fileprivate func ungrouped(by marks: String) -> String? {
        guard let mark = first(where: { marks.contains($0) }), let first = first(where: { $0 != "-" }), first != "0" else { return nil }
        let groups = split(separator: mark, omittingEmptySubsequences: false)
        guard groups.count > 1, (1...3).contains(groups[0].count(where: \.isNumber)), groups.dropFirst().allSatisfy({ $0.count == 3 }), groups.allSatisfy({ $0.drop { $0 == "-" }.allSatisfy(\.isASCII) && $0.drop { $0 == "-" }.allSatisfy(\.isNumber) }) else { return nil }
        return groups.joined()
    }

    fileprivate var cleaned: String { trimmingCharacters(in: .whitespaces).replacing("−", with: "-").replacing("\u{A0}", with: " ").replacing("\u{202F}", with: " ") }
}

/// Large enough for everything the app counts and measures. A typing error with many zeros must not end it.
private let largestNumber = 1_000_000.0

extension Int: TypedNumber {
    init?(typed: String) {
        let text = typed.cleaned
        guard let number = Int(text.ungrouped(by: ",. '’") ?? text), abs(Double(number)) <= largestNumber else { return nil }
        self = number
    }

    var typed: String { String(self) }
}

extension Double: TypedNumber {
    /// Takes a decimal comma as well as a point. “1,000” is a thousand, as the rest of the app is written in English.
    init?(typed: String) {
        let text = typed.cleaned, plain = text.ungrouped(by: ", '’") ?? text.replacing(",", with: ".")
        guard plain.allSatisfy({ $0.isASCII && $0.isNumber || $0 == "." || $0 == "-" }), let number = Double(plain), abs(number) <= largestNumber else { return nil }
        self = number
    }

    var typed: String { formatted(.number.grouping(.never).locale(Locale(identifier: "en_US"))) }
}

struct TypedFormat<Value: TypedNumber>: ParseableFormatStyle, ParseStrategy {
    struct Refused: Error {}
    var parseStrategy: Self { self }
    func format(_ value: Value) -> String { value.typed }
    /// The field keeps its number if this one makes no sense.
    func parse(_ text: String) throws -> Value {
        guard let value = Value(typed: text) else { throw Refused() }
        return value
    }
}

struct NumberField<Value: TypedNumber>: View {
    let label: String
    @Binding var value: Value
    var info: String? = nil

    var body: some View {
        Row(label: label, info: info) {
            TextField(label, value: $value, format: TypedFormat<Value>())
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
    /// A short name below the symbol, if there is room for it.
    var name: String?
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { isOn.toggle() } label: {
            VStack(spacing: 2) {
                SymbolImage(name: symbol).font(.system(size: 13)).frame(height: name == nil ? 26 : 18)
                if let name { Text(name).font(.system(size: 9)).lineLimit(1).fixedSize() }
            }
                .frame(minWidth: name == nil ? 30 : 38).padding(.horizontal, name == nil ? 0 : 3).padding(.vertical, name == nil ? 0 : 4)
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

/// A system symbol, or stripes for the zebra, which macOS has no symbol for.
struct SymbolImage: View {
    nonisolated static let zebra = "zebra"
    let name: String

    var body: some View {
        if name == Self.zebra {
            Canvas { context, size in
                let frame = CGRect(x: size.width / 2 - 7, y: size.height / 2 - 6, width: 14, height: 12), shape = Path(roundedRect: frame, cornerRadius: 2.5)
                context.drawLayer { layer in
                    layer.clip(to: shape)
                    for offset in stride(from: -12.0, through: 14, by: 5) {
                        layer.stroke(Path { $0.move(to: CGPoint(x: frame.minX + offset, y: frame.maxY)); $0.addLine(to: CGPoint(x: frame.minX + offset + 12, y: frame.minY)) }, with: .foreground, lineWidth: 2)
                    }
                }
                context.stroke(shape, with: .foreground, lineWidth: 1.2)
            }
            .frame(width: 20, height: 18)
        } else { Image(systemName: name) }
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

/// A text that changes with the time. `TimelineView` would do the same, but keeps the whole window busy between two seconds: 20% of the main thread for one clock.
struct Ticker<Content: View>: View {
    let start: Date
    let interval: Double
    @ViewBuilder let content: (Date) -> Content
    @State private var now = Date()

    init(from start: Date, every interval: Double, @ViewBuilder content: @escaping (Date) -> Content) { (self.start, self.interval, self.content) = (start, interval, content) }

    var body: some View {
        content(now).task(id: start) {
            while !Task.isCancelled {
                now = Date()
                // To the next full step, so that no second is skipped.
                let passed = now.timeIntervalSince(start), rest = interval - (passed - (passed / interval).rounded(.down) * interval)
                guard (try? await Task.sleep(for: .seconds(max(0.02, rest)))) != nil else { return }
            }
        }
    }
}
