import AppKit
import Carbon

/// Chế độ nhập bảo mật. Ứng dụng nào bật (ô mật khẩu, trình quản lý mật khẩu, Terminal) thì macOS giấu phím khỏi
/// mọi event tap, tức là gõ đè không thấy phím ở cả các ứng dụng khác; bộ gõ chuẩn ở đó vẫn nhận phím.
enum SecureInput {
    static var isOn: Bool { IsSecureEventInputEnabled() }

    /// Ứng dụng đang bật; nil khi macOS không cho biết.
    static var holder: NSRunningApplication? {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return (session?["kCGSSessionSecureInputPID"] as? pid_t).flatMap(NSRunningApplication.init(processIdentifier:))
    }
}
