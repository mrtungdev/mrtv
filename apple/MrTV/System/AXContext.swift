import AppKit
import ApplicationServices

/// Đọc chữ ngay trước con trỏ qua Trợ năng, cho đường B (gõ đè): con trỏ vừa đổi chỗ thì lấy từ
/// trước con trỏ làm từ đang gõ. Gọi được từ luồng của event tap; chờ tối đa 25 ms mỗi lần hỏi.
enum AXContext {
    private static let tapTimeout: Float = 0.025
    private static let uiTimeout: Float = 0.05
    /// Trang web trong Chromium, Electron: cây Trợ năng ở đó mỗi giây mới cập nhật một lần. Vừa bấm chuột, bôi đen hay
    /// bấm phím mũi tên thì nó còn báo chỗ cũ, có khi là chữ của hội thoại trước.
    static let chromiumLag: TimeInterval = 1.5
    /// Vừa bấm chuột, phím mũi tên hay xoá dòng rồi gõ ngay (< 150 ms): không gọi Trợ năng trên luồng tap.
    /// Tránh vừa làm khựng phím khi gõ nhanh, vừa đọc phải chữ cũ trước khi ứng dụng kịp dời con trỏ hay xoá xong.
    static let minIdle: TimeInterval = 0.15

    /// Ứng dụng không trả lời kịp, hay ô vừa đóng. Phải bỏ cả lượt đọc: thiếu chữ sau con trỏ, hay nhầm trang web
    /// với ô thường, là sửa sai chữ.
    private struct NoAnswer: Error {}

    /// Loại ô đang gõ. Thanh địa chỉ của Chromium/Safari là `.nativeAutocomplete` (ô thường, đọc được ngay);
    /// trang web của Chromium (dù bật hay tắt Trợ năng) là `.chromium` hoặc `.nativeOther` — không bao giờ có gợi ý
    /// tự điền kiểu thanh địa chỉ; của Firefox là `.gecko`.
    enum Field: Equatable {
        case nativeAutocomplete
        case nativeOther
        case chromium
        case webkit
        case gecko(isTextField: Bool)

        /// Ô thật sự có thể tự bôi đen phần gợi ý (thanh địa chỉ, ô tìm kiếm của trình duyệt, ô Excel).
        var mayHaveAutocomplete: Bool {
            self == .nativeAutocomplete || self == .gecko(isTextField: true)
        }
    }

    static func field(_ element: AXUIElement) -> Field? { try? classify(element) }

    /// Loại của ô đang nhận phím; nil khi không đọc được. Gọi được từ luồng của event tap.
    static func focusedField() -> Field? { focusedElement(timeout: tapTimeout).flatMap(field) }

    private static func classify(_ element: AXUIElement) throws -> Field {
        var out: CFArray?
        // Ô nào cũng có tên thuộc tính; không có là ô vừa đóng.
        guard AXUIElementCopyAttributeNames(element, &out) == .success, let names = out as? [String], !names.isEmpty else { throw NoAnswer() }
        if names.contains("AXStartTextMarker") {
            if names.contains("ChromeAXNodeId") { return .chromium }
            if names.contains("AXIntersectionWithSelectionRange") { return .webkit }
            let role = try attribute(element, kAXRoleAttribute) as? String
            return .gecko(isTextField: isAutocompleteRole(role))
        }
        let role = try attribute(element, kAXRoleAttribute) as? String
        return isAutocompleteRole(role) ? .nativeAutocomplete : .nativeOther
    }

    private static func isAutocompleteRole(_ role: String?) -> Bool {
        guard let role else { return false }
        return role == (kAXTextFieldRole as String) || role == (kAXComboBoxRole as String) || role == "AXSearchField"
    }

    /// Chữ trước con trỏ (tối đa `length` ký tự). nil khi đang bôi đen, con trỏ ở giữa một từ,
    /// hay ứng dụng không cho đọc. `idle`: số giây từ phím hay cú bấm chuột trước đó.
    static func textBeforeCaret(length: Int = 32, idle: TimeInterval) -> String? {
        guard idle >= minIdle else { return nil }
        guard let element = focusedElement(timeout: tapTimeout) else { return nil }
        return try? textBeforeCaret(element, length, idle)
    }

    private static func textBeforeCaret(_ element: AXUIElement, _ length: Int, _ idle: TimeInterval) throws -> String? {
        let field = try classify(element)
        if field == .chromium && idle < chromiumLag { return nil }
        guard let range = try selectedRange(element), range.length == 0, range.location > 0 else { return nil }
        let start = max(0, range.location - length)
        let isNative = field == .nativeAutocomplete || field == .nativeOther
        let around = isNative
            ? (before: try string(element, CFRange(location: start, length: range.location - start)),
               after: try string(element, CFRange(location: range.location, length: 1)))
            : try webText(element)
        if let next = around.after?.unicodeScalars.first, CharacterSet.alphanumerics.contains(next) { return nil }
        return around.before.map { String($0.suffix(length)) }
    }

    /// Trang web: chữ trước và sau con trỏ trong đúng nút chữ đang chứa nó; nil khi con trỏ không nằm trong chữ.
    /// Đọc theo vị trí ở đây lấy nhầm: Chromium tính cả chữ gợi ý mờ của ô trống ("Nhập @, tin nhắn tới Hoa") và bỏ mất
    /// chỗ xuống dòng, nên "từ đang gõ" thành tên người nhận, hay từ cuối của dòng trên.
    private static func webText(_ element: AXUIElement) throws -> (before: String?, after: String?) {
        guard let selection = try attribute(element, "AXSelectedTextMarkerRange"),
              CFGetTypeID(selection) == AXTextMarkerRangeGetTypeID() else { return (nil, nil) }
        let caret = AXTextMarkerRangeCopyStartMarker(selection as! AXTextMarkerRange)
        guard let found = try ask(element, "AXUIElementForTextMarker", caret),
              CFGetTypeID(found) == AXUIElementGetTypeID() else { return (nil, nil) }
        let node = found as! AXUIElement
        // Có nút con: con trỏ ở ô trống hay cạnh emoji, không nằm trong chữ. Số nút âm (Chromium trả dạng chữ): chữ do
        // CSS vẽ ra, như dòng gợi ý của Notion.
        guard (try attribute(node, kAXChildrenAttribute) as? [Any] ?? []).isEmpty,
              try attribute(node, "ChromeAXNodeId").map({ Int("\($0)") ?? -1 }) ?? 0 >= 0,
              let whole = try ask(element, "AXTextMarkerRangeForUIElement", node),
              CFGetTypeID(whole) == AXTextMarkerRangeGetTypeID() else { return (nil, nil) }
        func text(_ from: AXTextMarker, _ to: AXTextMarker) throws -> String? {
            try ask(element, "AXStringForTextMarkerRange", AXTextMarkerRangeCreate(nil, from, to)) as? String
        }
        let before = try text(AXTextMarkerRangeCopyStartMarker(whole as! AXTextMarkerRange), caret)
        guard var after = try text(caret, AXTextMarkerRangeCopyEndMarker(whole as! AXTextMarkerRange)) else { return (nil, nil) }
        // Cuối nút chữ chưa chắc là cuối từ: nửa sau của từ có thể ở nút bên cạnh ("vi" đậm, "ết" thường).
        if after.isEmpty, let next = try ask(element, "AXNextTextMarkerForTextMarker", caret),
           CFGetTypeID(next) == AXTextMarkerGetTypeID() {
            // Hết ô thì Chromium trả nil ở đây: sau con trỏ không còn chữ.
            after = try text(caret, next as! AXTextMarker) ?? ""
        }
        return (before, after)
    }

    /// Số đơn vị UTF-16 đang bôi đen trong ô đang gõ (0 là không bôi đen); nil khi không đọc được.
    /// Trang web của Chromium luôn là 0: ở đó đọc ra chỗ cũ (xem `chromiumLag`), mà ô có gợi ý tự điền thì hiếm.
    /// Gọi được từ luồng của event tap.
    static func selectionLength() -> Int? {
        guard let element = focusedElement(timeout: tapTimeout) else { return nil }
        return try? classify(element) == .chromium ? 0 : selectedRange(element)?.length
    }

    private static func selectedRange(_ element: AXUIElement) throws -> CFRange? {
        var range = CFRange()
        guard let value = try attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    private static func attribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef? {
        var out: CFTypeRef?
        return try answered(AXUIElementCopyAttributeValue(element, name as CFString, &out)) ? out : nil
    }

    private static func ask(_ element: AXUIElement, _ name: String, _ argument: CFTypeRef) throws -> CFTypeRef? {
        var out: CFTypeRef?
        return try answered(AXUIElementCopyParameterizedAttributeValue(element, name as CFString, argument, &out)) ? out : nil
    }

    /// false: ứng dụng trả lời là không có thuộc tính này.
    private static func answered(_ error: AXError) throws -> Bool {
        if error == .cannotComplete || error == .invalidUIElement { throw NoAnswer() }
        return error == .success
    }

    /// Khung con trỏ chữ trên màn hình (toạ độ AppKit), để nhãn Việt/Anh hiện ngay dưới chỗ đang gõ.
    /// nil khi chưa có quyền Trợ năng hay ứng dụng không cho đọc vị trí chữ.
    @MainActor
    static func caretRect() -> CGRect? {
        guard Permissions.accessibility, let element = focusedElement(timeout: uiTimeout) else { return nil }
        guard let range = try? selectedRange(element) else { return nil }
        // Khung của ký tự ngay trước con trỏ (con trỏ ở đầu ô thì ký tự sau nó).
        let before = range.location > 0
        let probe = CFRange(location: before ? range.location - 1 : range.location, length: 1)
        guard let glyph = bounds(element, probe) ?? bounds(element, CFRange(location: range.location, length: 0)),
              glyph.height > 0 else { return nil }
        return appKit(CGRect(x: before ? glyph.maxX : glyph.minX, y: glyph.minY, width: 1, height: glyph.height))
    }

    /// Khung cửa sổ đang dùng (toạ độ AppKit).
    @MainActor
    static func focusedWindowFrame() -> CGRect? {
        guard Permissions.accessibility else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, uiTimeout)
        var app: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &app) == .success,
              let app, CFGetTypeID(app) == AXUIElementGetTypeID() else { return nil }
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app as! AXUIElement, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let w = window as! AXUIElement
        var pos: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &origin), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return appKit(CGRect(origin: origin, size: extent))
    }

    private static func focusedElement(timeout: Float) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    private static func bounds(_ element: AXUIElement, _ range: CFRange) -> CGRect? {
        var r = range
        guard let value = AXValueCreate(.cfRange, &r) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, value, &out) == .success,
              let out, CFGetTypeID(out) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(out as! AXValue, .cgRect, &rect), rect.width < 10_000 else { return nil }
        return rect
    }

    /// Trợ năng tính từ góc trên bên trái màn hình chính; AppKit tính từ góc dưới.
    @MainActor
    private static func appKit(_ r: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
    }

    private static func string(_ element: AXUIElement, _ range: CFRange) throws -> String? {
        var r = range
        guard let value = AXValueCreate(.cfRange, &r) else { return nil }
        if let s = try ask(element, kAXStringForRangeParameterizedAttribute, value) as? String { return s }
        // Ứng dụng không hỗ trợ đọc theo khoảng: chỉ đọc cả giá trị khi ô ngắn, hỏi độ dài trước
        // để không chép hàng megabyte lịch sử Terminal hay tài liệu dài qua IPC.
        if let count = try attribute(element, kAXNumberOfCharactersAttribute) as? Int, count > 50_000 { return nil }
        guard let text = try attribute(element, kAXValueAttribute) as? String else { return nil }
        let utf16 = Array(text.utf16)
        guard utf16.count <= 50_000, range.location >= 0, range.location + range.length <= utf16.count else { return nil }
        return String(utf16CodeUnits: Array(utf16[range.location..<range.location + range.length]), count: range.length)
    }
}
