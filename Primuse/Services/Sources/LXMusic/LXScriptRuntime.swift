import Foundation
import JavaScriptCore
import PrimuseKit

enum LXScriptRuntimeError: Error, Equatable {
    case notStarted
    case initializationTimeout
    case initializationFailed(String)
    case noRegistration
    case unsupportedSource(String)
    case unsupportedAction(String)
    case executionFailed(String)
    case timedOut
    case stopped

    var localizedMessage: String {
        switch self {
        case .notStarted: return "脚本还没有启动"
        case .initializationTimeout: return "脚本初始化超时"
        case .initializationFailed(let message): return "脚本初始化失败：\(message)"
        case .noRegistration: return "脚本没有声明任何源"
        case .unsupportedSource(let source): return "脚本没有登记 \(source) 源"
        case .unsupportedAction(let action): return "脚本不支持 \(action)"
        case .executionFailed(let message): return "脚本执行失败：\(message)"
        case .timedOut: return "脚本响应超时"
        case .stopped: return "脚本已停止"
        }
    }
}

/// 一个脚本对应一个实例。JSContext 不是线程安全的，所有 JS 访问都被锁在这一条串行队列上；
/// 对外只暴露 async 方法，continuation 统一在队列里恢复。
final class LXScriptRuntime: @unchecked Sendable {
    let info: LXScriptInfo
    private let policy: LXScriptHTTPPolicy
    private let httpClient: LXScriptHTTPClient
    private let queue = DispatchQueue(label: "com.welape.yuanyin.lx-script", qos: .userInitiated)

    private var context: JSContext?
    private var pendingInitialization: CheckedContinuation<LXScriptRegistration, Error>?
    private var pendingResults: [Int: CheckedContinuation<LXScriptPayload, Error>] = [:]
    private var pendingTimeouts: [Int: DispatchWorkItem] = [:]
    private var requestTasks: [Int: Task<Void, Never>] = [:]
    private var timerWork: [Int: DispatchWorkItem] = [:]
    private var nextIdentifier = 0
    private var stopped = false
    private(set) var registration: LXScriptRegistration?
    /// 脚本用 `lx.send(lx.EVENT_NAMES.updateAlert, …)` 报出新版本时回调给服务层。
    var onUpdateAlert: (@Sendable (String) -> Void)?

    private let initializationTimeout: TimeInterval = 6
    private let requestTimeout: TimeInterval = 18

    init(info: LXScriptInfo, policy: LXScriptHTTPPolicy, httpClient: LXScriptHTTPClient? = nil) {
        self.info = info
        self.policy = policy
        self.httpClient = httpClient ?? LXScriptURLSessionClient(policy: policy)
    }

    deinit {
        requestTasks.values.forEach { $0.cancel() }
    }

    // MARK: - 生命周期

    func start() async throws -> LXScriptRegistration {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard !self.stopped else {
                    continuation.resume(throwing: LXScriptRuntimeError.stopped)
                    return
                }
                self.pendingInitialization = continuation
                do {
                    try self.bootstrap()
                } catch {
                    self.finishInitialization(with: .failure(error as? LXScriptRuntimeError ?? .initializationFailed(error.localizedDescription)))
                    return
                }
                self.queue.asyncAfter(deadline: .now() + self.initializationTimeout) { [weak self] in
                    guard let self, self.pendingInitialization != nil else { return }
                    self.finishInitialization(with: .failure(LXScriptRuntimeError.initializationTimeout))
                }
            }
        }
    }

    func stop() {
        queue.async {
            self.stopped = true
            self.finishInitialization(with: .failure(LXScriptRuntimeError.stopped))
            for (id, continuation) in self.pendingResults {
                continuation.resume(throwing: LXScriptRuntimeError.stopped)
                self.pendingResults[id] = nil
            }
            self.pendingTimeouts.values.forEach { $0.cancel() }
            self.pendingTimeouts.removeAll()
            self.requestTasks.values.forEach { $0.cancel() }
            self.requestTasks.removeAll()
            self.timerWork.values.forEach { $0.cancel() }
            self.timerWork.removeAll()
            self.context?.exceptionHandler = nil
            self.context = nil
        }
    }

    // MARK: - 请求

    func request(
        provider: LXMusicProvider,
        action: LXSourceAction,
        musicInfo: LXMusicInfo,
        quality: LXMusicQuality?
    ) async throws -> LXScriptPayload {
        guard let registration = self.registration else { throw LXScriptRuntimeError.noRegistration }
        guard let source = registration.registration(for: provider) else {
            throw LXScriptRuntimeError.unsupportedSource(provider.rawValue)
        }
        guard source.supports(action) else {
            throw LXScriptRuntimeError.unsupportedAction(action.rawValue)
        }
        let payloadJSON = try Self.requestPayloadJSON(
            provider: provider,
            action: action,
            quality: quality,
            musicInfo: musicInfo
        )
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                guard let context = self.context, !self.stopped else {
                    continuation.resume(throwing: LXScriptRuntimeError.stopped)
                    return
                }
                let identifier = self.makeIdentifier()
                self.pendingResults[identifier] = continuation
                let dispatch = context.objectForKeyedSubscript("__lxDispatch")
                let value = dispatch?.call(withArguments: ["request", payloadJSON])
                if let exception = context.exception {
                    context.exception = nil
                    self.resolvePending(identifier, with: .failure(.executionFailed(exception.toString() ?? "未知异常")))
                    return
                }
                guard let value, !value.isUndefined, !value.isNull else {
                    self.resolvePending(identifier, with: .failure(.unsupportedAction(action.rawValue)))
                    return
                }
                context.objectForKeyedSubscript("__lxAwaitWithId")?.call(withArguments: [identifier, value])
                if let exception = context.exception {
                    context.exception = nil
                    self.resolvePending(identifier, with: .failure(.executionFailed(exception.toString() ?? "未知异常")))
                    return
                }
                let timeout = DispatchWorkItem { [weak self] in
                    self?.resolvePending(identifier, with: .failure(.timedOut))
                }
                self.pendingTimeouts[identifier] = timeout
                self.queue.asyncAfter(deadline: .now() + self.requestTimeout, execute: timeout)
            }
        }
    }

    // MARK: - 初始化

    private func finishInitialization(with result: Result<LXScriptRegistration, Error>) {
        guard let continuation = pendingInitialization else { return }
        pendingInitialization = nil
        switch result {
        case .success(let registration):
            self.registration = registration
            continuation.resume(returning: registration)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }

    private func bootstrap() throws {
        guard let context = JSContext() else {
            throw LXScriptRuntimeError.initializationFailed("无法创建 JavaScript 上下文")
        }
        self.context = context
        context.exceptionHandler = { [weak self] _, exception in
            let message = exception?.toString() ?? "未知异常"
            self?.queue.async { self?.handleUncaughtException(message) }
        }
        installNativeFunctions(on: context)
        let scriptInfoJSON = try Self.scriptInfoJSON(info)
        context.setObject(scriptInfoJSON, forKeyedSubscript: "__lxScriptInfoJSON" as NSString)
        context.setObject("2.0.0", forKeyedSubscript: "__lxVersion" as NSString)
        let bootstrap = context.evaluateScript(Self.bootstrapScript, withSourceURL: URL(string: "primuse://lx-bootstrap.js"))
        if let exception = context.exception {
            context.exception = nil
            throw LXScriptRuntimeError.initializationFailed(exception.toString() ?? "bootstrap 执行失败")
        }
        _ = bootstrap
        context.evaluateScript(info.rawText, withSourceURL: URL(string: "primuse://lx-source.js"))
        if let exception = context.exception {
            context.exception = nil
            throw LXScriptRuntimeError.initializationFailed(exception.toString() ?? "脚本执行失败")
        }
    }

    private func handleUncaughtException(_ message: String) {
        // 初始化阶段的异常让 `start` 尽早失败；请求阶段只记录，不打断其他请求。
        if pendingInitialization != nil {
            finishInitialization(with: .failure(.initializationFailed(message)))
        }
    }

    private func makeIdentifier() -> Int {
        nextIdentifier += 1
        return nextIdentifier
    }

    private func resolvePending(_ identifier: Int, with result: Result<LXScriptPayload, LXScriptRuntimeError>) {
        guard let continuation = pendingResults.removeValue(forKey: identifier) else { return }
        pendingTimeouts.removeValue(forKey: identifier)?.cancel()
        switch result {
        case .success(let payload): continuation.resume(returning: payload)
        case .failure(let error): continuation.resume(throwing: error)
        }
    }

    // MARK: - 原生桥

    private func installNativeFunctions(on context: JSContext) {
        // JSContext 只把 `@convention(block)` 的闭包桥接成 JS 函数，普通 Swift 闭包会被当成对象。
        let log: @convention(block) (String, String) -> Void = { [weak self] level, message in
            self?.log(level: level, message: message)
        }
        context.setObject(log, forKeyedSubscript: "__lxLog" as NSString)

        let inited: @convention(block) (String) -> Void = { [weak self] payload in
            self?.handleInited(payloadJSON: payload)
        }
        context.setObject(inited, forKeyedSubscript: "__lxInited" as NSString)

        let updateAlert: @convention(block) (String) -> Void = { [weak self] payload in
            self?.log(level: "update", message: payload)
            self?.onUpdateAlert?(payload)
        }
        context.setObject(updateAlert, forKeyedSubscript: "__lxUpdateAlert" as NSString)

        let resolved: @convention(block) (NSNumber, String) -> Void = { [weak self] identifier, payload in
            self?.handleResolved(identifier: identifier.intValue, payloadJSON: payload)
        }
        context.setObject(resolved, forKeyedSubscript: "__lxResolveResult" as NSString)

        let rejected: @convention(block) (NSNumber, String) -> Void = { [weak self] identifier, message in
            self?.resolvePending(identifier.intValue, with: .failure(.executionFailed(message)))
        }
        context.setObject(rejected, forKeyedSubscript: "__lxRejectResult" as NSString)

        let startRequest: @convention(block) (NSNumber, String) -> Void = { [weak self] identifier, payload in
            self?.startHTTP(identifier: identifier.intValue, payloadJSON: payload)
        }
        context.setObject(startRequest, forKeyedSubscript: "__lxHTTPRequest" as NSString)

        let cancelRequest: @convention(block) (NSNumber) -> Void = { [weak self] identifier in
            self?.requestTasks.removeValue(forKey: identifier.intValue)?.cancel()
        }
        context.setObject(cancelRequest, forKeyedSubscript: "__lxCancelHTTP" as NSString)

        let scheduleTimerBlock: @convention(block) (NSNumber, NSNumber) -> Void = { [weak self] identifier, delay in
            self?.scheduleTimer(identifier: identifier.intValue, delay: delay.doubleValue)
        }
        context.setObject(scheduleTimerBlock, forKeyedSubscript: "__lxScheduleTimer" as NSString)

        let cancelTimerBlock: @convention(block) (NSNumber) -> Void = { [weak self] identifier in
            self?.timerWork.removeValue(forKey: identifier.intValue)?.cancel()
        }
        context.setObject(cancelTimerBlock, forKeyedSubscript: "__lxCancelTimer" as NSString)

        installUtilityFunctions(on: context)
    }

    private func installUtilityFunctions(on context: JSContext) {
        let bufferFrom: @convention(block) (String, String) -> [NSNumber] = { text, format in
            (LXScriptCrypto.bytes(from: text, format: format) ?? []).map(NSNumber.init)
        }
        context.setObject(bufferFrom, forKeyedSubscript: "__lxBufferFrom" as NSString)

        let bufferToString: @convention(block) ([NSNumber], String) -> String? = { bytes, format in
            LXScriptCrypto.string(from: bytes.map { UInt8(truncating: $0) }, format: format)
        }
        context.setObject(bufferToString, forKeyedSubscript: "__lxBufToString" as NSString)

        let utf8Bytes: @convention(block) (String) -> [NSNumber] = { text in
            Array(text.utf8).map(NSNumber.init)
        }
        context.setObject(utf8Bytes, forKeyedSubscript: "__lxBytesFromUTF8" as NSString)

        let md5: @convention(block) (String) -> String = { text in
            LXScriptCrypto.md5Hex(text)
        }
        context.setObject(md5, forKeyedSubscript: "__lxMD5" as NSString)

        let aes: @convention(block) ([NSNumber], String, String, String) -> [NSNumber]? = { bytes, mode, key, iv in
            guard let output = LXScriptCrypto.aesEncrypt(
                bytes: bytes.map { UInt8(truncating: $0) },
                mode: mode,
                key: Array(key.utf8),
                iv: iv.isEmpty ? nil : Array(iv.utf8)
            ) else { return nil }
            return output.map(NSNumber.init)
        }
        context.setObject(aes, forKeyedSubscript: "__lxAESEncrypt" as NSString)

        let random: @convention(block) (NSNumber) -> [NSNumber] = { count in
            LXScriptCrypto.randomBytes(count.intValue).map(NSNumber.init)
        }
        context.setObject(random, forKeyedSubscript: "__lxRandom" as NSString)

        let rsa: @convention(block) ([NSNumber], String) -> [NSNumber]? = { bytes, key in
            guard let output = LXScriptCrypto.rsaEncrypt(
                bytes: bytes.map { UInt8(truncating: $0) },
                publicKey: key
            ) else { return nil }
            return output.map(NSNumber.init)
        }
        context.setObject(rsa, forKeyedSubscript: "__lxRSAEncrypt" as NSString)
    }

    private func handleInited(payloadJSON: String) {
        guard let data = payloadJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            finishInitialization(with: .failure(.initializationFailed("inited 事件内容无法解析")))
            return
        }
        let entries = Self.registrationEntries(from: object)
        let registration = LXScriptRegistration.parse(entries: entries)
        guard !registration.playableSources.isEmpty else {
            finishInitialization(with: .failure(.noRegistration))
            return
        }
        finishInitialization(with: .success(registration))
    }

    private func handleResolved(identifier: Int, payloadJSON: String) {
        let payload = Self.payload(fromJSON: payloadJSON)
        guard let payload else {
            resolvePending(identifier, with: .failure(.executionFailed("脚本返回值无法解析")))
            return
        }
        resolvePending(identifier, with: .success(payload))
    }

    private func log(level: String, message: String) {
        #if DEBUG
        print("[LXScript \(info.name)] \(level): \(message)")
        #endif
    }

    private func scheduleTimer(identifier: Int, delay: TimeInterval) {
        let clamped = max(0, min(delay, 3_600))
        let work = DispatchWorkItem { [weak self] in
            guard let self, let context = self.context else { return }
            self.timerWork.removeValue(forKey: identifier)
            context.objectForKeyedSubscript("__lxTimerFire")?.call(withArguments: [identifier])
            if let exception = context.exception {
                context.exception = nil
                self.log(level: "error", message: exception.toString() ?? "定时器异常")
            }
        }
        timerWork[identifier]?.cancel()
        timerWork[identifier] = work
        queue.asyncAfter(deadline: .now() + clamped, execute: work)
    }

    // MARK: - HTTP

    private func startHTTP(identifier: Int, payloadJSON: String) {
        let request: LXScriptHTTPRequest
        do {
            request = try LXScriptHTTPOptionParser.request(fromOptionsJSON: payloadJSON, policy: policy)
        } catch {
            deliverHTTPFailure(identifier: identifier, message: Self.httpErrorText(error))
            return
        }
        let client = httpClient
        let task = Task { [weak self] in
            do {
                let response = try await client.send(request)
                self?.deliverHTTPResponse(identifier: identifier, response: response)
            } catch {
                self?.deliverHTTPFailure(identifier: identifier, message: Self.httpErrorText(error))
            }
        }
        requestTasks[identifier] = task
    }

    private func deliverHTTPResponse(identifier: Int, response: LXScriptHTTPResponse) {
        queue.async {
            self.requestTasks.removeValue(forKey: identifier)
            guard let context = self.context else { return }
            var object: [String: Any] = [
                "statusCode": response.statusCode,
                "headers": response.headers,
                "body": String(data: response.body, encoding: .utf8)
                    ?? String(decoding: response.body, as: UTF8.self)
            ]
            if let finalURL = response.finalURL { object["url"] = finalURL.absoluteString }
            let json = (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            context.objectForKeyedSubscript("__lxHTTPCallback")?.call(withArguments: [identifier, NSNull(), json])
            if let exception = context.exception {
                context.exception = nil
                self.log(level: "error", message: exception.toString() ?? "HTTP 回调异常")
            }
        }
    }

    private func deliverHTTPFailure(identifier: Int, message: String) {
        queue.async {
            self.requestTasks.removeValue(forKey: identifier)
            guard let context = self.context else { return }
            context.objectForKeyedSubscript("__lxHTTPCallback")?.call(withArguments: [identifier, message, NSNull()])
            if let exception = context.exception {
                context.exception = nil
                self.log(level: "error", message: exception.toString() ?? "HTTP 失败回调异常")
            }
        }
    }

    static func httpErrorText(_ error: Error) -> String {
        if let httpError = error as? LXScriptHTTPError {
            switch httpError {
            case .invalidURL(let value): return "URL 无效：\(value)"
            case .unsupportedScheme(let scheme): return "只支持 http(s)，收到 \(scheme)"
            case .blockedHost(let host): return "请求被拦截：\(host)"
            case .responseTooLarge(let bytes): return "响应过大：\(bytes) 字节"
            case .httpStatus(let code): return "HTTP \(code)"
            case .transport(let message): return message
            }
        }
        return error.localizedDescription
    }

    // MARK: - 编解码

    static func requestPayloadJSON(
        provider: LXMusicProvider,
        action: LXSourceAction,
        quality: LXMusicQuality?,
        musicInfo: LXMusicInfo
    ) throws -> String {
        var info: [String: Any] = ["musicInfo": musicInfo.jsonObject()]
        if action == .musicUrl {
            if let quality {
                info["type"] = quality.rawValue
            } else if provider == .local {
                // local 源的音质按官方约定传 null。
                info["type"] = NSNull()
            } else {
                info["type"] = LXMusicQuality.k128.rawValue
            }
        }
        let payload: [String: Any] = [
            "source": provider.rawValue,
            "action": action.rawValue,
            "info": info
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw LXScriptRuntimeError.executionFailed("请求内容无法编码")
        }
        return text
    }

    static func scriptInfoJSON(_ info: LXScriptInfo) throws -> String {
        let object: [String: Any] = [
            "name": info.name,
            "description": info.summary ?? "",
            "version": info.version ?? "",
            "author": info.author ?? "",
            "homepage": info.homepage ?? "",
            "rawScript": info.rawText
        ]
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else {
            throw LXScriptRuntimeError.initializationFailed("脚本信息无法编码")
        }
        return text
    }

    static func registrationEntries(from payload: [String: Any]) -> [LXRegistrationEntry] {
        // 宿主发送的是 `{ data: { sources: … } }`，也兼容直接 `{ sources: … }`。
        let sourcesObject = (payload["data"] as? [String: Any])?["sources"] as? [String: Any]
            ?? payload["sources"] as? [String: Any]
        guard let sourcesObject else { return [] }
        return sourcesObject.compactMap { key, value in
            guard let entry = value as? [String: Any] else { return nil }
            let actions = (entry["actions"] as? [String]) ?? (entry["actions"] as? [Any])?.compactMap { $0 as? String } ?? []
            let qualities = (entry["qualitys"] as? [String]) ?? (entry["qualitys"] as? [Any])?.compactMap { $0 as? String } ?? []
            return LXRegistrationEntry(
                providerKey: key,
                name: entry["name"] as? String,
                type: entry["type"] as? String ?? "music",
                actions: actions,
                qualities: qualities
            )
        }
    }

    static func payload(fromJSON json: String) -> LXScriptPayload? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if object is NSNull { return .text("") }
        if let text = object as? String {
            if let url = URL(string: text), url.scheme?.lowercased().hasPrefix("http") == true { return .url(url) }
            return .text(text)
        }
        guard let dictionary = object as? [String: Any] else { return .text(json) }
        if let urlText = dictionary["url"] as? String, let url = URL(string: urlText) {
            return .url(url)
        }
        if dictionary["lyric"] != nil || dictionary["tlyric"] != nil
            || dictionary["tlryic"] != nil || dictionary["rlyric"] != nil || dictionary["lxlyric"] != nil {
            let lyric = dictionary["lyric"] as? String
            let translated = (dictionary["tlyric"] as? String) ?? (dictionary["tlryic"] as? String)
            let romanized = dictionary["rlyric"] as? String
            return .lyrics(LXScriptLyrics(lyric: lyric, translated: translated, romanized: romanized))
        }
        if let text = dictionary["data"] as? String { return .text(text) }
        return .text(json)
    }
}
