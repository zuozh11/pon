import SwiftUI

// Supply SwiftPM's resource accessor without building or starting the app.
extension Bundle {
    static let module = Bundle(path: "Sources/WindowIsle/Localization/zh-Hans.lproj")!
}

@main
struct Render {
    let kind: DemoKind
    let captions: [String]
    let changes: [Double]
    let end: Double

    init(_ name: String) {
        end = name == "shake-layout" ? 1.10 : 1
        switch name {
        case "pair-windows":
            kind = .partner
            captions = ["按住 ⌃，从窗口中央拖到边缘", "别松手，按 Tab 选同屏搭档", "松开鼠标，两窗一起就位"]
            changes = [0.45, 0.745]
        case "shake-layout":
            kind = .shake
            captions = ["拖住标题栏，左右轻摇", "滑到左边的格子，松手", "只剩一格一窗，自动补齐"]
            changes = [0.49, 0.90]
        case "resize-together":
            kind = .divider
            captions = ["把指针移到两窗接缝中间", "拖动白条", "两扇窗同步调整大小"]
            changes = [0.29, 0.80]
        case "switch-windows":
            kind = .overview
            captions = ["轻按 ⌘ Tab 快切，长按展开", "在调度中心选中相册", "松开 ⌘，回到相册"]
            changes = [0.32, 0.735]
        case "restore-layout":
            kind = .layout
            captions = ["收藏当前布局", "窗口挪乱了", "从菜单栏点「工作」恢复布局"]
            changes = [0.32, 0.55]
        default: fatalError("Unknown film")
        }
    }

    @MainActor func scene(_ time: Double, reset: Double) -> some View {
        let step = reset >= 0.5 ? 0 : changes.filter { time >= $0 }.count
        return VStack(spacing: 0) {
            FeatureFilm(kind: kind, progress: time, options: Preferences())
                .frame(width: 504, height: 240)
                .overlay {
                    // Wipe only the stage so the caption stays readable through the loop.
                    if reset > 0 {
                        let fraction = reset * reset * (3 - 2 * reset)
                        FeatureFilm(kind: kind, progress: 0, options: Preferences())
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: 504 * fraction)
                            }
                    }
                }
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    ForEach(0..<3) { i in
                        Capsule().fill(i == step ? Tint.pull.fill : .white.opacity(0.28))
                            .frame(width: 13, height: 4)
                    }
                }
                Text(verbatim: captions[step]).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 504, height: 48)
            .background(Color(white: 0.09))
        }
        .environment(\.colorScheme, kind == .divider || kind == .overview ? .dark : .light)
        .environment(\.locale, Locale(identifier: "zh-Hans"))
    }

    @MainActor static func main() {
        let film = Render(CommandLine.arguments[1])
        let width = 840, height = 480
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let scale = CGFloat(width) / 504
        context.scaleBy(x: scale, y: scale)
        let duration = Int(80 * film.end)
        for tick in -9...(duration + 26) {
            autoreleasepool {
                let time = min(film.end, Double(max(0, tick)) / 80)
                let reset = Double(max(0, tick - duration - 17)) / 9
                let renderer = ImageRenderer(content: film.scene(time, reset: reset))
                renderer.scale = scale
                renderer.render(rasterizationScale: scale) { _, draw in draw(context) }
                FileHandle.standardOutput.write(Data(bytes: context.data!, count: width * height * 4))
            }
        }
    }
}
