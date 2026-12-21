import AppKit
import Foundation

enum NavSection: String, CaseIterable, Identifiable, Hashable {
  case source = "Source"
  case schedule = "Schedule"
  case library = "Library"
  case digests = "Digests"
  case review = "Review"
  case maintenance = "Maintenance"
  case destinations = "Destinations"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .source: return "Source & Privacy"
    case .schedule: return "Auto-Collect"
    case .library: return "Library"
    case .digests: return "Digests"
    case .review: return "Follow-ups"
    case .maintenance: return "Archive & Health"
    case .destinations: return "Exports & Sync"
    }
  }

  var icon: String {
    switch self {
    case .source: return "waveform"
    case .schedule: return "clock.arrow.circlepath"
    case .library: return "books.vertical"
    case .digests: return "calendar"
    case .review: return "checklist"
    case .maintenance: return "externaldrive"
    case .destinations: return "arrow.up.forward.square"
    }
  }

  var subtitle: String {
    switch self {
    case .source:
      return "Connect the local Siri store, check permissions, and choose what metadata to retain."
    case .schedule:
      return "Keep your archive current automatically and trigger enabled exports on every run."
    case .library:
      return "Browse, search, filter by topic, and copy notes from your archived recaps."
    case .digests:
      return "Review weekly or monthly summaries and jump straight into topics."
    case .review:
      return "Inspect decisions, commitments, reminders, and tasks spotted locally in recap text."
    case .maintenance:
      return "Manage archive time zone, verified backups, integrity checks, and storage."
    case .destinations:
      return "Configure local file formats and Notion sync for automatic or on-demand exports."
    }
  }

  var snapshotFilename: String { rawValue.lowercased() + ".png" }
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
  var enabled = false, verify = true, topics = true, timing = true, context = false, notion = false
  var source = "", output = "", parent = "", zone = "Europe/London"
  var formats: [String] = []
  var credential = ""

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

struct Capture: Codable, Identifiable, Hashable {
  let id, title, summary, local_start: String
  let duration: Double
  let points, tags: [String]

  var day: String { String(local_start.prefix(10)) }
  var month: String { String(local_start.prefix(7)) }
  var time: String { String(local_start.dropFirst(11).prefix(5)) }
  var minutes: Int { max(1, Int((duration / 60).rounded())) }

  var lines: [String] {
    Array(Set(points + summary.components(separatedBy: .init(charactersIn: ".;\n"))))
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
      || ([title, summary, day] + tags + points).contains { $0.localizedCaseInsensitiveContains(q) }
  }

  var markdownDocument: String {
    var out = ["# \(title)", ""]
    out.append("**Date:** \(RecapFormat.dayLabel(day)) at \(time) (\(minutes) min)")
    if !tags.isEmpty {
      out.append("**Topics:** " + tags.map { "#\($0.replacingOccurrences(of: " ", with: "-"))" }.joined(separator: " "))
    }
    out.append("")
    out.append(summary)
    if !points.isEmpty {
      out.append("")
      out.append("## Key Points")
      for point in points { out.append("- \(point)") }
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
    if !points.isEmpty {
      out.append("")
      for point in points { out.append("• \(point)") }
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
    return Capture(
      id: "demo-\(i)", title: titles[i], summary: briefs[i],
      local_start: "2026-05-\(24-i)T\(16-i/2):15:00+01:00", duration: Double(1020 - i * 68),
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
    let sameMonth = f.calendar.component(.month, from: start) == f.calendar.component(.month, from: end)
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
        if key == "bytes" {
          let fmt = ByteCountFormatter.string(fromByteCount: num.int64Value, countStyle: .file)
          entries.append(ReportEntry(id: key, label: "Size", value: fmt, isIssue: false))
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
