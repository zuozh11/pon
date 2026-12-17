// Pull · regenerate both application icon files with swift Scripts/DrawIcon.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

typealias P = CGPoint
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ n: Int, _ a: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: rgb,
        components: [CGFloat(n >> 16) / 255, CGFloat((n >> 8) & 255) / 255, CGFloat(n & 255) / 255, a])!
}

func pt(_ x: CGFloat, _ y: CGFloat) -> P { P(x: x, y: y) }

func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(
        roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

// A continuous corner in each quadrant, with a 100-unit inset for the legacy .icns mask.
func tile() -> CGPath {
    let p = CGMutablePath()
    p.move(to: pt(512, 100))
    var t = CGAffineTransform.identity
    for _ in 0..<4 {
        p.addLine(to: pt(610, 100), transform: t)
        p.addCurve(to: pt(864, 160), control1: pt(737, 100), control2: pt(809, 105), transform: t)
        p.addCurve(to: pt(924, 414), control1: pt(919, 215), control2: pt(924, 287), transform: t)
        p.addLine(to: pt(924, 512), transform: t)
        t = t.concatenating(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1024, ty: 0))
    }
    p.closeSubpath()
    return p
}

// Unit canvas: top left origin, 1024 × 1024. Core Graphics, no linked assets.
func b(_ x: CGFloat, _ y: CGFloat) -> P { pt(x, y) }
func path(_ x: CGFloat, _ y: CGFloat, _ draw: (CGMutablePath) -> Void) -> CGPath {
    let p = CGMutablePath()
    p.move(to: b(x, y))
    draw(p)
    return p
}
extension CGMutablePath {
    func l(_ x: CGFloat, _ y: CGFloat) { addLine(to: b(x, y)) }
    func q(_ a: CGFloat, _ b1: CGFloat, _ c: CGFloat, _ d: CGFloat) {
        addQuadCurve(to: b(c, d), control: b(a, b1))
    }
}
func offset(_ p: CGPath, _ x: CGFloat, _ y: CGFloat) -> CGPath {
    var t = CGAffineTransform(translationX: x, y: y)
    return p.copy(using: &t)!
}
func outline(_ path: CGPath, _ w: CGFloat, _ cap: CGLineCap = .round, _ join: CGLineJoin = .round) -> CGPath {
    path.copy(strokingWithWidth: w, lineCap: cap, lineJoin: join, miterLimit: 6)
}
func mix(_ colors: [Int]) -> [CGColor] { colors.map { color($0) } }
let white = 0xffffff
let black = 0x000000
final class Art {
    let g: CGContext
    let size: Int
    var small: Bool { size <= 32 }
    var tiny: Bool { size <= 16 }
    var s: CGFloat { CGFloat(g.width) / 1024 }
    init(_ pixels: Int) {
        size = pixels
        let k = pixels <= 128 ? 4 : 2
        let n = max(320, pixels * k)
        g = CGContext(
            data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        g.translateBy(x: 0, y: CGFloat(n))
        g.scaleBy(x: CGFloat(n) / 1024, y: -CGFloat(n) / 1024)
        g.setLineCap(.round)
        g.setLineJoin(.round)
    }
    func state(_ body: () -> Void) {
        g.saveGState()
        body()
        g.restoreGState()
    }
    func clip(_ p: CGPath, _ even: Bool = false, _ body: () -> Void) {
        state {
            g.addPath(p)
            g.clip(using: even ? .evenOdd : .winding)
            body()
        }
    }
    func zoom(_ factor: CGFloat, _ x: CGFloat = 512, _ y: CGFloat = 512, _ body: () -> Void) {
        state {
            g.translateBy(x: x, y: y)
            g.scaleBy(x: factor, y: factor)
            g.translateBy(x: -x, y: -y)
            body()
        }
    }
    func fill(_ p: CGPath, _ n: Int, _ a: CGFloat = 1, _ even: Bool = false) {
        g.setFillColor(color(n, a))
        g.addPath(p)
        g.fillPath(using: even ? .evenOdd : .winding)
    }
    func pen(_ p: CGPath, _ w: CGFloat, _ n: Int, _ a: CGFloat = 1) {
        g.setLineWidth(w)
        g.setStrokeColor(color(n, a))
        g.addPath(p)
        g.strokePath()
    }
    func grad(_ cs: [CGColor], _ a: P, _ z: P, _ stops: [CGFloat]? = nil) {
        let gradient = CGGradient(colorsSpace: rgb, colors: cs as CFArray, locations: stops)!
        g.drawLinearGradient(
            gradient, start: a, end: z, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func paint(_ p: CGPath, _ c: [Int], _ a: P? = nil, _ z: P? = nil, _ stops: [CGFloat]? = nil) {
        let r = p.boundingBoxOfPath
        clip(p) { grad(mix(c), a ?? b(r.midX, r.minY), z ?? b(r.midX, r.maxY), stops) }
    }
    func radial(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ colors: [CGColor], _ stops: [CGFloat]? = nil) {
        let c = b(x, y)
        let grad = CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: stops)!
        g.drawRadialGradient(
            grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: r,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ n: Int, _ a: CGFloat) {
        radial(x, y, r, [color(n, a), color(n, a * 0.5), color(n, 0)], [0, 0.43, 1])
    }
    func cast(
        _ p: CGPath, _ dy: CGFloat, _ blur: CGFloat, _ c: Int, _ alpha: CGFloat, _ face: Int = white,
        _ dx: CGFloat = 0, _ even: Bool = false
    ) {
        state {
            g.setShadow(offset: CGSize(width: s * dx, height: -s * dy), blur: s * blur, color: color(c, alpha))
            fill(p, face, 1, even)
        }
    }
    func rim(_ p: CGPath, _ w: CGFloat = 6, _ a: CGFloat = 0.9, _ z: CGFloat = 0.25, _ even: Bool = false) {
        if small { return }
        let r = p.boundingBoxOfPath
        clip(p, even) {
            clip(outline(p, w * 2)) {
                grad(
                    [color(white, a), color(white, 0.19 * a), color(white, 0.04), color(black, z)],
                    b(r.midX - 0.1 * r.width, r.minY), b(r.midX + 0.1 * r.width, r.maxY), [0, 0.34, 0.64, 1])
            }
        }
    }
    func enamel(
        _ p: CGPath, _ colors: [Int], _ side: Int, _ ink: Int, _ depth: CGFloat = 11, _ castY: CGFloat = 22,
        _ blur: CGFloat = 30, _ opacity: CGFloat = 0.45, _ edge: CGFloat = 5
    ) {
        let base = offset(p, 0, depth)
        cast(base, castY, blur, ink, opacity, side)
        if depth > 1 { for y in 1...Int(depth) { fill(offset(p, 0, CGFloat(y)), side) } }
        paint(p, colors)
        rim(p, edge)
    }
    func tileBase(
        _ c: [Int], _ halo: [(CGFloat, CGFloat, CGFloat, Int, CGFloat)], _ spin: CGFloat = 0.13,
        _ reflect: CGFloat = 0.16
    ) {
        let p = tile()
        cast(p, 14, 23, 0x151627, 0.225, c.last!)
        clip(p) {
            grad(mix(c), b(512 - 412 * spin, 100), b(512 + 412 * spin, 924))
            for (x, y, r, col, a) in halo { glow(x, y, r, col, a) }
            if !small {
                pen(p, 31, white, reflect * 0.37)
                clip(outline(p, 16)) {
                    grad(
                        [color(white, 0.68), color(white, 0.15), color(black, 0.065), color(black, 0.24)],
                        b(482, 100), b(548, 924), [0, 0.28, 0.66, 1])
                }
                pen(p, 2, 0x131d39, 0.18)
            }
        }
    }
    func save(_ url: URL) {
        let raw = g.makeImage()!
        let out = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        out.interpolationQuality = .high
        out.draw(raw, in: CGRect(x: 0, y: 0, width: size, height: size))
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, out.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}

// A raised graphite corner catches the white window.
extension Art {
    func pull() {
        tileBase(
            [0xffef68, 0xffd80f, 0xffb400],
            [(157, 122, 615, 0xfffee4, 0.82), (832, 592, 442, 0xffaf00, 0.66), (513, 854, 630, 0xffd714, 0.51)],
            0.58)
        zoom(small ? 1.1 : 1) {
            let p = outline(
                path(327, 293) { p in
                    p.l(567, 293)
                    p.addCurve(to: pt(735, 454), control1: pt(669, 293), control2: pt(735, 352))
                    p.l(735, 698)
                }, tiny ? 146 : 127)
            enamel(p, [0x3b3e49, 0x181a22, 0x0c0d16], 0x191018, 0xa75300, 13, 22, 32, 0.60)
            let magnet = rect(tiny ? 231 : 254, tiny ? 428 : 445, tiny ? 346 : 331, tiny ? 346 : 331, 104)
            enamel(magnet, [0xffffff, 0xf8fbff, 0xe4e8ef], 0xbdb7ad, 0x8c4c00, 13, 28, 31, 0.56, 7)
            clip(magnet) {
                glow(296, 491, 300, 0xffffff, 0.63)
                if !small { pen(magnet, 23, white, 0.36) }
            }
        }
    }
}
func generate() throws {
    let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources")
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let set = temp.appendingPathComponent("AppIcon.iconset")
    try fm.createDirectory(at: set, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }

    for points in [16, 32, 128, 256, 512] {
        for scale in 1...2 {
            let suffix = scale == 1 ? "" : "@2x"
            let url = set.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
            let artwork = Art(points * scale)
            artwork.pull()
            artwork.save(url)
        }
    }
    let icns = temp.appendingPathComponent("AppIcon.icns")
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", set.path, "-o", icns.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }

    let png = set.appendingPathComponent("icon_512x512@2x.png")
    try Data(contentsOf: png).write(to: resources.appendingPathComponent("AppIcon.png"), options: .atomic)
    try Data(contentsOf: icns).write(to: resources.appendingPathComponent("AppIcon.icns"), options: .atomic)
}

try generate()
