import SwiftUI

struct ContentView: View {
  @EnvironmentObject var store: Library
  var body: some View {
    NavigationSplitView {
      List(selection: $store.selected) {
        Section("Archive") {
          Label("Library", systemImage: "books.vertical").tag("Library").badge(
            store.snapshot.rows.count)
          Label("Digests", systemImage: "calendar").tag("Digests")
          Label("Review", systemImage: "checklist").tag("Review")
        }
        Section("Setup") {
          Label("Source", systemImage: "waveform").tag("Source")
          Label("Schedule", systemImage: "clock").tag("Schedule")
          Label("Destinations", systemImage: "arrow.up.forward.square").tag("Destinations")
          Label("Maintenance", systemImage: "externaldrive").tag("Maintenance")
        }
      }
      .navigationSplitViewColumnWidth(min: 182, ideal: 198, max: 240)
      .safeAreaInset(edge: .bottom) {
        VStack(alignment: .leading, spacing: 6) {
          Label(
            store.demo ? "Sample data" : store.snapshot.managed ? "Managed worker" : "This Mac",
            systemImage: store.demo ? "sparkles" : "desktopcomputer"
          ).font(.headline)
          Text(
            store.demo
              ? "No live connections"
              : store.snapshot.stale
                ? "Source is stale"
                : store.snapshot.config.enabled
                  ? "Every \(store.snapshot.config.interval) min" : "Manual collection"
          )
          .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
      }
    } detail: {
      VStack(spacing: 0) {
        if !store.notice.isEmpty || store.snapshot.issue != nil {
          HStack {
            Text(store.notice.isEmpty ? store.snapshot.issue ?? "" : store.notice).lineLimit(3)
              .textSelection(.enabled)
            Spacer()
            if !store.notice.isEmpty { Button("Dismiss") { store.notice = "" } }
          }.font(.callout).padding(10).background(.quaternary)
        }
        switch store.selected {
        case "Library": CaptureList()
        case "Review": ReviewView()
        case "Digests": DigestView()
        default: SetupView()
        }
        if store.dirty {
          Divider()
          HStack {
            Text("Unsaved changes").foregroundStyle(.secondary)
            Spacer()
            Button("Revert") { store.draft = store.snapshot.config }
            Button("Save Changes") { store.run("save") }.buttonStyle(.borderedProminent)
          }.padding(12).disabled(store.busy)
        }
      }
      .navigationTitle(store.selected ?? "Recap Ledger")
      .toolbar {
        if store.busy { ProgressView().controlSize(.small) }
        if store.demo {
          Button("Leave Demo") {
            store.demo = false
            store.snapshot = Snapshot()
            store.draft = Settings()
            store.run()
          }
        } else {
          Button("Refresh", systemImage: "arrow.clockwise") { store.run() }.disabled(store.busy)
          Button("Collect Now", systemImage: "arrow.down.circle") { store.run("collect") }
            .labelStyle(.titleAndIcon).disabled(store.busy || store.dirty)
        }
      }
    }
    .sheet(item: $store.focus) { item in CaptureDetail(item: item).id(item.id) }
    .sheet(
      isPresented: Binding(get: { !store.report.isEmpty }, set: { if !$0 { store.report = "" } })
    ) {
      VStack(alignment: .leading) {
        Text("Activity report").font(.title2.bold())
        ScrollView {
          Text(formatted(store.report)).font(.body.monospaced()).textSelection(.enabled).frame(
            maxWidth: .infinity, alignment: .leading)
        }
        HStack {
          Spacer()
          Button("Done") { store.report = "" }.keyboardShortcut(.defaultAction)
        }
      }.padding(22).frame(width: 540, height: 390)
    }
  }
  func formatted(_ message: String) -> String {
    guard let object = try? JSONSerialization.jsonObject(with: Data(message.utf8)),
      let data = try? JSONSerialization.data(
        withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    else { return message }
    return String(decoding: data, as: UTF8.self)
  }
}
