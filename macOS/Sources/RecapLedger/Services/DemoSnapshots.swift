import AppKit
import SwiftUI

// Render only the bundled sample model. Never capture another window or a live archive.
@MainActor enum DemoSnapshots {
  static func runIfRequested() {
    let args = ProcessInfo.processInfo.arguments
    guard args.contains("--demo"), let i = args.firstIndex(of: "--render-samples"),
      args.indices.contains(i + 1)
    else { return }
    let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
    Task { @MainActor in
      let sections: [NavSection] = [
        .library, .schedule, .destinations, .manualExport, .digests, .review, .source, .maintenance,
      ]
      for section in sections {
        let example = Library()
        example.demo = true
        example.run()
        example.selected = section
        example.rendering = true
        let view = NSHostingView(
          rootView: ContentView().environmentObject(example).frame(width: 1120, height: 820)
            .background(Color(nsColor: .windowBackgroundColor)).preferredColorScheme(.light))
        let window = NSWindow(
          contentRect: NSRect(x: 0, y: 0, width: 1120, height: 820),
          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered,
          defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        window.title = section.title
        window.contentView = view
        window.orderBack(nil)
        window.titleVisibility = .visible
        try? await Task.sleep(nanoseconds: 550_000_000)
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
        view.cacheDisplay(in: view.bounds, to: image)
        if let png = image.representation(using: .png, properties: [:]) {
          try? png.write(
            to: folder.appendingPathComponent(section.snapshotFilename),
            options: .withoutOverwriting)
        }
        window.close()
      }
      NSApp.terminate(nil)
    }
  }
}
