import Foundation
import LocalAuthentication
import Security

/// Only successful provider reads are retained, never access decisions or failures.
/// Serialize operations for the same account without holding the lock during Security calls.
final class CredentialCache: @unchecked Sendable {
    private struct Entry {
        let value: String
        let deadline: DispatchTime
        let token: UUID
    }

    private let condition = NSCondition()
    private var entries: [String: Entry] = [:]
    private var busy: Set<String> = []
    private var generation = UUID()
    private let lifetime: TimeInterval
    private let now: @Sendable () -> DispatchTime

    init(lifetime: TimeInterval = 300, now: @escaping @Sendable () -> DispatchTime = { .now() }) {
        self.lifetime = lifetime
        self.now = now
    }

    func clear() {
        condition.lock()
        generation = UUID()
        entries.removeAll()
        condition.unlock()
    }

    func read(_ id: String, load: () throws -> String?) throws -> String? {
        try access(id, reading: true, operation: load)
    }

    func update(_ id: String, value: String?, write: () throws -> Void) throws {
        _ = try access(id, reading: false) {
            try write()
            return value
        }
    }

    private func access(_ id: String, reading: Bool, operation: () throws -> String?) throws -> String? {
        condition.lock()
        let epoch = generation
        while busy.contains(id) { condition.wait() }
        if reading, generation != epoch {
            condition.unlock()
            throw CancellationError()
        }
        if reading, let entry = entries[id], now() < entry.deadline {
            condition.unlock()
            return entry.value
        }
        entries[id] = nil
        busy.insert(id)
        condition.unlock()
        var value: String?
        defer {
            condition.lock()
            if epoch == generation, let value, !value.isEmpty {
                let token = UUID()
                entries[id] = Entry(value: value, deadline: now() + lifetime, token: token)
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + lifetime) { [weak self] in
                    guard let self else { return }
                    self.condition.lock()
                    if self.entries[id]?.token == token { self.entries[id] = nil }
                    self.condition.unlock()
                }
            }
            busy.remove(id)
            condition.broadcast()
            condition.unlock()
        }
        value = try operation()
        if reading {
            condition.lock()
            let invalidated = epoch != generation
            condition.unlock()
            if invalidated { throw CancellationError() }
        }
        return value
    }
}

func preventKeychainInteraction(_ query: inout [String: Any]) {
    let context = LAContext()
    context.interactionNotAllowed = true
    query[kSecUseAuthenticationContext as String] = context
}
