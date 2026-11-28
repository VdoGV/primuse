import XCTest
@testable import PrimuseKit

final class LXMusicInfoTests: XCTestCase {
    func testVirtualPathRoundTrips() {
        let path = LXVirtualPath.make(provider: .kw, songID: "003abc+def/ghi")
        let parsed = LXVirtualPath.parse(path)
        XCTAssertEqual(parsed?.provider, .kw)
        XCTAssertEqual(parsed?.songID, "003abc+def/ghi")
    }

    func testVirtualPathCarriesSongHints() {
        let path = LXVirtualPath.make(
            provider: .wy,
            songID: "2022/abc",
            title: "晴天 (Live)",
            artistName: "周杰伦",
            duration: 162.4
        )
        let parsed = LXVirtualPath.parse(path)
        XCTAssertEqual(parsed?.songID, "2022/abc")
        XCTAssertEqual(parsed?.title, "晴天 (Live)")
        XCTAssertEqual(parsed?.artistName, "周杰伦")
        XCTAssertEqual(parsed?.duration, 162)
        XCTAssertEqual(parsed?.musicInfo.provider, .wy)
        XCTAssertEqual(parsed?.musicInfo.primaryID, "2022/abc")
    }

    func testVirtualPathWithoutHintsStaysShort() {
        let path = LXVirtualPath.make(provider: .kw, songID: "003abc")
        XCTAssertEqual(path, "lxmusic://kw/003abc")
        XCTAssertNil(LXVirtualPath.parse(path)?.title)
    }

    func testVirtualPathRejectsForeignSchemes() {
        XCTAssertNil(LXVirtualPath.parse("file:///tmp/a.mp3"))
        XCTAssertNil(LXVirtualPath.parse("/music/a.flac"))
        XCTAssertNil(LXVirtualPath.parse("lxmusic://qq/123"))
        XCTAssertNil(LXVirtualPath.parse("lxmusic://kw/"))
    }

    func testProviderIdentifierExtractsOnlyMatchingProvider() throws {
        let path = LXVirtualPath.make(provider: .tx, songID: "001")
        XCTAssertEqual(LXVirtualPath.providerIdentifier(in: path, provider: .tx), "001")
        XCTAssertNil(LXVirtualPath.providerIdentifier(in: path, provider: .kw))
        XCTAssertNil(LXVirtualPath.providerIdentifier(in: "/local/晴天.mp3", provider: .kw))
    }

    func testJSONObjectUsesProviderSpecificKeys() throws {
        let kw = LXMusicInfo(
            provider: .kw,
            title: "夜曲",
            artistName: "周杰伦",
            albumName: "十一月的萧邦",
            duration: 229,
            primaryID: "003abc"
        )
        let kwObject = kw.jsonObject()
        XCTAssertEqual(kwObject["songmid"] as? String, "003abc")
        XCTAssertEqual(kwObject["name"] as? String, "夜曲")
        XCTAssertEqual(kwObject["singer"] as? String, "周杰伦")
        XCTAssertEqual(kwObject["interval"] as? Int, 229)
        XCTAssertEqual(kwObject["source"] as? String, "kw")

        let kg = LXMusicInfo(
            provider: .kg,
            title: "晴天",
            artistName: "周杰伦",
            primaryID: "ABCDEF",
            secondaryIDs: ["albumId": "12345"]
        )
        let kgObject = kg.jsonObject()
        XCTAssertEqual(kgObject["hash"] as? String, "ABCDEF")
        XCTAssertEqual(kgObject["albumId"] as? String, "12345")

        let wy = LXMusicInfo(provider: .wy, title: "晴天", artistName: "周杰伦", primaryID: "186016")
        XCTAssertEqual(wy.jsonObject()["id"] as? Int, 186016)
    }

    func testJSONStringIsStable() throws {
        let info = LXMusicInfo(provider: .mg, title: "测试", artistName: "某人", primaryID: "600123")
        let json = try info.jsonString()
        XCTAssertTrue(json.contains("\"copyrightId\":\"600123\""))
        XCTAssertTrue(json.contains("\"source\":\"mg\""))
    }
}
