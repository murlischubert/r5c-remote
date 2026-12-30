import Foundation
import SwiftUI

/// How copied photos are called on this Mac. The names on the card stay as they are.
struct FileNaming: Codable, Equatable {
    enum Template: String, Codable, CaseIterable, Identifiable {
        case camera, nameNumber, dateNameNumber, nameCamera, dateCamera
        var id: Self { self }

        var usesName: Bool { self == .nameNumber || self == .dateNameNumber || self == .nameCamera }
        var usesNumber: Bool { self == .nameNumber || self == .dateNameNumber }
    }

    var template = Template.camera
    /// Client or project, as somebody has typed it.
    var name = ""

    static let digits = 4
    private static let longest = 60

    /// The typed name without anything that has a meaning in paths.
    var cleanName: String {
        let kept = name.unicodeScalars.map { scalar in CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines).contains(scalar) ? "-" : Character(scalar) }
        var text = String(kept).trimmingCharacters(in: .whitespaces)
        while text.first == "." { text.removeFirst() }
        text = String(text.prefix(Self.longest))
        // A file name can have 255 bytes, and one character can take many of them.
        while text.utf8.count > 180 { text.removeLast() }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Everything before the running number, or the whole name if there is none.
    func stem(camera: String, date: Date, timeZone: TimeZone = .current) -> String {
        let day = date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
        let parts: [String] = switch template {
        case .camera: [camera]
        case .nameNumber: [cleanName.isEmpty ? "Photo" : cleanName]
        case .dateNameNumber: [day, cleanName]
        case .nameCamera: [cleanName, camera]
        case .dateCamera: [day, camera]
        }
        return parts.filter { !$0.isEmpty }.joined(separator: "_")
    }

    static func numbered(_ stem: String, _ number: Int) -> String { stem + "_" + String(format: "%0\(digits)d", number) }

    /// The highest running number among file names with this beginning, 0 if there is none.
    static func highest(of stem: String, in names: [String]) -> Int {
        names.compactMap { name -> Int? in
            let base = (name as NSString).deletingPathExtension
            guard base.lowercased().hasPrefix(stem.lowercased() + "_") else { return nil }
            // A second file of the same photo ends with “-2”.
            let rest = base.dropFirst(stem.count + 1).prefix { $0 != "-" }
            return rest.count >= digits && rest.allSatisfy { $0.isASCII && $0.isNumber } ? Int(rest) : nil
        }.max() ?? 0
    }

    /// What the first photo would be called.
    func example(on date: Date = Date()) -> String {
        let stem = stem(camera: "IMG_0042", date: date)
        return (template.usesNumber ? Self.numbered(stem, 1) : stem) + ".CR3"
    }

    func title(of template: Template) -> String {
        switch template {
        case .camera: "As on the camera"
        case .nameNumber: "Name and number"
        case .dateNameNumber: "Date, name and number"
        case .nameCamera: "Name and camera's name"
        case .dateCamera: "Date and camera's name"
        }
    }
}

struct FileNamingControls: View {
    @Bindable var session: SessionStore

    var body: some View {
        Row(label: "File names", info: "How new photos are called on this Mac. RAW and JPEG of one photo always get the same name, numbers go on in the folder of the day, and nothing is ever overwritten. The names on the card do not change, so choose one with the camera's name if you want to find the original there.") {
            Picker("File names", selection: $session.naming.template) { ForEach(FileNaming.Template.allCases) { Text(session.naming.title(of: $0)).tag($0) } }.labelsHidden().controlSize(.small).frame(maxWidth: 170, alignment: .trailing)
        }
        if session.naming.template.usesName {
            Row(label: "Name", info: "The client, the project or the scene, up to 60 characters. Characters that cannot be in a file name become a hyphen.") {
                TextField("Client or project", text: $session.naming.name).labelsHidden().textFieldStyle(.plain).font(Theme.value).padding(.horizontal, 6).frame(width: 150, height: 20).background(Theme.window, in: .rect(cornerRadius: 3))
            }
        }
        if session.naming.template != .camera { Note("For example \(session.naming.example())") }
    }
}
