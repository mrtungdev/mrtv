import XCTest

final class SyntheticTextTests: XCTestCase {
    func testOneEventPerCharacter() {
        XCTAssertEqual(SyntheticText.keys(""), [])
        XCTAssertEqual(SyntheticText.keys("ếng").map(\.count), [1, 1, 1])
        // Emoji nhiều đơn vị UTF-16 không bị cắt đôi.
        XCTAssertEqual(SyntheticText.keys("a😀👨‍👩‍👧").map(\.count), [1, 2, 8])
    }

    func testLongTextIsGrouped() {
        let text = String(repeating: "Tiếng Việt 😀👨‍👩‍👧 ", count: 200)
        let keys = SyntheticText.keys(text)
        XCTAssertLessThan(keys.count, 400)
        XCTAssertLessThanOrEqual(keys.map(\.count).max()!, 20)
        XCTAssertEqual(keys.map { String(utf16CodeUnits: $0, count: $0.count) }.joined(), text)
        // Không sự kiện nào bắt đầu giữa một emoji.
        XCTAssertEqual(keys.reduce(0) { $0 + String(utf16CodeUnits: $1, count: $1.count).count }, text.count)
    }
}
