import Foundation
import SwiftUI

enum Collector {
  struct Request: Encodable {
    var mode: String
    var config: Settings
    var accessToken: String?
    var oneOff: Settings?
  }
  struct Answer: Decodable {
    var message: String
    var failed: Bool?
  }
  static func send(
    _ action: String, _ cfg: Settings, token: String? = nil, oneOff: Settings? = nil
  ) throws -> Data {
    let p = Process()
    let tools = [
      "/opt/homebrew/bin/python3", "/usr/local/bin/python3",
      "/Library/Frameworks/Python.framework/Versions/Current/bin/python3",
    ]
    guard let python = tools.first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
      let root = Bundle.main.resourceURL
    else {
      throw Failure(
        "Install Python 3.11 or later from Homebrew or python.org, then reopen Recap Ledger.")
    }
    p.executableURL = URL(fileURLWithPath: python)
    p.arguments = ["-IB", root.appendingPathComponent("recap_ledger/desktop.py").path]
    let input = Pipe()
    let output = Pipe()
    p.standardInput = input
    p.standardOutput = output
    p.standardError = FileHandle.nullDevice
    try p.run()
    try input.fileHandleForWriting.write(
      contentsOf: JSONEncoder().encode(
        Request(mode: action, config: cfg, accessToken: token, oneOff: oneOff)))
    try input.fileHandleForWriting.close()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    if p.terminationStatus != 0 || data.isEmpty {
      throw Failure("Could not run the bundled collector. Check Python 3.11+ and folder access.")
    }
    if let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.failed == true {
      throw Failure(answer.message)
    }
    return data
  }
  struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
}

@MainActor final class Library: ObservableObject {
  @Published var snapshot = Snapshot()
  @Published var draft = Settings()
  @Published var permissions = PermissionSnapshot.sample
  @Published var busy = false
  @Published var report = ""
  @Published var reportTitle = "Activity Report"
  @Published var reportMode = ""
  @Published var notice = ""
  @Published var selected: NavSection? = .library
  @Published var query = ""
  @Published var timeframe: LibraryTimeframe = .all
  @Published var selectedTopic: String? = nil
  @Published var sortOrder: LibrarySort = .newest
  @Published var selectedCaptureID: String? = nil
  @Published var focus: Capture?
  @Published var showQuickStart = false
  @Published var demo = ProcessInfo.processInfo.arguments.contains("--demo")
  var rendering = false
  var next: Date?
  private var timer: Timer?

  func start() {
    if timer == nil {
      timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
        Task { @MainActor in self?.tick() }
      }
    }
    refreshPermissions()
    run()
  }

  func refreshPermissions() {
    permissions = MacPermissions.check(
      customSourcePath: draft.source, demo: demo, managed: snapshot.managed)
  }

  var dirty: Bool { !demo && draft != snapshot.config }

  var allTopics: [(name: String, count: Int)] {
    let counts = Dictionary(grouping: snapshot.rows.flatMap(\.tags), by: { $0 }).mapValues(\.count)
    return counts.sorted {
      $0.value == $1.value
        ? $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending : $0.value > $1.value
    }.map { ($0.key, $0.value) }
  }

  var totalFollowUps: Int {
    snapshot.rows.reduce(0) { $0 + $1.followUps.count }
  }

  var filtered: [Capture] {
    let newestDay = snapshot.rows.map(\.day).max()
    let matching = snapshot.rows.filter { item in
      let queryOK = item.matches(query)
      let timeOK: Bool
      switch timeframe {
      case .all:
        timeOK = true
      case .month(let m):
        timeOK = item.day.hasPrefix(m)
      case .last7Days:
        timeOK = Self.isWithin(days: 7, day: item.day, anchor: newestDay)
      case .last30Days:
        timeOK = Self.isWithin(days: 30, day: item.day, anchor: newestDay)
      }
      let topicOK =
        selectedTopic == nil
        || item.tags.contains(where: { $0.caseInsensitiveCompare(selectedTopic!) == .orderedSame })
      return queryOK && timeOK && topicOK
    }
    switch sortOrder {
    case .newest:
      return matching.sorted { $0.local_start > $1.local_start }
    case .oldest:
      return matching.sorted { $0.local_start < $1.local_start }
    case .longest:
      return matching.sorted { $0.duration > $1.duration }
    }
  }

  private static func isWithin(days: Int, day: String, anchor: String?) -> Bool {
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier: "en_GB")
    fmt.dateFormat = "yyyy-MM-dd"
    guard let itemDate = fmt.date(from: day) else { return true }
    let ref = anchor.flatMap { fmt.date(from: $0) } ?? Date()
    guard let cutoff = Calendar(identifier: .iso8601).date(byAdding: .day, value: -(days - 1), to: ref)
    else { return true }
    return itemDate >= cutoff
  }

  var activeCapture: Capture? {
    if let id = selectedCaptureID, let match = filtered.first(where: { $0.id == id }) {
      return match
    }
    return filtered.first
  }

  func openInLibrary(_ item: Capture) {
    if !item.matches(query) { query = "" }
    if timeframe != .all {
      if case .month(let m) = timeframe, !item.day.hasPrefix(m) { timeframe = .all }
      if timeframe == .last7Days || timeframe == .last30Days { timeframe = .all }
    }
    if let topic = selectedTopic,
      !item.tags.contains(where: { $0.caseInsensitiveCompare(topic) == .orderedSame })
    {
      selectedTopic = nil
    }
    selectedCaptureID = item.id
    focus = nil
    selected = .library
  }

  func filterByTopic(_ topic: String) {
    selectedTopic = selectedTopic?.caseInsensitiveCompare(topic) == .orderedSame ? nil : topic
    selected = .library
  }

  func clearFilters() {
    query = ""
    timeframe = .all
    selectedTopic = nil
  }

  func reportTitle(for mode: String) -> String {
    switch mode {
    case "doctor": return "Diagnostics"
    case "stats": return "Archive Statistics"
    case "check": return "Integrity Check"
    case "preview": return "Export Preview (Dry Run)"
    case "export": return "Export Complete"
    case "verify": return "Notion Verify & Sync"
    case "backup": return "Database Backup"
    case "compact": return "Database Compaction"
    case "rezone": return "Archive Regrouped"
    default: return "Activity Report"
    }
  }

  func run(_ mode: String = "refresh", thenCollect: Bool = false) {
    guard !busy else { return }
    if demo {
      if mode == "doctor" {
        reportMode = "doctor"
        reportTitle = "Diagnostics"
        report = """
          {"ok":true,"version":"Demo","python":"3.14","sqlite":"3.49","london_tz":true,"tls_ca_available":true,"source_access":"ok","state_exists":true,"state_private":true,"archive_exists":true,"archive_version":5,"archive_zone":"Europe/London","integrity":"ok","interrupted_write":false,"blocked":0,"issues":[]}
          """
        return
      }
      snapshot = Snapshot(
        config: Settings(enabled: true, notion: true, formats: ["markdown", "html"]),
        rows: Capture.sample, checked: "2026-05-24T17:00:00Z", version: "Demo")
      draft = snapshot.config
      permissions = .sample
      if selectedCaptureID == nil { selectedCaptureID = snapshot.rows.first?.id }
      return
    }
    let cfg = mode == "scheduled" ? snapshot.config : draft
    let needsGrant =
      !snapshot.managed && cfg.notion && !cfg.credential.isEmpty
      && ["collect", "scheduled", "preview", "verify", "export"].contains(mode)
    if dirty && mode != "save" && mode != "scheduled" && mode != "refresh" && mode != "doctor" {
      notice = "Save your changes before running \(mode)."
      return
    }
    let keep = dirty && (mode == "refresh" || mode == "scheduled" || mode == "doctor")
    busy = true
    if mode != "refresh" { notice = "" }
    Task {
      var savedSuccessfully = false
      do {
        let (data, message) = try await Task.detached(priority: .userInitiated) {
          () -> (Data, String) in
          var msg = ""
          if mode != "refresh" {
            var token: String?
            if needsGrant {
              token = try? await NotionAPI.shared.authorizedToken(cfg.credential)
            }
            let response = try Collector.send(
              mode == "scheduled" ? "collect" : mode, cfg, token: token)
            msg = try JSONDecoder().decode(Collector.Answer.self, from: response).message
          }
          return (try Collector.send("refresh", cfg), msg)
        }.value
        let fresh = try JSONDecoder().decode(Snapshot.self, from: data)
        snapshot = fresh
        if !keep { draft = fresh.config }
        refreshPermissions()
        if selectedCaptureID == nil { selectedCaptureID = fresh.rows.first?.id }
        if mode == "save" || mode == "collect" || next == nil {
          next = Date().addingTimeInterval(Double(fresh.config.interval) * 60)
        }
        savedSuccessfully = (mode == "save")
        if !message.isEmpty {
          if ["save", "collect"].contains(mode) && !message.hasPrefix("{") {
            notice = message
          } else if mode == "scheduled" {
            notice = fresh.issue ?? ""
          } else if mode == "collect" {
            notice = fresh.issue ?? "Collection complete"
          } else {
            reportMode = mode
            reportTitle = reportTitle(for: mode)
            report = message
          }
        }
      } catch { notice = error.localizedDescription }
      busy = false
      if thenCollect && savedSuccessfully {
        run("collect")
      }
    }
  }

  /// Runs an immediate one-off export or dry-run preview without modifying saved Auto-Export config.
  func runOneOffExport(
    formats: [String], output: String, includeNotion: Bool, verify: Bool, dryRun: Bool
  ) {
    guard !busy, !demo else { return }
    var oneOff = snapshot.config
    oneOff.formats = formats
    oneOff.output = output
    oneOff.notion = includeNotion
    oneOff.verify = verify
    let mode = dryRun ? "preview" : (includeNotion && verify ? "verify" : "export")
    let needsGrant = !snapshot.managed && oneOff.notion && !oneOff.credential.isEmpty

    busy = true
    notice = ""
    let savedCfg = snapshot.config
    Task {
      do {
        let message = try await Task.detached(priority: .userInitiated) { () -> String in
          var token: String?
          if needsGrant {
            token = try? await NotionAPI.shared.authorizedToken(oneOff.credential)
          }
          let response = try Collector.send(mode, savedCfg, token: token, oneOff: oneOff)
          return try JSONDecoder().decode(Collector.Answer.self, from: response).message
        }.value
        if !message.isEmpty {
          reportMode = mode
          reportTitle = dryRun ? "One-Off Export Preview" : "One-Off Export Complete"
          report = message
        }
      } catch {
        notice = error.localizedDescription
      }
      busy = false
    }
  }

  func saveAndCollect() {
    if dirty {
      run("save", thenCollect: true)
    } else {
      run("collect")
    }
  }

  func tick() {
    if demo || busy { return }
    if snapshot.managed {
      if !dirty { run() }
      return
    }
    if snapshot.config.enabled, let next, Date() >= next {
      self.next = Date().addingTimeInterval(Double(snapshot.config.interval) * 60)
      run("scheduled")
    }
  }

  func folder(_ path: Binding<String>) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    if panel.runModal() == .OK, let url = panel.url { path.wrappedValue = url.path }
  }

  func show(_ item: Capture) { focus = item }

  func openFolder(_ path: String) {
    let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/RecapLedger")
    NSWorkspace.shared.open(path.isEmpty ? base : URL(fileURLWithPath: path))
  }
}
