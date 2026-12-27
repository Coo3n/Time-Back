// Run from the repository root with: swift native/ConvertIcon.swift
// assets/TimeBack.png is the master. All other icon sizes are derived from it.
import Foundation
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("assets/TimeBack.png")
guard let input = CGImageSourceCreateWithURL(source as CFURL, nil),
      let master = CGImageSourceCreateImageAtIndex(input, 0, nil),
      master.width == 1024, master.height == 1024
else { fatalError("Expected a 1024 × 1024 PNG at assets/TimeBack.png") }

func png(_ width: Int) throws -> Data {
    if width == master.width { return try Data(contentsOf: source) }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: width,
        kCGImageSourceCreateThumbnailWithTransform: true
    ]
    let output = NSMutableData()
    guard let image = CGImageSourceCreateThumbnailAtIndex(input, 0, options as CFDictionary),
          image.width == width, image.height == width,
          let dest = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
}

// Each ICNS entry has a four-character tag and a big-endian byte count.
func chunk(_ name: String, _ contents: Data) -> Data {
    var length = UInt32(contents.count + 8).bigEndian
    return Data(name.utf8) + withUnsafeBytes(of: &length) { Data($0) } + contents
}
let macSizes = [
    ("icp4", 16), ("ic11", 32), ("icp5", 32), ("ic12", 64),
    ("ic07", 128), ("ic13", 256), ("ic08", 256), ("ic14", 512),
    ("ic09", 512), ("ic10", 1024)
]
var parts = Data()
for (tag, width) in macSizes { parts += chunk(tag, try png(width)) }
try chunk("icns", parts).write(to: root.appendingPathComponent("assets/TimeBack.icns"), options: .atomic)

// ICO supports PNG payloads on every Windows version supported by Time Back.
func littleEndian<T: FixedWidthInteger>(_ number: T) -> Data {
    var value = number.littleEndian
    return withUnsafeBytes(of: &value) { Data($0) }
}
let sizes = [16, 24, 32, 48, 64, 128, 256]
var directory = Data([0, 0, 1, 0]) + littleEndian(UInt16(sizes.count))
var payload = Data()
for size in sizes {
    let dim = UInt8(size % 256)
    let bytes = try png(size)
    directory += Data([dim, dim, 0, 0, 1, 0, 32, 0])
    directory += littleEndian(UInt32(bytes.count))
    directory += littleEndian(UInt32(6 + sizes.count * 16 + payload.count))
    payload += bytes
}
try (directory + payload).write(to: root.appendingPathComponent("assets/TimeBack.ico"), options: .atomic)
try png(96).write(to: root.appendingPathComponent("desktop/assets/time-back.png"), options: .atomic)
for size in [16, 32, 48, 128] {
    let bytes = try png(size)
    for folder in ["browser/extension", "browser/safari/extension"] {
        try bytes.write(to: root.appendingPathComponent("\(folder)/icon-\(size).png"), options: .atomic)
    }
}
