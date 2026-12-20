import SwiftUI

struct CaptureList: View {
  @EnvironmentObject var store: Library
  @State var filter = ""
  @State private var setup = false
  var body: some View {
    let rows = store.filtered.filter { filter.isEmpty || $0.day.hasPrefix(filter) }
    let groups = Dictionary(grouping: rows, by: \.day)
    VStack(spacing: 0) {
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Search titles, notes, dates and topics", text: $store.query).textFieldStyle(
          .plain)
        if !store.query.isEmpty {
          Button("Clear", systemImage: "xmark.circle.fill") { store.query = "" }.labelStyle(
            .iconOnly
          ).buttonStyle(.plain)
        }
        Picker("Month", selection: $filter) {
          Text("All months").tag("")
          ForEach(
            Set(store.snapshot.rows.map { String($0.day.prefix(7)) }).sorted(by: >), id: \.self
          ) { Text($0).tag($0) }
        }.labelsHidden().fixedSize()
      }.padding(.horizontal, 22).padding(.vertical, 14)
      Divider()
      if rows.isEmpty {
        ContentUnavailableView {
          Label(
            store.snapshot.rows.isEmpty ? "Your recap library" : "No matching recaps",
            systemImage: "waveform")
        } description: {
          Text(
            store.snapshot.rows.isEmpty
              ? "Choose the Siri store on this Mac to begin. You can also explore with sample data."
              : "Try another month or a shorter search.")
        } actions: {
          if store.snapshot.rows.isEmpty {
            Button("Set Up Recap Ledger") { setup = true }.buttonStyle(.borderedProminent)
            Button("Try Demo") {
              store.demo = true
              store.run()
            }
          } else {
            Button("Clear Filters") {
              store.query = ""
              filter = ""
            }
          }
        }
      } else {
        List {
          ForEach(groups.keys.sorted(by: >), id: \.self) { day in
            Section {
              ForEach(groups[day] ?? []) { item in
                Button {
                  store.show(item)
                } label: {
                  HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) {
                      Text(item.time).monospacedDigit().fontWeight(.medium)
                      Text("\(item.minutes) min").font(.caption).foregroundStyle(.secondary)
                    }.frame(width: 54, alignment: .leading)
                    VStack(alignment: .leading, spacing: 5) {
                      Text(item.title).font(.headline).lineLimit(1)
                      Text(item.summary).lineLimit(2).foregroundStyle(.secondary)
                      if !item.tags.isEmpty {
                        Text(item.tags.prefix(4).joined(separator: "   ·   ")).lineLimit(1).font(
                          .caption
                        ).foregroundStyle(.tint)
                      }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                  }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .padding(.vertical, 9)
                }.buttonStyle(.plain)
              }
            } header: {
              Text(dayLabel(day)).font(.headline).foregroundStyle(.secondary)
            }
          }
        }.listStyle(.inset)
      }
    }
    .sheet(isPresented: $setup) { QuickStart() }
  }
}

private func dayLabel(_ day: String) -> String {
  let f = DateFormatter()
  f.locale = Locale(identifier: "en_GB")
  f.dateFormat = "yyyy-MM-dd"
  guard let d = f.date(from: day) else { return day }
  f.dateFormat = "EEEE, d MMMM yyyy"
  return f.string(from: d)
}

struct CaptureDetail: View {
  @EnvironmentObject var store: Library
  @Environment(\.dismiss) var dismiss
  let item: Capture
  var related: [Capture] {
    let tags = Set(item.tags.map { $0.lowercased() })
    return store.snapshot.rows.filter {
      $0.id != item.id && !tags.isDisjoint(with: $0.tags.map { $0.lowercased() })
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("\(dayLabel(item.day)) · \(item.time) · \(item.minutes) min").foregroundStyle(
          .secondary)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Text(item.title).font(.title.bold())
          if !item.tags.isEmpty {
            Text(item.tags.joined(separator: "  ·  ")).foregroundStyle(.tint)
          }
          Text(item.summary).font(.body).lineSpacing(4)
          ForEach(item.points.indices, id: \.self) { i in Text("•  " + item.points[i]) }
          if !related.isEmpty {
            Divider()
            Text("Shared topics").font(.headline)
            ForEach(related.prefix(6)) { r in
              Button(r.day + "  " + r.title) { store.show(r) }.buttonStyle(.link)
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
      }
    }.padding(24).frame(width: 640, height: 500)
  }
}

struct DigestView: View {
  @EnvironmentObject var store: Library
  @State private var weekly = true
  @State private var at = ""
  var body: some View {
    let groups = Dictionary(grouping: store.snapshot.rows) { r in
      weekly ? weekStart(r.day) : String(r.day.prefix(7))
    }
    let keys = groups.keys.sorted(by: >)
    let key = keys.contains(at) ? at : keys.first ?? ""
    let items = groups[key] ?? []
    let tags = Dictionary(grouping: items.flatMap(\.tags), by: { $0 }).sorted {
      $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count
    }
    List {
      HStack {
        Picker("Period", selection: $weekly) {
          Text("Week").tag(true)
          Text("Month").tag(false)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 175)
        Spacer()
        Picker("Starting", selection: Binding(get: { key }, set: { at = $0 })) {
          ForEach(keys, id: \.self) { Text($0).tag($0) }
        }.fixedSize()
      }
      Section("Overview") {
        Text(
          "\(items.count) recaps  ·  \(items.reduce(0){$0+$1.minutes}) minutes  ·  \(Set(items.map(\.day)).count) days"
        ).font(.title3.weight(.medium))
        if !tags.isEmpty {
          Text(tags.prefix(8).map { "\($0.key) (\($0.value.count))" }.joined(separator: "   ·   "))
            .foregroundStyle(.tint)
        }
      }
      Section("Highlights by day") {
        ForEach(items) { item in
          Button {
            store.show(item)
          } label: {
            VStack(alignment: .leading, spacing: 5) {
              Text(item.day + "   " + item.title).bold()
              Text(item.summary.prefix(220)).lineLimit(3).foregroundStyle(.secondary)
            }.padding(.vertical, 6)
          }.buttonStyle(.plain)
        }
      }
    }.listStyle(.inset)
  }
  func weekStart(_ day: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_GB")
    f.calendar = Calendar(identifier: .iso8601)
    f.dateFormat = "yyyy-MM-dd"
    guard let d = f.date(from: day),
      let date = f.calendar.dateInterval(of: .weekOfYear, for: d)?.start
    else { return day }
    return f.string(from: date)
  }
}

struct ReviewView: View {
  @EnvironmentObject var store: Library
  @State var kind = "All"
  var body: some View {
    let rows = store.snapshot.rows.filter { r in
      r.signals.contains { kind == "All" || $0.0 == kind }
    }
    VStack(alignment: .leading) {
      Text("Possible follow-ups from recap text. Review the original before acting.")
        .foregroundStyle(.secondary)
      Picker("Type", selection: $kind) {
        ForEach(["All", "Decision", "Commitment", "Reminder", "Task"], id: \.self) {
          Text($0).tag($0)
        }
      }.pickerStyle(.segmented).labelsHidden()
      if rows.isEmpty {
        ContentUnavailableView("No suggestions", systemImage: "checkmark.circle")
      } else {
        List(rows) { item in
          let signals = item.signals.filter { kind == "All" || $0.0 == kind }
          VStack(alignment: .leading, spacing: 8) {
            Button(item.day + "   " + item.title) { store.show(item) }.buttonStyle(.link)
            ForEach(signals.indices, id: \.self) { i in
              Text(signals[i].0 + "   ").bold() + Text(signals[i].1)
            }
          }.padding(.vertical, 6).textSelection(.enabled)
        }.listStyle(.inset)
      }
    }.padding()
  }
}
