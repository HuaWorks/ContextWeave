import XCTest
@testable import ContextWeaveCore

final class CredentialCacheTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    func testAbsoluteExpiryAndIsolation() throws {
        let clock = Counter()
        let cache = CredentialCache(lifetime: 2, now: { DispatchTime(uptimeNanoseconds: UInt64(clock.value + 1) * 1_000_000_000) })
        XCTAssertEqual(try cache.read("first") { "a" }, "a")
        XCTAssertEqual(try cache.read("other") { "b" }, "b")
        clock.increment()
        XCTAssertEqual(try cache.read("first") { XCTFail(); return nil }, "a")
        clock.increment()
        XCTAssertEqual(try cache.read("first") { "renewed" }, "renewed")
        cache.clear()
        XCTAssertNil(try cache.read("first") { nil })
    }

    func testConcurrentReadsShareOneSuccessfulLookup() {
        let calls = Counter()
        let cache = CredentialCache()
        DispatchQueue.concurrentPerform(iterations: 12) { _ in
            let value = try? cache.read("id") {
                calls.increment()
                Thread.sleep(forTimeInterval: 0.02)
                return "fixture"
            }
            XCTAssertEqual(value, "fixture")
        }
        XCTAssertEqual(calls.value, 1)
    }

    func testFailuresMissesRotationAndRemoval() throws {
        let cache = CredentialCache()
        XCTAssertNil(try cache.read("id") { nil })
        XCTAssertThrowsError(try cache.read("id") { throw CancellationError() })
        XCTAssertEqual(try cache.read("id") { "old" }, "old")
        try cache.update("id", value: "new") {}
        XCTAssertEqual(try cache.read("id") { XCTFail(); return nil }, "new")
        XCTAssertThrowsError(try cache.update("id", value: "failed") { throw CancellationError() })
        XCTAssertEqual(try cache.read("id") { "reloaded" }, "reloaded")
        try cache.update("id", value: nil) {}
        XCTAssertNil(try cache.read("id") { nil })
    }

    func testLockDuringReadCannotRepopulateCache() throws {
        let cache = CredentialCache()
        XCTAssertThrowsError(try cache.read("id") {
            cache.clear()
            return "stale"
        })
        XCTAssertNil(try cache.read("id") { nil })
    }

    func testEndpointRotationAndFailureRollback() throws {
        let a = ModelProviderEndpoint(format: .anthropic, baseURL: "https://a.invalid")
        let b = ModelProviderEndpoint(format: .openAIChat, baseURL: "https://b.invalid")
        let c = ModelProviderEndpoint(format: .anthropic, baseURL: "https://c.invalid")
        let before = ModelProvider(id: "demo", endpoints: [a,b])
        let after = ModelProvider(id: "demo", endpoints: [b,c])
        func id(_ e: ModelProviderEndpoint) -> String { e.credentialID(providerID: before.id) }
        let old = [id(a): "a", id(b): "b"]
        for failure in 0...4 {
            var items = old, step = 0, persisted = false
            func check() throws {
                step += 1
                if failure == step { throw CancellationError() }
            }
            do {
                try ModelProviderKeychain.apply(previous: before, next: after, keys: [(b,"new"),(c,"c")],
                    read: { items[$0] }, write: { try check(); items[$0] = $1 },
                    persist: { try check(); persisted = true })
            } catch { XCTAssertNotEqual(failure, 0) }
            XCTAssertEqual(items, failure == 0 ? [id(b):"new",id(c):"c"] : old)
            XCTAssertEqual(persisted, failure == 0)
        }
    }

    func testDeniedDeletionAndRollbackFailureAreReported() {
        let provider = ModelProvider(id: "p", endpoints: [
            .init(format: .anthropic, baseURL: "https://a.invalid"),
            .init(format: .openAIChat, baseURL: "https://b.invalid")])
        for failRollback in [false,true] {
            var calls = 0
            XCTAssertThrowsError(try ModelProviderKeychain.apply(previous: provider, next: nil, keys: [],
                read: { _ in "fixture" }, write: { _,_ in
                    calls += 1
                    if calls == 2 || (calls == 3 && failRollback) { throw CancellationError() }
                }, persist: { XCTFail("Must not remove provider") })) { error in
                    XCTAssertEqual(error is ModelProviderKeychain.ChangeError, failRollback)
                }
            XCTAssertEqual(calls, 3)
        }
    }
}
