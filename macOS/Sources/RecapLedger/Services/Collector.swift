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
  @Published var notice = ""
  @Published var selected: String? = "Library"
  @Published var query = ""
  @Published var focus: Capture?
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
  var filtered: [Capture] { snapshot.rows.filter { $0.matches(query) } }
  func run(_ mode: String = "refresh") {
    guard !busy else { return }
    if demo {
      snapshot = Snapshot(
        config: Settings(enabled: true, notion: true, formats: ["markdown", "html"]),
        rows: Capture.sample, checked: "2026-05-24T17:00:00Z", version: "Demo")
      draft = snapshot.config
      return
    }
    let cfg = mode == "scheduled" ? snapshot.config : draft
    let needsGrant =
      !snapshot.managed && cfg.notion && !cfg.credential.isEmpty
      && ["collect", "scheduled", "preview", "verify", "export"].contains(mode)
    if dirty && mode != "save" && mode != "scheduled" && mode != "refresh" {
      notice = "Save your changes first."
      return
    }
    let keep = dirty && (mode == "refresh" || mode == "scheduled")
    busy = true
    if mode != "refresh" { notice = "" }
    Task {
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
        if mode == "save" || mode == "collect" || next == nil {
          next = Date().addingTimeInterval(Double(fresh.config.interval) * 60)
        }
        if !message.isEmpty {
          if ["save", "collect"].contains(mode) && !message.hasPrefix("{") {
            notice = message
          } else if mode == "scheduled" {
            notice = fresh.issue ?? ""
          } else if mode == "collect" {
            notice = fresh.issue ?? "Collection complete"
          } else {
            report = message
          }
        }
      } catch { notice = error.localizedDescription }
      busy = false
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
