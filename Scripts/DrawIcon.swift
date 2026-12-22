// Generate the Icon Composer artwork and fallback macOS icon sizes.
// Run with swift Scripts/DrawIcon.swift on macOS.
import AppKit
import ImageIO
import UniformTypeIdentifiers

func generate() throws {
    let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources")
    guard let image = NSImage(contentsOf: resources.appendingPathComponent("AppIcon.png")),
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)
    else { throw CocoaError(.fileReadCorruptFile) }

    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let set = temp.appendingPathComponent("AppIcon.iconset")
    try fm.createDirectory(at: set, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }

    func render(_ image: NSImage, pixels: Int, to url: URL) throws {
        guard
            let bitmap = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(
            in: CGRect(x: 0, y: 0, width: pixels, height: pixels),
            from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let rendered = bitmap.makeImage(),
            let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, rendered, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
    }

    // Supersample the strokes before Icon Composer generates the smaller sizes.
    let large = temp.appendingPathComponent("Faces.png")
    guard let vector = NSImage(contentsOf: resources.appendingPathComponent("Faces.svg"))
    else { throw CocoaError(.fileReadCorruptFile) }
    try render(vector, pixels: 2048, to: large)
    guard let faces = NSImage(contentsOf: large) else { throw CocoaError(.fileReadCorruptFile) }
    try render(faces, pixels: 1024, to: resources.appendingPathComponent("AppIcon.icon/Assets/Faces.png"))

    for points in [16, 32, 128, 256, 512] {
        for scale in 1...2 {
            let suffix = scale == 1 ? "" : "@2x"
            let url = set.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
            try render(image, pixels: points * scale, to: url)
        }
    }
    let icns = temp.appendingPathComponent("AppIcon.icns")
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", set.path, "-o", icns.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }

    try Data(contentsOf: icns).write(to: resources.appendingPathComponent("AppIcon.icns"), options: .atomic)
}

try generate()
