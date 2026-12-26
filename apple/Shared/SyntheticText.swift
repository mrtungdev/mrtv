import Foundation

/// Chữ gửi đi bằng phím tổng hợp.
enum SyntheticText {
    /// Mỗi ký tự một sự kiện, như người gõ từng phím: có ứng dụng (Adobe) chỉ đọc ký tự đầu của một sự kiện
    /// nhiều ký tự, terminal web (xterm.js) thì làm lẫn nó với phím xoá đi trước. Emoji đi trọn một sự kiện.
    static func keys(_ text: String) -> [[UInt16]] {
        text.map { Array(String($0).utf16) }
    }
}
