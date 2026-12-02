/// Bounded cache owned by a single actor. The list runs from least to most recent.
final class LRUCache<Key: Hashable, Value> {
    private final class Entry {
        let key: Key
        var value: Value
        weak var previous: Entry?
        var next: Entry?

        init(key: Key, value: Value) {
            self.key = key
            self.value = value
        }
    }

    private let capacity: Int
    private var entries: [Key: Entry] = [:]
    private var leastRecent: Entry?
    private var mostRecent: Entry?

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
    }

    func removeAll() {
        entries.removeAll()
        leastRecent = nil
        mostRecent = nil
    }

    func value(forKey key: Key) -> Value? {
        guard let entry = entries[key] else { return nil }
        promote(entry)
        return entry.value
    }

    func insert(_ value: Value, forKey key: Key) {
        if let entry = entries[key] {
            entry.value = value
            promote(entry)
            return
        }
        if entries.count == capacity, let oldest = leastRecent {
            entries.removeValue(forKey: oldest.key)
            leastRecent = oldest.next
            leastRecent?.previous = nil
            if leastRecent == nil { mostRecent = nil }
        }

        let entry = Entry(key: key, value: value)
        entries[key] = entry
        appendMostRecent(entry)
    }

    private func promote(_ entry: Entry) {
        guard entry !== mostRecent else { return }
        if let previous = entry.previous {
            previous.next = entry.next
        } else {
            leastRecent = entry.next
        }
        entry.next?.previous = entry.previous
        appendMostRecent(entry)
    }

    private func appendMostRecent(_ entry: Entry) {
        entry.previous = mostRecent
        entry.next = nil
        if let mostRecent {
            mostRecent.next = entry
        } else {
            leastRecent = entry
        }
        mostRecent = entry
    }
}
