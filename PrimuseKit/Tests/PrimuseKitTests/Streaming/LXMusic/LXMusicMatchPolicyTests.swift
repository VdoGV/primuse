import XCTest
@testable import PrimuseKit

final class LXMusicMatchPolicyTests: XCTestCase {
    func testNormalizeTitleDropsBracketsAndFeaturedArtists() {
        XCTAssertEqual(
            LXMusicMatchPolicy.normalizeTitle("夜曲 (Live) [Remastered] feat. 某人"),
            "夜曲"
        )
        XCTAssertEqual(
            LXMusicMatchPolicy.normalizeTitle("Ｈｅｌｌｏ　Ｗｏｒｌｄ"),
            "helloworld"
        )
    }

    func testSameTitleAndArtistMatches() {
        XCTAssertTrue(LXMusicMatchPolicy.matches(
            expectedTitle: "晴天",
            expectedArtist: "周杰伦",
            expectedDuration: 269,
            candidateTitle: "晴天",
            candidateArtist: "周杰伦",
            candidateDuration: 269
        ))
    }

    func testDurationOutsideToleranceRejects() {
        XCTAssertFalse(LXMusicMatchPolicy.matches(
            expectedTitle: "晴天",
            expectedArtist: "周杰伦",
            expectedDuration: 269,
            candidateTitle: "晴天",
            candidateArtist: "周杰伦",
            candidateDuration: 290
        ))
    }

    func testDifferentTitleRejectsEvenWithSameArtist() {
        XCTAssertFalse(LXMusicMatchPolicy.matches(
            expectedTitle: "晴天",
            expectedArtist: "周杰伦",
            expectedDuration: 269,
            candidateTitle: "雨天",
            candidateArtist: "周杰伦",
            candidateDuration: 269
        ))
    }

    func testShortTitlesDoNotMatchByContainment() {
        XCTAssertFalse(LXMusicMatchPolicy.matches(
            expectedTitle: "Love",
            expectedArtist: "A",
            expectedDuration: 0,
            candidateTitle: "Love Story",
            candidateArtist: "A",
            candidateDuration: nil
        ))
    }

    func testMissingDurationStillMatchesOnTitleAndArtist() {
        XCTAssertTrue(LXMusicMatchPolicy.matches(
            expectedTitle: "夜曲",
            expectedArtist: "周杰伦",
            expectedDuration: 0,
            candidateTitle: "夜曲",
            candidateArtist: "周杰伦",
            candidateDuration: nil
        ))
    }

    func testArtistSetNormalizationSplitsCommonSeparators() {
        XCTAssertEqual(
            LXMusicMatchPolicy.normalizeArtist("周杰伦/费玉清、方文山"),
            Set(["周杰伦", "费玉清", "方文山"])
        )
    }
}
