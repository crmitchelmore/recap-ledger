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
  @State private var openedPrivacySettings = false

  // Local state for Manual One-Off Export (never alters saved Auto-Export settings)
  @State private var oneOffFormats: Set<String> = ["markdown"]
  @State private var oneOffOutput: String = ""
  @State private var oneOffInitialized = false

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
      case .destinations: autoExport
      case .manualExport: manualExport
      default: maintenance
      }
    }
    .formStyle(.grouped)
    .disabled(store.busy || (store.demo && !store.rendering))
    .onAppear {
      if activeSection == .source { store.refreshPermissions() }
      syncOneOffDefaultsIfNeeded()
    }
    .onChange(of: activeSection) { _, newValue in
      if newValue == .source { store.refreshPermissions() }
      if newValue == .manualExport { syncOneOffDefaultsIfNeeded() }
    }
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

  private func syncOneOffDefaultsIfNeeded() {
    guard !oneOffInitialized else { return }
    oneOffInitialized = true
    if !store.snapshot.config.formats.isEmpty {
      oneOffFormats = Set(store.snapshot.config.formats)
    }
    oneOffOutput = store.snapshot.config.output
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

  private func statusPill(_ title: String, color: Color) -> some View {
    Text(title)
      .font(.caption.weight(.semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(color.opacity(0.12))
      .clipShape(Capsule())
  }

  // MARK: - 1. Ingestion: Source & Privacy
  @ViewBuilder var source: some View {
    Section("macOS Permissions") {
      // Row 1: Full Disk Access (live TCC functional probe)
      HStack(alignment: .center, spacing: 12) {
        Image(
          systemName: (store.permissions.fullDiskAccess == .granted
            || store.permissions.fullDiskAccess == .managedByWorker)
            ? "checkmark.shield.fill"
            : (store.permissions.fullDiskAccess == .denied
              ? "exclamationmark.shield.fill" : "shield")
        )
        .font(.title3)
        .foregroundStyle(
          (store.permissions.fullDiskAccess == .granted
            || store.permissions.fullDiskAccess == .managedByWorker)
            ? Color.green
            : (store.permissions.fullDiskAccess == .denied ? Color.orange : Color.secondary)
        )
        .frame(width: 22)

        VStack(alignment: .leading, spacing: 2) {
          Text("Full Disk Access")
            .font(.callout.weight(.medium))
          Text(store.permissions.fullDiskSummary)
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Spacer(minLength: 8)

        statusPill(
          store.permissions.fullDiskAccess.badgeTitle,
          color: (store.permissions.fullDiskAccess == .granted
            || store.permissions.fullDiskAccess == .managedByWorker)
            ? .green : (store.permissions.fullDiskAccess == .denied ? .orange : .secondary)
        )
      }
      .padding(.vertical, 2)

      // Row 2: Siri Recaps Source Access
      HStack(alignment: .center, spacing: 12) {
        Image(
          systemName: store.permissions.sourceAccess.isHealthy
            ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        )
        .font(.title3)
        .foregroundStyle(store.permissions.sourceAccess.isHealthy ? Color.green : Color.orange)
        .frame(width: 22)

        VStack(alignment: .leading, spacing: 2) {
          Text("Siri Recaps Store")
            .font(.callout.weight(.medium))
          Text(store.permissions.sourceSummary)
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        Spacer(minLength: 8)

        statusPill(
          store.permissions.sourceAccess.badgeTitle,
          color: store.permissions.sourceAccess.isHealthy ? .green : .orange
        )
      }
      .padding(.vertical, 2)

      // Minimal contextual permission actions
      HStack(spacing: 10) {
        if store.permissions.needsAttention {
          Button("Open Full Disk Access…") {
            openedPrivacySettings = true
            MacPermissions.openFullDiskAccessSettings()
          }
          .buttonStyle(.borderedProminent)

          Button("Show App in Finder") {
            MacPermissions.revealAppInFinder()
          }
          .help("Reveal Recap Ledger.app so you can drag it into Full Disk Access if needed")

          if openedPrivacySettings && MacPermissions.canRelaunchAppBundle {
            Button("Relaunch App") {
              MacPermissions.relaunchApp()
            }
            .help("macOS may require relaunching after enabling Full Disk Access")
          }
        } else {
          Button("Open Full Disk Access…") {
            MacPermissions.openFullDiskAccessSettings()
          }
        }

        Button("Recheck") {
          store.refreshPermissions()
        }

        if section == nil {
          Button("Run Diagnostics") { store.run("doctor") }
        }
      }

      if store.permissions.needsAttention {
        Text(
          "In System Settings → Privacy & Security → Full Disk Access, enable Recap Ledger. Status updates automatically when you switch back; relaunch if macOS prompts."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }

    Section("Siri Recaps Source") {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(
            store.snapshot.rows.isEmpty
              ? "No recaps archived yet"
              : "\(store.snapshot.rows.count) archived recaps"
          )
          .font(.callout.weight(.medium))
          Text(
            store.snapshot.rows.isEmpty
              ? "Sign in to your Apple Account, enable Siri AI, and record a recap on a supported device."
              : "Latest capture: \(store.snapshot.newest)"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        Spacer()
        Button("Open Siri Settings") {
          MacPermissions.openSiriSettings()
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

    Section("Other Sources") {
      VStack(alignment: .leading, spacing: 4) {
        Text("Extensible via source adapters")
          .font(.callout.weight(.medium))
        Text(
          "Recap Ledger currently ingests macOS Siri Recaps out of the box. Additional capture sources can be configured by implementing a source adapter in code (recap_ledger/) and registering it in the app."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .padding(.vertical, 2)
    }
  }

  // MARK: - 1. Ingestion: Auto-Collect Schedule
  @ViewBuilder var schedule: some View {
    Section("What Runs Automatically") {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(
            systemName: store.draft.enabled
              ? "arrow.triangle.2.circlepath.circle.fill" : "hand.tap"
          )
          .foregroundStyle(store.draft.enabled ? Color.green : Color.secondary)
          Text(
            store.draft.enabled
              ? "\(store.draft.intervalDescription): collect Siri recaps → update archive → run Auto-Export"
              : "Manual mode: collection runs only when you click Collect Now"
          )
          .font(.callout.weight(.medium))
        }
        HStack {
          Text("Auto-Export targets: \(store.draft.activeExportSummary)")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          if section == nil {
            Button("Configure Auto-Export →") { store.selected = .destinations }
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
        LabeledContent(
          "Next scheduled run", value: date.formatted(date: .abbreviated, time: .shortened))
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
            Text(
              "Keeps the menu bar icon running so scheduled collections resume automatically after sleep."
            )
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
        DisclosureGroup("Optional safeguards", isExpanded: $showAdvancedSchedule) {
          VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $store.draft.staleAlerts) {
              VStack(alignment: .leading, spacing: 2) {
                Text("Inactivity alert")
                Text("Show a subtle reminder if no new recaps arrive within the chosen window.")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }

            if store.draft.staleAlerts {
              LabeledContent("Alert after") {
                Picker("Inactivity window", selection: $store.draft.stale) {
                  ForEach(Settings.stalePresets, id: \.hours) { preset in
                    Text(preset.label).tag(preset.hours)
                  }
                  if !Settings.stalePresets.contains(where: { $0.hours == store.draft.stale }) {
                    Text("\(store.draft.stale) hours").tag(store.draft.stale)
                  }
                }
                .labelsHidden()
                .frame(width: 140)
              }
            }

            Divider()

            Toggle(
              isOn: Binding(
                get: { store.draft.lockWait > 0 },
                set: { enabled in store.draft.lockWait = enabled ? 5 : 0 }
              )
            ) {
              VStack(alignment: .leading, spacing: 2) {
                Text("Wait if archive is busy")
                Text(
                  "Pause briefly instead of skipping if a backup or CLI run is writing to the archive."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
              }
            }

            if store.draft.lockWait > 0 {
              LabeledContent("Wait up to") {
                Picker("Lock wait", selection: $store.draft.lockWait) {
                  ForEach(Settings.lockWaitPresets, id: \.seconds) { preset in
                    Text(preset.label).tag(preset.seconds)
                  }
                  if !Settings.lockWaitPresets.contains(where: { $0.seconds == store.draft.lockWait })
                  {
                    Text("\(store.draft.lockWait) seconds").tag(store.draft.lockWait)
                  }
                }
                .labelsHidden()
                .frame(width: 140)
              }
            }
          }
          .padding(.top, 6)
        }
      }
    }
  }

  // MARK: - 3. Export & Sync: Auto-Export (Scheduled)
  @ViewBuilder var autoExport: some View {
    Section("Automatic Export Schedule") {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          Image(
            systemName: store.draft.activeExportCount > 0
              ? (store.draft.enabled ? "checkmark.circle.fill" : "clock.badge.exclamationmark")
              : "internaldrive"
          )
          .foregroundStyle(
            store.draft.activeExportCount > 0
              ? (store.draft.enabled ? Color.green : Color.orange) : Color.secondary)

          VStack(alignment: .leading, spacing: 2) {
            if store.draft.activeExportCount == 0 {
              Text("No Auto-Export destinations enabled")
                .font(.callout.weight(.medium))
              Text(
                "Turn on Notion or local file formats below so they stay up to date automatically whenever collection runs."
              )
              .font(.caption)
              .foregroundStyle(.secondary)
            } else if store.draft.enabled {
              Text("Auto-Export active · \(store.draft.intervalDescription)")
                .font(.callout.weight(.medium))
              Text(
                "\(store.draft.activeExportSummary) update automatically on every scheduled run and Collect Now."
              )
              .font(.caption)
              .foregroundStyle(.secondary)
            } else {
              Text("Auto-Export destinations ready (schedule paused)")
                .font(.callout.weight(.medium))
              Text(
                "Auto-Collect is currently off. Turn on a schedule to export automatically, or use One-Off Export anytime."
              )
              .font(.caption)
              .foregroundStyle(.secondary)
            }
          }
          Spacer()
        }

        if section == nil {
          HStack(spacing: 12) {
            Button(store.draft.enabled ? "Edit Schedule →" : "Turn On Schedule →") {
              store.selected = .schedule
            }
            .buttonStyle(.link)
            .font(.caption)

            Button("Run One-Off Export →") {
              store.selected = .manualExport
            }
            .buttonStyle(.link)
            .font(.caption)
          }
        }
      }
      .padding(.vertical, 2)
    }

    Section("Notion Monthly Sync") {
      if !store.snapshot.managed {
        NotionConnectionView(setup: section != nil)
      } else {
        HStack {
          Label(
            store.draft.notion
              ? "Connected through the local worker"
              : "Managed by local worker (sync paused)",
            systemImage: store.draft.notion ? "checkmark.circle.fill" : "server.rack"
          )
          .foregroundStyle(store.draft.notion ? .green : .secondary)
          Spacer()
          if let target = store.snapshot.destination, let url = URL(string: target),
            url.host == "app.notion.com"
          {
            Link("Open Notion Archive", destination: url)
          }
        }
        Toggle(
          "Auto-sync monthly pages on every collection",
          isOn: Binding(
            get: { store.draft.notion },
            set: { v in if v { publish = true } else { store.draft.notion = false } }))
        if store.draft.notion {
          Toggle("Include capture dates, duration and source", isOn: $store.draft.timing)
          Toggle("Verify unchanged pages on every run", isOn: $store.draft.verify)
          Text(
            "Topic visibility follows Source & Privacy. Saving a change updates existing pages on the next scheduled sync."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
      }
    }

    Section("Scheduled File Exports") {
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
        "Use a dedicated private folder (0700). Each enabled format writes the complete archive on every collection; disabling a format leaves existing files untouched."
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

    Section("Custom Destinations") {
      VStack(alignment: .leading, spacing: 4) {
        Text("Extensible via export adapters")
          .font(.callout.weight(.medium))
        Text(
          "Additional export targets can be built using the Adapter interface in recap_ledger/destinations.py and registered in the app."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      .padding(.vertical, 2)
    }
  }

  // MARK: - 3. Export & Sync: Manual One-Off Export
  @ViewBuilder var manualExport: some View {
    let orderedFormats = ExportFormatInfo.all.map(\.id).filter { oneOffFormats.contains($0) }
    let notionConfigured =
      store.snapshot.managed
      ? store.snapshot.config.notion
      : (!store.snapshot.config.parent.isEmpty && store.snapshot.config.notion)

    Section("One-Off File Export") {
      Text(
        "Export a snapshot of your archive right now in any format below. This never changes your saved Auto-Export schedule or settings."
      )
      .font(.callout)
      .foregroundStyle(.secondary)

      HStack(spacing: 8) {
        Text("Select:")
          .font(.caption)
          .foregroundStyle(.secondary)
        if !store.snapshot.config.formats.isEmpty {
          Button("Match Auto-Export") {
            oneOffFormats = Set(store.snapshot.config.formats)
            oneOffOutput = store.snapshot.config.output
          }
          .controlSize(.small)
        }
        Button("Obsidian / Notes") {
          oneOffFormats = ["markdown", "html"]
        }
        .controlSize(.small)
        Button("CSV + JSON") {
          oneOffFormats = ["csv", "json"]
        }
        .controlSize(.small)
        if !oneOffFormats.isEmpty {
          Button("Clear") { oneOffFormats = [] }
            .controlSize(.small)
        }
      }

      location(
        "Export folder", $oneOffOutput,
        store.snapshot.managed ? "Archive / files (default)" : "Archive / exports (default)")

      ForEach(ExportFormatInfo.all) { info in
        Toggle(
          isOn: Binding(
            get: { oneOffFormats.contains(info.id) },
            set: { selected in
              if selected { oneOffFormats.insert(info.id) } else { oneOffFormats.remove(info.id) }
            })
        ) {
          HStack(spacing: 6) {
            Text(info.title)
            Text(info.filename)
              .font(.caption.monospaced())
              .foregroundStyle(.secondary)
          }
        }
      }

      HStack(spacing: 10) {
        Button("Preview (Dry Run)") {
          store.runOneOffExport(
            formats: orderedFormats, output: oneOffOutput, includeNotion: false, verify: false,
            dryRun: true)
        }
        .disabled(orderedFormats.isEmpty)

        Button("Export Files Now") {
          store.runOneOffExport(
            formats: orderedFormats, output: oneOffOutput, includeNotion: false, verify: false,
            dryRun: false)
        }
        .buttonStyle(.borderedProminent)
        .disabled(orderedFormats.isEmpty)

        Button("Open Export Folder") {
          let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/RecapLedger")
          store.openFolder(
            oneOffOutput.isEmpty
              ? base.appendingPathComponent(store.snapshot.managed ? "files" : "exports").path
              : oneOffOutput)
        }
      }
      .padding(.top, 4)
    }

    Section("One-Off Notion Sync") {
      if notionConfigured {
        VStack(alignment: .leading, spacing: 6) {
          Label("Notion destination is configured", systemImage: "checkmark.circle.fill")
            .foregroundStyle(.green)
          Text(
            "Preview changes without writing, or verify and push updates to your configured Notion parent page right now."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        HStack(spacing: 10) {
          Button("Preview Notion Changes") {
            store.runOneOffExport(
              formats: [], output: "", includeNotion: true, verify: false, dryRun: true)
          }
          .disabled(store.dirty)

          Button("Verify & Sync Notion Now") {
            store.run("verify")
          }
          .buttonStyle(.borderedProminent)
          .disabled(store.dirty)
        }
      } else {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("Notion is not configured yet")
              .font(.callout.weight(.medium))
            Text("Connect your workspace and choose a private parent page in Auto-Export first.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
          Button("Set Up Notion →") { store.selected = .destinations }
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
      LabeledContent(
        "Collector version", value: store.snapshot.version.isEmpty ? "—" : store.snapshot.version)
      Button("Open Archive Folder") { store.openFolder("") }
    }

    Section("Time Zone & Day Grouping") {
      LabeledContent("Archive time zone") {
        HStack(spacing: 8) {
          TextField("Time zone", text: $store.draft.zone, prompt: Text("e.g. Europe/London"))
            .labelsHidden()
            .multilineTextAlignment(.leading)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 160, idealWidth: 200, maxWidth: 210)
            .disabled(store.snapshot.managed)
          if !store.draft.isValidTimeZone {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
              .help(
                "Enter a valid IANA time zone identifier such as Europe/London or America/New_York"
              )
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
          Text(
            "Save a new zone, then regroup to recompute day/month buckets across existing recaps."
          )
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
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 10) {
          Button(store.snapshot.managed ? "Back Up to Encrypted Storage" : "Back Up Database") {
            store.run("backup")
          }
          Button("Check Integrity") { store.run("check") }
          Button("Archive Statistics") { store.run("stats") }
          Button("Compact Database…") { compact = true }
        }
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
