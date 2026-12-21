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
}
