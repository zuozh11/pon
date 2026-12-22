import SwiftUI

// Supply SwiftPM's resource accessor without building or starting the app.
extension Bundle {
    static let module = Bundle(path: "Sources/Pon/Localization/zh-Hans.lproj")!
}

@main
struct Render {
    let demo: WindowDemo
    let captions: [String]
    let changes: [Double]

    init(_ name: String) {
        let topic: WindowDemo.Topic
        switch name {
        case "resize-together":
            topic = .handle
            captions = ["把两个窗口靠在一起", "指向接缝中间的白色把手", "拖动把手调整两边的大小"]
            changes = [0.4, 0.59]
        case "switch-windows":
            topic = .commandTab
            captions = ["按住 ⌘Tab 打开调度中心", "指向想切换的窗口", "松开 ⌘ 切换窗口"]
            changes = [0.32, 0.85]
        default: fatalError("Unknown demo: \(name)")
        }
        demo = WindowDemo(topic: topic, options: Preferences())
    }

    @MainActor private func stage(_ progress: Double) -> some View {
        let sample = demo.frame(progress)
        return StudioArtwork(pane: demo.pane, scene: sample.scene, options: sample.options, grabbing: false)
            .scaleEffect(504.0 / 640)
            .frame(width: 504, height: 240)
            .overlay(alignment: .bottom) {
                StudioKeystrokes(keys: demo.keys(at: progress, scene: sample.scene))
            }
            .background(Color(white: 0.09))
    }

    @MainActor func scene(_ time: Double, reset: Double) -> some View {
        let step = reset >= 0.5 ? 0 : changes.filter { time >= $0 }.count
        return VStack(spacing: 0) {
            stage(time)
                .overlay {
                    // Wipe only the stage so the caption stays readable through the loop.
                    if reset > 0 {
                        let fraction = reset * reset * (3 - 2 * reset)
                        stage(0)
                            .mask(alignment: .leading) {
                                Rectangle().frame(width: 504 * fraction)
                            }
                    }
                }
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    ForEach(0..<3) { i in
                        Capsule().fill(i == step ? Tint.pon.fill : .white.opacity(0.28))
                            .frame(width: 13, height: 4)
                    }
                }
                Text(verbatim: captions[step]).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 504, height: 48)
            .background(Color(white: 0.09))
        }
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "zh-Hans"))
    }

    @MainActor static func main() {
        let film = Render(CommandLine.arguments[1])
        let width = 840
        let height = 480
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        let scale = CGFloat(width) / 504
        context.scaleBy(x: scale, y: scale)
        let duration = Int(20 * film.demo.topic.seconds)
        for tick in -9...(duration + 26) {
            autoreleasepool {
                let time = min(1, Double(max(0, tick)) / Double(duration))
                let reset = Double(max(0, tick - duration - 17)) / 9
                let renderer = ImageRenderer(content: film.scene(time, reset: reset))
                renderer.scale = scale
                renderer.render(rasterizationScale: scale) { _, draw in draw(context) }
                FileHandle.standardOutput.write(Data(bytes: context.data!, count: width * height * 4))
            }
        }
    }
}
