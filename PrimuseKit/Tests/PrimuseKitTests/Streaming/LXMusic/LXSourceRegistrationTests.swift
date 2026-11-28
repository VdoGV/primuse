import XCTest
@testable import PrimuseKit

final class LXSourceRegistrationTests: XCTestCase {
    func testPlatformSourceKeepsOnlyMusicURL() {
        let registration = LXSourceRegistration(
            providerKey: "kw",
            name: "酷我",
            type: "music",
            actions: ["musicUrl", "lyric", "pic"],
            qualities: ["128k", "320k", "flac"]
        )
        XCTAssertEqual(registration?.provider, .kw)
        XCTAssertEqual(registration?.actions, [.musicUrl])
        XCTAssertEqual(registration?.qualities, [.k128, .k320, .flac])
    }

    func testLocalSourceKeepsAllDeclaredActions() {
        let registration = LXSourceRegistration(
            providerKey: "local",
            name: "本地",
            actions: ["musicUrl", "lyric", "pic"],
            qualities: []
        )
        XCTAssertEqual(registration?.provider, .local)
        XCTAssertEqual(Set(registration?.actions ?? []), Set([.musicUrl, .lyric, .pic]))
        XCTAssertTrue(registration?.supports(quality: .flac) == true)
    }

    func testUnknownProviderOrTypeIsRejected() {
        XCTAssertNil(LXSourceRegistration(providerKey: "qq", actions: ["musicUrl"], qualities: ["128k"]))
        XCTAssertNil(LXSourceRegistration(providerKey: "kw", type: "podcast", actions: ["musicUrl"], qualities: ["128k"]))
    }

    func testInvalidQualitiesAreDroppedAndFallBackTo128k() {
        let registration = LXSourceRegistration(
            providerKey: "wy",
            actions: ["musicUrl"],
            qualities: ["hires", "128k", "128k"]
        )
        XCTAssertEqual(registration?.qualities, [.k128])
    }

    func testDedupesAndOrdersQualities() {
        let registration = LXSourceRegistration(
            providerKey: "kg",
            actions: ["musicUrl"],
            qualities: ["320k", "flac", "320k", "flac24bit"]
        )
        XCTAssertEqual(registration?.qualities, [.flac24bit, .flac, .k320])
    }

    func testParseDropsBrokenEntries() {
        let entries = [
            LXRegistrationEntry(providerKey: "kw", name: "A", type: "music", actions: ["musicUrl"], qualities: ["flac"]),
            LXRegistrationEntry(providerKey: "bad", name: "B", type: "music", actions: ["musicUrl"], qualities: ["flac"]),
            LXRegistrationEntry(providerKey: "local", name: "C", type: "music", actions: ["lyric", "pic"], qualities: [])
        ]
        let registration = LXScriptRegistration.parse(entries: entries)
        XCTAssertEqual(registration.playableSources.map(\.provider), [.kw, .local])
        XCTAssertEqual(registration.bestQuality, .flac)
    }

    func testQualityDowngradePrefersSupportedValue() {
        let available: [LXMusicQuality] = [.k320, .k128]
        XCTAssertEqual(LXMusicQuality.best(preferred: .flac, available: available), .k320)
        XCTAssertEqual(LXMusicQuality.best(preferred: .k128, available: available), .k128)
        XCTAssertNil(LXMusicQuality.best(preferred: .flac, available: []))
    }
}
