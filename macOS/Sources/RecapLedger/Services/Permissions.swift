import AppKit
import Darwin
import Foundation

/// Live, non-destructive macOS TCC Full Disk Access and source folder probe.
///
/// Apple does not expose a public API to query `kTCCServiceSystemPolicyAllFiles`.
/// The recommended macOS 14+ methodology is a functional POSIX open/close probe
/// against the target resource (plus standard FDA-protected system paths when the
/// target folder does not yet exist), refreshed automatically when the app regains
/// focus from System Settings.
enum PermissionState: Equatable {
  case granted
  case denied
  case unavailable
  case managedByWorker
  case demo

  var badgeTitle: String {
    switch self {
    case .granted: return "Granted"
    case .denied: return "Not granted"
    case .unavailable: return "Unknown"
    case .managedByWorker: return "Managed by worker"
    case .demo: return "Sample mode"
    }
  }
}

enum SourceAccessState: Equatable {
  case ready(storeCount: Int)
  case accessibleNoStore
  case permissionRequired
  case permissionDenied
  case notFound
  case managedByWorker
  case demo

  var badgeTitle: String {
    switch self {
    case .ready: return "Ready"
    case .accessibleNoStore: return "Accessible"
    case .permissionRequired: return "Access needed"
    case .permissionDenied: return "Denied"
    case .notFound: return "Not found"
    case .managedByWorker: return "Managed by worker"
    case .demo: return "Sample data"
    }
  }

  var isHealthy: Bool {
    switch self {
    case .ready, .accessibleNoStore, .managedByWorker, .demo: return true
    case .permissionRequired, .permissionDenied, .notFound: return false
    }
  }
}

struct PermissionSnapshot: Equatable {
  var fullDiskAccess: PermissionState
  var sourceAccess: SourceAccessState
  var checkedAt: Date
  var customSource: Bool

  var needsAttention: Bool {
    if fullDiskAccess == .demo || fullDiskAccess == .managedByWorker { return false }
    if customSource {
      return sourceAccess == .permissionRequired || sourceAccess == .permissionDenied
    }
    return fullDiskAccess == .denied || sourceAccess == .permissionRequired
      || sourceAccess == .permissionDenied
  }

  var fullDiskSummary: String {
    switch fullDiskAccess {
    case .granted:
      return "Recap Ledger can read macOS protected folders locally."
    case .denied:
      return "Required so Recap Ledger can read Siri’s local recap database. Nothing leaves this Mac."
    case .unavailable:
      return "Could not determine Full Disk Access status automatically. Run Diagnostics to verify."
    case .managedByWorker:
      return "Your local background worker handles Siri collection, so this window does not need Full Disk Access."
    case .demo:
      return "Sample mode uses bundled fictional recaps without checking live macOS permissions."
    }
  }

  var sourceSummary: String {
    switch sourceAccess {
    case .ready(let count):
      return count == 1
        ? "Siri Recaps database found and readable."
        : "\(count) Siri Recaps databases found and readable."
    case .accessibleNoStore:
      return customSource
        ? "Folder is readable, but AgentSessionStore.sqlite was not found inside it."
        : "Daemon Containers is readable. Record a Siri recap and allow time for it to sync."
    case .permissionRequired:
      return "Blocked by macOS privacy controls. Enable Full Disk Access for Recap Ledger in System Settings."
    case .permissionDenied:
      return "macOS denied read access to the selected folder."
    case .notFound:
      return customSource
        ? "The selected source folder does not exist on this Mac."
        : "Siri’s Daemon Containers folder is not present yet on this Mac."
    case .managedByWorker:
      return "The connected background worker collects Siri Recaps into this archive automatically."
    case .demo:
      return "Reading 9 bundled sample recaps."
    }
  }

  static let sample = PermissionSnapshot(
    fullDiskAccess: .demo,
    sourceAccess: .demo,
    checkedAt: Date(),
    customSource: false
  )
}

enum MacPermissions {
  static let daemonContainersPath: String = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Daemon Containers").path

  static let fdaCanaryPaths: [String] = [
    "/Library/Preferences/com.apple.TimeMachine.plist",
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Safari/Bookmarks.plist").path,
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Mail").path,
  ]

  static let storeFilename = "AgentSessionStore.sqlite"

  enum OpenResult: Equatable {
    case opened
    case eperm
    case eacces
    case enoent
    case other(Int32)
  }

  /// Non-destructive POSIX open/close probe. More reliable than `access()` under macOS TCC.
  static func probeOpen(path: String, directory: Bool = false) -> OpenResult {
    let flags = O_RDONLY | O_NONBLOCK | (directory ? O_DIRECTORY : 0)
    let fd = open(path, flags)
    if fd >= 0 {
      close(fd)
      return .opened
    }
    switch errno {
    case EPERM: return .eperm
    case EACCES: return .eacces
    case ENOENT, ENOTDIR: return .enoent
    default: return .other(errno)
    }
  }

  static func check(
    customSourcePath: String = "", demo: Bool = false, managed: Bool = false
  ) -> PermissionSnapshot {
    if demo { return .sample }
    if managed {
      return PermissionSnapshot(
        fullDiskAccess: .managedByWorker,
        sourceAccess: .managedByWorker,
        checkedAt: Date(),
        customSource: !customSourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      )
    }
    let trimmed = customSourcePath.trimmingCharacters(in: .whitespacesAndNewlines)
    let isCustom = !trimmed.isEmpty

    let fda = probeFullDiskAccess()
    let source = isCustom
      ? probeCustomSource(path: trimmed)
      : probeDefaultSiriSource()

    // If probing the actual Siri Daemon Containers hit EPERM, reflect that in FDA state too.
    let resolvedFDA: PermissionState =
      (!isCustom && source == .permissionRequired) ? .denied : fda

    return PermissionSnapshot(
      fullDiskAccess: resolvedFDA,
      sourceAccess: source,
      checkedAt: Date(),
      customSource: isCustom
    )
  }

  static func probeFullDiskAccess() -> PermissionState {
    switch probeOpen(path: daemonContainersPath, directory: true) {
    case .opened:
      // Confirm directory listing works under TCC (not just stat/open).
      if (try? FileManager.default.contentsOfDirectory(atPath: daemonContainersPath)) != nil {
        return .granted
      }
      return .denied
    case .eperm:
      return .denied
    case .eacces, .enoent, .other:
      break
    }

    // Fallback to standard FDA-protected system locations if Daemon Containers does not exist yet.
    for path in fdaCanaryPaths {
      let isDir = path.hasSuffix("/Mail")
      switch probeOpen(path: path, directory: isDir) {
      case .opened:
        return .granted
      case .eperm:
        return .denied
      case .eacces, .enoent, .other:
        continue
      }
    }
    return .unavailable
  }

  static func probeDefaultSiriSource() -> SourceAccessState {
    switch probeOpen(path: daemonContainersPath, directory: true) {
    case .eperm:
      return .permissionRequired
    case .eacces:
      return .permissionDenied
    case .enoent:
      return .notFound
    case .other:
      return .permissionDenied
    case .opened:
      break
    }

    guard let entries = try? FileManager.default.contentsOfDirectory(atPath: daemonContainersPath)
    else {
      return .permissionRequired
    }

    var storeCount = 0
    var sawEperm = false
    let rootURL = URL(fileURLWithPath: daemonContainersPath, isDirectory: true)
    for name in entries.prefix(4096) {
      let kitDir = rootURL
        .appendingPathComponent(name, isDirectory: true)
        .appendingPathComponent("Data/AgentSessionKit", isDirectory: true)
      switch probeOpen(path: kitDir.path, directory: true) {
      case .opened:
        let storePath = kitDir.appendingPathComponent(storeFilename).path
        if probeOpen(path: storePath, directory: false) == .opened {
          storeCount += 1
        }
      case .eperm:
        sawEperm = true
      case .eacces, .enoent, .other:
        continue
      }
    }
    if storeCount > 0 { return .ready(storeCount: storeCount) }
    if sawEperm { return .permissionRequired }
    return .accessibleNoStore
  }

  static func probeCustomSource(path: String) -> SourceAccessState {
    switch probeOpen(path: path, directory: true) {
    case .eperm:
      return .permissionRequired
    case .eacces:
      return .permissionDenied
    case .enoent:
      return .notFound
    case .other:
      return .permissionDenied
    case .opened:
      let storePath = URL(fileURLWithPath: path, isDirectory: true)
        .appendingPathComponent(storeFilename).path
      switch probeOpen(path: storePath, directory: false) {
      case .opened:
        return .ready(storeCount: 1)
      case .eperm:
        return .permissionRequired
      case .eacces:
        return .permissionDenied
      case .enoent, .other:
        return .accessibleNoStore
      }
    }
  }

  static func openFullDiskAccessSettings() {
    let primary = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
    let fallback = URL(string: "x-apple.systempreferences:com.apple.preference.security")!
    if !NSWorkspace.shared.open(primary) {
      NSWorkspace.shared.open(fallback)
    }
  }

  static func openSiriSettings() {
    let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!
    NSWorkspace.shared.open(url)
  }

  static func revealAppInFinder() {
    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
  }

  static var canRelaunchAppBundle: Bool {
    Bundle.main.bundleURL.pathExtension == "app"
  }

  static func relaunchApp() {
    guard canRelaunchAppBundle else { return }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    task.arguments = ["-n", Bundle.main.bundleURL.path]
    if (try? task.run()) != nil {
      NSApp.terminate(nil)
    }
  }
}
