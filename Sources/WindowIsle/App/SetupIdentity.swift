import Foundation
import Security

/// The local transition build can have the same designated requirement as
/// EdgeIsland. Report the running process's identity without opening a keychain.
enum SetupIdentity {
    static let usesLegacyID = Bundle.main.bundleIdentifier == Upgrade.oldDomain

    static var explanation: String {
        usesLegacyID
            ? L10n.text("settings.setup.identity.legacy")
            : L10n.text("settings.setup.identity.current", L10n.brand)
    }

    static let signer: String? = {
        var live: SecCode?
        var disk: SecStaticCode?
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySelf([], &live) == errSecSuccess, let live,
            SecCodeCopyStaticCode(live, [], &disk) == errSecSuccess, let disk,
            SecCodeCopySigningInformation(disk, flags, &information) == errSecSuccess,
            let certificates = (information as NSDictionary?)?[kSecCodeInfoCertificates] as? [SecCertificate],
            let leaf = certificates.first
        else { return nil }
        return SecCertificateCopySubjectSummary(leaf) as String?
    }()
}
