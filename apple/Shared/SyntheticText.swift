import Foundation

/// Chữ gửi đi bằng phím tổng hợp.
enum SyntheticText {
    /// Mỗi ký tự một sự kiện, như người gõ từng phím: có ứng dụng (Adobe) chỉ đọc ký tự đầu của một sự kiện
    /// nhiều ký tự, terminal web (xterm.js) thì làm lẫn nó với phím xoá đi trước. Emoji đi trọn một sự kiện.
    /// Đoạn gõ tắt quá dài thì gộp lại: phát từng ký tự lâu hơn một giây là macOS tắt event tap.
    static func keys(_ text: String) -> [[UInt16]] {
        let limit = text.utf16.count > 1000 ? 20 : 1
        var keys: [[UInt16]] = []
        for character in text {
            let units = Array(String(character).utf16)
            if let last = keys.last, last.count + units.count <= limit {
                keys[keys.count - 1] += units
            } else {
                keys.append(units)
            }
        }
        return keys
    }
}
