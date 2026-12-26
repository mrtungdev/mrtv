import XCTest

final class SyntheticTextTests: XCTestCase {
    func testOneEventPerCharacter() {
        XCTAssertEqual(SyntheticText.keys(""), [])
        XCTAssertEqual(SyntheticText.keys("ếng").map(\.count), [1, 1, 1])
        // Emoji nhiều đơn vị UTF-16 không bị cắt đôi.
        XCTAssertEqual(SyntheticText.keys("a😀👨‍👩‍👧").map(\.count), [1, 2, 8])
    }
}
