import Foundation

/// Fixed-capacity ring buffer for maintaining recent telemetry history samples.
public struct RingBuffer<Element: Sendable>: Sendable, Equatable where Element: Equatable {
    private var storage: [Element] = []
    public let capacity: Int

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
        self.storage.reserveCapacity(self.capacity)
    }

    /// Appends a new element, evicting the oldest element when at capacity.
    public mutating func append(_ element: Element) {
        if storage.count >= capacity {
            storage.removeFirst(storage.count - capacity + 1)
        }
        storage.append(element)
    }

    /// Returns elements in chronological order (oldest to newest).
    public var elements: [Element] {
        storage
    }

    public var count: Int {
        storage.count
    }

    public var isEmpty: Bool {
        storage.isEmpty
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
    }
}
