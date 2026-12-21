import SwiftUI

struct ContentView: View {
  @EnvironmentObject var store: Library
  var body: some View {
    NavigationSplitView {
      List(selection: $store.selected) {
        Section("1. Ingestion") {
          sidebarRow(.source)
          sidebarRow(.schedule)
        }
        Section("2. Organise & Manage") {
          sidebarRow(.library)
            .badge(store.snapshot.rows.count)
          sidebarRow(.digests)
          sidebarRow(.review)
            .badge(store.totalFollowUps)
          sidebarRow(.maintenance)
        }
        Section("3. Export & Sync") {
          sidebarRow(.destinations)
            .badge(store.snapshot.config.activeExportCount)
        }
      }
      .navigationSplitViewColumnWidth(min: 205, ideal: 224, max: 260)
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
        switch store.selected ?? .library {
        case .library: CaptureList()
        case .review: ReviewView()
        case .digests: DigestView()
        default: SetupView()
        }
        if store.dirty {
          Divider()
          HStack(spacing: 12) {
            Image(systemName: "pencil.circle.fill")
              .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
              Text("Unsaved configuration changes")
                .font(.callout.weight(.medium))
              Text("Save changes before running collection or exports.")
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
            store.run()
          }
        } else {
          Button("Refresh", systemImage: "arrow.clockwise") { store.run() }
            .disabled(store.busy)
            .help("Reload archive and status from disk")
          Button("Collect Now", systemImage: "arrow.down.circle") { store.run("collect") }
            .labelStyle(.titleAndIcon)
            .disabled(store.busy || store.dirty)
            .help(
              store.dirty
                ? "Save your changes before collecting"
                : "Ingest new Siri recaps and update enabled exports")
        }
      }
    }
    .sheet(item: $store.focus) { item in CaptureDetail(item: item).id(item.id) }
    .sheet(isPresented: $store.showQuickStart) { QuickStart() }
    .sheet(
      isPresented: Binding(get: { !store.report.isEmpty }, set: { if !$0 { store.report = "" } })
    ) {
      ActivityReportView(title: store.reportTitle, raw: store.report) {
        store.report = ""
      }
    }
  }

  private func sidebarRow(_ section: NavSection) -> some View {
    Label(section.title, systemImage: section.icon).tag(section)
  }

  private var statusColor: Color {
    if store.demo { return .blue }
    if store.snapshot.issue != nil { return .red }
    if store.snapshot.stale { return .orange }
    return store.snapshot.config.enabled ? .green : .secondary
  }

  private var scheduleStatusLine: String {
    if store.demo { return "No live connections" }
    if store.snapshot.stale { return "Source is stale — check Ingestion" }
    return store.snapshot.config.enabled
      ? store.snapshot.config.intervalDescription
      : "Manual collection"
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
          Text(title).font(.title2.bold())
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
            DisclosureGroup("Raw output", isExpanded: $showRaw) {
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
          Label(copied ? "Copied" : "Copy Report", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        Spacer()
        Button("Done") { onClose() }
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(22)
    .frame(width: 560, height: 420)
  }
}
