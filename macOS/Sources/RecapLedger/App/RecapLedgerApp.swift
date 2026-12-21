import SwiftUI

final class Delegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    DemoSnapshots.runIfRequested()
  }
}

@main struct RecapLedgerApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  @StateObject var library = Library()
  @Environment(\.openWindow) var openWindow

  var body: some Scene {
    Window("Recap Ledger", id: "main") {
      ContentView().environmentObject(library)
        .frame(minWidth: 900, minHeight: 600)
        .onAppear { library.start() }
    }
    .defaultSize(width: 1120, height: 720)
    .commands {
      CommandMenu("Recaps") {
        Button("Collect Now") { library.run("collect") }
          .keyboardShortcut("r")
          .disabled(library.demo || library.busy || library.dirty)
        Button("Save Settings") { library.run("save") }
          .keyboardShortcut("s")
          .disabled(!library.dirty)
        Divider()
        Button("Guided Setup…") { library.showQuickStart = true }
          .disabled(library.demo)
      }
    }

    MenuBarExtra("Recap Ledger", systemImage: "waveform.circle") {
      Text(library.demo ? "Sample archive" : "\(library.snapshot.rows.count) archived recaps")
      Text(
        library.demo
          ? "No live connections"
          : (library.snapshot.config.enabled
            ? "\(library.snapshot.config.intervalDescription) · \(library.snapshot.config.activeExportSummary)"
            : "Manual · \(library.snapshot.config.activeExportSummary)")
      )
      .font(.caption)
      Divider()
      Button("Open Library") {
        library.selected = .library
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
      }
      Button("Collect Now") { library.run("collect") }
        .disabled(library.demo || library.busy || library.dirty)
      Divider()
      Button("Auto-Collect Schedule") {
        library.selected = .schedule
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
      }
      Button("Exports & Sync") {
        library.selected = .destinations
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
      }
      Divider()
      Button("Quit Recap Ledger") { NSApp.terminate(nil) }
        .keyboardShortcut("q")
    }
  }
}
