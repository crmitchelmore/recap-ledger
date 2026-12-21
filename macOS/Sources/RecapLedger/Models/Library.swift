import AppKit
import Foundation

enum NavSection: String, CaseIterable, Identifiable, Hashable {
  case source = "Source"
  case schedule = "Schedule"
  case library = "Library"
  case review = "Review"
  case maintenance = "Maintenance"
  case destinations = "Destinations"
  case manualExport = "ManualExport"

  var id: Self { self }

  var title: String {
    switch self {
    case .source: return "Source & Privacy"
    case .schedule: return "Auto-Collect"
    case .library: return "Library"
    case .review: return "Follow-ups"
    case .maintenance: return "Archive & Health"
    case .destinations: return "Auto-Export"
    case .manualExport: return "One-Off Export"
    }
  }

  var icon: String {
    switch self {
    case .source: return "waveform"
    case .schedule: return "clock.arrow.circlepath"
    case .library: return "books.vertical"
    case .review: return "checklist"
    case .maintenance: return "externaldrive"
    case .destinations: return "arrow.triangle.2.circlepath"
    case .manualExport: return "square.and.arrow.up"
    }
  }

  var subtitle: String {
    switch self {
    case .source:
      return "Check macOS permissions, connect the local Siri store, and choose metadata privacy."
    case .schedule:
      return "Keep your archive current automatically and trigger Auto-Export on every run."
    case .library:
      return "Browse, search, filter by timeframe or topic, and copy notes or digests."
    case .review:
      return "Inspect decisions, commitments, reminders, and tasks spotted locally in recap text."
    case .maintenance:
      return "Manage archive time zone, verified backups, integrity checks, and storage."
    case .destinations:
      return "Destinations here update automatically on every scheduled or manual collection."
    case .manualExport:
      return "Run an immediate export or preview without changing your Auto-Export schedule."
    }
  }

  var snapshotFilename: String { rawValue.lowercased() + ".png" }
}

enum LibraryTimeframe: Hashable {
  case all
  case last7Days
  case last30Days
  case month(String)

  var label: String {
    switch self {
    case .all: return "All time"
    case .last7Days: return "Last 7 days"
    case .last30Days: return "Last 30 days"
    case .month(let m): return RecapFormat.monthLabel(m)
    }
  }
}

enum LibrarySort: String, CaseIterable, Identifiable {
  case newest = "Newest first"
  case oldest = "Oldest first"
  case longest = "Longest first"
  var id: String { rawValue }
}

struct ExportFormatInfo: Identifiable {
  let id: String
  let title: String
  let filename: String
  let detail: String

  static let all: [ExportFormatInfo] = [
    ExportFormatInfo(
      id: "markdown", title: "Markdown / Obsidian", filename: "Recaps.md",
      detail: "Readable notes ready for Obsidian vaults, Bear, or any Markdown editor."),
    ExportFormatInfo(
      id: "html", title: "HTML", filename: "Recaps.html",
      detail: "Standalone self-contained web page you can open and search in any browser."),
    ExportFormatInfo(
      id: "csv", title: "CSV", filename: "Recaps.csv",
      detail: "Spreadsheet table for Numbers, Excel, or personal analytics."),
    ExportFormatInfo(
      id: "ics", title: "Calendar (.ics)", filename: "Recaps.ics",
      detail: "Import recap sessions as calendar events into Apple Calendar."),
    ExportFormatInfo(
      id: "json", title: "JSON", filename: "Recaps.json",
      detail: "Full structured archive for custom scripts and lossless backups."),
    ExportFormatInfo(
      id: "jsonl", title: "JSON Lines", filename: "Recaps.jsonl",
      detail: "One JSON object per line for streaming pipelines and tooling."),
    ExportFormatInfo(
      id: "text", title: "Plain text", filename: "Recaps.txt",
      detail: "Simple chronological log with zero markup."),
    ExportFormatInfo(
      id: "org", title: "Org mode", filename: "Recaps.org",
      detail: "Safe Emacs Org archive with active links and code blocks neutralised."),
  ]

  static func title(for id: String) -> String {
    all.first(where: { $0.id == id })?.title ?? id
  }
}

struct Settings: Codable, Equatable {
  var interval = 360, stale = 48, lockWait = 5
  var enabled = false, verify = true, staleAlerts = true, topics = true, timing = true,
    context = false, notion = false
  var source = "", output = "", parent = "", zone = "Europe/London"
  var formats: [String] = []
  var credential = ""

  init(
    interval: Int = 360, stale: Int = 48, lockWait: Int = 5,
    enabled: Bool = false, verify: Bool = true, staleAlerts: Bool = true,
    topics: Bool = true, timing: Bool = true, context: Bool = false, notion: Bool = false,
    source: String = "", output: String = "", parent: String = "", zone: String = "Europe/London",
    formats: [String] = [], credential: String = ""
  ) {
    self.interval = interval
    self.stale = stale
    self.lockWait = lockWait
    self.enabled = enabled
    self.verify = verify
    self.staleAlerts = staleAlerts
    self.topics = topics
    self.timing = timing
    self.context = context
    self.notion = notion
    self.source = source
    self.output = output
    self.parent = parent
    self.zone = zone
    self.formats = formats
    self.credential = credential
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    interval = try c.decodeIfPresent(Int.self, forKey: .interval) ?? 360
    stale = try c.decodeIfPresent(Int.self, forKey: .stale) ?? 48
    lockWait = try c.decodeIfPresent(Int.self, forKey: .lockWait) ?? 5
    enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    verify = try c.decodeIfPresent(Bool.self, forKey: .verify) ?? true
    staleAlerts = try c.decodeIfPresent(Bool.self, forKey: .staleAlerts) ?? true
    topics = try c.decodeIfPresent(Bool.self, forKey: .topics) ?? true
    timing = try c.decodeIfPresent(Bool.self, forKey: .timing) ?? true
    context = try c.decodeIfPresent(Bool.self, forKey: .context) ?? false
    notion = try c.decodeIfPresent(Bool.self, forKey: .notion) ?? false
    source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
    output = try c.decodeIfPresent(String.self, forKey: .output) ?? ""
    parent = try c.decodeIfPresent(String.self, forKey: .parent) ?? ""
    zone = try c.decodeIfPresent(String.self, forKey: .zone) ?? "Europe/London"
    formats = try c.decodeIfPresent([String].self, forKey: .formats) ?? []
    credential = try c.decodeIfPresent(String.self, forKey: .credential) ?? ""
  }

  var intervalDescription: String {
    Self.describeInterval(interval)
  }

  static func describeInterval(_ minutes: Int) -> String {
    if minutes == 1440 { return "Daily" }
    if minutes == 60 { return "Every hour" }
    if minutes > 60 && minutes % 60 == 0 { return "Every \(minutes / 60) hours" }
    if minutes == 1 { return "Every minute" }
    return "Every \(minutes) min"
  }

  static let stalePresets: [(hours: Int, label: String)] = [
    (24, "24 hours"), (48, "2 days"), (72, "3 days"),
    (168, "1 week"), (336, "2 weeks"), (720, "30 days"),
  ]

  static let lockWaitPresets: [(seconds: Int, label: String)] = [
    (5, "5 seconds"), (10, "10 seconds"), (15, "15 seconds"),
    (30, "30 seconds"), (60, "60 seconds"),
  ]

  var activeExportCount: Int {
    formats.count + (notion ? 1 : 0)
  }

  var activeExportNames: [String] {
    var names = formats.map { ExportFormatInfo.title(for: $0) }
    if notion { names.append("Notion") }
    return names
  }

  var activeExportSummary: String {
    let names = activeExportNames
    if names.isEmpty { return "Local archive only" }
    if names.count <= 3 { return names.joined(separator: ", ") }
    return names.prefix(2).joined(separator: ", ") + " +\(names.count - 2) more"
  }

  var isValidTimeZone: Bool {
    !zone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && TimeZone(identifier: zone.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
  }

  static let commonTimeZones: [String] = [
    "Europe/London", "UTC", "America/New_York", "America/Chicago",
    "America/Denver", "America/Los_Angeles", "Europe/Berlin", "Europe/Paris",
    "Asia/Tokyo", "Asia/Singapore", "Australia/Sydney",
  ]
}

enum FollowUpKind: String, CaseIterable, Identifiable {
  case decision = "Decision"
  case commitment = "Commitment"
  case reminder = "Reminder"
  case task = "Task"

  var id: String { rawValue }

  var icon: String {
    switch self {
    case .decision: return "checkmark.seal"
    case .commitment: return "hand.raised"
    case .reminder: return "bell"
    case .task: return "checklist"
    }
  }
}

struct FollowUpItem: Identifiable, Hashable {
  let id: String
  let kind: FollowUpKind
  let text: String
}

struct CaptureSection: Hashable, Identifiable {
  let id: String
  let title: String
  let points: [String]
}

struct Capture: Codable, Identifiable, Hashable {
  let id, title, summary, local_start: String
  let duration: Double
  let sections: [CaptureSection]
  let points, tags: [String]

  private enum CodingKeys: String, CodingKey {
    case id, title, summary, local_start, duration, sections, points, tags
  }

  init(
    id: String, title: String, summary: String, local_start: String,
    duration: Double, sections: [CaptureSection] = [], points: [String], tags: [String]
  ) {
    self.id = id
    self.title = title
    self.summary = summary
    self.local_start = local_start
    self.duration = duration
    self.sections = sections
    self.points = points
    self.tags = tags
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    title = try c.decode(String.self, forKey: .title)
    summary = try c.decode(String.self, forKey: .summary)
    local_start = try c.decode(String.self, forKey: .local_start)
    duration = try c.decode(Double.self, forKey: .duration)
    points = try c.decodeIfPresent([String].self, forKey: .points) ?? []
    tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
    var parsedSections: [CaptureSection] = []
    if var outer = try? c.nestedUnkeyedContainer(forKey: .sections) {
      var idx = 0
      while !outer.isAtEnd {
        if var pair = try? outer.nestedUnkeyedContainer(),
          let heading = try? pair.decode(String.self),
          let items = try? pair.decode([String].self)
        {
          parsedSections.append(CaptureSection(id: "\(id)-sec-\(idx)", title: heading, points: items))
        }
        idx += 1
      }
    }
    sections = parsedSections
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(title, forKey: .title)
    try c.encode(summary, forKey: .summary)
    try c.encode(local_start, forKey: .local_start)
    try c.encode(duration, forKey: .duration)
    try c.encode(points, forKey: .points)
    try c.encode(tags, forKey: .tags)
  }

  /// Flat points that are not already covered by a structured section (mirrors Record.details()).
  var ungroupedPoints: [String] {
    let covered = Set(sections.flatMap(\.points))
    return points.filter { !covered.contains($0) }
  }

  var allPoints: [String] {
    var seen = Set<String>()
    var result: [String] = []
    for p in sections.flatMap(\.points) + points {
      if seen.insert(p).inserted { result.append(p) }
    }
    return result
  }

  var day: String { String(local_start.prefix(10)) }
  var month: String { String(local_start.prefix(7)) }
  var time: String { String(local_start.dropFirst(11).prefix(5)) }
  var minutes: Int { max(1, Int((duration / 60).rounded())) }

  var lines: [String] {
    Array(Set(allPoints + summary.components(separatedBy: .init(charactersIn: ".;\n"))))
      .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.sorted()
  }

  var signals: [(String, String)] {
    lines.compactMap { text in
      for (label, pattern) in [
        ("Decision", #"\b(decided|agreed|selected|approved|chose|settled on)\b"#),
        (
          "Commitment",
          #"\b(promised|committed|undertook|will send|will call|will get|i'll|we'll)\b"#
        ),
        ("Reminder", #"\b(remember|remind|reminder|due by|deadline|don't forget)\b"#),
        ("Task", #"\b(todo|to-do|needs? to|follow up|action item|to arrange|must)\b"#),
      ] {
        if text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
          return (label, text)
        }
      }
      return nil
    }
  }

  var followUps: [FollowUpItem] {
    signals.enumerated().compactMap { index, pair in
      guard let kind = FollowUpKind(rawValue: pair.0) else { return nil }
      return FollowUpItem(id: "\(id)-\(index)-\(pair.0)", kind: kind, text: pair.1)
    }
  }

  func matches(_ q: String) -> Bool {
    q.isEmpty
      || ([title, summary, day] + tags + sections.map(\.title) + allPoints).contains {
        $0.localizedCaseInsensitiveContains(q)
      }
  }

  var markdownDocument: String {
    var out = ["# \(title)", ""]
    out.append("**Date:** \(RecapFormat.dayLabel(day)) at \(time) (\(minutes) min)")
    if !tags.isEmpty {
      out.append(
        "**Topics:** "
          + tags.map { "#\($0.replacingOccurrences(of: " ", with: "-"))" }.joined(separator: " "))
    }
    out.append("")
    out.append(summary)
    for sec in sections {
      out.append("")
      out.append("### \(sec.title)")
      for point in sec.points { out.append("- \(point)") }
    }
    let extra = ungroupedPoints
    if !extra.isEmpty {
      out.append("")
      out.append(sections.isEmpty ? "## Key Points" : "### Additional Points")
      for point in extra { out.append("- \(point)") }
    }
    if !followUps.isEmpty {
      out.append("")
      out.append("## Possible Follow-ups")
      for item in followUps { out.append("- [ ] **\(item.kind.rawValue):** \(item.text)") }
    }
    return out.joined(separator: "\n")
  }

  var plainSummary: String {
    var out = ["\(title) (\(day) \(time), \(minutes) min)", "", summary]
    for sec in sections {
      out.append("")
      out.append(sec.title)
      for point in sec.points { out.append("• \(point)") }
    }
    let extra = ungroupedPoints
    if !extra.isEmpty {
      out.append("")
      for point in extra { out.append("• \(point)") }
    }
    return out.joined(separator: "\n")
  }

  static let sample: [Capture] = (0..<9).map { i in
    let titles = [
      "Studio lighting and sound", "Garden plans for spring", "A weekend on the coast",
      "Studio opening night", "Cycling route ideas", "The new reading list",
      "Choosing a studio space", "A day at the allotment", "Planning a short film",
    ]
    let briefs = [
      "We agreed to test warm lights before the next recording. The back wall needs a little more sound absorption.",
      "Sweet peas will go by the fence. We need to order seeds before March.",
      "A short trip by rail with a walk beside the lighthouse.",
      "We decided to invite the neighbourhood on Friday evening.",
      "The riverside trail avoids the busiest road into town.",
      "A mix of short fiction and essays for the next book group.",
      "The old print room has quiet afternoons and good natural light.",
      "The beds need compost. Remember to bring the rake.",
      "A two-minute film about the last ferry of the evening.",
    ]
    let topic = ["Studio", "Garden", "Travel"][i % 3]
    let sampleSections: [CaptureSection] =
      i == 0
      ? [
        CaptureSection(
          id: "demo-0-sec-0", title: "Lighting",
          points: ["Use a warmer key light"]),
        CaptureSection(
          id: "demo-0-sec-1", title: "Acoustics & Gear",
          points: [
            "We will send the microphone shortlist on Friday",
            "Add a curtain behind the desk",
          ]),
      ]
      : []
    return Capture(
      id: "demo-\(i)", title: titles[i], summary: briefs[i],
      local_start: "2026-05-\(24-i)T\(16-i/2):15:00+01:00", duration: Double(1020 - i * 68),
      sections: sampleSections,
      points: i == 0
        ? [
          "Use a warmer key light", "We will send the microphone shortlist on Friday",
          "Add a curtain behind the desk",
        ] : [],
      tags: [topic, i % 2 == 0 ? "Ideas" : "Planning"])
  }
}

struct Snapshot: Decodable {
  var config = Settings()
  var rows: [Capture] = []
  var managed = false
  var checked, latest, issue, destination, backup: String?
  var stale = false
  var nextRun: Double?
  var version = ""
  var newest: String { rows.first.map { $0.day + " · " + $0.time } ?? "No captures yet" }
}

enum RecapFormat {
  private static func dayParser() -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.calendar = Calendar(identifier: .iso8601)
    f.dateFormat = "yyyy-MM-dd"
    return f
  }

  static func dayLabel(_ day: String) -> String {
    let parser = dayParser()
    guard let d = parser.date(from: day) else { return day }
    let out = DateFormatter()
    out.locale = Locale(identifier: "en_GB")
    out.dateFormat = "EEEE, d MMMM yyyy"
    return out.string(from: d)
  }

  static func shortDayLabel(_ day: String) -> String {
    let parser = dayParser()
    guard let d = parser.date(from: day) else { return day }
    let out = DateFormatter()
    out.locale = Locale(identifier: "en_GB")
    out.dateFormat = "EEE, d MMM"
    return out.string(from: d)
  }

  static func monthLabel(_ month: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.dateFormat = "yyyy-MM"
    guard let d = f.date(from: month) else { return month }
    let out = DateFormatter()
    out.locale = Locale(identifier: "en_GB")
    out.dateFormat = "MMMM yyyy"
    return out.string(from: d)
  }

  static func weekStart(_ day: String) -> String {
    let f = dayParser()
    guard let d = f.date(from: day),
      let start = f.calendar.dateInterval(of: .weekOfYear, for: d)?.start
    else { return day }
    return f.string(from: start)
  }

  static func weekRangeLabel(_ startDay: String) -> String {
    let f = dayParser()
    guard let start = f.date(from: startDay),
      let end = f.calendar.date(byAdding: .day, value: 6, to: start)
    else { return startDay }
    let startFmt = DateFormatter()
    startFmt.locale = Locale(identifier: "en_GB")
    let endFmt = DateFormatter()
    endFmt.locale = Locale(identifier: "en_GB")
    let sameMonth =
      f.calendar.component(.month, from: start) == f.calendar.component(.month, from: end)
    startFmt.dateFormat = sameMonth ? "d" : "d MMM"
    endFmt.dateFormat = "d MMM yyyy"
    return "\(startFmt.string(from: start))–\(endFmt.string(from: end))"
  }

  static func digestMarkdown(title: String, items: [Capture], topTags: [(String, Int)]) -> String {
    let totalMinutes = items.reduce(0) { $0 + $1.minutes }
    let activeDays = Set(items.map(\.day)).count
    var lines = [
      "# Recap Digest — \(title)",
      "",
      "\(items.count) recaps · \(totalMinutes) minutes · \(activeDays) days",
    ]
    if !topTags.isEmpty {
      lines.append(
        "**Top topics:** " + topTags.prefix(8).map { "\($0.0) (\($0.1))" }.joined(separator: ", "))
    }
    lines.append("")
    lines.append("## Highlights")
    for item in items {
      lines.append("- **\(item.day) · \(item.title)** (\(item.minutes) min) — \(item.summary)")
    }
    return lines.joined(separator: "\n")
  }

  static func checklistMarkdown(entries: [(Capture, [FollowUpItem])]) -> String {
    var lines = ["# Follow-ups from Recaps", ""]
    for (capture, items) in entries {
      lines.append("## \(capture.day) — \(capture.title)")
      for item in items {
        lines.append("- [ ] **\(item.kind.rawValue):** \(item.text)")
      }
      lines.append("")
    }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func copy(_ text: String) {
    let pb = NSPasteboard.general
    pb.clearContents()
    pb.setString(text, forType: .string)
  }
}

enum DiagnosticStatus: Equatable {
  case ok
  case warning
  case neutral
}

enum DiagnosticAction: Equatable {
  case openFullDiskAccess
}

struct DiagnosticCheck: Identifiable, Equatable {
  let id: String
  let title: String
  let detail: String
  let status: DiagnosticStatus
  var action: DiagnosticAction? = nil
}

struct DiagnosticsSummary: Equatable {
  let overallOK: Bool
  let headline: String
  let subtitle: String
  let checks: [DiagnosticCheck]
  let issues: [String]
  let prettyJSON: String

  static func parse(_ raw: String, permissions: PermissionSnapshot? = nil) -> DiagnosticsSummary {
    guard let data = raw.data(using: .utf8),
      let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    else {
      return DiagnosticsSummary(
        overallOK: false,
        headline: "Diagnostics could not be parsed",
        subtitle: raw.isEmpty ? "No output returned." : raw,
        checks: [],
        issues: raw.isEmpty ? [] : [raw],
        prettyJSON: raw
      )
    }
    let prettyData = try? JSONSerialization.data(
      withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])
    let pretty = prettyData.map { String(decoding: $0, as: UTF8.self) } ?? raw

    var checks: [DiagnosticCheck] = []

    // 1. Source & Full Disk Access
    let managed = permissions?.fullDiskAccess == .managedByWorker
    let sourceAccess = dict["source_access"] as? String ?? "unknown"
    if managed && (sourceAccess == "full_disk_access_required" || sourceAccess == "denied") {
      checks.append(
        DiagnosticCheck(
          id: "source",
          title: "Siri Recaps Source",
          detail: "Managed by your local background worker — this app window does not need Full Disk Access.",
          status: .ok
        ))
    } else {
      switch sourceAccess {
      case "ok":
        checks.append(
          DiagnosticCheck(
            id: "source",
            title: "Full Disk Access & Source",
            detail: "Granted — Siri Recaps source folder is accessible.",
            status: .ok
          ))
      case "full_disk_access_required":
        checks.append(
          DiagnosticCheck(
            id: "source",
            title: "Full Disk Access",
            detail: "Not granted — enable Full Disk Access for Recap Ledger in System Settings.",
            status: .warning,
            action: .openFullDiskAccess
          ))
      case "denied":
        checks.append(
          DiagnosticCheck(
            id: "source",
            title: "Source Folder Access",
            detail: "Permission denied when opening the configured source folder.",
            status: .warning,
            action: .openFullDiskAccess
          ))
      case "missing":
        let fdaOK = permissions?.fullDiskAccess == .granted
        checks.append(
          DiagnosticCheck(
            id: "source",
            title: "Siri Recaps Source",
            detail: fdaOK
              ? "Full Disk Access is granted, but no Siri Recaps folder exists on this Mac yet."
              : "Siri Recaps folder was not found on this Mac yet.",
            status: .neutral
          ))
      default:
        checks.append(
          DiagnosticCheck(
            id: "source",
            title: "Siri Recaps Source",
            detail: "Could not inspect the source folder.",
            status: .warning
          ))
      }
    }

    // 2. Local Archive
    let stateExists = dict["state_exists"] as? Bool ?? false
    let statePrivate = dict["state_private"] as? Bool ?? false
    let archiveExists = dict["archive_exists"] as? Bool ?? false
    let interrupted = dict["interrupted_write"] as? Bool ?? false
    let integrity = dict["integrity"] as? String
    let zone = dict["archive_zone"] as? String
    let version = dict["archive_version"] as? Int
    let blocked = dict["blocked"] as? Int ?? 0

    if interrupted {
      checks.append(
        DiagnosticCheck(
          id: "archive",
          title: "Local Archive",
          detail: "An earlier write was interrupted. Run Collect Now to recover cleanly.",
          status: .warning
        ))
    } else if !stateExists {
      checks.append(
        DiagnosticCheck(
          id: "archive",
          title: "Local Archive",
          detail: "Not initialised yet — will be created privately on your first collection.",
          status: .neutral
        ))
    } else if !statePrivate {
      checks.append(
        DiagnosticCheck(
          id: "archive",
          title: "Local Archive",
          detail: "Archive folder permissions need repair (must be private to your user).",
          status: .warning
        ))
    } else if !archiveExists {
      checks.append(
        DiagnosticCheck(
          id: "archive",
          title: "Local Archive",
          detail: "Private folder ready — archive will initialise on first collection.",
          status: .ok
        ))
    } else if integrity == "ok" && blocked == 0 {
      var parts = ["Healthy"]
      if let zone, !zone.isEmpty { parts.append(zone) }
      if let version { parts.append("schema v\(version)") }
      checks.append(
        DiagnosticCheck(
          id: "archive",
          title: "Local Archive",
          detail: parts.joined(separator: " · "),
          status: .ok
        ))
    } else if blocked > 0 {
      checks.append(
        DiagnosticCheck(
          id: "archive",
          title: "Local Archive",
          detail: "\(blocked) unsupported capture(s) paused export until the next clean collection.",
          status: .warning
        ))
    } else {
      checks.append(
        DiagnosticCheck(
          id: "archive",
          title: "Local Archive",
          detail: "Integrity check reported an issue. Back up before repairing.",
          status: .warning
        ))
    }

    // 3. Runtime & Time Zones
    let py = dict["python"] as? String ?? "?"
    let sql = dict["sqlite"] as? String ?? "?"
    let tzOK = dict["london_tz"] as? Bool ?? true
    checks.append(
      DiagnosticCheck(
        id: "runtime",
        title: "Runtime & Time Zones",
        detail: tzOK
          ? "Python \(py) · SQLite \(sql) · System time zones ready"
          : "Python \(py) · SQLite \(sql) · System time zone data unavailable",
        status: tzOK ? .ok : .warning
      ))

    // 4. TLS Certificates (for optional Notion sync)
    let tlsOK = dict["tls_ca_available"] as? Bool ?? true
    checks.append(
      DiagnosticCheck(
        id: "tls",
        title: "Network Certificates",
        detail: tlsOK
          ? "System TLS certificates available for optional Notion sync."
          : "System CA certificates not found — Notion sync will fail until certificates are installed.",
        status: tlsOK ? .ok : .warning
      ))

    let rawIssues = (dict["issues"] as? [String]) ?? []
    let issues =
      managed
      ? rawIssues.filter { !$0.localizedCaseInsensitiveContains("Full Disk Access") }
      : rawIssues
    let warningCount = checks.filter { $0.status == .warning }.count
    let overallOK = warningCount == 0 && issues.isEmpty

    let headline =
      overallOK
      ? "Everything looks good"
      : (warningCount == 1 ? "1 check needs attention" : "\(max(warningCount, issues.count)) checks need attention")
    let subtitle =
      overallOK
      ? "Recap Ledger is ready to collect and archive Siri Recaps on this Mac."
      : "Review the highlighted item below, then re-run Diagnostics."

    return DiagnosticsSummary(
      overallOK: overallOK,
      headline: headline,
      subtitle: subtitle,
      checks: checks,
      issues: issues,
      prettyJSON: pretty
    )
  }
}

struct ReportEntry: Identifiable, Equatable {
  let id: String
  let label: String
  let value: String
  let isIssue: Bool
}

enum ReportParser {
  static func humanizeKey(_ key: String) -> String {
    let words = key.replacingOccurrences(of: "_", with: " ").split(separator: " ")
    return words.map { w in
      let s = String(w)
      if ["utc", "tls", "ca", "db", "id", "json", "csv", "html", "ics"].contains(s.lowercased()) {
        return s.uppercased()
      }
      return s.prefix(1).uppercased() + s.dropFirst()
    }.joined(separator: " ")
  }

  static func summarize(_ raw: String) -> (statusOK: Bool?, entries: [ReportEntry], prettyJSON: String) {
    guard let data = raw.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data)
    else {
      return (nil, [], raw)
    }
    let prettyData = try? JSONSerialization.data(
      withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    let pretty = prettyData.map { String(decoding: $0, as: UTF8.self) } ?? raw

    guard let dict = object as? [String: Any] else {
      return (nil, [], pretty)
    }

    var statusOK: Bool?
    if let ok = dict["ok"] as? Bool {
      statusOK = ok
    } else if let integrity = dict["integrity"] as? String {
      statusOK = integrity == "ok"
    } else if let backup = dict["backup"] as? String {
      statusOK = backup == "ok"
    } else if let sync = dict["sync"] as? String {
      statusOK = sync == "complete" || sync == "dry_run"
    }

    var entries: [ReportEntry] = []
    for key in dict.keys.sorted() {
      guard key != "ok" else { continue }
      let val = dict[key]!
      let label = humanizeKey(key)
      if let boolVal = val as? Bool {
        entries.append(
          ReportEntry(id: key, label: label, value: boolVal ? "Yes" : "No", isIssue: false))
      } else if let num = val as? NSNumber {
        if key == "bytes" || key == "before_bytes" || key == "after_bytes" {
          let fmt = ByteCountFormatter.string(fromByteCount: num.int64Value, countStyle: .file)
          let friendly = key == "bytes" ? "Size" : label.replacingOccurrences(of: " Bytes", with: "")
          entries.append(ReportEntry(id: key, label: friendly, value: fmt, isIssue: false))
        } else {
          entries.append(ReportEntry(id: key, label: label, value: num.stringValue, isIssue: false))
        }
      } else if let str = val as? String {
        entries.append(
          ReportEntry(
            id: key, label: label, value: str.isEmpty ? "—" : str,
            isIssue: str.lowercased() == "failed" || key == "error"))
      } else if let arr = val as? [Any] {
        if arr.isEmpty {
          entries.append(ReportEntry(id: key, label: label, value: "None", isIssue: false))
        } else {
          let text = arr.map { "\($0)" }.joined(separator: "; ")
          entries.append(ReportEntry(id: key, label: label, value: text, isIssue: key == "issues"))
        }
      } else if let nested = val as? [String: Any] {
        let pairs = nested.keys.sorted().map { k -> String in
          if let inner = nested[k] as? [String: Any] {
            let status = (inner["ok"] as? Bool) == true ? "ok" : "attention"
            let changed = (inner["changed"] as? Bool) == true ? " (updated)" : ""
            return "\(k): \(status)\(changed)"
          }
          return "\(k): \(nested[k]!)"
        }
        entries.append(
          ReportEntry(
            id: key, label: label, value: pairs.isEmpty ? "None" : pairs.joined(separator: " · "),
            isIssue: false))
      }
    }
    return (statusOK, entries, pretty)
  }
}
