import Foundation

/// Chữ gửi đi bằng phím tổng hợp.
enum SyntheticText {
    /// Mỗi ký tự (cụm grapheme) một sự kiện: dành cho Safari (Google Docs) và Adobe (chỉ đọc ký tự đầu của sự kiện nhiều chữ).
    static func keys(_ text: String) -> [[UInt16]] {
        text.map { Array(String($0).utf16) }
    }

    /// Gom chữ thành các gói tối đa `maxUTF16` đơn vị UTF-16, không cắt đôi cặp surrogate hay cụm emoji.
    /// Một từ sửa dấu ("ếng", "ươ", "ợc", "ười") đi gọn trong một sự kiện duy nhất: giảm 3× số lượt XPC/IPC
    /// qua bộ gõ và Electron renderer, tránh rớt hoặc đảo thứ tự giữa các ký tự khi gõ nhanh.
    static func chunks(_ text: String, maxUTF16: Int = 16) -> [[UInt16]] {
        guard !text.isEmpty else { return [] }
        let limit = max(1, maxUTF16)
        var out: [[UInt16]] = []
        var cur: [UInt16] = []
        for ch in text {
            let units = Array(String(ch).utf16)
            if !cur.isEmpty && cur.count + units.count > limit {
                out.append(cur)
                cur = []
            }
            cur.append(contentsOf: units)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}

/// Nhịp nghỉ (micro giây) giữa các phím tổng hợp của đường B, để ứng dụng Electron/Chromium/IDE kịp xử lý
/// từng phím xoá và từng gói chữ mà không nuốt phím xoá ("khoó") hay mất chữ ("nhất l") khi gõ nhanh.
struct SyntheticPacing: Equatable {
    /// Nghỉ rất ngắn trước phím xoá đầu khi người dùng gõ hai phím liền sát nhau (< 40 ms, kiểu gõ chéo hai tay `o`→`s`, `a`→`f`),
    /// để phím chữ vừa thả qua kịp vào renderer trước khi phím xoá tới.
    var preBackspace: useconds_t
    /// Nghỉ giữa hai phím xoá liên tiếp (và sau ký tự giả U+202F trước phím xoá đầu).
    var backspaceStep: useconds_t
    /// Nghỉ sau loạt phím xoá trước khi gõ chữ mới đầu tiên.
    var afterBackspaces: useconds_t
    /// Nghỉ giữa hai gói chữ liên tiếp.
    var chunkStep: useconds_t
    /// Nghỉ ổn định sau gói chữ cuối trước khi mở đường cho phím thật kế tiếp (dấu cách, chữ sau).
    var afterText: useconds_t

    /// Tổng thời gian nghỉ tối đa của một lần sửa (150 ms): tránh macOS tắt event tap kể cả với câu gõ tắt rất dài.
    static let maxBudget: UInt64 = 150_000
    /// Ngưỡng coi là hai phím bấm nối tiếp siêu nhanh (40 ms, kiểu gõ chéo hai tay `o`→`s`, `a`→`f`).
    static let fastRollover: TimeInterval = 0.040

    static func plan(delay: useconds_t, backspaces: Int, chunkCount: Int, hasPrefix: Bool = false,
                     idle: TimeInterval = 1.0) -> SyntheticPacing {
        guard delay > 0, backspaces > 0 || chunkCount > 0 else {
            return SyntheticPacing(preBackspace: 0, backspaceStep: 0, afterBackspaces: 0, chunkStep: 0, afterText: 0)
        }
        let bsGaps = max(0, backspaces - 1) + (hasPrefix && backspaces > 0 ? 1 : 0)
        let chunkGaps = max(0, chunkCount - 1)

        var preBs: useconds_t = (backspaces > 0 && idle < fastRollover) ? min(delay, 6_000) : 0
        var bsStep = min(delay / 3, 4_000)
        var afterBs = backspaces > 0 ? delay : 0
        var chunkStep = min(delay / 3, 3_000)
        var afterText = min(delay, 12_000)

        let total = UInt64(preBs)
            + UInt64(bsGaps) * UInt64(bsStep)
            + UInt64(afterBs)
            + UInt64(chunkGaps) * UInt64(chunkStep)
            + UInt64(afterText)
        if total > maxBudget {
            // Câu gõ tắt dài: co nhịp giữa các gói chữ trước, vẫn giữ nhịp sau loạt xoá.
            let fixed = UInt64(preBs) + UInt64(bsGaps) * UInt64(bsStep) + UInt64(afterBs) + UInt64(afterText)
            if fixed >= maxBudget {
                let scale = Double(maxBudget) / Double(total)
                preBs = useconds_t(Double(preBs) * scale)
                bsStep = useconds_t(Double(bsStep) * scale)
                afterBs = useconds_t(Double(afterBs) * scale)
                chunkStep = useconds_t(Double(chunkStep) * scale)
                afterText = useconds_t(Double(afterText) * scale)
            } else if chunkGaps > 0 {
                chunkStep = useconds_t((maxBudget - fixed) / UInt64(chunkGaps))
            }
        }
        return SyntheticPacing(preBackspace: preBs, backspaceStep: bsStep, afterBackspaces: afterBs,
                               chunkStep: chunkStep, afterText: afterText)
    }
}
