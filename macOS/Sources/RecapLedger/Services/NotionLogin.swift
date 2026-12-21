import AuthenticationServices
import CryptoKit
import SwiftUI

@MainActor
final class NotionLogin: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding
{
  @Published var workspace = ""
  @Published var binding = ""
  @Published var status = ""
  @Published var busy = false
  @Published var pages = [NotionPage]()
  @Published var cursor: String?
  @Published var query = ""
  @Published var selectedName = ""
  @Published var manual = false
  private var browser: ASWebAuthenticationSession?
  private var anchor: NSWindow?
  private var searchText = ""

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    anchor ?? NSApplication.shared.keyWindow ?? NSWindow()
  }
  func apply(_ g: NotionGrant?) {
    workspace = g?.workspace_name ?? (g == nil ? "" : "Notion")
    binding = g?.binding ?? ""
    manual = g != nil && g?.refresh_token == nil
  }
  func load() {
    do { apply(try GrantStore.read()) } catch { status = error.localizedDescription }
  }
  func run(_ task: @escaping () async throws -> Void) {
    guard !busy else { return }
    busy = true
    status = ""
    Task {
      defer { busy = false }
      do { try await task() } catch {
        status =
          (error as? NotionIssue)?.localizedDescription
          ?? "Notion couldn’t complete this request. Please retry."
      }
    }
  }
  static func b64(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/", with: "_"
    ).replacingOccurrences(of: "=", with: "")
  }
  static func random() -> String {
    SymmetricKey(size: .bits256).withUnsafeBytes { b64(Data($0)) }
  }
  static func ticket(_ url: URL, state: String) throws -> String {
    guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
      c.scheme == "org.recapledger.desktop", c.host == "notion", c.path == "/callback",
      c.user == nil, c.password == nil, c.port == nil, c.fragment == nil, let q = c.queryItems,
      q.filter({ $0.name == "state" }).count == 1,
      q.first(where: { $0.name == "state" })?.value == state
    else { throw NotionIssue.invalid }
    if q.contains(where: { $0.name == "error" }) { throw NotionIssue.cancelled }
    guard q.filter({ $0.name == "ticket" }).count == 1,
      let ticket = q.first(where: { $0.name == "ticket" })?.value, !ticket.isEmpty
    else { throw NotionIssue.invalid }
    return ticket
  }
  func authorize() async throws -> NotionGrant {
    try await NotionAPI.shared.ready()
    let state = Self.random()
    let verifier = Self.random()
    let challenge = Self.b64(Data(SHA256.hash(data: Data(verifier.utf8))))
    guard
      let url = URL(string: NotionAPI.broker + "start?state=" + state + "&challenge=" + challenge)
    else { throw NotionIssue.invalid }
    anchor = NSApp.keyWindow ?? NSApp.mainWindow
    defer {
      browser = nil
      anchor = nil
    }
    let callback: URL = try await withCheckedThrowingContinuation { continuation in
      let flow = ASWebAuthenticationSession(url: url, callbackURLScheme: "org.recapledger.desktop")
      { url, error in
        if let url {
          continuation.resume(returning: url)
        } else {
          continuation.resume(throwing: NotionIssue.cancelled)
        }
      }
      browser = flow
      flow.presentationContextProvider = self
      if !flow.start() { continuation.resume(throwing: NotionIssue.unavailable) }
    }
    let ticket = try Self.ticket(callback, state: state)
    return try await NotionAPI.shared.exchange(ticket: ticket, verifier: verifier)
  }
  func search(more: Bool = false) async throws {
    let next = more ? cursor : nil
    if !more {
      pages = []
      cursor = nil
      searchText = query
    }
    let results = try await NotionAPI.shared.pages(binding, query: searchText, cursor: next)
    for p in results.0 where !pages.contains(where: { $0.id == p.id }) { pages.append(p) }
    cursor = results.1
    if pages.isEmpty {
      status = "No shared pages found. Share a parent page in Notion, then refresh."
    }
  }
}
