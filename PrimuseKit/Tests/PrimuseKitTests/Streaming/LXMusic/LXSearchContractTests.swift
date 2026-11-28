import XCTest
@testable import PrimuseKit

final class LXSearchContractTests: XCTestCase {
    func testBuildsRequestURLWithProvidersAndKeyword() throws {
        let base = try XCTUnwrap(URL(string: "https://search.example.com"))
        let request = LXSearchRequest(
            baseURL: base,
            keyword: "夜曲 周杰伦",
            providers: [.kw, .wy],
            page: 2,
            limit: 15
        )
        let url = try XCTUnwrap(request.url)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.path, "/search")
        XCTAssertEqual(components.queryItems?.first { $0.name == "keyword" }?.value, "夜曲 周杰伦")
        XCTAssertEqual(components.queryItems?.first { $0.name == "source" }?.value, "kw,wy")
        XCTAssertEqual(components.queryItems?.first { $0.name == "page" }?.value, "2")
        XCTAssertEqual(components.queryItems?.first { $0.name == "limit" }?.value, "15")
    }

    func testEmptyKeywordHasNoURL() throws {
        let base = try XCTUnwrap(URL(string: "https://search.example.com"))
        XCTAssertNil(LXSearchRequest(baseURL: base, keyword: "   ", providers: [.kw]).url)
    }

    func testDecodesTopLevelArray() throws {
        let json = """
        [
          {"songmid":"003abc","name":"夜曲","singer":"周杰伦","albumName":"十一月的萧邦","interval":229,"pic":"https://img.example.com/a.jpg"}
        ]
        """
        let results = try LXSearchResponseDecoder.decode(data: Data(json.utf8), requestedProvider: .kw)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.songID, "003abc")
        XCTAssertEqual(results.first?.title, "夜曲")
        XCTAssertEqual(results.first?.artistName, "周杰伦")
        XCTAssertEqual(results.first?.duration, 229)
        XCTAssertEqual(results.first?.coverURL?.absoluteString, "https://img.example.com/a.jpg")
        let path = try XCTUnwrap(results.first?.virtualPath)
        XCTAssertTrue(path.hasPrefix("lxmusic://kw/003abc?"))
        let parsed = try XCTUnwrap(LXVirtualPath.parse(path))
        XCTAssertEqual(parsed.songID, "003abc")
        XCTAssertEqual(parsed.title, "夜曲")
        XCTAssertEqual(parsed.artistName, "周杰伦")
        XCTAssertEqual(parsed.duration, 229)
    }

    func testDecodesNestedDataListAndArrayArtist() throws {
        let json = """
        {"code":0,"data":{"list":[
          {"id":12345,"name":"晴天","singer":[{"name":"周杰伦"}],"duration":162000,"source":"wy"}
        ]}}
        """
        let results = try LXSearchResponseDecoder.decode(data: Data(json.utf8), requestedProvider: .kw)
        XCTAssertEqual(results.first?.provider, .wy)
        XCTAssertEqual(results.first?.songID, "12345")
        XCTAssertEqual(results.first?.artistName, "周杰伦")
        // 毫秒会被折算成秒。
        XCTAssertEqual(results.first?.duration, 162)
    }

    func testSkipsRecordsWithoutIdentifierOrTitle() throws {
        let json = """
        [{"name":"没有 ID"},{"songmid":"x1"}]
        """
        let results = try LXSearchResponseDecoder.decode(data: Data(json.utf8), requestedProvider: .kg)
        XCTAssertTrue(results.isEmpty)
    }

    func testGarbageThrows() {
        XCTAssertThrowsError(
            try LXSearchResponseDecoder.decode(data: Data("<html>".utf8), requestedProvider: .kw)
        ) { error in
            XCTAssertEqual(error as? LXSearchError, .invalidResponse)
        }
    }
}
