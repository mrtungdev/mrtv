import AppKit
import XCTest

final class PasteboardSnapshotTests: XCTestCase {
    private var board: NSPasteboard!

    override func setUp() {
        board = NSPasteboard(name: NSPasteboard.Name("dev.mrtung.mrtv.tests.\(UUID().uuidString)"))
    }

    override func tearDown() {
        board.releaseGlobally()
    }

    func testRestoresEveryType() {
        let item = NSPasteboardItem()
        item.setString("Tiếng Việt", forType: .string)
        item.setData(Data("<b>Tiếng Việt</b>".utf8), forType: .html)
        item.setData(Data([0x89, 0x50, 0x4E, 0x47]), forType: .png)
        board.clearContents()
        board.writeObjects([item])

        let saved = PasteboardSnapshot(board)
        board.clearContents()
        board.setString("chữ tạm", forType: .string)
        saved.restore(to: board)

        XCTAssertEqual(board.string(forType: .string), "Tiếng Việt")
        XCTAssertEqual(board.data(forType: .html), Data("<b>Tiếng Việt</b>".utf8))
        XCTAssertEqual(board.data(forType: .png), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    func testImageOnlyClipboardIsNotEmptied() {
        board.clearContents()
        board.setData(Data([1, 2, 3]), forType: .tiff)

        let saved = PasteboardSnapshot(board)
        board.clearContents()
        board.setString("chữ tạm", forType: .string)
        saved.restore(to: board)

        XCTAssertNil(board.string(forType: .string))
        XCTAssertEqual(board.data(forType: .tiff), Data([1, 2, 3]))
    }

    /// Chép qua clipboard; `write` là việc ứng dụng làm khi nhận ⌘C.
    @MainActor
    private func borrow(_ write: @escaping @MainActor () -> Void) -> String? {
        var got: String?
        let done = expectation(description: "xong")
        PasteboardSnapshot.borrow(board, copy: { write() }, done: { got = $0; done.fulfill() })
        wait(for: [done], timeout: 2)
        return got
    }

    @MainActor
    func testBorrowWaitsForSlowCopy() {
        board.clearContents()
        board.setString("cũ", forType: .string)
        let board = board!
        let text = borrow {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                board.clearContents()
                board.setString("vừa chép", forType: .string)
            }
        }
        XCTAssertEqual(text, "vừa chép")
        XCTAssertEqual(board.string(forType: .string), "cũ")
    }

    @MainActor
    func testBorrowRestoresWhenNoTextCopied() {
        board.clearContents()
        board.setString("cũ", forType: .string)
        // Đang chọn một ảnh.
        XCTAssertNil(borrow { [board] in
            board!.clearContents()
            board!.setData(Data([1, 2, 3]), forType: .tiff)
        })
        XCTAssertEqual(board.string(forType: .string), "cũ")
        // VS Code không bôi đen gì: chép cả dòng.
        XCTAssertNil(borrow { [board] in
            board!.clearContents()
            board!.setString("cả dòng", forType: .string)
            board!.setData("{\"isFromEmptySelection\":true}".data(using: .utf16LittleEndian)!, forType: .init("org.chromium.web-custom-data"))
        })
        XCTAssertEqual(board.string(forType: .string), "cũ")
    }

    @MainActor
    func testBorrowLeavesNewerCopyAlone() {
        board.clearContents()
        board.setString("cũ", forType: .string)
        let board = board!
        XCTAssertNil(borrow {
            board.clearContents()
            board.setData(Data([1, 2, 3]), forType: .tiff)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                board.clearContents()
                board.setString("người dùng vừa chép", forType: .string)
            }
        })
        XCTAssertEqual(board.string(forType: .string), "người dùng vừa chép")
    }

    func testKeepsEveryItem() {
        board.clearContents()
        board.writeObjects(["một" as NSString, "hai" as NSString])

        let saved = PasteboardSnapshot(board)
        saved.restore(to: board)

        XCTAssertEqual(board.pasteboardItems?.compactMap { $0.string(forType: .string) }, ["một", "hai"])
    }
}
