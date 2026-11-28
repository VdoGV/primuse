import Foundation

/// 曲库歌曲与"在线结果/脚本回退"之间的匹配规则。
///
/// 只在没有平台 ID 的时候用（本地曲库的歌、或 B 形态的直链回退）。判断顺序：
/// 标题归一化后相等是前提，艺术家集合有交集加分，时长差超过容差不通过。
public enum LXMusicMatchPolicy {
    /// 时长容差：整轨与现场版常常差几秒，超过 8 秒直接判不匹配。
    public static let durationTolerance: TimeInterval = 8
    /// 标题完全对不上时，允许"包含关系"回退，但要求长度足够，避免 "Love" 命中一堆歌。
    public static let minimumContainmentLength = 6

    public static func normalizeTitle(_ title: String) -> String {
        var text = title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        text = text.replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
        // 去掉括号里的修饰："(Live)" "(Remastered 2011)" "【MV版】" 这些不参与主标题比对。
        text = removingParentheticalGroups(in: text)
        for token in ["feat.", "feat", "ft.", "ft", "with ", "&"] {
            if let range = text.range(of: token, options: [.caseInsensitive]) {
                text = String(text[text.startIndex..<range.lowerBound])
            }
        }
        let kept = text.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || CharacterSet.letters.contains(scalar)
        }
        return String(String.UnicodeScalarView(kept)).lowercased()
    }

    public static func normalizeArtist(_ artist: String) -> Set<String> {
        let separators = CharacterSet(charactersIn: "/&,、;；|")
        return Set(
            artist
                .components(separatedBy: separators)
                .map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }

    /// 0 到 1 的匹配分，低于 `acceptanceThreshold` 视为不匹配。
    public static func score(
        expectedTitle: String,
        expectedArtist: String?,
        expectedDuration: TimeInterval,
        candidateTitle: String,
        candidateArtist: String?,
        candidateDuration: TimeInterval?
    ) -> Double {
        let normalizedExpected = normalizeTitle(expectedTitle)
        let normalizedCandidate = normalizeTitle(candidateTitle)
        guard !normalizedExpected.isEmpty, !normalizedCandidate.isEmpty else { return 0 }

        let titleScore: Double
        if normalizedExpected == normalizedCandidate {
            titleScore = 1
        } else if normalizedExpected.count >= minimumContainmentLength,
                  normalizedCandidate.contains(normalizedExpected)
                    || normalizedExpected.contains(normalizedCandidate) {
            titleScore = 0.6
        } else {
            return 0
        }

        var total = titleScore
        if let expectedArtist, let candidateArtist {
            let expected = normalizeArtist(expectedArtist)
            let candidate = normalizeArtist(candidateArtist)
            if !expected.isEmpty, !candidate.isEmpty {
                total += expected.isSubset(of: candidate) || candidate.isSubset(of: expected) ? 0.3 : 0
            }
        }
        if expectedDuration > 0, let candidateDuration, candidateDuration > 0 {
            if abs(expectedDuration - candidateDuration) > durationTolerance { return 0 }
            total += 0.2
        }
        return min(total, 1)
    }

    public static let acceptanceThreshold = 0.6

    public static func matches(
        expectedTitle: String,
        expectedArtist: String?,
        expectedDuration: TimeInterval,
        candidateTitle: String,
        candidateArtist: String?,
        candidateDuration: TimeInterval?
    ) -> Bool {
        score(
            expectedTitle: expectedTitle,
            expectedArtist: expectedArtist,
            expectedDuration: expectedDuration,
            candidateTitle: candidateTitle,
            candidateArtist: candidateArtist,
            candidateDuration: candidateDuration
        ) >= acceptanceThreshold
    }

    static func removingParentheticalGroups(in text: String) -> String {
        var result = ""
        var depth = 0
        for character in text {
            switch character {
            case "(", "[", "【", "〔":
                depth += 1
            case ")", "]", "】", "〕":
                depth = max(0, depth - 1)
            default:
                if depth == 0 { result.append(character) }
            }
        }
        return result
    }
}
