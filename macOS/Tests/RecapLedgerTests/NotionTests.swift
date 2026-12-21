import XCTest

@testable import RecapLedger

final class NotionTests: XCTestCase {
  func testCallbackBinding() async throws {
    try await MainActor.run {
      let base = "org.recapledger.desktop://notion/callback?state=abc&ticket=test"
      XCTAssertEqual(try NotionLogin.ticket(URL(string: base)!, state: "abc"), "test")
      for bad in [
        base + "&state=abc", base + "&ticket=again", base + "&error=denied",
        base.replacingOccurrences(of: "abc", with: "different"),
        base.replacingOccurrences(of: "notion/", with: "other/"),
        base.replacingOccurrences(of: "org.recapledger.desktop:", with: "https:"),
      ] {
        XCTAssertThrowsError(try NotionLogin.ticket(URL(string: bad)!, state: "abc"))
      }
      XCTAssertEqual(NotionLogin.random().count, 43)
      XCTAssertNotEqual(NotionLogin.random(), NotionLogin.random())
    }
  }

  func testPickerOnlyShowsLivePages() {
    var page: [String: Any] = [
      "object": "page", "id": UUID().uuidString,
      "properties": [
        "Name": ["type": "title", "title": [["plain_text": "Field "], ["plain_text": "notes"]]]
      ],
    ]
    XCTAssertEqual(NotionAPI.page(page)?.name, "Field notes")
    page["in_trash"] = true
    XCTAssertNil(NotionAPI.page(page))
    page["in_trash"] = false
    page["object"] = "data_source"
    XCTAssertNil(NotionAPI.page(page))
  }

  func testNoCredentialInSettings() throws {
    let text = String(decoding: try JSONEncoder().encode(Settings()), as: UTF8.self)
    XCTAssertFalse(text.contains("access_token"))
    XCTAssertFalse(text.contains("refresh_token"))
  }

  func testIntervalAndExportSummaries() {
    XCTAssertEqual(Settings.describeInterval(15), "Every 15 min")
    XCTAssertEqual(Settings.describeInterval(60), "Every hour")
    XCTAssertEqual(Settings.describeInterval(360), "Every 6 hours")
    XCTAssertEqual(Settings.describeInterval(1440), "Daily")

    var cfg = Settings()
    XCTAssertEqual(cfg.activeExportCount, 0)
    XCTAssertEqual(cfg.activeExportSummary, "Local archive only")
    XCTAssertTrue(cfg.isValidTimeZone)

    cfg.formats = ["markdown", "html"]
    cfg.notion = true
    XCTAssertEqual(cfg.activeExportCount, 3)
    XCTAssertEqual(cfg.activeExportSummary, "Markdown / Obsidian, HTML, Notion")

    cfg.zone = "Not/A_Zone"
    XCTAssertFalse(cfg.isValidTimeZone)
  }

  func testRecapAndDigestFormatting() {
    let first = Capture.sample[0]
    let md = first.markdownDocument
    XCTAssertTrue(md.contains("# Studio lighting and sound"))
    XCTAssertTrue(md.contains("## Key Points"))
    XCTAssertTrue(md.contains("## Possible Follow-ups"))
    XCTAssertTrue(md.contains("#Studio"))

    XCTAssertEqual(RecapFormat.monthLabel("2026-05"), "May 2026")
    XCTAssertEqual(RecapFormat.weekRangeLabel("2026-05-18"), "18–24 May 2026")

    let digest = RecapFormat.digestMarkdown(
      title: "18–24 May 2026", items: [first], topTags: [("Studio", 1)])
    XCTAssertTrue(digest.contains("# Recap Digest — 18–24 May 2026"))
    XCTAssertTrue(digest.contains("Studio lighting and sound"))
  }

  func testReportParserSummarizesJSON() {
    let raw = #"{"ok":true,"integrity":"ok","captures":9,"issues":[],"bytes":4096}"#
    let parsed = ReportParser.summarize(raw)
    XCTAssertEqual(parsed.statusOK, true)
    XCTAssertTrue(parsed.entries.contains(where: { $0.label == "Captures" && $0.value == "9" }))
    XCTAssertTrue(parsed.entries.contains(where: { $0.label == "Issues" && $0.value == "None" }))
  }
}
