import ServiceManagement
import SwiftUI

struct SetupView: View {
  var section: NavSection? = nil
  @EnvironmentObject var store: Library
  @State private var login = SMAppService.mainApp.status == .enabled
  @State private var compact = false
  @State private var publish = false
  @State private var regroup = false
  @State private var showAdvancedSchedule = false

  private var activeSection: NavSection {
    section ?? store.selected ?? .maintenance
  }

  var body: some View {
    Form {
      if store.demo && !store.rendering {
        Section {
          Label(
            "Sample archive mode — leave Demo in the toolbar to configure your own Mac.",
            systemImage: "sparkles"
          )
          .foregroundStyle(.secondary)
        }
      }

      if section == nil {
        Section {
          HStack(spacing: 12) {
            Image(systemName: activeSection.icon)
              .font(.title2)
              .foregroundStyle(Color.accentColor)
              .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
              Text(activeSection.title).font(.headline)
              Text(activeSection.subtitle)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
          }
          .padding(.vertical, 2)
        }
      }

      switch activeSection {
      case .source: source
      case .schedule: schedule
      case .destinations: destinations
      default: maintenance
      }
    }
    .formStyle(.grouped)
    .disabled(store.busy || (store.demo && !store.rendering))
    .confirmationDialog("Regroup the full archive?", isPresented: $regroup) {
      Button("Regroup") { store.run("rezone") }
    } message: {
      Text(
        "This changes the dates and months used to group every capture. Make a backup before proceeding."
      )
    }
    .confirmationDialog("Compact the verified archive?", isPresented: $compact) {
      Button("Compact") { store.run("compact") }
    } message: {
      Text("This rewrites the local SQLite file to reclaim space. Make a backup first.")
    }
    .confirmationDialog("Allow the entire archive to sync to Notion?", isPresented: $publish) {
      Button("Enable Notion") { store.draft.notion = true }
    } message: {
      Text(
        "Anyone with access to the destination page can read the exported recaps. Use a dedicated private page."
      )
    }
  }

  func location(_ label: String, _ value: Binding<String>, _ hint: String) -> some View {
    LabeledContent(label) {
      HStack(spacing: 8) {
        Text(value.wrappedValue.isEmpty ? hint : value.wrappedValue)
          .foregroundStyle(value.wrappedValue.isEmpty ? .secondary : .primary)
          .lineLimit(1)
          .truncationMode(.middle)
          .help(value.wrappedValue)
        if !value.wrappedValue.isEmpty {
          Button("Reset") { value.wrappedValue = "" }
        }
        Button("Choose…") { store.folder(value) }
      }
    }
  }

  // MARK: - 1. Ingestion: Source & Privacy
  @ViewBuilder var source: some View {
    Section("Siri Recaps Source") {
      HStack(spacing: 12) {
        Image(
          systemName: store.snapshot.rows.isEmpty
            ? "waveform.badge.magnifyingglass" : "checkmark.circle.fill"
        )
        .font(.title3)
        .foregroundStyle(store.snapshot.rows.isEmpty ? Color.accentColor : Color.green)
        VStack(alignment: .leading, spacing: 2) {
          Text(
            store.snapshot.rows.isEmpty
              ? "Ready to connect Siri Recaps"
              : "\(store.snapshot.rows.count) archived recaps"
          )
          .font(.headline)
          Text(
            store.snapshot.rows.isEmpty
              ? "Sign in to your Apple Account, enable Siri AI, and grant Full Disk Access if prompted."
              : "Latest capture: \(store.snapshot.newest)"
          )
          .font(.callout)
          .foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 2)

      HStack(spacing: 10) {
        Button("Open Siri Settings") {
          NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
        }
        Button("Full Disk Access") {
          NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
          )
        }
        if section == nil {
          Button("Run Diagnostics") { store.run("doctor") }
        }
      }

      location("Source folder", $store.draft.source, "Automatic discovery (recommended)")
      Text(
        "Automatic discovery finds AgentSessionStore.sqlite on this Mac and reads a temporary snapshot copy without modifying Siri’s database."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }

    Section("Privacy & Metadata") {
      Toggle(isOn: $store.draft.topics) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Collect topic tags")
          Text("Enables clickable topic filters in Library and top-topic summaries in Digests.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      Toggle(isOn: $store.draft.context) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Keep additional source context locally")
          Text(
            "May include inferred location and media playback activity. Stays local; changes apply to new observations only."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
      }
    }
  }

  // MARK: - 1. Ingestion: Auto-Collect Schedule
  @ViewBuilder var schedule: some View {
    Section("What Runs Automatically") {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(systemName: store.draft.enabled ? "arrow.triangle.2.circlepath.circle.fill" : "hand.tap")
            .foregroundStyle(store.draft.enabled ? Color.green : Color.secondary)
          Text(
            store.draft.enabled
              ? "\(store.draft.intervalDescription): collect Siri recaps → update archive → run enabled exports"
              : "Manual mode: collection and exports run only when you click Collect Now or Export Now"
          )
          .font(.callout.weight(.medium))
        }
        HStack {
          Text("Auto-export targets: \(store.draft.activeExportSummary)")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          if section == nil {
            Button("Configure Exports →") { store.selected = .destinations }
              .buttonStyle(.link)
              .font(.caption)
          }
        }
      }
      .padding(.vertical, 2)
    }

    Section("Collection Schedule") {
      Toggle("Collect automatically on a schedule", isOn: $store.draft.enabled)

      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Frequency")
          Text(store.draft.intervalDescription)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Menu("Presets") {
          ForEach([15, 30, 60, 180, 360, 720, 1440], id: \.self) { mins in
            Button(Settings.describeInterval(mins)) {
              store.draft.interval = mins
            }
          }
        }
        .fixedSize()
        TextField("Minutes", value: $store.draft.interval, format: .number)
          .textFieldStyle(.roundedBorder)
          .multilineTextAlignment(.trailing)
          .labelsHidden()
          .frame(width: 64)
        Text("min").foregroundStyle(.secondary)
        Stepper("Interval", value: $store.draft.interval, in: 1...1440).labelsHidden()
      }
      .disabled(!store.draft.enabled)

      if store.snapshot.config.enabled,
        let date = store.snapshot.nextRun.map({ Date(timeIntervalSince1970: $0) }) ?? store.next
      {
        LabeledContent("Next scheduled run", value: date.formatted(date: .abbreviated, time: .shortened))
      }

      if store.snapshot.managed {
        Label(
          "A connected background worker runs the schedule even when this window is closed.",
          systemImage: "server.rack"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
      } else {
        Toggle(isOn: $login) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Open Recap Ledger at login")
            Text("Keeps the menu bar icon running so scheduled collections resume automatically after sleep.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .onChange(of: login) { _, newValue in
          do {
            if newValue {
              try SMAppService.mainApp.register()
            } else {
              try SMAppService.mainApp.unregister()
            }
          } catch { store.notice = error.localizedDescription }
          login = SMAppService.mainApp.status == .enabled
        }
      }
    }

    if section == nil {
      Section {
        DisclosureGroup("Advanced thresholds", isExpanded: $showAdvancedSchedule) {
          Stepper(value: $store.draft.stale, in: 1...8760) {
            VStack(alignment: .leading, spacing: 2) {
              Text("Flag source inactivity after \(store.draft.stale) hours")
              Text("Shows a stale warning in the sidebar if Siri hasn’t synced new recaps.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          Stepper(value: $store.draft.lockWait, in: 0...60) {
            VStack(alignment: .leading, spacing: 2) {
              Text("Wait up to \(store.draft.lockWait)s for another writer")
              Text("Prevents conflicts if a CLI run or backup holds the archive lock.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
    }
  }

  // MARK: - 3. Export & Auto-Export
  @ViewBuilder var destinations: some View {
    Section("Auto-Export & Manual Runs") {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Image(
            systemName: store.draft.activeExportCount > 0
              ? (store.draft.enabled ? "checkmark.circle.fill" : "arrow.up.forward.circle.fill")
              : "internaldrive"
          )
          .foregroundStyle(
            store.draft.activeExportCount > 0
              ? (store.draft.enabled ? Color.green : Color.accentColor) : Color.secondary)
          VStack(alignment: .leading, spacing: 2) {
            if store.draft.activeExportCount == 0 {
              Text("Local archive only — no export destinations enabled")
                .font(.callout.weight(.medium))
              Text("Enable file formats or Notion below to export manually or automatically after collection.")
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if store.draft.enabled {
              Text("Auto-export active (\(store.draft.intervalDescription))")
                .font(.callout.weight(.medium))
              Text("Enabled destinations (\(store.draft.activeExportSummary)) update automatically whenever collection runs.")
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
              Text("Exports enabled for manual runs (\(store.draft.activeExportSummary))")
                .font(.callout.weight(.medium))
              Text("Exports run when you click Collect Now or Export Now. Turn on Auto-Collect to run on a schedule.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          Spacer()
          if section == nil && !store.draft.enabled && store.draft.activeExportCount > 0 {
            Button("Enable Schedule →") { store.selected = .schedule }
              .buttonStyle(.link)
              .font(.caption)
          }
        }

        if section == nil {
          HStack(spacing: 10) {
            Button("Preview Changes") { store.run("preview") }
              .disabled(store.dirty || store.draft.activeExportCount == 0)
              .help(
                store.dirty
                  ? "Save changes before previewing"
                  : "Dry-run enabled exports without writing files or Notion pages")
            Button("Export Now") { store.run("export") }
              .buttonStyle(.borderedProminent)
              .disabled(store.dirty || store.draft.activeExportCount == 0)
              .help(
                store.dirty
                  ? "Save changes before exporting"
                  : "Write all enabled destinations immediately")
            Button("Open Export Folder") {
              let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support/RecapLedger")
              store.openFolder(
                store.draft.output.isEmpty
                  ? base.appendingPathComponent(store.snapshot.managed ? "files" : "exports").path
                  : store.draft.output)
            }
          }
        }
      }
      .padding(.vertical, 2)
    }

    Section("Notion Monthly Sync") {
      if !store.snapshot.managed {
        NotionConnectionView(setup: section != nil)
      } else {
        Toggle(
          "Sync monthly pages",
          isOn: Binding(
            get: { store.draft.notion },
            set: { v in if v { publish = true } else { store.draft.notion = false } }))
        if store.draft.notion {
          Label("Connected through the local worker", systemImage: "checkmark.circle.fill")
            .foregroundStyle(.green)
          if let target = store.snapshot.destination, let url = URL(string: target),
            url.host == "app.notion.com"
          {
            Link("Open Notion archive", destination: url)
          }
          Toggle("Include capture dates, duration and source", isOn: $store.draft.timing)
          Text(
            "Topic visibility follows the Source & Privacy setting. Saving a change updates existing pages on the next sync."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          Toggle("Verify unchanged pages on every run", isOn: $store.draft.verify)
          Button("Verify & Sync") { store.run("verify") }
            .disabled(store.dirty || section != nil)
        }
      }
    }

    Section("Local File Exports") {
      HStack(spacing: 8) {
        Text("Quick presets:")
          .font(.caption)
          .foregroundStyle(.secondary)
        Button("Obsidian / Notes") {
          store.draft.formats = ["markdown", "html"]
        }
        .controlSize(.small)
        Button("Structured Data") {
          store.draft.formats = ["json", "csv"]
        }
        .controlSize(.small)
        if !store.draft.formats.isEmpty {
          Button("Clear All") {
            store.draft.formats = []
          }
          .controlSize(.small)
        }
      }

      location(
        "Destination folder", $store.draft.output,
        store.snapshot.managed ? "Archive / files (default)" : "Archive / exports (default)")
      Text(
        "Use a dedicated private folder (0700). Each enabled format writes the complete archive; disabling a format leaves existing files untouched."
      )
      .font(.caption)
      .foregroundStyle(.secondary)

      ForEach(ExportFormatInfo.all) { info in
        Toggle(
          isOn: Binding(
            get: { store.draft.formats.contains(info.id) },
            set: { value in
              store.draft.formats.removeAll { $0 == info.id }
              if value { store.draft.formats.append(info.id) }
            })
        ) {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(info.title)
              Text(info.filename)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            }
            Text(info.detail)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }

  // MARK: - 2. Organise & Manage: Archive & Health
  @ViewBuilder var maintenance: some View {
    Section("Archive Overview") {
      LabeledContent("Archived recaps", value: "\(store.snapshot.rows.count)")
      LabeledContent("Latest capture", value: store.snapshot.newest)
      LabeledContent(
        "Last scan (UTC)",
        value: store.snapshot.checked.map {
          String($0.prefix(19)).replacingOccurrences(of: "T", with: " ")
        } ?? "Never")
      LabeledContent("Collector version", value: store.snapshot.version.isEmpty ? "—" : store.snapshot.version)
      Button("Open Archive Folder") { store.openFolder("") }
    }

    Section("Time Zone & Day Grouping") {
      LabeledContent("Archive time zone") {
        HStack(spacing: 8) {
          TextField("Time zone", text: $store.draft.zone, prompt: Text("e.g. Europe/London"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 210)
            .disabled(store.snapshot.managed)
          if !store.draft.isValidTimeZone {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .help("Enter a valid IANA time zone identifier such as Europe/London or America/New_York")
          }
          Menu("Common") {
            Button("This Mac (\(TimeZone.current.identifier))") {
              store.draft.zone = TimeZone.current.identifier
            }
            Divider()
            ForEach(Settings.commonTimeZones, id: \.self) { tz in
              Button(tz) { store.draft.zone = tz }
            }
          }
          .fixedSize()
          .disabled(store.snapshot.managed)
        }
      }

      if !store.snapshot.managed && !store.snapshot.rows.isEmpty {
        HStack {
          Text("Save a new zone, then regroup to recompute day/month buckets across existing recaps.")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button("Regroup Archive…") { regroup = true }
            .disabled(store.dirty || !store.draft.isValidTimeZone || section != nil)
        }
      }
    }

    Section("Backups & Integrity") {
      if let backup = store.snapshot.backup {
        LabeledContent("Last verified backup", value: backup)
      }
      HStack(spacing: 10) {
        Button(store.snapshot.managed ? "Back Up to Encrypted Storage" : "Back Up Database") {
          store.run("backup")
        }
        Button("Check Integrity") { store.run("check") }
        Button("Archive Statistics") { store.run("stats") }
        Button("Compact Database…") { compact = true }
      }
      if !store.snapshot.managed {
        Text(
          "Backups are saved to a sibling “Recap Ledger Backups” folder and are verified with SQLite integrity checks. Back up metadata and settings separately."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }

    Section("Diagnostics & Support") {
      HStack(spacing: 12) {
        if section == nil {
          Button("Run Diagnostics") { store.run("doctor") }
        }
        Link(
          "Setup and Recovery Guide",
          destination: URL(string: "https://github.com/crmitchelmore/recap-ledger#readme")!)
      }
    }
  }
}
