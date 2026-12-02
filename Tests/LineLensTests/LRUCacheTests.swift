import XCTest
@testable import LineLens

final class LRUCacheTests: XCTestCase {
    func testReadingOlderAndMiddleEntriesProtectsThemFromEviction() {
        let cache = LRUCache<Int, String>(capacity: 3)
        for key in 1...3 { cache.insert(String(key), forKey: key) }

        XCTAssertEqual(cache.value(forKey: 1), "1")
        XCTAssertEqual(cache.value(forKey: 3), "3")
        cache.insert("4", forKey: 4)
        XCTAssertNil(cache.value(forKey: 2))

        cache.insert("5", forKey: 5)
        XCTAssertNil(cache.value(forKey: 1))
        XCTAssertEqual(cache.value(forKey: 3), "3")
        XCTAssertEqual(cache.value(forKey: 4), "4")
        XCTAssertEqual(cache.value(forKey: 5), "5")
    }

    func testOverwriteAtCapacityPromotesWithoutEvictingAnotherEntry() {
        let cache = LRUCache<Int, String>(capacity: 2)
        cache.insert("first", forKey: 1)
        cache.insert("second", forKey: 2)
        cache.insert("updated", forKey: 1)

        XCTAssertEqual(cache.value(forKey: 2), "second")
        cache.insert("updated again", forKey: 1)
        cache.insert("third", forKey: 3)
        XCTAssertNil(cache.value(forKey: 2))
        XCTAssertEqual(cache.value(forKey: 1), "updated again")
        XCTAssertEqual(cache.value(forKey: 3), "third")
    }

    func testEvictionAndCacheTeardownReleaseReferenceValues() {
        final class Payload {}
        weak var evicted: Payload?
        weak var cached: Payload?
        do {
            let cache = LRUCache<Int, Payload>(capacity: 2)
            cache.insert(Payload(), forKey: 1)
            evicted = cache.value(forKey: 1)
            cache.insert(Payload(), forKey: 2)
            cached = cache.value(forKey: 2)
            cache.insert(Payload(), forKey: 3)
            withExtendedLifetime(cache) {
                XCTAssertNil(evicted)
                XCTAssertNotNil(cached)
            }
        }
        XCTAssertNil(cached)
    }

    func testSingleEntryCacheReplacesItsOnlyEntry() {
        let cache = LRUCache<Int, Int>(capacity: 1)
        for key in 1...3 {
            cache.insert(key, forKey: key)
            XCTAssertNil(cache.value(forKey: key - 1))
            XCTAssertEqual(cache.value(forKey: key), key)
        }
    }

    func testRemovingAllReleasesEntriesAndRetainsEvictionCapacity() {
        final class Payload {}
        let cache = LRUCache<Int, Payload>(capacity: 2)
        cache.insert(Payload(), forKey: 1)
        cache.insert(Payload(), forKey: 2)
        weak var first = cache.value(forKey: 1)
        weak var second = cache.value(forKey: 2)

        cache.removeAll()
        XCTAssertNil(first)
        XCTAssertNil(second)
        XCTAssertNil(cache.value(forKey: 1))

        for key in 3...5 { cache.insert(Payload(), forKey: key) }
        XCTAssertNil(cache.value(forKey: 3))
        XCTAssertNotNil(cache.value(forKey: 4))
        XCTAssertNotNil(cache.value(forKey: 5))
    }
}
