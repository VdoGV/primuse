import XCTest
@testable import PrimuseKit

final class LXScriptHeaderTests: XCTestCase {
    func testParsesDeclaredFields() {
        let script = """
        /**
         * @name 测试音源
         * @description 只是测试
         * @version 1.2.3
         * @author someone
         * @homepage https://example.com
         */
        const { on, send } = globalThis.lx
        """
        let info = LXScriptHeader.parse(script)
        XCTAssertEqual(info?.name, "测试音源")
        XCTAssertEqual(info?.summary, "只是测试")
        XCTAssertEqual(info?.version, "1.2.3")
        XCTAssertEqual(info?.author, "someone")
        XCTAssertEqual(info?.homepage, "https://example.com")
        XCTAssertEqual(info?.rawText, script)
    }

    func testMissingNameReturnsNil() {
        let script = """
        /**
         * @description 没有名字
         */
        """
        XCTAssertNil(LXScriptHeader.parse(script))
    }

    func testHeaderMustBeLeadingBlockComment() {
        let script = """
        const a = 1
        /**
         * @name 晚到的声明
         */
        """
        XCTAssertNil(LXScriptHeader.parse(script))
    }

    func testToleratesBOMAndBlankLines() {
        let script = "\u{FEFF}\n\n/**\n * @name 带 BOM\n * @version 0.1\n */\n"
        XCTAssertEqual(LXScriptHeader.parse(script)?.name, "带 BOM")
        XCTAssertEqual(LXScriptHeader.parse(script)?.version, "0.1")
    }

    func testFirstValueWinsForDuplicateKey() {
        let script = """
        /**
         * @name 真正的名字
         * @name 后面的名字
         */
        """
        XCTAssertEqual(LXScriptHeader.parse(script)?.name, "真正的名字")
    }
}
