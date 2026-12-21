import Foundation
import Security

struct NotionGrant: Codable {
  var access_token: String
  var refresh_token: String?
  var workspace_name: String?
  var workspace_id: String?
  var expires_in: Int?
  var expires: Date?
  var binding: String?
}

struct NotionPage: Identifiable, Hashable {
  let id: String
  let name: String
  var detail: String { String(id.suffix(8)) }
}

enum NotionIssue: LocalizedError {
  case setup, invalid, expired, access, unavailable, keychain, cancelled, missing
  var errorDescription: String? {
    switch self {
    case .setup:
      return "One-click browser sign-in isn’t active on this build yet. Connect below using a Notion internal integration token."
    case .invalid: return "Notion returned an unexpected response. Please reconnect."
    case .expired: return "Notion access expired. Reconnect to continue."
    case .access: return "This page is unavailable. Share it with your connection and refresh."
    case .unavailable: return "Couldn’t reach Notion. Check your connection and retry."
    case .keychain: return "Allow access to the login keychain, then try again."
    case .cancelled: return "Sign-in cancelled. Your previous settings are unchanged."
    case .missing: return "Connect Notion, choose a page and save your settings."
    }
  }
}

// The app owns only this entry. Leave the CLI's generic password alone.
enum GrantStore {
  static let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "org.recapledger.desktop.notion",
    kSecAttrAccount as String: "primary", kSecAttrSynchronizable as String: false,
  ]
  static func read() throws -> NotionGrant? {
    var attrs = query
    attrs[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(attrs as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data,
      let grant = try? JSONDecoder().decode(NotionGrant.self, from: data)
    else { throw NotionIssue.keychain }
    return grant
  }
  static func save(_ grant: NotionGrant) throws {
    let data = try JSONEncoder().encode(grant)
    let change = [kSecValueData as String: data]
    var status = SecItemUpdate(query as CFDictionary, change as CFDictionary)
    if status == errSecItemNotFound {
      var attrs = query
      attrs[kSecValueData as String] = data
      attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(attrs as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw NotionIssue.keychain }
  }
  static func remove() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw NotionIssue.keychain
    }
  }
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

actor NotionAPI {
  static let shared = NotionAPI()
  static let broker = "https://recap-ledger-auth.vercel.app/api/"
  private let session = URLSession(
    configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
  private var rotating: Task<NotionGrant, Error>?
  private var changing = false

  private func request(_ address: String, token: String? = nil, body: [String: Any]? = nil)
    async throws -> Data
  {
    guard let url = URL(string: address) else { throw NotionIssue.invalid }
    var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 22)
    req.httpShouldHandleCookies = false
    if let token {
      guard address.hasPrefix("https://api.notion.com/v1/"), !token.isEmpty,
        token.utf8.count <= 4096,
        token.utf8.allSatisfy({ 33...126 ~= $0 })
      else { throw NotionIssue.invalid }
      req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      req.setValue("2026-03-11", forHTTPHeaderField: "Notion-Version")
    }
    if let body {
      req.httpMethod = "POST"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let pair: (Data, URLResponse)
    do { pair = try await session.data(for: req) } catch { throw NotionIssue.unavailable }
    guard let reply = pair.1 as? HTTPURLResponse, pair.0.count <= 16_777_216 else {
      throw NotionIssue.invalid
    }
    switch reply.statusCode {
    case 200...299: return pair.0
    case 401: throw NotionIssue.expired
    case 403, 404: throw NotionIssue.access
    case 503 where token == nil: throw NotionIssue.setup
    case 400 where token == nil: throw NotionIssue.expired
    default: throw NotionIssue.unavailable
    }
  }
  private func decode(_ data: Data) throws -> NotionGrant {
    guard var g = try? JSONDecoder().decode(NotionGrant.self, from: data), !g.access_token.isEmpty,
      let refresh = g.refresh_token, !refresh.isEmpty
    else { throw NotionIssue.invalid }
    if let n = g.expires_in { g.expires = Date().addingTimeInterval(TimeInterval(n)) }
    return g
  }
  func ready() async throws {
    let d = try await request(Self.broker + "status")
    guard (try? JSONSerialization.jsonObject(with: d) as? [String: Bool])?["ready"] == true else {
      throw NotionIssue.setup
    }
  }
  func exchange(ticket: String, verifier: String) async throws -> NotionGrant {
    try await decode(
      request(
        Self.broker + "token", body: ["action": "exchange", "ticket": ticket, "verifier": verifier])
    )
  }
  func install(_ candidate: NotionGrant) async throws -> NotionGrant {
    guard !changing, rotating == nil else { throw NotionIssue.unavailable }
    changing = true
    defer { changing = false }
    var grant = candidate
    let data = try await request(
      "https://api.notion.com/v1/users/me", token: candidate.access_token)
    guard let r = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      r["type"] as? String == "bot"
    else { throw NotionIssue.invalid }
    let bot = r["bot"] as? [String: Any]
    grant.workspace_name =
      grant.workspace_name ?? bot?["workspace_name"] as? String ?? r["name"] as? String ?? "Notion"
    grant.binding = UUID().uuidString
    try GrantStore.save(grant)
    return grant
  }
  func disconnect(localOnly: Bool) async throws {
    guard !changing, rotating == nil else { throw NotionIssue.unavailable }
    changing = true
    defer { changing = false }
    if !localOnly, let g = try GrantStore.read(), g.refresh_token != nil {
      _ = try await request(
        Self.broker + "token", body: ["action": "revoke", "token": g.access_token])
    }
    try GrantStore.remove()
  }
  private func rotate(_ old: NotionGrant) async throws -> NotionGrant {
    guard let token = old.refresh_token else { throw NotionIssue.expired }
    let data = try await request(
      Self.broker + "token", body: ["action": "refresh", "token": token])
    var new = try decode(data)
    guard new.workspace_id == nil || old.workspace_id == nil || new.workspace_id == old.workspace_id
    else { throw NotionIssue.invalid }
    new.binding = old.binding
    new.workspace_name = new.workspace_name ?? old.workspace_name
    new.workspace_id = new.workspace_id ?? old.workspace_id
    try GrantStore.save(new)
    return new
  }
  func grant(_ binding: String, force: Bool = false) async throws -> NotionGrant {
    guard !changing, !binding.isEmpty, let g = try GrantStore.read(), g.binding == binding else {
      throw NotionIssue.missing
    }
    if let t = rotating { return try await t.value }
    if force || (g.expires?.timeIntervalSinceNow ?? .infinity) < 120 {
      let job = Task { try await rotate(g) }
      rotating = job
      defer { rotating = nil }
      return try await job.value
    }
    return g
  }
  private func api(_ path: String, binding: String, body: [String: Any]? = nil) async throws
    -> [String: Any]
  {
    for attempt in 0...1 {
      let g = try await grant(binding, force: attempt == 1)
      do {
        let data = try await request(
          "https://api.notion.com/v1/" + path, token: g.access_token, body: body)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
          throw NotionIssue.invalid
        }
        return json
      } catch NotionIssue.expired where attempt == 0 && g.refresh_token != nil { continue }
    }
    throw NotionIssue.expired
  }
  static func page(_ entry: [String: Any]) -> NotionPage? {
    guard entry["object"] as? String == "page", entry["archived"] as? Bool != true,
      entry["in_trash"] as? Bool != true,
      let raw = entry["id"] as? String, let id = UUID(uuidString: raw)
    else { return nil }
    let properties = entry["properties"] as? [String: [String: Any]]
    let parts =
      properties?.values.first(where: { $0["type"] as? String == "title" })?["title"]
      as? [[String: Any]]
    let title = parts?.compactMap { $0["plain_text"] as? String }.joined() ?? ""
    return NotionPage(id: id.uuidString.lowercased(), name: title.isEmpty ? "Untitled" : title)
  }
  func pages(_ binding: String, query: String, cursor: String?) async throws -> (
    [NotionPage], String?
  ) {
    var body: [String: Any] = ["page_size": 50, "filter": ["property": "object", "value": "page"]]
    if !query.isEmpty { body["query"] = query }
    if let cursor { body["start_cursor"] = cursor }
    let r = try await api("search", binding: binding, body: body)
    guard let rows = r["results"] as? [[String: Any]] else { throw NotionIssue.invalid }
    return (
      rows.compactMap(Self.page), r["has_more"] as? Bool == true ? r["next_cursor"] as? String : nil
    )
  }
  func authorizedToken(_ binding: String) async throws -> String {
    _ = try await api("users/me", binding: binding)
    return try await grant(binding).access_token
  }
  func test(_ binding: String, parent: String) async throws -> String {
    guard let id = UUID(uuidString: parent) else {
      _ = try await api("users/me", binding: binding)
      return "Connected. Choose a page to test its access."
    }
    let entry = try await api("pages/" + id.uuidString, binding: binding)
    guard let p = Self.page(entry), p.id == id.uuidString.lowercased() else {
      throw NotionIssue.access
    }
    _ = try await api("blocks/" + p.id + "/children?page_size=1", binding: binding)
    return "Read access confirmed for \(p.name). Nothing was published."
  }
}
