import Foundation

/// Deduplicates concurrent synchronous work for the same key so only one caller executes `work`
/// while concurrent waiters block on its result and share the outcome (or error).
public final class SingleFlight<Key: Hashable, Value>: @unchecked Sendable {
    private final class Flight {
        let group = DispatchGroup()
        var result: Result<Value, Error>?
    }

    private let lock = NSLock()
    private var inFlight: [Key: Flight] = [:]

    public init() {}

    public func run(for key: Key, work: () throws -> Value) throws -> Value {
        lock.lock()
        if let existing = inFlight[key] {
            lock.unlock()
            existing.group.wait()
            if let result = existing.result {
                return try result.get()
            }
            return try work()
        }

        let flight = Flight()
        flight.group.enter()
        inFlight[key] = flight
        lock.unlock()

        let outcome: Result<Value, Error>
        do {
            outcome = .success(try work())
        } catch {
            outcome = .failure(error)
        }

        lock.lock()
        flight.result = outcome
        inFlight.removeValue(forKey: key)
        lock.unlock()
        flight.group.leave()

        return try outcome.get()
    }
}
