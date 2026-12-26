import XCTest

final class SyntheticTextTests: XCTestCase {
    func testOneEventPerCharacter() {
        XCTAssertEqual(SyntheticText.keys(""), [])
        XCTAssertEqual(SyntheticText.keys("ếng").map(\.count), [1, 1, 1])
        // Emoji nhiều đơn vị UTF-16 không bị cắt đôi.
        XCTAssertEqual(SyntheticText.keys("a😀👨‍👩‍👧").map(\.count), [1, 2, 8])
    }

    func testAtomicChunksPreserveClustersAndRespectLimit() {
        XCTAssertEqual(SyntheticText.chunks(""), [])
        // Một âm tiết sửa dấu đi gọn trong đúng một sự kiện duy nhất.
        XCTAssertEqual(SyntheticText.chunks("ếng"), [Array("ếng".utf16)])
        // Chuỗi dài được cắt theo giới hạn UTF-16 mà không cắt đôi cặp surrogate hay cụm emoji ZWJ.
        let text = String(repeating: "ế", count: 15) + "👨‍👩‍👧" + "abc"
        let chunks = SyntheticText.chunks(text, maxUTF16: 16)
        XCTAssertEqual(chunks.count, 2)
        XCTAssertEqual(chunks[0], Array(String(repeating: "ế", count: 15).utf16))
        XCTAssertEqual(chunks[1], Array("👨‍👩‍👧abc".utf16))
        // Tái ghép lại phải khớp nguyên bản.
        let joined = chunks.flatMap { $0 }
        XCTAssertEqual(String(utf16CodeUnits: joined, count: joined.count), text)
    }

    func testPacingZeroAndEmpty() {
        let zero = SyntheticPacing(preBackspace: 0, backspaceStep: 0, afterBackspaces: 0, chunkStep: 0, afterText: 0)
        XCTAssertEqual(SyntheticPacing.plan(delay: 0, backspaces: 3, chunkCount: 1), zero)
        XCTAssertEqual(SyntheticPacing.plan(delay: 10_000, backspaces: 0, chunkCount: 0), zero)
    }

    func testPacingTypicalDiacriticAndFastRollover() {
        let normal = SyntheticPacing.plan(delay: 10_000, backspaces: 2, chunkCount: 1, idle: 0.1)
        XCTAssertEqual(normal.preBackspace, 0)
        XCTAssertEqual(normal.backspaceStep, 3_333)
        XCTAssertEqual(normal.afterBackspaces, 10_000)
        XCTAssertEqual(normal.chunkStep, 3_000)
        XCTAssertEqual(normal.afterText, 10_000)

        // Gõ chéo hai tay siêu nhanh (< 40 ms): nghỉ ngắn trước phím xoá đầu để phím chữ vừa thả qua kịp vào ứng dụng.
        let fast = SyntheticPacing.plan(delay: 10_000, backspaces: 1, chunkCount: 1, idle: 0.015)
        XCTAssertEqual(fast.preBackspace, 6_000)
        XCTAssertEqual(fast.afterBackspaces, 10_000)
        XCTAssertEqual(fast.afterText, 10_000)

        // Ứng dụng nhanh (delay = 3 ms): preBackspace không vượt quá delay.
        let fastNative = SyntheticPacing.plan(delay: 3_000, backspaces: 1, chunkCount: 1, idle: 0.01)
        XCTAssertEqual(fastNative.preBackspace, 3_000)
    }

    func testPacingCapsLongMacrosUnderBudget() {
        for chunks in [10, 50, 200] {
            let bs = 8
            let p = SyntheticPacing.plan(delay: 12_000, backspaces: bs, chunkCount: chunks, hasPrefix: true, idle: 0.01)
            let total = UInt64(p.preBackspace)
                + UInt64(bs) * UInt64(p.backspaceStep)
                + UInt64(p.afterBackspaces)
                + UInt64(chunks - 1) * UInt64(p.chunkStep)
                + UInt64(p.afterText)
            XCTAssertLessThanOrEqual(total, SyntheticPacing.maxBudget)
            XCTAssertGreaterThan(p.afterBackspaces, 0)
        }
    }
}
