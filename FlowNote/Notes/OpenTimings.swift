import Foundation
import QuartzCore

/// Measures the stages of opening and first showing a note (seconds), for tests and diagnosis.
/// `record` keeps the last value of each stage.
enum OpenTimings {
    private static let lock = NSLock()
    private static var values: [String: Double] = [:]

    static func record(_ stage: String, _ seconds: Double) {
        lock.lock()
        values[stage] = seconds
        lock.unlock()
    }

    @discardableResult
    static func measure<T>(_ stage: String, _ body: () throws -> T) rethrows -> T {
        let start = CACurrentMediaTime()
        defer { record(stage, CACurrentMediaTime() - start) }
        return try body()
    }

    static func reset() {
        lock.lock()
        values.removeAll()
        lock.unlock()
    }

    static var snapshot: [String: Double] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }

    static func report() -> String {
        snapshot.sorted { $0.key < $1.key }.map { String(format: "%@ %.4fs", $0.key, $0.value) }.joined(separator: ", ")
    }
}
