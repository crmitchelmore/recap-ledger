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

  func testSettingsDecodesLegacyPayloadWithoutStaleAlerts() throws {
    let legacy = #"{"interval":180,"enabled":true,"formats":["markdown"]}"#
    let decoded = try JSONDecoder().decode(Settings.self, from: Data(legacy.utf8))
    XCTAssertEqual(decoded.interval, 180)
    XCTAssertEqual(decoded.staleAlerts, true)
    XCTAssertEqual(decoded.formats, ["markdown"])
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
    XCTAssertTrue(md.contains("### Lighting"))
    XCTAssertTrue(md.contains("### Acoustics & Gear"))
    XCTAssertTrue(md.contains("## Possible Follow-ups"))
    XCTAssertTrue(md.contains("#Studio"))
    XCTAssertTrue(first.ungroupedPoints.isEmpty)

    XCTAssertEqual(RecapFormat.monthLabel("2026-05"), "May 2026")
    XCTAssertEqual(RecapFormat.weekRangeLabel("2026-05-18"), "18–24 May 2026")

    let digest = RecapFormat.digestMarkdown(
      title: "18–24 May 2026", items: [first], topTags: [("Studio", 1)])
    XCTAssertTrue(digest.contains("# Recap Digest — 18–24 May 2026"))
    XCTAssertTrue(digest.contains("Studio lighting and sound"))
  }

  func testCaptureDecodesStructuredSectionsFromBackendJSON() throws {
    let raw = """
      {"id":"abc","title":"Weekly sync","summary":"Summary text","local_start":"2026-05-24T10:00:00+01:00","duration":600,"sections":[["Decisions",["Ship Friday"]],["Next Steps",["Write notes"]]],"points":["Ship Friday","Write notes","Extra note"],"tags":["Work"]}
      """
    let decoded = try JSONDecoder().decode(Capture.self, from: Data(raw.utf8))
    XCTAssertEqual(decoded.sections.count, 2)
    XCTAssertEqual(decoded.sections[0].title, "Decisions")
    XCTAssertEqual(decoded.sections[0].points, ["Ship Friday"])
    XCTAssertEqual(decoded.ungroupedPoints, ["Extra note"])
  }

  func testReportParserSummarizesJSON() {
    let raw = #"{"ok":true,"integrity":"ok","captures":9,"issues":[],"bytes":4096}"#
    let parsed = ReportParser.summarize(raw)
    XCTAssertEqual(parsed.statusOK, true)
    XCTAssertTrue(parsed.entries.contains(where: { $0.label == "Captures" && $0.value == "9" }))
    XCTAssertTrue(parsed.entries.contains(where: { $0.label == "Issues" && $0.value == "None" }))
  }

  func testDiagnosticsSummaryTranslatesDoctorJSON() {
    let fdaMissing = """
      {"ok":false,"python":"3.14.8","sqlite":"3.54.1","london_tz":true,"tls_ca_available":true,"source_access":"full_disk_access_required","state_exists":true,"state_private":true,"archive_exists":true,"archive_version":5,"archive_zone":"Europe/London","integrity":"ok","interrupted_write":false,"blocked":0,"issues":["Grant Full Disk Access"]}
      """
    let parsed = DiagnosticsSummary.parse(fdaMissing)
    XCTAssertFalse(parsed.overallOK)
    XCTAssertEqual(parsed.headline, "1 check needs attention")
    XCTAssertEqual(parsed.checks.first?.action, .openFullDiskAccess)
    XCTAssertEqual(parsed.checks.first?.status, .warning)
    XCTAssertTrue(parsed.checks.contains(where: { $0.id == "archive" && $0.status == .ok }))

    let managedPerms = MacPermissions.check(managed: true)
    XCTAssertEqual(managedPerms.fullDiskAccess, .managedByWorker)
    XCTAssertFalse(managedPerms.needsAttention)
    let managedDiag = DiagnosticsSummary.parse(fdaMissing, permissions: managedPerms)
    XCTAssertTrue(managedDiag.overallOK)
    XCTAssertEqual(managedDiag.checks.first?.status, .ok)
  }

  func testPermissionsProbeHandlesTempFolderAndMissingPath() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "recap-perm-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    XCTAssertEqual(MacPermissions.probeCustomSource(path: tmp.path), .accessibleNoStore)
    let storeFile = tmp.appendingPathComponent(MacPermissions.storeFilename)
    try Data("SQLite format 3\0".utf8).write(to: storeFile)
    XCTAssertEqual(MacPermissions.probeCustomSource(path: tmp.path), .ready(storeCount: 1))
    XCTAssertEqual(
      MacPermissions.probeCustomSource(path: tmp.appendingPathComponent("missing").path),
      .notFound)
  }
}
