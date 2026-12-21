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
  var body: some View {
    Group {
      HStack {
        if connected {
          Label(login.workspace, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
          Label("Not connected", systemImage: "circle.dashed").foregroundStyle(.secondary)
        }
        Spacer()
        if login.busy { ProgressView().controlSize(.small) }
        Button(connected ? "Reconnect" : "Connect Notion") { connect(nil) }
          .buttonStyle(.borderedProminent)
      }
      if !login.status.isEmpty {
        Text(login.status).foregroundStyle(.secondary).textSelection(.enabled)
      }
      if connected {
        LabeledContent("Destination") {
          Text(
            selected
              ? (login.selectedName.isEmpty
                ? "Page ending in " + String(store.draft.parent.suffix(8)) : login.selectedName)
              : "None selected"
          ).lineLimit(1)
          Button("Choose Page…") { openPicker() }
        }
        HStack {
          Button("Test Connection") {
            login.run {
              login.status = try await NotionAPI.shared.test(
                login.binding, parent: selected ? store.draft.parent : "")
            }
          }
          Spacer()
          Button("Disconnect…", role: .destructive) { remove = true }
        }
        if selected {
          Toggle(
            "Sync monthly pages",
            isOn: Binding(
              get: { store.draft.notion },
              set: { v in
                if v { confirm = true } else { store.draft.notion = false }
              }))
          if store.draft.notion {
            Toggle("Verify unchanged pages on every run", isOn: $store.draft.verify)
            if !setup {
              HStack {
                Button("Preview Changes") { store.run("preview") }
                Button("Verify & Sync") { store.run("verify") }
              }.disabled(store.dirty)
            }
          }
        }
      }
      if !connected || login.manual {
        DisclosureGroup("Use an integration token", isExpanded: $manual) {
          SecureField("Notion token", text: $secret)
          HStack {
            Text("Saved in Keychain on this Mac.").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Connect with Token") {
              let value = secret.trimmingCharacters(in: .whitespacesAndNewlines)
              secret = ""
              connect(value)
            }.disabled(secret.isEmpty)
          }
        }
      }
      if !connected && store.draft.credential.isEmpty && !store.draft.parent.isEmpty {
        Label("Existing CLI / Keychain configuration", systemImage: "key")
        Toggle("Sync monthly pages", isOn: $store.draft.notion)
        TextField("Parent page UUID", text: $store.draft.parent)
        if !setup {
          Button("Preview Changes") { store.run("preview") }.disabled(
            store.dirty || !store.draft.notion)
        }
      }
      if localRemoval { Button("Forget on this Mac only", role: .destructive) { disconnect(true) } }
      Text(
        "Connecting and testing read page information only. Enable sync and save to export the entire archive."
      ).font(.caption).foregroundStyle(.secondary)
    }.disabled(login.busy)
      .onAppear { if !store.demo { login.load() } }
      .confirmationDialog("Sync all recaps to this page?", isPresented: $confirm) {
        Button("Enable Sync") { store.draft.notion = true }
      } message: {
        Text("Everyone with access to the destination can read these recaps. Use a private page.")
      }
      .confirmationDialog("Disconnect Notion on this Mac?", isPresented: $remove) {
        Button("Disconnect", role: .destructive) { disconnect(false) }
      } message: {
        Text(
          login.manual
            ? "Remove the saved token. Revoke it separately in Notion. Exported pages stay in place."
            : "This revokes the OAuth grant and removes the local credential. Exported pages stay in place."
        )
      }
      .sheet(isPresented: $picker) {
        VStack(alignment: .leading, spacing: 14) {
          Text("Choose a parent page").font(.title2.bold())
          Text("Only pages shared with this connection appear here.").foregroundStyle(.secondary)
          HStack {
            TextField("Search page titles", text: $login.query).onSubmit { search() }
            Button("Search") { search() }
            Button("Refresh", systemImage: "arrow.clockwise") {
              login.query = ""
              search()
            }.labelStyle(.iconOnly)
          }.disabled(login.busy)
          if !login.status.isEmpty { Text(login.status).font(.callout).foregroundStyle(.secondary) }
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
                if store.draft.parent == page.id { Image(systemName: "checkmark") }
              }.contentShape(Rectangle()).padding(.vertical, 5)
            }.buttonStyle(.plain)
          }.disabled(login.busy)
          HStack {
            if login.busy { ProgressView().controlSize(.small) }
            if login.cursor != nil {
              Button("Load More") { login.run { try await login.search(more: true) } }.disabled(
                login.busy)
            }
            Spacer()
            Button("Close") { picker = false }.keyboardShortcut(.cancelAction)
          }
        }.padding(20).frame(width: 490, height: 460)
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
      if let token { g = NotionGrant(access_token: token) } else { g = try await login.authorize() }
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
