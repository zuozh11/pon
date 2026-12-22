import Foundation
import XCTest

@testable import Pull

final class LocalizationTests: XCTestCase {
    private var languages: [String] {
        L10n.resources.localizations.filter { $0 != "Base" }.sorted()
    }

    func testPackagedLanguagesMatchTranslationFolders() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any])
        let declared = try XCTUnwrap(plist["CFBundleLocalizations"] as? [String])
        let folders = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("Sources/WindowIsle/Localization"), includingPropertiesForKeys: nil)
        XCTAssertEqual(declared.sorted(), folders.filter { $0.pathExtension == "lproj" }
            .map { $0.deletingPathExtension().lastPathComponent }.sorted())
        XCTAssertEqual(declared.sorted(), languages)
    }

    private func locale(_ language: String) throws -> Bundle {
        let folder = try XCTUnwrap(L10n.resources.url(forResource: language, withExtension: "lproj"))
        return try XCTUnwrap(Bundle(url: folder))
    }

    private func load(_ table: String, _ language: String) throws -> [String: String] {
        let url = try XCTUnwrap(try locale(language).url(forResource: table, withExtension: "strings"))
        let data = try Data(contentsOf: url)
        let result = try XCTUnwrap(
            try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                as? [String: String])
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(result.count, lines.filter { $0.hasPrefix("\"") }.count, "Duplicate key in \(url)")
        return result
    }

    func testMatchingTablesAndFormatArguments() throws {
        let formatter = try NSRegularExpression(pattern: #"%(?:\d+\$)?(?:@|ld|%|\d*\.?\d*f)"#)
        func tokens(_ text: String) -> [String] {
            let s = text as NSString
            return formatter.matches(in: text, range: .init(location: 0, length: s.length)).map {
                s.substring(with: $0.range)
            }
        }
        for table in ["app", "gestures", "settings"] {
            let en = try load(table, "en")
            XCTAssertFalse(en.isEmpty)
            for language in languages {
                let strings = try load(table, language)
                XCTAssertEqual(Set(en.keys), Set(strings.keys), language)
                for (key, value) in en {
                    let context = "\(language).\(key)"
                    let translated = try XCTUnwrap(strings[key], context)
                    XCTAssertFalse(translated.isEmpty, context)
                    XCTAssertTrue(key.hasPrefix(table + "."), context)
                    XCTAssertEqual(tokens(value), tokens(translated), context)
                    XCTAssertFalse(translated.contains("窗屿") || translated.contains("WindowIsle"), context)
                }
            }
        }
    }

    func testEveryUIKeyIsLocalizable() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/WindowIsle")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil))
        let lookup = try NSRegularExpression(pattern: #"L10n\.text\(\s*"([^"]+)""#)
        var used = Set<String>()
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8) as NSString
            for match in lookup.matches(in: text as String, range: .init(location: 0, length: text.length)) {
                used.insert(text.substring(with: match.range(at: 1)))
            }
        }
        let keys = Set(try ["app", "gestures", "settings"].flatMap { try load($0, "en").keys })
        XCTAssertFalse(used.isEmpty)
        XCTAssertEqual(used.subtracting(keys), [])
        XCTAssertEqual(keys.subtracting(used), [])
    }

    func testLanguagesResolveExamplesAndUserStrings() throws {
        let zh = try locale("zh-Hans")
        let en = try locale("en")
        XCTAssertEqual(L10n.string("settings.pane.home", in: zh), "概览")
        XCTAssertEqual(L10n.string("settings.pane.home", in: en), "Overview")
        XCTAssertEqual(L10n.string("settings.window.title", in: en, arguments: [L10n.brand]), "Pon! Settings")
        XCTAssertEqual(L10n.string("settings.window.title", in: zh, arguments: [L10n.brand]), "Pon! 设置")
        for language in languages {
            let bundle = try locale(language)
            XCTAssertEqual(L10n.string("settings.slider.percent", in: bundle, arguments: [25]), "25%")
            let input = "30% · Project A · %@"
            let title = L10n.string("app.history.undone", in: bundle, arguments: [input])
            XCTAssertTrue(title.contains(input))
        }
    }

    func testLanguageIndependentIdentityAndSliderValues() throws {
        XCTAssertEqual(L10n.brand, "Pon!")
        for language in languages {
            let names = try load("InfoPlist", language)
            XCTAssertEqual(names["CFBundleDisplayName"], L10n.brand)
            XCTAssertEqual(names["CFBundleName"], L10n.brand)
            for table in ["app", "settings", "gestures"] {
                let strings = try load(table, language)
                XCTAssertFalse(strings.values.contains(where: { $0.contains("Pull") }), "\(language).\(table)")
            }
        }
        XCTAssertEqual(Preferences().tint, .pull)
        XCTAssertEqual(SliderUnit.percent.label(0.25), "25%")
        XCTAssertEqual(SliderUnit.milliseconds.label(0.18), "180 ms")
        XCTAssertTrue(SliderUnit.seconds.label(1.25).contains("25"))
        XCTAssertTrue(SliderUnit.points.label(14).hasPrefix("14 "))
        XCTAssertEqual(Set(Action.allCases.map(\.title)).count, Action.allCases.count)
        XCTAssertEqual(Set(Pane.allCases.map(\.title)).count, Pane.allCases.count)
        XCTAssertFalse(Action.allCases.contains { $0.title.hasPrefix("app.action.") })
    }

    func testUpgradePreservesSettingsAndLayoutsWithoutRevivingOldTools() throws {
        let suite = "local.zuozhi.pull.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let data = Data("[]".utf8)
        let source: [String: Any] = [
            "WindowIsle.preferences.v1": [
                "edge": false, "tint": "海蓝", "appearance": "深色", "ignored": ["example.test"], "gap": 12],
            "WindowIsle.layouts.v1": data,
            "WindowIsle.manageLegacy": true,
            "WindowIsle.legacySession.v1": ["items": ["MissionTab"]],
            "WindowIsle.welcome": true,
        ]
        Upgrade.migrate(source, into: defaults)
        let preferences = Preferences.load(defaults)
        XCTAssertEqual(preferences.appearance, .dark)
        XCTAssertEqual(preferences.ignored, ["example.test"])
        XCTAssertEqual(preferences.gap, 12)
        XCTAssertFalse(preferences.edge)
        XCTAssertEqual(preferences.tint, .pull)
        XCTAssertEqual(defaults.data(forKey: Upgrade.legacyLayoutKey), data)
        for key in ["Pull.manageLegacy", "Pull.legacySession.v1", "Pull.welcome"] {
            XCTAssertNil(defaults.object(forKey: key))
        }
        defaults.removeObject(forKey: Upgrade.legacyLayoutKey)
        Upgrade.migrate(source, into: defaults)
        XCTAssertNil(defaults.object(forKey: Upgrade.legacyLayoutKey))
    }

    func testUpgradeKeepsUserAccentAndExistingPullOptions() throws {
        let suite = "local.zuozhi.pull.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = ["WindowIsle.preferences.v1": ["tint": "湖绿"]]
        Upgrade.migrate(source, into: defaults)
        XCTAssertEqual(Preferences.load(defaults).tint, .lagoon)
        defaults.removeObject(forKey: Upgrade.marker)
        defaults.set(["tint": "鸢紫"], forKey: Settings.key)
        Upgrade.migrate(source, into: defaults)
        XCTAssertEqual(Preferences.load(defaults).tint, .iris)
    }
}
