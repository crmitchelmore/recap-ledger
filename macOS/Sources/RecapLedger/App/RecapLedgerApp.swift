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
        .frame(minWidth: 830, minHeight: 570)
        .onAppear { library.start() }
    }.defaultSize(width: 1020, height: 680)
      .commands {
        CommandMenu("Recaps") {
          Button("Collect Now") { library.run("collect") }.keyboardShortcut("r")
            .disabled(library.demo || library.busy)
          Button("Save Settings") { library.run("save") }.keyboardShortcut("s")
            .disabled(!library.dirty)
        }
      }
    MenuBarExtra("Recap Ledger", systemImage: "waveform.circle") {
      Text(library.demo ? "Sample archive" : "\(library.snapshot.rows.count) recaps")
      Button("Open Recap Ledger") {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
      }
      Button("Collect Now") { library.run("collect") }.disabled(library.demo || library.busy)
      Button("Schedule") {
        library.selected = "Schedule"
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
      }
      Divider()
      Button("Quit Recap Ledger") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
  }
}
