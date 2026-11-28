import XCTest
@testable import PrimuseKit

final class LXScriptImportPolicyTests: XCTestCase {
    private var validScript: String {
        """
        /**
         * @name 示例源
         * @version 1.0.0
         * @author someone
         */
        const { on, send } = globalThis.lx
        on(globalThis.lx.EVENT_NAMES.request, () => Promise.resolve('https://cdn.example.com/a.mp3'))
        """
    }

    func testAcceptsWellFormedScript() throws {
        let info = try LXScriptImportPolicy.validate(text: validScript)
        XCTAssertEqual(info.name, "示例源")
    }

    func testRejectsEmptyAndBlankScript() {
        XCTAssertThrowsError(try LXScriptImportPolicy.validate(text: "")) { error in
            XCTAssertEqual(error as? LXScriptImportError, .emptyAfterTrim)
        }
    }

    func testRejectsOversizedScript() {
        let padding = String(repeating: "// filler\n", count: 300_000)
        XCTAssertThrowsError(try LXScriptImportPolicy.validate(text: validScript + padding)) { error in
            guard case .tooLarge = error as? LXScriptImportError else {
                return XCTFail("应判为过大：\(error)")
            }
        }
    }

    func testRejectsHTMLResponse() {
        XCTAssertThrowsError(try LXScriptImportPolicy.validate(text: "<!DOCTYPE html><html></html>")) { error in
            XCTAssertEqual(error as? LXScriptImportError, .missingHeader)
        }
    }

    func testRejectsScriptWithoutHeader() {
        XCTAssertThrowsError(try LXScriptImportPolicy.validate(text: "const a = 1")) { error in
            XCTAssertEqual(error as? LXScriptImportError, .missingHeader)
        }
    }

    func testHintedHostsAreSortedAndCapped() {
        let script = validScript + """
        // https://a.example.com/x https://b.example.com/y https://a.example.com/z
        """
        let hosts = LXScriptImportPolicy.hintedHosts(in: script)
        XCTAssertEqual(hosts, ["a.example.com", "b.example.com"])
    }

    func testDecodesUTF8WithBOM() throws {
        let text = "\u{FEFF}" + validScript
        let data = Data(text.utf8)
        let info = try LXScriptImportPolicy.validate(data: data)
        XCTAssertEqual(info.name, "示例源")
    }
}
