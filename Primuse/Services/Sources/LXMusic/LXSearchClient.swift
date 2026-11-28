import Foundation
import PrimuseKit

/// C 形态的搜索通道：用户自己填的服务地址，按 `LXSearchRequest` 的约定取 JSON。
actor LXSearchClient {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: configuration)
    }

    func search(keyword: String, providers: [LXMusicProvider], page: Int = 1, limit: Int = 20) async throws -> [LXSearchResult] {
        let baseText = LXMusicSettings.searchBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseText.isEmpty else { throw LXSearchError.emptyKeyword }
        guard let baseURL = URL(string: baseText) else { throw LXSearchError.invalidBaseURL }
        guard !providers.isEmpty else { return [] }
        let request = LXSearchRequest(baseURL: baseURL, keyword: keyword, providers: providers, page: page, limit: limit)
        guard let url = request.url else { throw LXSearchError.emptyKeyword }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "GET"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.timeoutInterval = 12
        let (data, response) = try await session.data(for: urlRequest)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LXSearchError.httpStatus(http.statusCode)
        }
        return try LXSearchResponseDecoder.decode(
            data: data,
            requestedProvider: providers.first ?? .kw,
            limit: limit
        )
    }
}
