import CoreGraphics
import Foundation

/// Thao tác gần nhất có thể đã bôi đen chữ hay không. Trong trang web của Chromium, vùng bôi đen đọc qua Trợ năng chậm
/// hơn một giây, còn ⌘C khi không bôi đen gì thì có ứng dụng (VS Code, Obsidian) chép cả dòng.
struct SelectionTrace {
    /// Lúc có phím hay cú bấm chuột gần nhất.
    private(set) var at: TimeInterval = -.infinity
    private(set) var maySelect = false
    private var pressed = CGPoint.zero

    mutating func mouseDown(at point: CGPoint, clicks: Int, shift: Bool, time: TimeInterval) {
        at = time
        pressed = point
        maySelect = clicks > 1 || shift
    }

    mutating func mouseUp(at point: CGPoint, time: TimeInterval) {
        at = time
        if hypot(point.x - pressed.x, point.y - pressed.y) > 3 { maySelect = true }
    }

    mutating func key(code: Int, command: Bool, modified: Bool, shift: Bool, time: TimeInterval) {
        at = time
        switch code {
        case 7 where command, 9 where command: maySelect = false  // ⌘X, ⌘V
        case 115, 116, 119, 121, 123...126: maySelect = shift
        // Phím tắt nào cũng có thể bôi đen (⌘A, ⌘D ở VS Code); Tab sang ô mới, esc đóng ô tìm cũng vậy.
        case _ where modified, 48, 53: maySelect = true
        default: maySelect = false
        }
    }
}
