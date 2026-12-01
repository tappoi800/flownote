import QuartzCore
import XCTest
@testable import FlowNote

/// The frame log's stall sampler finds where the main thread is while it is held up.
final class MainStallSamplerTests: XCTestCase {
    @inline(never)
    static func holdMainThreadForTesting(_ seconds: CFTimeInterval) {
        let end = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < end {}
    }

    func testSamplesWhereTheMainThreadIsHeldUp() {
        XCTAssertTrue(Thread.isMainThread)
        let sampler = MainStallSampler.shared
        sampler.start()
        defer { sampler.stop() }
        sampler.turnBegan(at: CACurrentMediaTime())
        Self.holdMainThreadForTesting(0.04)
        let samples = sampler.turnEnded()
        XCTAssertFalse(samples.isEmpty, "no sample taken during a 40 ms hold-up")
        let lines = samples.flatMap { MainStallSampler.describe($0.frames) }
        print("STALL SAMPLE:\n" + lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains { $0.contains("holdMainThreadForTesting") }, "the held-up function is not named")
        XCTAssertTrue(lines.contains { $0.contains("testSamplesWhereTheMainThreadIsHeldUp") }, "its caller is not named")
    }
}
