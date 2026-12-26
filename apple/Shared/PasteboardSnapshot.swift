import AppKit

/// Bản sao mọi thứ trong clipboard (chữ, chữ định dạng, ảnh, tệp…), giữ đúng thứ tự từng loại,
/// để mượn clipboard xong trả lại nguyên vẹn.
struct PasteboardSnapshot: @unchecked Sendable {
    private let items: [[(NSPasteboard.PasteboardType, Data)]]

    init(_ board: NSPasteboard) {
        items = (board.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    func restore(to board: NSPasteboard) {
        board.clearContents()
        let restored = items.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry { item.setData(data, forType: type) }
            return item
        }
        if !restored.isEmpty { board.writeObjects(restored) }
    }

    /// Mượn clipboard để chép đoạn đang bôi đen: gọi `copy`, chờ ứng dụng chép xong (tối đa `timeout`), trả clipboard
    /// lại như cũ rồi báo chữ vừa chép. nil khi ứng dụng không chép chữ nào.
    @MainActor
    static func borrow(_ board: NSPasteboard, timeout: TimeInterval = 0.4, copy: () -> Void,
                       done: @escaping @MainActor (String?) -> Void) {
        let saved = PasteboardSnapshot(board)
        let before = board.changeCount
        let deadline = Date().addingTimeInterval(timeout)
        var copied: Int?
        copy()
        @MainActor func check() {
            if copied == nil, board.changeCount != before { copied = board.changeCount }
            // Đổi thêm lần nữa: người dùng vừa chép cái khác, để nguyên.
            if let copied, copied != board.changeCount { return done(nil) }
            let text = copied == nil ? nil : board.string(forType: .string)
            guard text != nil || Date() >= deadline else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { MainActor.assumeIsolated { check() } }
                return
            }
            let selected = !copiedWithoutSelection(board)
            if copied != nil { saved.restore(to: board) }
            done(selected ? text : nil)
        }
        check()
    }

    /// VS Code chép cả dòng khi không bôi đen gì, và ghi chú điều đó trong dữ liệu riêng của Chromium (UTF-16).
    private static func copiedWithoutSelection(_ board: NSPasteboard) -> Bool {
        board.data(forType: .init("org.chromium.web-custom-data"))?
            .range(of: Data("\"isFromEmptySelection\":true".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })) != nil
    }
}
