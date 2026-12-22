import Foundation
import XCTest
@testable import Pull

final class FeedbackComposerTests: XCTestCase {
    func testDraftKeepsUnicodeAndLineBreaksWithoutIntroducingMoreHeaders() throws {
        let summary = "屏幕 2 + 外接\r\nA&B? C#D = 50%\n⌘Tab&cc=another@example.com"
        let draft = FeedbackDraft(version: "1.2.3", summary: summary)
        let url = try XCTUnwrap(draft.mailURL)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "mailto")
        XCTAssertEqual(parts.path, FeedbackDraft.recipient)
        XCTAssertNil(parts.fragment)
        XCTAssertEqual(parts.queryItems?.map(\.name), ["subject", "body"])
        XCTAssertEqual(parts.queryItems?.first?.value, draft.subject)
        XCTAssertTrue(draft.subject.contains("Pon! 1.2.3"))
        XCTAssertFalse(url.absoluteString.contains("+"))
        let normalized = try XCTUnwrap(parts.queryItems?.last?.value).replacingOccurrences(of: "\r\n", with: "\n")
        XCTAssertTrue(normalized.hasSuffix(summary.replacingOccurrences(of: "\r\n", with: "\n")))
        XCTAssertEqual(FeedbackDraft.issue.query, "template=bug_report.yml")
    }

    func testLocalizedReportIsCompleteBeyondTwoKilobytes() throws {
        for (language, title, firstSection, diagnostics) in [
            ("zh-Hans", "[Pon! 1.3.0] 问题反馈", "【问题简述】", "【环境与硬件】"),
            ("en", "[Pon! 1.3.0] Bug report", "[Summary]", "[System & hardware]")
        ] {
            let folder = try XCTUnwrap(L10n.resources.url(forResource: language, withExtension: "lproj"))
            let summary = diagnostics + "\n" + String(repeating: "显示器 3840 × 2160 · 2x · 60Hz\n", count: 36)
            let draft = FeedbackDraft(version: "1.3.0", summary: summary, language: try XCTUnwrap(Bundle(url: folder)))
            XCTAssertEqual(draft.subject, title)
            XCTAssertTrue(draft.body.hasPrefix(firstSection))
            XCTAssertTrue(draft.body.hasSuffix("──────\n\n" + summary))
            XCTAssertFalse(draft.body.contains("1. "))
            let url = try XCTUnwrap(draft.mailURL)
            XCTAssertGreaterThan(url.absoluteString.utf8.count, 2000)
            let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            XCTAssertEqual(parts.path, FeedbackDraft.recipient)
            XCTAssertEqual(parts.queryItems?.first?.value, title)
            XCTAssertEqual(parts.queryItems?.last?.value?.replacingOccurrences(of: "\r\n", with: "\n"), draft.body)
        }
    }

    func testTemporaryAttachmentIsPrivateAndReleasedWithComposer() throws {
        var file: FeedbackAttachment? = try FeedbackAttachment(events: "Example event")
        let url = try XCTUnwrap(file?.url)
        let directory = url.deletingLastPathComponent()
        XCTAssertEqual(url.pathExtension, "txt")
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Example event")
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
        file = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }
}
