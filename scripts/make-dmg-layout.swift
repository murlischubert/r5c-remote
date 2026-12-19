// Arranges the window of a mounted disk image without Finder, which would need permission to be controlled.
// Usage: swift scripts/make-dmg-layout.swift "/Volumes/Name"
// Writes .DS_Store: a block allocator (“Bud1”) that holds a B-tree (“DSDB”), here with a single leaf.
import CoreServices
import Foundation

let volume = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
let background = volume.appending(path: ".background/background.tiff")
let windowSize = (width: 640, height: 480)
let positions = ["R5C Remote.app": (170, 150), "Applications": (470, 150), "Read Me.txt": (230, 300), "Licenses": (410, 300)]

func bigEndian(_ values: Int...) -> Data {
    values.reduce(into: Data()) { data, value in withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).bigEndian) { data.append(contentsOf: $0) } }
}

/// macOS also notes where the disk image itself was: folders, user and disk of this Mac. Keeps only what describes the volume.
func withoutDiskImage(alias: Data) -> Data {
    let bytes = [UInt8](alias)
    func number(_ offset: Int) -> Int { Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) }
    var result = Array(bytes[..<150]), offset = 150
    while number(offset) != 0xFFFF { // tag, length, value padded to an even length
        let end = offset + 4 + (number(offset + 2) + 1) / 2 * 2
        if number(offset) != 20 { result += bytes[offset..<end] }
        offset = end
    }
    result += [0xFF, 0xFF, 0, 0]
    result[4] = UInt8(result.count >> 8)
    result[5] = UInt8(result.count & 0xFF)
    return Data(result)
}

/// The same for a bookmark. Items refer to each other by offset, so the wanted ones are copied into a new file.
func withoutDiskImage(bookmark: Data) -> Data {
    func number(_ offset: Int) -> Int { Int(UInt32(littleEndian: bookmark.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) })) }
    func littleEndian(_ values: Int...) -> Data {
        values.reduce(into: Data()) { data, value in withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).littleEndian) { data.append(contentsOf: $0) } }
    }
    // Path, file IDs, dates and properties of the file; path, name, size, UUID and properties of its volume.
    let wanted = [0x1004, 0x1005, 0x1010, 0x1040, 0x2002, 0x2005, 0x2010, 0x2011, 0x2012, 0x2013, 0x2020, 0x2030, 0xC001, 0xD001, 0xD010]
    let start = number(12), array = 0x601
    var body = littleEndian(0)
    func copy(_ offset: Int) -> Int {
        let item = start + offset, length = number(item), type = number(item + 4)
        var value = Data(bookmark[(item + 8)..<(item + 8 + length)])
        if type == array { value = stride(from: 0, to: length, by: 4).reduce(into: Data()) { $0 += littleEndian(copy(number(item + 8 + $1))) } }
        defer { body += littleEndian(length, type) + value + Data(count: (4 - length % 4) % 4) }
        return body.count
    }
    let contents = start + number(start)
    let entries = (0..<number(contents + 16)).map { (key: number(contents + 20 + $0 * 12), offset: number(contents + 24 + $0 * 12)) }
        .filter { wanted.contains($0.key) }.sorted { $0.key < $1.key }
    precondition(entries.contains { $0.key == 0x1004 }, "Unknown bookmark format")
    let table = entries.reduce(into: Data()) { $0 += littleEndian($1.key, copy($1.offset), 0) }
    body.replaceSubrange(0..<4, with: littleEndian(body.count))
    body += littleEndian(table.count + 12, 0xFFFF_FFFE, 1, 0, entries.count) + table
    var header = Data(bookmark[0..<start])
    header.replaceSubrange(4..<8, with: littleEndian(start + body.count))
    return header + body
}

/// Finder still looks up the background with an alias record. The functions exist, but Swift does not import them.
func aliasRecord(for file: URL) -> Data {
    let library = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW)
    typealias MakeRef = @convention(c) (UnsafePointer<CChar>, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Int32
    typealias NewAlias = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer, UnsafeMutablePointer<UnsafeMutablePointer<UnsafeRawPointer>?>) -> Int16
    typealias AliasSize = @convention(c) (UnsafeMutablePointer<UnsafeRawPointer>) -> Int
    let makeRef = unsafeBitCast(dlsym(library, "FSPathMakeRef"), to: MakeRef.self)
    let newAlias = unsafeBitCast(dlsym(library, "FSNewAlias"), to: NewAlias.self)
    let aliasSize = unsafeBitCast(dlsym(library, "GetAliasSize"), to: AliasSize.self)
    var folder = [UInt8](repeating: 0, count: 80), target = folder // FSRef
    var alias: UnsafeMutablePointer<UnsafeRawPointer>?
    precondition(makeRef(volume.path, &folder, nil) == 0 && makeRef(file.path, &target, nil) == 0, "Cannot find \(file.path)")
    precondition(newAlias(folder, target, &alias) == 0, "Cannot create the alias")
    return Data(bytes: alias!.pointee, count: aliasSize(alias!))
}

func propertyList(_ values: [String: Any]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
}

func record(_ name: String, _ key: String, _ type: String, _ value: Data) -> Data {
    bigEndian(name.utf16.count) + name.data(using: .utf16BigEndian)! + Data(key.utf8) + Data(type.utf8) + value
}

func blob(_ name: String, _ key: String, _ value: Data) -> Data { record(name, key, "blob", bigEndian(value.count) + value) }

let window = try propertyList([
    "WindowBounds": "{{200, 160}, {\(windowSize.width), \(windowSize.height)}}", "ShowSidebar": false, "ContainerShowSidebar": false,
    "ShowToolbar": false, "ShowStatusBar": false, "ShowPathbar": false, "ShowTabView": false,
])
let icons = try propertyList([
    "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": 112.0, "textSize": 13.0, "labelOnBottom": true, "showIconPreview": true, "showItemInfo": false,
    "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    "backgroundType": 2, "backgroundImageAlias": withoutDiskImage(alias: aliasRecord(for: background)),
    "backgroundColorRed": 0.5, "backgroundColorGreen": 0.5, "backgroundColorBlue": 0.5,
])
var records = [
    blob(".", "bwsp", window), blob(".", "icvp", icons),
    blob(".", "pBBk", withoutDiskImage(bookmark: try background.bookmarkData(options: .withoutImplicitSecurityScope, relativeTo: nil))), record(".", "vSrn", "long", bigEndian(1)),
]
for (name, position) in positions.sorted(by: { $0.key.lowercased() < $1.key.lowercased() }) {
    precondition(FileManager.default.fileExists(atPath: volume.appending(path: name).path), "Missing on the disk image: \(name)")
    records.append(blob(name, "Iloc", bigEndian(position.0, position.1, 0xFFFF_FFFF, 0xFFFF_0000)))
}
let leaf = bigEndian(0, records.count) + records.reduce(Data(), +)
precondition(leaf.count <= 4096, "The layout does not fit into one B-tree page")

// Three blocks; an address is offset plus the size as a power of two.
let root = (offset: 0x800, power: 11), tree = (offset: 0x20, power: 5), page = (offset: 0x1000, power: 12)
var allocator = bigEndian(3, 0)
for index in 0..<256 { allocator += index < 3 ? bigEndian([root, tree, page].map { $0.offset + $0.power }[index]) : bigEndian(0) }
allocator += bigEndian(1) + Data([4]) + Data("DSDB".utf8) + bigEndian(1)
// Everything else up to 2 GB is free: one block per size, except where the three blocks are.
for power in 0..<32 { allocator += (6...10).contains(power) || (13...30).contains(power) ? bigEndian(1, 1 << power) : bigEndian(0) }

var file = Data(count: 4 + page.offset + 4096)
func place(_ data: Data, at offset: Int) { file.replaceSubrange(4 + offset..<4 + offset + data.count, with: data) }
file.replaceSubrange(0..<4, with: bigEndian(1))
place(Data("Bud1".utf8) + bigEndian(root.offset, 1 << root.power, root.offset), at: 0)
place(bigEndian(2, 0, records.count, 1, 4096), at: tree.offset)
place(allocator, at: root.offset)
place(leaf, at: page.offset)
try file.write(to: volume.appending(path: ".DS_Store"))
