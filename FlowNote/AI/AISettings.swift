import Foundation
import Security

/// The models that can be chosen, and what they cost (the one place prices are kept).
enum AIModel: String, CaseIterable {
    case haiku = "claude-haiku-5-5"
    case sonnet = "claude-sonnet-5-6"

    var title: String {
        switch self {
        case .haiku: return "Haiku"
        case .sonnet: return "Sonnet"
        }
    }

    /// Dollars per million tokens.
    private struct Price {
        var input: Double, output: Double, cacheWrite: Double, cacheRead: Double
    }

    private var price: Price {
        switch self {
        case .haiku: return Price(input: 0.10, output: 0.50, cacheWrite: 0.125, cacheRead: 0.01)
        case .sonnet: return Price(input: 2, output: 10, cacheWrite: 2.5, cacheRead: 0.1)
        }
    }

    /// Haiku: a request whose input is over 100,000 tokens costs five times as much, all of it.
    private func factor(inputTokens: Int) -> Double {
        self == .haiku && inputTokens > 100_000 ? 5 : 1
    }

    /// Dollars for one request.
    func cost(_ usage: AIUsage) -> Double {
        let p = price
        var sum = Double(usage.input) * p.input
        sum += Double(usage.output) * p.output
        sum += Double(usage.cacheWrite) * p.cacheWrite
        sum += Double(usage.cacheRead) * p.cacheRead
        return sum * factor(inputTokens: usage.allInput) / 1_000_000
    }
}

/// One request's tokens, as the API says them.
struct AIUsage: Codable, Equatable {
    var input = 0
    var output = 0
    var cacheWrite = 0
    var cacheRead = 0

    var allInput: Int { input + cacheWrite + cacheRead }

    /// Takes over the numbers an event has (they are totals, not additions).
    mutating func take(_ json: [String: Any]) {
        if let n = json["input_tokens"] as? Int { input = n }
        if let n = json["output_tokens"] as? Int { output = n }
        if let n = json["cache_creation_input_tokens"] as? Int { cacheWrite = n }
        if let n = json["cache_read_input_tokens"] as? Int { cacheRead = n }
    }
}

/// What is chosen in 設定 → AIに聞く (this device; never the key: `AIKey`).
enum AISettings {
    private static let answerKey = "FlowNoteAI.answerModel"
    private static let memoKey = "FlowNoteAI.memoModel"

    static var answerModel: AIModel {
        get { model(answerKey) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: answerKey) }
    }

    static var memoModel: AIModel {
        get { model(memoKey) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: memoKey) }
    }

    private static func model(_ key: String) -> AIModel {
        UserDefaults.standard.string(forKey: key).flatMap(AIModel.init) ?? .haiku
    }

    /// "$0.0012" (small sums keep their digits).
    static func dollars(_ value: Double) -> String {
        if value > 0, value < 0.0001 { return "$0.0001未満" }
        return String(format: value < 0.1 ? "$%.4f" : "$%.2f", value)
    }
}

/// About how much was used this month, on this device. Any thread.
enum AISpend {
    private static let lock = NSLock()

    private static var key: String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
        return String(format: "FlowNoteAI.spent.%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    static var thisMonth: Double { UserDefaults.standard.double(forKey: key) }

    static func add(_ dollars: Double) {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.set(thisMonth + dollars, forKey: key)
    }
}

/// The API key: typed in by the owner, kept in the keychain only (iCloud Keychain brings it to
/// their other devices). It goes into the request's header and nowhere else.
enum AIKey {
    private static let service = "com.tappoi800.flownote.ai"
    private static let account = "anthropic-api-key"
    /// Posted (main thread) when a key was saved or removed.
    static let changed = Notification.Name("FlowNoteAIKeyChanged")

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: true]
    }

    static func load() -> String? {
        var asked = query
        asked[kSecReturnData as String] = true
        asked[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(asked as CFDictionary, &found) == errSecSuccess, let data = found as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    static var isSet: Bool { load() != nil }

    /// "…abcd" (nil: no key).
    static var ending: String? { load().map { "…" + String($0.suffix(4)) } }

    /// False: the keychain would not take it.
    static func save(_ text: String) -> Bool {
        let key = text.components(separatedBy: .whitespacesAndNewlines).joined()
        guard !key.isEmpty else { return false }
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let saved = SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        NotificationCenter.default.post(name: changed, object: nil)
        return saved
    }

    static func remove() {
        SecItemDelete(query as CFDictionary)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// Anything that looks like a key taken out (what the API said, before it is kept or shown).
    static func hidden(_ text: String) -> String {
        text.replacingOccurrences(of: "sk-ant-[A-Za-z0-9_\\-]+", with: "（キー）", options: .regularExpression)
    }
}
