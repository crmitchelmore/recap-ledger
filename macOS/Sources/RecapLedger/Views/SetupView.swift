import ServiceManagement
import SwiftUI

struct SetupView: View {
  var section: String? = nil
  @EnvironmentObject var store: Library
  @State private var login = SMAppService.mainApp.status == .enabled
  @State private var compact = false
  @State private var publish = false
  @State private var regroup = false
  let formats = [
    ("markdown", "Markdown / Obsidian"), ("html", "HTML"), ("csv", "CSV"),
    ("ics", "Calendar (.ics)"), ("json", "JSON"), ("jsonl", "JSON Lines"), ("text", "Plain text"),
    ("org", "Org mode"),
  ]
  var body: some View {
    Form {
      if store.demo && !store.rendering {
        Text("Sample data only. Leave Demo to configure your own Mac.").foregroundStyle(.secondary)
      }
      switch section ?? store.selected {
      case "Source": source
      case "Schedule": schedule
      case "Destinations": destinations
      default: maintenance
      }
    }.formStyle(.grouped).disabled(store.busy || (store.demo && !store.rendering))
      .confirmationDialog("Regroup the full archive?", isPresented: $regroup) {
        Button("Regroup") { store.run("rezone") }
      } message: {
        Text("This changes the dates used to group every capture. Make a backup before proceeding.")
      }
      .confirmationDialog("Compact the verified archive?", isPresented: $compact) {
        Button("Compact") { store.run("compact") }
      } message: {
        Text("This rewrites the local SQLite file. Make a backup first.")
      }
      .confirmationDialog("Allow the entire archive to sync to Notion?", isPresented: $publish) {
        Button("Enable Notion") { store.draft.notion = true }
      } message: {
        Text(
          "Anyone with access to the destination can read the exported recaps. Use a dedicated private page."
        )
      }
  }
  func location(_ label: String, _ value: Binding<String>, _ hint: String) -> some View {
    LabeledContent(label) {
      Text(value.wrappedValue.isEmpty ? hint : value.wrappedValue).lineLimit(1).truncationMode(
        .middle
      )
      .help(value.wrappedValue)
      if !value.wrappedValue.isEmpty { Button("Reset") { value.wrappedValue = "" } }
      Button("Choose…") { store.folder(value) }
    }
  }
  @ViewBuilder var source: some View {
    Section("Siri Recaps") {
      Label(
        store.snapshot.rows.isEmpty
          ? "Connect this Mac" : "\(store.snapshot.rows.count) archived recaps",
        systemImage: "waveform"
      )
      .font(.headline)
      Text(
        "Sign in to your Apple Account and enable Siri AI in System Settings. Record a recap on a supported device and allow time for it to sync."
      ).foregroundStyle(.secondary)
      HStack {
        Button("Open Siri Settings") {
          NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
        }
        if section == nil { Button("Run Diagnostics") { store.run("doctor") } }
      }
      location("Source folder", $store.draft.source, "Automatic discovery")
      Text(
        "Leave automatic discovery on unless you want to select the AgentSessionKit folder containing AgentSessionStore.sqlite. The collector reads a temporary copy."
      ).font(.callout).foregroundStyle(.secondary)
    }
    Section("Archive") {
      LabeledContent("Latest capture", value: store.snapshot.newest)
      LabeledContent(
        "Last scan (UTC)",
        value: store.snapshot.checked.map {
          String($0.prefix(19)).replacingOccurrences(of: "T", with: " ")
        } ?? "Never")
      TextField("Time zone", text: $store.draft.zone).disabled(store.snapshot.managed)
      if !store.snapshot.managed && !store.snapshot.rows.isEmpty {
        Text("Save the zone, then regroup the archive. Check exports after changing time zones.")
          .font(.caption).foregroundStyle(.secondary)
        Button("Regroup by Time Zone…") { regroup = true }.disabled(store.dirty || section != nil)
      }
      Button("Show Archive") { store.openFolder("") }
    }
    Section("Privacy") {
      Toggle("Collect topic tags", isOn: $store.draft.topics)
      Toggle("Keep additional source context locally", isOn: $store.draft.context)
      Text(
        "Context can include inferred location and media activity. Changes apply to new observations. Previously saved metadata stays in the archive."
      ).font(.callout).foregroundStyle(.secondary)
    }
  }
  @ViewBuilder var schedule: some View {
    Section("Automatic collection") {
      Toggle("Run on a schedule", isOn: $store.draft.enabled)
      HStack {
        Text("Collect every")
        Spacer()
        TextField("Minutes", value: $store.draft.interval, format: .number).multilineTextAlignment(
          .trailing
        ).labelsHidden().frame(width: 65)
        Text("minutes").foregroundStyle(.secondary)
        Stepper("Interval", value: $store.draft.interval, in: 1...1440).labelsHidden()
        Menu("Presets") {
          ForEach([15, 30, 60, 180, 360, 720, 1440], id: \.self) { i in
            Button(i < 60 ? "\(i) minutes" : i == 1440 ? "Daily" : "\(i/60) hr") {
              store.draft.interval = i
            }
          }
        }.fixedSize()
      }.disabled(!store.draft.enabled)
      if store.snapshot.config.enabled,
        let date = store.snapshot.nextRun.map({ Date(timeIntervalSince1970: $0) }) ?? store.next
      {
        LabeledContent("Next run", value: date.formatted(date: .abbreviated, time: .shortened))
      }
      if store.snapshot.managed {
        Text("A connected worker runs the schedule even when this window is closed.")
          .foregroundStyle(.secondary)
      } else {
        Toggle("Open at login", isOn: $login).onChange(of: login) { _, newValue in
          do {
            if newValue {
              try SMAppService.mainApp.register()
            } else {
              try SMAppService.mainApp.unregister()
            }
          } catch { store.notice = error.localizedDescription }
          login = SMAppService.mainApp.status == .enabled
        }
        Text("Keep Recap Ledger open in the menu bar. Collection resumes after sleep.")
          .foregroundStyle(.secondary)
      }
    }
    Section("Advanced") {
      Stepper(
        "Flag inactivity after \(store.draft.stale) hours", value: $store.draft.stale, in: 1...8760)
      Stepper(
        "Wait \(store.draft.lockWait)s for an active writer", value: $store.draft.lockWait,
        in: 0...60)
    }
  }
  @ViewBuilder var destinations: some View {
    Section("Notion") {
      Toggle(
        "Sync monthly pages",
        isOn: Binding(
          get: { store.draft.notion },
          set: { v in if v { publish = true } else { store.draft.notion = false } }))
      if store.draft.notion {
        if store.snapshot.managed {
          Label("Connected through the local worker", systemImage: "checkmark.circle")
            .foregroundStyle(.green)
          if let target = store.snapshot.destination, let url = URL(string: target),
            url.host == "app.notion.com"
          {
            Link("Open Notion archive", destination: url)
          }
          Toggle("Include capture dates, duration and source", isOn: $store.draft.timing)
          Text(
            "Topic visibility follows the Source setting. Saving a change updates existing pages on the next sync."
          ).font(.caption).foregroundStyle(.secondary)
        } else {
          TextField("Parent page UUID", text: $store.draft.parent)
          Text(
            "Share a private parent page with your integration. In Keychain Access, add a generic password named RecapLedger with your Notion token as the password."
          ).foregroundStyle(.secondary)
          Button("Open Keychain Access") {
            NSWorkspace.shared.open(
              URL(fileURLWithPath: "/System/Library/CoreServices/Applications/Keychain Access.app"))
          }
        }
        Toggle("Verify unchanged pages on every run", isOn: $store.draft.verify)
        if !store.snapshot.managed {
          Button("Preview Notion Changes") { store.run("preview") }.disabled(
            store.dirty || section != nil)
        }
        Button("Verify & Sync") { store.run("verify") }.disabled(store.dirty || section != nil)
      }
    }
    Section("File exports") {
      ForEach(formats, id: \.0) { id, title in
        Toggle(
          title,
          isOn: Binding(
            get: { store.draft.formats.contains(id) },
            set: { value in
              store.draft.formats.removeAll { $0 == id }
              if value { store.draft.formats.append(id) }
            }))
      }
      location(
        "Folder", $store.draft.output,
        store.snapshot.managed ? "Archive / files" : "Archive / exports")
      Text(
        "Select a dedicated private folder. All selected formats contain the entire archive. Disabling a format keeps previously exported files."
      ).font(.caption).foregroundStyle(.secondary)
      HStack {
        Button("Preview") { store.run("preview") }
        Button("Export Now") { store.run("export") }
        Button("Show Files") {
          let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/RecapLedger")
          store.openFolder(
            store.draft.output.isEmpty
              ? base.appendingPathComponent(store.snapshot.managed ? "files" : "exports").path
              : store.draft.output)
        }
      }.disabled(store.dirty || section != nil || store.draft.formats.isEmpty)
    }
  }
  @ViewBuilder var maintenance: some View {
    Section("Storage") {
      LabeledContent("Collector version", value: store.snapshot.version)
      if let backup = store.snapshot.backup {
        LabeledContent("Last verified backup", value: backup)
      }
      Button(store.snapshot.managed ? "Back Up to Encrypted Storage" : "Back Up Database") {
        store.run("backup")
      }
      if !store.snapshot.managed {
        Text(
          "The database backup is local and unencrypted. Back up separate metadata and settings too."
        ).foregroundStyle(.secondary)
      }
      Button("Check Integrity") { store.run("check") }
      Button("Archive Statistics") { store.run("stats") }
      Button("Compact Database…") { compact = true }
    }
    Section("Support") {
      if section == nil { Button("Run Diagnostics") { store.run("doctor") } }
      Button("Show Archive Folder") { store.openFolder("") }
      Link(
        "Setup and recovery guide",
        destination: URL(string: "https://github.com/crmitchelmore/recap-ledger#readme")!)
    }
  }
}
