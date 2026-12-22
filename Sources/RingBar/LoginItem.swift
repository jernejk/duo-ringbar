import Foundation
import ServiceManagement

/// Whether macOS opens RingBar when the user logs in. The switch is macOS's own (System Settings → General → Login Items),
/// so it can change without RingBar and is read each time.
@MainActor
enum LoginItem {
    /// nil for a copy that wouldn't be there at the next login, such as a build folder's.
    static var isOn: Bool? {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let folders = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        guard app.pathExtension == "app", folders.contains(where: { app.path.hasPrefix($0.path + "/") }) else { return nil }
        return SMAppService.mainApp.status == .enabled
    }

    /// Returns what the user has to know or do, if anything.
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            if SMAppService.mainApp.status != .requiresApproval { return "macOS refused: \(error.localizedDescription)" }
        }
        guard on, SMAppService.mainApp.status == .requiresApproval else { return nil }
        SMAppService.openSystemSettingsLoginItems()
        return "Allow RingBar under Login Items in System Settings."
    }
}
