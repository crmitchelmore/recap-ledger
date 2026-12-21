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
    let audit = args.contains("--audit")
    Task { @MainActor in
      let sections: [NavSection] = [
        .library, .schedule, .destinations, .manualExport, .digests, .review, .source, .maintenance,
      ]
      for section in sections {
        await capture(
          view: {
            let example = Library()
            example.demo = true
            example.run()
            example.selected = section
            example.rendering = true
            return ContentView().environmentObject(example)
          }(),
          title: section.title,
          width: 1120, height: 820, dark: false,
          to: folder.appendingPathComponent(section.snapshotFilename)
        )
      }

      if audit {
        // Narrow min-width check (920x620) for Library, Digests, Maintenance
        for section in [NavSection.library, .digests, .maintenance] {
          await capture(
            view: {
              let example = Library()
              example.demo = true
              example.run()
              example.selected = section
              example.rendering = true
              return ContentView().environmentObject(example)
            }(),
            title: section.title + " (Narrow)",
            width: 920, height: 620, dark: false,
            to: folder.appendingPathComponent("audit-narrow-\(section.rawValue.lowercased()).png")
          )
        }
        // Dark Mode check for Library, Source, Auto-Export
        for section in [NavSection.library, .source, .destinations] {
          await capture(
            view: {
              let example = Library()
              example.demo = true
              example.run()
              example.selected = section
              example.rendering = true
              return ContentView().environmentObject(example)
            }(),
            title: section.title + " (Dark)",
            width: 1120, height: 820, dark: true,
            to: folder.appendingPathComponent("audit-dark-\(section.rawValue.lowercased()).png")
          )
        }
        // Diagnostics sheet audit (warning state)
        let diagRaw = """
          {"ok":false,"version":"2.2.0","python":"3.14.8","sqlite":"3.54.1","london_tz":true,"tls_ca_available":true,"source_access":"full_disk_access_required","state_exists":true,"state_private":true,"archive_exists":true,"archive_version":5,"archive_zone":"Europe/London","integrity":"ok","interrupted_write":false,"blocked":0,"issues":["Grant Full Disk Access"]}
          """
        await capture(
          view: DiagnosticsView(
            raw: diagRaw,
            permissions: PermissionSnapshot(
              fullDiskAccess: .denied, sourceAccess: .permissionRequired,
              checkedAt: Date(), customSource: false),
            onRerun: {}, onClose: {}
          ),
          title: "Diagnostics",
          width: 520, height: 390, dark: false,
          to: folder.appendingPathComponent("audit-diagnostics.png")
        )
      }

      NSApp.terminate(nil)
    }
  }

  private static func capture<V: View>(
    view root: V, title: String, width: CGFloat, height: CGFloat, dark: Bool, to url: URL
  ) async {
    let view = NSHostingView(
      rootView: root.frame(width: width, height: height)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(dark ? .dark : .light))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height),
      styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered,
      defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.isReleasedWhenClosed = false
    window.title = title
    window.contentView = view
    window.orderBack(nil)
    window.titleVisibility = .visible
    try? await Task.sleep(nanoseconds: 500_000_000)
    view.layoutSubtreeIfNeeded()
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
      window.close()
      return
    }
    view.cacheDisplay(in: view.bounds, to: image)
    if let png = image.representation(using: .png, properties: [:]) {
      try? png.write(to: url, options: .withoutOverwriting)
    }
    window.close()
  }
}
