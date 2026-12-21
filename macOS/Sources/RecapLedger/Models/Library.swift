import Foundation

struct Settings: Codable, Equatable {
  var interval = 360, stale = 48, lockWait = 5
  var enabled = false, verify = true, topics = true, timing = true, context = false, notion = false
  var source = "", output = "", parent = "", zone = "Europe/London"
  var formats: [String] = []
  var credential = ""
}

struct Capture: Codable, Identifiable {
  let id, title, summary, local_start: String
  let duration: Double
  let points, tags: [String]
  var day: String { String(local_start.prefix(10)) }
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
  func matches(_ q: String) -> Bool {
    q.isEmpty
      || ([title, summary, day] + tags + points).contains { $0.localizedCaseInsensitiveContains(q) }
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
