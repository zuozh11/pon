// Regenerate both WindowIsle assets on macOS with swift Scripts/DrawIcon.swift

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

final class Icon {
    let g: CGContext
    let small: Bool
    let size: Int

    init(_ size: Int) {
        self.size = size
        small = size <= 32
        let n = max(256, size)
        g = CGContext(
            data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        g.translateBy(x: 0, y: CGFloat(n))
        g.scaleBy(x: CGFloat(n) / 1024, y: -CGFloat(n) / 1024)
    }

    func state(_ block: () -> Void) {
        g.saveGState()
        block()
        g.restoreGState()
    }

    func clip(_ path: CGPath, _ block: () -> Void) {
        state {
            g.addPath(path)
            g.clip()
            block()
        }
    }

    func gradient(_ colors: [CGColor], _ a: P, _ b: P) {
        g.drawLinearGradient(
            CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!, start: a, end: b,
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ n: Int, _ a: CGFloat) {
        let center = pt(x, y)
        g.drawRadialGradient(
            CGGradient(colorsSpace: rgb, colors: [color(n, a), color(n, 0)] as CFArray, locations: nil)!,
            startCenter: center, startRadius: 0, endCenter: center, endRadius: r, options: [])
    }

    func fill(_ path: CGPath, _ color: CGColor) {
        g.addPath(path)
        g.setFillColor(color)
        g.fillPath()
    }

    func stroke(_ path: CGPath, _ w: CGFloat, _ color: CGColor) {
        g.setStrokeColor(color)
        g.setLineWidth(w)
        g.addPath(path)
        g.strokePath()
    }

    func shadow(_ path: CGPath, _ y: CGFloat, _ blur: CGFloat, _ color: CGColor, _ base: CGColor) {
        state {
            let s = CGFloat(g.width) / 1024
            g.setShadow(offset: CGSize(width: 0, height: -y * s), blur: blur * s, color: color)
            fill(path, base)
        }
    }

    func surface() {
        let p = tile()
        shadow(p, 12, 24, color(0x07102a, 0.26), color(0x1138a4))
        clip(p) {
            gradient(
                [color(0x009aff), color(0x064ce8), color(0x2527b6), color(0x0d135f)], pt(390, 110),
                pt(646, 940))
            glow(200, 190, 540, 0x73faff, 0.68)
            glow(900, 330, 520, 0x442afa, 0.35)
            glow(190, 840, 470, 0x026cff, 0.74)
            stroke(p, 16, color(0x92eeff, 0.10))
            state {
                g.addPath(p)
                g.setLineWidth(10)
                g.replacePathWithStrokedPath()
                g.clip()
                gradient(
                    [color(0xffffff, 0.7), color(0x89abff, 0.14), color(0x061149, 0.47)], pt(512, 100),
                    pt(512, 916))
            }
        }
    }

    func sun(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) {
        let p = rect(x - r, y - r, 2 * r, 2 * r, r)
        glow(x, y, 2 * r, 0xffd171, 0.32)
        shadow(p, 10, 24, color(0xc45813, 0.37), color(0xffffff))
        clip(p) {
            gradient(
                [color(small ? 0xffc34a : 0xffec8a), color(0xffab35), color(0xff5f25)],
                pt(x - r * 0.22, y - r), pt(x + r * 0.2, y + r))
            stroke(p, 7, color(0xfffdd2, 0.65))
        }
    }

    func window(_ pane: CGPath) {
        let b = pane.boundingBoxOfPath
        shadow(pane, 26, 43, color(0x031069, 0.68), color(0x7fe2ff))
        clip(pane) {
            gradient(
                [color(0xffffff), color(0x7fe2ff)], pt(b.minX, b.minY), pt(b.midX, b.minY + 0.86 * b.height))
            glow(b.midX, b.minY + 200, 220, 0xffffff, 0.58)
            glow(b.maxX, b.minY + 100, 160, 0x54ddff, 0.28)
            if b.midX < 512 {
                sun(b.midX, size == 16 ? 421 : 461, small ? 100 : 90)
            }
            ocean()
            if !small {
                stroke(pane, 21, color(0xdcffff, 0.17))
                stroke(pane, 7, color(0xffffff, 0.79))
            }
            if size > 16 {
                let radius: CGFloat = size <= 64 ? 17 : 13
                for i in 0...2 {
                    let x = b.minX + (small ? 48 : 65) + CGFloat(i) * (small ? 64 : size == 64 ? 49 : 40)
                    let y = b.minY + (small ? 48 : 66)
                    fill(
                        rect(x - radius, y - radius, 2 * radius, 2 * radius, radius),
                        color(0x1984eb))
                }
            }
        }
    }

    // Both panes look out onto the same continuous series of curves.
    func ocean() {
        func wave(_ start: CGFloat, _ control1: P, _ control2: P, _ end: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.move(to: pt(192, start))
            path.addCurve(to: pt(832, end), control1: control1, control2: control2)
            path.addLine(to: pt(832, 820))
            path.addLine(to: pt(192, 820))
            path.closeSubpath()
            return path
        }
        let island = wave(502, pt(482, 501), pt(506, 748), 649)
        clip(island) {
            gradient([color(0x1f9fff), color(0x2215a8)], pt(209, 489), pt(572, 788))
        }
        let crest = wave(642, pt(524, 649), pt(573, 423), 437)
        shadow(crest, 8, 28, color(0x0728bb, 0.34), color(0x1450fd))
        clip(crest) {
            gradient([color(0x39fffa), color(0x00c9ff), color(0x164aff)], pt(682, 416), pt(754, 808))
            stroke(crest, 7, color(0xb5ffff, 0.62))
        }
        if !small {
            let swell = wave(752, pt(548, 768), pt(645, 507), 517)
            clip(swell) {
                gradient([color(0x099cfc, 0.28), color(0x2246ff, 0.5)], pt(700, 480), pt(758, 780))
                stroke(swell, 4, color(0xd0faff, 0.36))
            }
        }
    }

    func draw() -> CGImage {
        surface()
        // At 16 and 32 px, widen the center gap so the panes stay separate.
        if size == 16 {
            window(rect(192, 192, 256, 512, 64))
            window(rect(576, 320, 256, 512, 64))
        } else if small {
            window(rect(192, 224, 288, 480, 64))
            window(rect(544, 320, 288, 480, 64))
        } else {
            window(rect(209, 236, 282, 480, 64))
            window(rect(533, 308, 282, 480, 64))
        }
        let image = g.makeImage()!
        guard g.width > size else { return image }
        let output = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        output.interpolationQuality = .high
        output.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        return output.makeImage()!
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
            let dest = CGImageDestinationCreateWithURL(
                url as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, Icon(points * scale).draw(), nil)
            precondition(CGImageDestinationFinalize(dest))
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
