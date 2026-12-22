// Verify only with the pinned public key. No Keychain, signing tools or network needed.
import CryptoKit
import Foundation

func reject(_ reason: String) -> Never {
    FileHandle.standardError.write(Data("Update rejected: \(reason)\n".utf8))
    exit(1)
}

func verify(_ directory: URL) throws {
    let info = try Data(contentsOf: URL(fileURLWithPath: "Resources/Info.plist"))
    guard let values = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any],
        let encoded = values["SUPublicEDKey"] as? String, let raw = Data(base64Encoded: encoded),
        let version = values["CFBundleShortVersionString"] as? String,
        let build = values["CFBundleVersion"] as? String
    else { reject("Info.plist") }
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: raw)
    let feed = try Data(contentsOf: directory.appendingPathComponent("appcast.xml"))
    guard let marker = feed.range(of: Data("<!-- sparkle-signatures:\n".utf8)),
        let block = String(data: feed[marker.lowerBound...], encoding: .utf8),
        let match = block.wholeMatch(
            of: #/<!-- sparkle-signatures:\nedSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)\n-->\n/#),
        Int(match.2) == marker.lowerBound, let signature = Data(base64Encoded: String(match.1)),
        key.isValidSignature(signature, for: feed[..<marker.lowerBound])
    else { reject("appcast signature") }

    let xml = try XMLDocument(data: feed, options: .nodeLoadExternalEntitiesNever)
    let name = "Pon-\(version)-arm64.zip"
    let expected = "https://github.com/zuozh11/pon/releases/download/v\(version)/\(name)"
    func field(_ path: String) throws -> String? {
        let nodes = try xml.nodes(forXPath: "/rss/channel/" + path)
        return nodes.count == 1 ? nodes.first?.stringValue : nil
    }
    guard try field("sparkle:bundleIdentifier") == "local.zuozhi.Pull",
        try field("item/sparkle:version") == build,
        try field("item/sparkle:shortVersionString") == version,
        try field("item/enclosure/@url") == expected,
        let base64 = try field("item/enclosure/@sparkle:edSignature"),
        let archiveSignature = Data(base64Encoded: base64)
    else { reject("appcast metadata") }
    let archive = try Data(contentsOf: directory.appendingPathComponent(name))
    guard try field("item/enclosure/@length") == String(archive.count),
        key.isValidSignature(archiveSignature, for: archive)
    else { reject("archive signature") }
    print("Verified appcast.xml and \(name) (\(build))")
}

do {
    try verify(URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "out"))
} catch {
    reject(error.localizedDescription)
}
