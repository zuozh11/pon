import Foundation

/// Native application bundles and command-line builds use the same three tables.
/// The first component of a semantic key is its .strings file name.
enum L10n {
    static let brand = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "WindowIsle"

    static let resources: Bundle = {
        if Bundle.main.bundleURL.pathExtension == "app" { return .main }
        return .module
    }()

    static func text(_ key: String, _ arguments: CVarArg...) -> String {
        string(key, in: resources, arguments: arguments)
    }

    static func string(_ key: String, in bundle: Bundle, arguments: [CVarArg] = []) -> String {
        let table = String(key.prefix { $0 != "." })
        let value = bundle.localizedString(forKey: key, value: nil, table: table)
        guard !arguments.isEmpty else { return value }
        return String(format: value, locale: Locale.current, arguments: arguments)
    }
}
