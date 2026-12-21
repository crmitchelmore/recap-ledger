import SwiftUI

struct NotionConnectionView: View {
  @EnvironmentObject var store: Library
  @StateObject private var login = NotionLogin()
  @State private var picker = false
  @State private var secret = ""
  @State private var manual = false
  @State private var remove = false
  @State private var confirm = false
  @State private var localRemoval = false
  let setup: Bool

  var connected: Bool { !login.binding.isEmpty }
  var selected: Bool {
    connected && !store.draft.parent.isEmpty && store.draft.credential == login.binding
  }
  var hasAnyNotionConfig: Bool {
    connected || !store.draft.parent.isEmpty || !store.draft.credential.isEmpty || store.draft.notion
  }

  var body: some View {
    Group {
      // Step 1: Workspace connection
      HStack(spacing: 10) {
        if connected {
          Label("1. Connected to \(login.workspace)", systemImage: "checkmark.circle.fill")
            .foregroundStyle(.green)
        } else if hasAnyNotionConfig {
          Label("1. Saved Notion configuration", systemImage: "key.fill")
            .foregroundStyle(.orange)
        } else {
          Label("1. Connect your Notion workspace", systemImage: "1.circle")
            .foregroundStyle(.primary)
        }
        Spacer()
        if login.busy { ProgressView().controlSize(.small) }
        if hasAnyNotionConfig {
          Button("Disconnect…", role: .destructive) { remove = true }
        }
        Button(connected ? "Reconnect" : "Connect Notion") { connect(nil) }
          .buttonStyle(.borderedProminent)
      }

      if !login.status.isEmpty {
        Text(login.status)
          .font(.callout)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
      }

      // Step 2: Parent page selection
      if connected {
        LabeledContent {
          HStack(spacing: 8) {
            Text(
              selected
                ? (login.selectedName.isEmpty
                  ? "Page ending in " + String(store.draft.parent.suffix(8)) : login.selectedName)
                : "No parent page selected"
            )
            .foregroundStyle(selected ? .primary : .secondary)
            .lineLimit(1)
            Button("Choose Page…") { openPicker() }
          }
        } label: {
          Label(
            "2. Destination page",
            systemImage: selected ? "checkmark.circle.fill" : "2.circle"
          )
          .foregroundStyle(selected ? .green : .primary)
        }

        HStack(spacing: 10) {
          Button("Test Connection") {
            login.run {
              login.status = try await NotionAPI.shared.test(
                login.binding, parent: selected ? store.draft.parent : "")
            }
          }
          Spacer()
          Button("Disconnect…", role: .destructive) { remove = true }
        }

        // Step 3: Enable auto-sync
        if selected {
          Toggle(
            isOn: Binding(
              get: { store.draft.notion },
              set: { v in
                if v { confirm = true } else { store.draft.notion = false }
              })
          ) {
            VStack(alignment: .leading, spacing: 2) {
              Text("3. Sync monthly pages to Notion")
              Text("Creates one page per month under your chosen parent page on every export or scheduled run.")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }

          if store.draft.notion {
            Toggle("Verify unchanged pages on every run", isOn: $store.draft.verify)
            if !setup {
              HStack(spacing: 10) {
                Button("Preview Changes") { store.run("preview") }
                Button("Verify & Sync") { store.run("verify") }
              }
              .disabled(store.dirty)
              .help(store.dirty ? "Save changes before running Notion sync" : "")
            }
          }
        }
      }

      if !connected || login.manual {
        DisclosureGroup("Connect with an internal integration token", isExpanded: $manual) {
          VStack(alignment: .leading, spacing: 8) {
            Text(
              "1. Create an internal integration in Notion and copy its secret token. 2. Share your private destination page with that integration, then paste the token below."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Link(
              "Open Notion Integrations ↗",
              destination: URL(string: "https://www.notion.so/profile/integrations")!
            )
            .font(.caption)
            SecureField("Notion integration token (ntn_… or secret_…)", text: $secret)
              .textFieldStyle(.roundedBorder)
            HStack {
              Text("Stored locally in the macOS Login Keychain.")
                .font(.caption)
                .foregroundStyle(.secondary)
              Spacer()
              Button("Connect with Token") {
                let value = secret.trimmingCharacters(in: .whitespacesAndNewlines)
                secret = ""
                connect(value)
              }
              .buttonStyle(.borderedProminent)
              .disabled(secret.isEmpty)
            }
          }
          .padding(.top, 4)
        }
      }

      if !connected && store.draft.credential.isEmpty && !store.draft.parent.isEmpty {
        Label("Existing CLI / Keychain configuration", systemImage: "key")
        Toggle("Sync monthly pages", isOn: $store.draft.notion)
        TextField("Parent page UUID", text: $store.draft.parent)
          .textFieldStyle(.roundedBorder)
        HStack(spacing: 10) {
          if !setup {
            Button("Preview Changes") { store.run("preview") }
              .disabled(store.dirty || !store.draft.notion)
          }
          Spacer()
          Button("Disconnect…", role: .destructive) { remove = true }
        }
      }

      if localRemoval {
        Button("Forget on this Mac only", role: .destructive) { disconnect(true) }
      }

      Text(
        "Connecting and testing only read page metadata. Nothing is published until you enable sync, save settings, and run an export."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .disabled(login.busy)
    .onAppear { if !store.demo { login.load() } }
    .confirmationDialog("Sync all recaps to this page?", isPresented: $confirm) {
      Button("Enable Sync") { store.draft.notion = true }
    } message: {
      Text("Everyone with access to the destination can read these recaps. Use a private page.")
    }
    .confirmationDialog("Disconnect Notion on this Mac?", isPresented: $remove) {
      Button("Disconnect", role: .destructive) { disconnect(!connected) }
    } message: {
      Text(
        !connected
          ? "Clear the saved Notion destination and remove any stored credential on this Mac. Exported pages stay in place."
          : (login.manual
            ? "Remove the saved token. Revoke it separately in Notion. Exported pages stay in place."
            : "This revokes the OAuth grant and removes the local credential. Exported pages stay in place.")
      )
    }
    .sheet(isPresented: $picker) {
      VStack(alignment: .leading, spacing: 14) {
        Text("Choose a parent page").font(.title2.bold())
        Text("Only pages shared with this connection appear here. Pick a private page dedicated to Recap Ledger.")
          .foregroundStyle(.secondary)
        HStack {
          TextField("Search page titles", text: $login.query)
            .textFieldStyle(.roundedBorder)
            .onSubmit { search() }
          Button("Search") { search() }
          Button("Refresh", systemImage: "arrow.clockwise") {
            login.query = ""
            search()
          }
          .labelStyle(.iconOnly)
        }
        .disabled(login.busy)
        if !login.status.isEmpty {
          Text(login.status).font(.callout).foregroundStyle(.secondary)
        }
        List(login.pages) { page in
          Button {
            login.run {
              login.status = try await NotionAPI.shared.test(login.binding, parent: page.id)
              if store.draft.parent != page.id || store.draft.credential != login.binding {
                store.draft.notion = false
              }
              store.draft.parent = page.id
              store.draft.credential = login.binding
              login.selectedName = page.name
              picker = false
            }
          } label: {
            HStack {
              Image(systemName: "doc.text")
              Text(page.name).lineLimit(1)
              Spacer()
              Text(page.detail).font(.caption.monospaced()).foregroundStyle(.secondary)
              if store.draft.parent == page.id {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
              }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 5)
          }
          .buttonStyle(.plain)
        }
        .disabled(login.busy)
        HStack {
          if login.busy { ProgressView().controlSize(.small) }
          if login.cursor != nil {
            Button("Load More") { login.run { try await login.search(more: true) } }
              .disabled(login.busy)
          }
          Spacer()
          Button("Close") { picker = false }.keyboardShortcut(.cancelAction)
        }
      }
      .padding(20)
      .frame(width: 500, height: 470)
    }
  }

  func search() { login.run { try await login.search() } }

  func openPicker() {
    picker = true
    login.query = ""
    search()
  }

  func connect(_ token: String?) {
    login.run {
      let g: NotionGrant
      if let token {
        g = NotionGrant(access_token: token)
      } else {
        do {
          g = try await login.authorize()
        } catch NotionIssue.setup {
          manual = true
          throw NotionIssue.setup
        }
      }
      let saved = try await NotionAPI.shared.install(g)
      login.apply(saved)
      store.draft.notion = false
      store.draft.parent = ""
      store.draft.credential = login.binding
      login.selectedName = ""
      login.query = ""
      manual = false
      localRemoval = false
      picker = true
      try await login.search()
    }
  }

  func disconnect(_ local: Bool) {
    login.run {
      do {
        try await NotionAPI.shared.disconnect(localOnly: local)
      } catch {
        localRemoval = true
        login.status =
          "Couldn’t revoke access. Retry or forget locally and remove access in Notion."
        return
      }
      login.apply(nil)
      localRemoval = false
      login.pages = []
      login.selectedName = ""
      store.draft.notion = false
      store.draft.parent = ""
      store.draft.credential = ""
      let cfg = store.snapshot.config
      _ = try await Task.detached { try Collector.send("disconnect", cfg) }.value
      store.run()
      login.status = "Disconnected. Existing pages were kept."
    }
  }
}
