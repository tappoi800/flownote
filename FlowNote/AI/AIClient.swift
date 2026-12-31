import Foundation

/// What went wrong, in words for the owner.
enum AIError: LocalizedError, Equatable {
    case noKey, badKey, noCredits, spendLimit, notAllowed, noModel, tooLarge
    case busy(Int)
    case server(Int, String)
    case offline
    case network(String)
    case refused, tooLong, contextFull, noAnswer, badShape
    case stopped(String?)

    /// The API would not take the request as it was.
    var isRefusedRequest: Bool {
        switch self {
        case .server(400, _), .tooLarge: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .noKey: return "設定で API キーを入れてください"
        case .badKey: return "キーが違います"
        case .noCredits: return "クレジットが切れています（Anthropic の Console で足してください）"
        case .spendLimit: return "Anthropic 側の使える金額の上限に達しています"
        case .notAllowed: return "このキーでは使えません（権限がありません）"
        case .noModel: return "このキーではこのモデルを使えません"
        case .tooLarge: return "送る量が大きすぎました"
        case .busy: return "混み合っています。少し待ってからもう一度試してください"
        case .server(let status, let message): return message.isEmpty ? "エラー（\(status)）" : "エラー（\(status)）：\(message)"
        case .offline: return "インターネットにつながっていません"
        case .network(let message): return "通信が途切れました（\(message)）"
        case .refused: return "この内容には、AI の安全のための決まりで答えられませんでした"
        case .tooLong: return "答えが長くなりすぎて、途中で切れました"
        case .contextFull: return "会話が長くなりすぎました。新しい会話で聞いてください"
        case .noAnswer: return "答えが返ってきませんでした"
        case .badShape: return "返ってきた形が正しくありませんでした"
        case .stopped(let reason): return "途中で止まりました（\(reason ?? "理由は不明")）"
        }
    }
}

/// One answer of the API: its blocks exactly as they came (thinking too), to be sent back unchanged.
struct AIReply {
    var content: [[String: Any]] = []
    var stopReason: String?
    var usage = AIUsage()
    var seconds: Double = 0

    var text: String {
        content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
    }
}

/// The Messages API, called straight from the app: always streamed.
final class AIClient {
    static let shared = AIClient()
    private static let address = URL(string: "https://api.anthropic.com/v1/messages")!
    private static let version = "2026-10-21"

    /// Nothing is kept (no cache, no cookies). Nothing may come for a good while (thinking): the
    /// wait between two pieces is long.
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 1800
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 20
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// The same words every time for the same content (the cache needs it): keys in order.
    static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Sends a request; tries again up to three times when the API is busy or the line broke.
    /// `text`: the words so far (from the start of this answer). `used`: each try's tokens.
    /// `busy`: the API said it is too much (each time).
    func send(_ body: [String: Any], key: String, tries most: Int = 3, text: ((String) -> Void)? = nil, busy: (() -> Void)? = nil,
              used: @escaping (AILog.Round) -> Void) async throws -> AIReply {
        var body = body
        body["stream"] = true
        var request = URLRequest(url: Self.address)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(Self.version, forHTTPHeaderField: "anthropic-version")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.httpBody = try Self.json(body)
        var tries = 0
        while true {
            try Task.checkCancellation()
            let began = Date()
            var usage = AIUsage()
            do {
                var reply = try await once(request, text: text, usage: &usage)
                reply.seconds = Date().timeIntervalSince(began)
                used(AILog.Round(seconds: reply.seconds, tokens: reply.usage, stop: reply.stopReason, error: nil))
                DispatchQueue.main.async { AIMemoAuto.shared.worked() }
                return reply
            } catch {
                let failure = Failure.of(error)
                let said = failure.error?.errorDescription ?? "やめました"
                used(AILog.Round(seconds: Date().timeIntervalSince(began), tokens: usage, stop: nil, error: said))
                guard let known = failure.error else { throw CancellationError() }
                if case .busy = known { busy?() }
                tries += 1
                guard failure.again, tries <= most else { throw known }
                text?("")
                let wait = failure.after ?? [2, 6, 15][min(tries, 3) - 1]
                try await Task.sleep(nanoseconds: UInt64(min(wait, 60) * 1_000_000_000))
            }
        }
    }

    /// Why a try failed, and whether another may do.
    private struct Failure: Error {
        /// nil: it was stopped on purpose.
        var error: AIError?
        var again = false
        var after: Double?

        static func of(_ error: Error) -> Failure {
            if let failure = error as? Failure { return failure }
            if error is CancellationError { return Failure(error: nil) }
            guard let url = error as? URLError else { return Failure(error: .network(error.localizedDescription)) }
            switch url.code {
            case .cancelled: return Failure(error: nil)
            case .notConnectedToInternet, .dataNotAllowed: return Failure(error: .offline)
            default: return Failure(error: .network("\(url.code.rawValue)"), again: true)
            }
        }
    }

    private func once(_ request: URLRequest, text: ((String) -> Void)?, usage: inout AIUsage) async throws -> AIReply {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure(error: .noAnswer, again: true) }
        guard http.statusCode == 200 else {
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > 200_000 { break }
            }
            throw Self.failure(http, data)
        }
        var reply = AIReply()
        var words = ""
        var inputs: [Int: String] = [:]
        var ended = false
        // (Not `bytes.lines`: it also breaks at the odd line separators a text may have in it.)
        var line = Data()
        line.reserveCapacity(4096)
        for try await byte in bytes {
            guard byte == 0x0A else {
                line.append(byte)
                continue
            }
            defer { line.removeAll(keepingCapacity: true) }
            guard line.starts(with: Array("data:".utf8)),
                  let event = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5))) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "message_start":
                let message = event["message"] as? [String: Any]
                if let told = message?["usage"] as? [String: Any] { usage.take(told) }
            case "content_block_start":
                guard let index = event["index"] as? Int, let block = event["content_block"] as? [String: Any] else { continue }
                while reply.content.count <= index { reply.content.append([:]) }
                reply.content[index] = block
            case "content_block_delta":
                guard let index = event["index"] as? Int, reply.content.indices.contains(index),
                      let delta = event["delta"] as? [String: Any] else { continue }
                switch delta["type"] as? String {
                case "text_delta":
                    let more = delta["text"] as? String ?? ""
                    Self.add(more, to: "text", of: &reply.content[index])
                    words += more
                    text?(words)
                case "thinking_delta":
                    Self.add(delta["thinking"] as? String ?? "", to: "thinking", of: &reply.content[index])
                case "signature_delta":
                    Self.add(delta["signature"] as? String ?? "", to: "signature", of: &reply.content[index])
                case "input_json_delta":
                    inputs[index, default: ""] += delta["partial_json"] as? String ?? ""
                default:
                    break
                }
            case "content_block_stop":
                guard let index = event["index"] as? Int, let written = inputs[index], !written.isEmpty else { continue }
                let input = try? JSONSerialization.jsonObject(with: Data(written.utf8)) as? [String: Any]
                reply.content[index]["input"] = input ?? [String: Any]()
            case "message_delta":
                if let delta = event["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String { reply.stopReason = reason }
                if let told = event["usage"] as? [String: Any] { usage.take(told) }
            case "message_stop":
                ended = true
            case "error":
                let error = event["error"] as? [String: Any]
                let kind = error?["type"] as? String ?? ""
                let message = AIKey.hidden(error?["message"] as? String ?? "")
                if kind == "overloaded_error" || kind == "rate_limit_error" { throw Failure(error: .busy(529), again: true) }
                throw Failure(error: .server(200, message), again: kind == "api_error" || kind == "timeout_error")
            default:
                break
            }
            if ended { break }
        }
        try Task.checkCancellation()
        guard ended || reply.stopReason != nil else { throw Failure(error: .network("途中で切れました"), again: true) }
        reply.usage = usage
        return reply
    }

    private static func add(_ more: String, to key: String, of block: inout [String: Any]) {
        block[key] = (block[key] as? String ?? "") + more
    }

    /// An answer that is not 200.
    private static func failure(_ http: HTTPURLResponse, _ data: Data) -> Failure {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let error = json?["error"] as? [String: Any]
        let message = AIKey.hidden(error?["message"] as? String ?? "")
        let code = (error?["details"] as? [String: Any])?["error_code"] as? String ?? ""
        let status = http.statusCode
        let after = http.value(forHTTPHeaderField: "retry-after").flatMap(Double.init)
        let told = http.value(forHTTPHeaderField: "x-should-retry")
        switch status {
        case 401: return Failure(error: .badKey)
        case 402: return Failure(error: .noCredits)
        case 403: return Failure(error: .notAllowed)
        case 404: return Failure(error: .noModel)
        case 413: return Failure(error: .tooLarge)
        case 429:
            if code == "enforced_spend_limit_reached" { return Failure(error: .spendLimit) }
            return Failure(error: .busy(status), again: told != "false", after: after)
        case 400:
            // (The API has no code of its own for this one: known by its words.)
            if message.lowercased().contains("credit balance") { return Failure(error: .noCredits) }
            return Failure(error: .server(status, message))
        case 500...:
            let known: AIError = status == 529 ? .busy(status) : .server(status, message)
            return Failure(error: known, again: told != "false", after: after)
        default:
            return Failure(error: .server(status, message))
        }
    }

    /// Whether the key works: the smallest question there is.
    func test(_ key: String, model: AIModel) async throws {
        let body: [String: Any] = [
            "model": model.rawValue, "max_tokens": 1024, "output_config": ["effort": "low"],
            "messages": [["role": "user", "content": "「はい」とだけ答えてください。"]],
        ]
        _ = try await send(body, key: key) { round in AISpend.add(model.cost(round.tokens)) }
    }
}
