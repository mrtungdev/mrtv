import AppKit
import Carbon

/// Chế độ nhập bảo mật. Ứng dụng nào bật (ô mật khẩu, trình quản lý mật khẩu, Terminal) thì macOS giấu phím khỏi
/// mọi event tap, tức là gõ đè không thấy phím ở cả các ứng dụng khác; bộ gõ chuẩn ở đó vẫn nhận phím.
enum SecureInput {
    static var isOn: Bool { IsSecureEventInputEnabled() }

    /// Ứng dụng đang bật; nil khi macOS không cho biết, hay đó không phải ứng dụng.
    static var holder: NSRunningApplication? { pid.flatMap(NSRunningApplication.init(processIdentifier:)) }

    /// Ứng dụng khác đang bật, không phải `bundleID`. Không biết ai bật thì coi như chính nó: đó có thể là ô mật khẩu,
    /// phải để phím đi nguyên.
    static func isOn(outside bundleID: String?) -> Bool {
        isOn && pid != nil && holder?.bundleIdentifier != bundleID
    }

    private static var pid: pid_t? {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["kCGSSessionSecureInputPID"] as? pid_t
    }
}
