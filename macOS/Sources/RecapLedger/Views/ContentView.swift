import AppKit
import SwiftUI

struct ContentView: View {
  @EnvironmentObject var store: Library

  private let ingestionSections: [NavSection] = [.source, .schedule]
  private let organiseSections: [NavSection] = [.library, .digests, .review, .maintenance]
  private let exportSections: [NavSection] = [.destinations, .manualExport]

  var body: some View {
    NavigationSplitView {
      List(selection: $store.selected) {
        Section("1. Ingestion") {
          ForEach(ingestionSections) { section in
            sidebarRow(section)
          }
        }
        Section("2. Organise & Manage") {
          ForEach(organiseSections) { section in
            sidebarRow(section)
          }
        }
        Section("3. Export & Sync") {
          ForEach(exportSections) { section in
            sidebarRow(section)
          }
        }
      }
      .listStyle(.sidebar)
      .navigationSplitViewColumnWidth(min: 210, ideal: 228, max: 265)
      .safeAreaInset(edge: .bottom) {
        VStack(alignment: .leading, spacing: 8) {
          Divider()
          VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
              Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
              Text(
                store.demo
                  ? "Sample archive"
                  : store.snapshot.managed ? "Managed worker" : "This Mac"
              )
              .font(.headline)
            }
            Text(scheduleStatusLine)
              .font(.caption)
              .foregroundStyle(.secondary)
            Text(store.snapshot.config.activeExportSummary)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
            if !store.demo {
              Button {
                store.showQuickStart = true
              } label: {
                Label("Guided Setup…", systemImage: "wand.and.stars")
                  .font(.caption)
              }
              .buttonStyle(.link)
              .padding(.top, 2)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 14)
          .padding(.bottom, 12)
          .padding(.top, 4)
        }
      }
    } detail: {
      VStack(spacing: 0) {
        if !store.notice.isEmpty || store.snapshot.issue != nil {
          let isIssue = store.notice.isEmpty && store.snapshot.issue != nil
          HStack(spacing: 10) {
            Image(systemName: isIssue ? "exclamationmark.triangle.fill" : "info.circle.fill")
              .foregroundStyle(isIssue ? Color.orange : Color.accentColor)
            Text(store.notice.isEmpty ? store.snapshot.issue ?? "" : store.notice)
              .lineLimit(3)
              .textSelection(.enabled)
            Spacer()
            if !store.notice.isEmpty {
              Button("Dismiss") { store.notice = "" }
                .buttonStyle(.borderless)
            }
          }
          .font(.callout)
          .padding(.horizontal, 16)
          .padding(.vertical, 10)
          .background((isIssue ? Color.orange : Color.accentColor).opacity(0.10))
          Divider()
        }

        Group {
          switch store.selected ?? .library {
          case .library: CaptureList()
          case .review: ReviewView()
          case .digests: DigestView()
          default: SetupView()
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        if store.dirty {
          Divider()
          HStack(spacing: 12) {
            Image(systemName: "pencil.circle.fill")
              .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
              Text("Unsaved configuration changes")
                .font(.callout.weight(.medium))
              Text("Save changes before running collection or scheduled exports.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Discard") { store.draft = store.snapshot.config }
            Button("Save Changes") { store.run("save") }
              .buttonStyle(.borderedProminent)
              .keyboardShortcut("s")
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 10)
          .background(Color.accentColor.opacity(0.06))
          .disabled(store.busy)
        }
      }
      .navigationTitle((store.selected ?? .library).title)
      .toolbar {
        if store.busy {
          ProgressView().controlSize(.small)
        }
        if store.demo {
          Button("Leave Demo") {
            store.demo = false
            store.snapshot = Snapshot()
            store.draft = Settings()
            store.selectedCaptureID = nil
            store.clearFilters()
            store.refreshPermissions()
            store.run()
          }
        } else {
          Button("Refresh", systemImage: "arrow.clockwise") {
            store.refreshPermissions()
            store.run()
          }
          .disabled(store.busy)
          .help("Reload archive, permissions, and status from disk")
          Button("Collect Now", systemImage: "arrow.down.circle") { store.run("collect") }
            .labelStyle(.titleAndIcon)
            .disabled(store.busy || store.dirty)
            .help(
              store.dirty
                ? "Save your changes before collecting"
                : "Ingest new Siri recaps and run enabled Auto-Export destinations")
        }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
      _ in
      store.refreshPermissions()
    }
    .onChange(of: store.draft.source) { _, _ in
      store.refreshPermissions()
    }
    .sheet(item: $store.focus) { item in CaptureDetail(item: item).id(item.id) }
    .sheet(isPresented: $store.showQuickStart) { QuickStart() }
    .sheet(
      isPresented: Binding(get: { !store.report.isEmpty }, set: { if !$0 { store.report = "" } })
    ) {
      if store.reportMode == "doctor" {
        DiagnosticsView(
          raw: store.report,
          permissions: store.permissions,
          onRerun: {
            store.refreshPermissions()
            store.run("doctor")
          },
          onClose: { store.report = "" }
        )
      } else {
        ActivityReportView(title: store.reportTitle, raw: store.report) {
          store.report = ""
        }
      }
    }
  }

  private func sidebarRow(_ section: NavSection) -> some View {
    let badgeCount = count(for: section)
    let needsPermission = section == .source && store.permissions.needsAttention
    let isSelected = store.selected == section
    return HStack(spacing: 8) {
      Image(systemName: section.icon)
        .font(.callout)
        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
        .frame(width: 18, alignment: .center)
      Text(section.title)
        .foregroundStyle(.primary)
        .lineLimit(1)
      Spacer(minLength: 4)
      if needsPermission {
        Image(systemName: "exclamationmark.circle.fill")
          .font(.caption)
          .foregroundStyle(.orange)
          .help("Full Disk Access is required to read Siri Recaps")
      } else if let badgeCount, badgeCount > 0 {
        Text("\(badgeCount)")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
          .fixedSize()
      }
    }
    .contentShape(Rectangle())
    .tag(section)
  }

  private func count(for section: NavSection) -> Int? {
    switch section {
    case .library: return store.snapshot.rows.count
    case .review: return store.totalFollowUps
    case .destinations: return store.snapshot.config.activeExportCount
    default: return nil
    }
  }

  private var statusColor: Color {
    if store.demo { return .blue }
    if store.snapshot.issue != nil || store.permissions.needsAttention { return .orange }
    if store.snapshot.stale { return .orange }
    return store.snapshot.config.enabled ? .green : .secondary
  }

  private var scheduleStatusLine: String {
    if store.demo { return "No live connections" }
    if store.permissions.needsAttention { return "Permission needed — see Source" }
    if store.snapshot.stale { return "No recent recaps — check Source" }
    return store.snapshot.config.enabled
      ? store.snapshot.config.intervalDescription
      : "Manual collection"
  }
}

struct DiagnosticsView: View {
  let raw: String
  let permissions: PermissionSnapshot
  let onRerun: () -> Void
  let onClose: () -> Void
  @State private var showDetails = false
  @State private var copied = false

  var body: some View {
    let summary = DiagnosticsSummary.parse(raw, permissions: permissions)
    VStack(alignment: .leading, spacing: 18) {
      // Minimal calm hero header
      HStack(spacing: 12) {
        Image(
          systemName: summary.overallOK
            ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
        )
        .font(.system(size: 30))
        .foregroundStyle(summary.overallOK ? Color.green : Color.orange)

        VStack(alignment: .leading, spacing: 2) {
          Text(summary.headline)
            .font(.title3.bold())
          Text(summary.subtitle)
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        Spacer()
      }

      // Clean minimal check rows
      if !summary.checks.isEmpty {
        VStack(spacing: 0) {
          ForEach(Array(summary.checks.enumerated()), id: \.element.id) { idx, check in
            HStack(alignment: .center, spacing: 12) {
              Image(systemName: icon(for: check.status))
                .font(.body)
                .foregroundStyle(color(for: check.status))
                .frame(width: 18)

              VStack(alignment: .leading, spacing: 2) {
                Text(check.title)
                  .font(.callout.weight(.medium))
                Text(check.detail)
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .fixedSize(horizontal: false, vertical: true)
              }

              Spacer(minLength: 8)

              if check.action == .openFullDiskAccess {
                Button("Open Settings…") {
                  MacPermissions.openFullDiskAccessSettings()
                }
                .controlSize(.small)
              }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            if idx < summary.checks.count - 1 {
              Divider().padding(.leading, 44)
            }
          }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10)
            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
      }

      // Technical details hidden by default for minimal UX
      DisclosureGroup("Technical details", isExpanded: $showDetails) {
        VStack(alignment: .leading, spacing: 8) {
          ScrollView {
            Text(summary.prettyJSON)
              .font(.caption.monospaced())
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(10)
          }
          .frame(maxHeight: 140)
          .background(Color(nsColor: .controlBackgroundColor))
          .clipShape(RoundedRectangle(cornerRadius: 6))

          Button {
            RecapFormat.copy(summary.prettyJSON)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
          } label: {
            Label(
              copied ? "Copied" : "Copy Raw Output",
              systemImage: copied ? "checkmark" : "doc.on.doc")
              .font(.caption)
          }
          .controlSize(.small)
        }
        .padding(.top, 6)
      }
      .font(.callout)
      .foregroundStyle(.secondary)

      Spacer(minLength: 0)

      HStack {
        Button("Re-run") { onRerun() }
        Spacer()
        Button("Done") { onClose() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(22)
    .frame(minWidth: 520, maxWidth: 520, minHeight: 350)
  }

  private func icon(for status: DiagnosticStatus) -> String {
    switch status {
    case .ok: return "checkmark.circle.fill"
    case .warning: return "exclamationmark.triangle.fill"
    case .neutral: return "info.circle"
    }
  }

  private func color(for status: DiagnosticStatus) -> Color {
    switch status {
    case .ok: return .green
    case .warning: return .orange
    case .neutral: return .secondary
    }
  }
}

struct ActivityReportView: View {
  let title: String
  let raw: String
  let onClose: () -> Void
  @State private var showRaw = false
  @State private var copied = false

  var body: some View {
    let parsed = ReportParser.summarize(raw)
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 10) {
        if let ok = parsed.statusOK {
          Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
            .font(.title2)
            .foregroundStyle(ok ? Color.green : Color.orange)
        } else {
          Image(systemName: "doc.text.magnifyingglass")
            .font(.title2)
            .foregroundStyle(Color.accentColor)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(.title3.bold())
          if let ok = parsed.statusOK {
            Text(ok ? "Completed without issues" : "Needs attention — review details below")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
        }
        Spacer()
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if !parsed.entries.isEmpty {
            VStack(spacing: 0) {
              ForEach(Array(parsed.entries.enumerated()), id: \.element.id) { idx, entry in
                HStack(alignment: .top, spacing: 12) {
                  Text(entry.label)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 150, alignment: .leading)
                  Text(entry.value)
                    .font(.callout.weight(entry.isIssue ? .semibold : .regular))
                    .foregroundStyle(entry.isIssue ? Color.orange : Color.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                if idx < parsed.entries.count - 1 { Divider() }
              }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
              RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
          } else {
            Text(parsed.prettyJSON)
              .font(.body.monospaced())
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(12)
              .background(Color(nsColor: .controlBackgroundColor))
              .clipShape(RoundedRectangle(cornerRadius: 8))
          }

          if !parsed.entries.isEmpty {
            DisclosureGroup("Technical details", isExpanded: $showRaw) {
              Text(parsed.prettyJSON)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding(.top, 6)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
          }
        }
      }

      HStack {
        Button {
          RecapFormat.copy(parsed.prettyJSON)
          copied = true
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copied = false }
        } label: {
          Label(copied ? "Copied" : "Copy Output", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        Spacer()
        Button("Done") { onClose() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(22)
    .frame(width: 540, height: 400)
  }
}
