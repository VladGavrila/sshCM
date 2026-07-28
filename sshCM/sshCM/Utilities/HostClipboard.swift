import AppKit

/// Puts host details on the general pasteboard. Shared by the command palette
/// (⌘C on the selected row) and the main window's double-click-to-copy, so both
/// surfaces copy exactly the same string.
enum HostClipboard {
    /// Copies the host's address — `HostName` if set, otherwise the primary
    /// alias. No-op when the host has neither.
    @discardableResult
    static func copyAddress(of host: SSHHost) -> Bool {
        guard let value = host.copyableAddress else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
        return true
    }
}
