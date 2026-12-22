import XCTest
@testable import Pull

@MainActor
final class SupportReportTests: XCTestCase {
    private func report(_ settings: Settings, _ language: String, extra: Int = 0, supported: Bool = true) throws -> String {
        let url = try XCTUnwrap(L10n.resources.url(forResource: language, withExtension: "lproj"))
        let bundle = try XCTUnwrap(Bundle(url: url))
        let hardware = SupportReport.Hardware(model: "Mac16,7", chip: "Apple M4 Pro", cores: 14,
                                              memoryBytes: 24 * 1_073_741_824, build: "24F74",
                                              input: language == "en" ? "USB mouse" : "USB 鼠标")
        let status = SupportReport.service(settings, bundle, windowNumbers: supported, dock: supported)
        return SupportReport(options: settings.options, status: status, bundle: bundle, hardware: hardware, displays: [
            .init(builtIn: false, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), scale: 2,
                  usable: CGRect(x: 0, y: 25, width: 2560, height: 1415),
                  pixels: CGSize(width: 5120, height: 2880), nominalHz: 59.94, maximumFPS: 60),
            .init(builtIn: true, frame: CGRect(x: -1512, y: 280, width: 1512, height: 982), scale: 2,
                  nominalHz: 0, maximumFPS: 120)
        ], total: 2 + extra).summary
    }

    func testLocalizedDoubleDisplaySummaryKeepsSettingsAndGroupsCompact() throws {
        let settings = Settings(defaults: nil)
        settings.trusted = true
        settings.capture = true
        settings.mouseReady = true
        settings.keysReady = true
        settings.options.dragModifiers = [.control, .option]
        settings.options.islandMode = .choose

        let zh = try report(settings, "zh-Hans")
        let en = try report(settings, "en")
        for text in [zh, en] {
            XCTAssertTrue(text.contains("Pon! "))
            XCTAssertTrue(text.contains("macOS "))
            XCTAssertTrue(text.contains("Apple M4 Pro"))
            XCTAssertTrue(text.contains("Mac16,7"))
            XCTAssertTrue(text.contains("24F74"))
            XCTAssertTrue(text.contains("24 GB"))
            XCTAssertTrue(text.contains("2560×1440 pt (0,0) · @2x"))
            XCTAssertTrue(text.contains("2560×1415 pt (0,25)"))
            XCTAssertTrue(text.contains("5120×2880 px"))
            XCTAssertTrue(text.contains("59.94 Hz"))
            XCTAssertTrue(text.contains("120 fps"))
            XCTAssertFalse(text.contains("0 Hz"))
            XCTAssertTrue(text.contains("1512×982 pt (-1512,280)"))
            XCTAssertTrue(text.contains("⌃⌥"))
            XCTAssertTrue(text.contains("10 pt"))
            XCTAssertEqual(text.components(separatedBy: "\n\n").count, 4)
            XCTAssertFalse(text.contains("settings.diagnostics."))
            XCTAssertFalse(text.contains("   "))
        }
        XCTAssertTrue(zh.hasPrefix("【环境与硬件】\n"))
        XCTAssertTrue(en.hasPrefix("[System & hardware]\n"))
        XCTAssertFalse(zh.contains("安全输入"))
        XCTAssertFalse(en.contains("Secure Input"))
        XCTAssertTrue(zh.contains("主屏 外接"))
        XCTAssertTrue(zh.contains("手动补位"))
        XCTAssertTrue(zh.contains("遮挡优先"))
        XCTAssertTrue(en.contains("Main External"))
        XCTAssertTrue(en.contains("Manual fill"))
        XCTAssertTrue(en.contains("covered first"))
        XCTAssertLessThan(zh.count, 520)
        XCTAssertLessThan(en.count, 740)
    }

    func testUnavailableHardwareFieldsAreOmitted() throws {
        let url = try XCTUnwrap(L10n.resources.url(forResource: "en", withExtension: "lproj"))
        let report = SupportReport(options: Preferences(), status: ["Running"], bundle: try XCTUnwrap(Bundle(url: url)),
                                   hardware: .init(), displays: [.init(builtIn: true,
                                      frame: CGRect(x: 0, y: 0, width: 1080, height: 1920), scale: 1,
                                      nominalHz: 0, maximumFPS: 0, rotation: 90, mirrored: true)], total: 1).summary
        XCTAssertTrue(report.contains("90° · Mirrored"))
        for missing in [" GB", " CPU", " Hz", " fps", "Input devices", "Mode  ", "Usable  "] {
            XCTAssertFalse(report.contains(missing))
        }
    }

    func testReportsOnlyAllowlistedDiagnosticsWhenRuntimeFails() throws {
        let settings = Settings(defaults: nil)
        let secret = "/Users/confidential-user/private-title"
        settings.takeoverError = secret
        settings.loginError = secret
        settings.legacySummary = secret
        settings.recentAction = secret
        settings.undoTitle = secret
        settings.options.ignored = [secret]
        settings.options.commandTab = false
        settings.secure = true
        let text = try report(settings, "zh-Hans", extra: 4, supported: false)
        XCTAssertFalse(text.contains("private-title"))
        XCTAssertFalse(text.contains("/Users/"))
        XCTAssertTrue(text.contains("另有 4 块屏幕"))
        XCTAssertTrue(text.contains("系统安全输入已启用"))
        XCTAssertTrue(text.contains("已暂停冲突服务"))
        XCTAssertTrue(text.contains("窗口识别不可用"))
        XCTAssertTrue(text.contains("⌘Tab 系统默认"))
        XCTAssertFalse(text.contains("景深"))
        XCTAssertFalse(text.contains("备用入口"))
        settings.takeoverError = nil
        settings.trusted = true
        settings.keysReady = true
        settings.secure = false
        settings.options.commandTab = true
        let en = try report(settings, "en", supported: false)
        XCTAssertTrue(en.contains("Mouse listener unavailable"))
        XCTAssertFalse(en.contains("Keyboard listener unavailable"))
        XCTAssertTrue(en.contains("Mission Control fallback"))
        XCTAssertFalse(en.contains("private-title"))
    }
}
