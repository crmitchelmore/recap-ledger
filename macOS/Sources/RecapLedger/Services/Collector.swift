import Foundation
import SwiftUI

enum Collector {
  struct Request: Encodable {
    var mode: String
    var config: Settings
    var accessToken: String?
  }
  struct Answer: Decodable {
    var message: String
    var failed: Bool?
  }
  static func send(_ action: String, _ cfg: Settings, token: String? = nil) throws -> Data {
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
      contentsOf: JSONEncoder().encode(Request(mode: action, config: cfg, accessToken: token)))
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
  @Published var busy = false
  @Published var report = ""
  @Published var reportTitle = "Activity Report"
  @Published var notice = ""
  @Published var selected: NavSection? = .library
  @Published var query = ""
  @Published var selectedMonth = ""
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
    run()
  }

  var dirty: Bool { !demo && draft != snapshot.config }

  var allTopics: [(name: String, count: Int)] {
    let counts = Dictionary(grouping: snapshot.rows.flatMap(\.tags), by: { $0 }).mapValues(\.count)
    return counts.sorted {
      $0.value == $1.value ? $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending : $0.value > $1.value
    }.map { ($0.key, $0.value) }
  }

  var totalFollowUps: Int {
    snapshot.rows.reduce(0) { $0 + $1.followUps.count }
  }

  var filtered: [Capture] {
    let matching = snapshot.rows.filter { item in
      let queryOK = item.matches(query)
      let monthOK = selectedMonth.isEmpty || item.day.hasPrefix(selectedMonth)
      let topicOK = selectedTopic == nil || item.tags.contains(where: { $0.caseInsensitiveCompare(selectedTopic!) == .orderedSame })
      return queryOK && monthOK && topicOK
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

  var activeCapture: Capture? {
    if let id = selectedCaptureID, let match = filtered.first(where: { $0.id == id }) {
      return match
    }
    return filtered.first
  }

  func openInLibrary(_ item: Capture) {
    if !item.matches(query) { query = "" }
    if !selectedMonth.isEmpty && !item.day.hasPrefix(selectedMonth) { selectedMonth = "" }
    if let topic = selectedTopic, !item.tags.contains(where: { $0.caseInsensitiveCompare(topic) == .orderedSame }) {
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
    selectedMonth = ""
    selectedTopic = nil
  }

  func reportTitle(for mode: String) -> String {
    switch mode {
    case "doctor": return "Diagnostics Report"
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
      snapshot = Snapshot(
        config: Settings(enabled: true, notion: true, formats: ["markdown", "html"]),
        rows: Capture.sample, checked: "2026-05-24T17:00:00Z", version: "Demo")
      draft = snapshot.config
      if selectedCaptureID == nil { selectedCaptureID = snapshot.rows.first?.id }
      return
    }
    let cfg = mode == "scheduled" ? snapshot.config : draft
    let needsGrant =
      !snapshot.managed && cfg.notion && !cfg.credential.isEmpty
      && ["collect", "scheduled", "preview", "verify", "export"].contains(mode)
    if dirty && mode != "save" && mode != "scheduled" && mode != "refresh" {
      notice = "Save your changes before running \(mode)."
      return
    }
    let keep = dirty && (mode == "refresh" || mode == "scheduled")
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
