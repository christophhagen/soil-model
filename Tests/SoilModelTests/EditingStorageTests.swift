import Foundation
import Soil
import Testing
@testable import SoilModel

@Suite("Editing storage")
struct EditingStorageTests {

    let base = InMemorySynchronousStorage()

    let editing: EditingStorage

    init() {
        editing = EditingStorage(base: base, baseTime: nil)
    }

    private func sample(_ value: Int, at seconds: Double) -> Sample {
        Sample(value: .integer(value), timeIntervalSince1970: seconds)
    }

    private func values(_ tree: SampleTree) -> [Value] {
        tree.samples.map(\.value)
    }

    @Test("Sort order follows the provider rules")
    func sortOrder() {
        base.accept([sample(1, at: 1), sample(3, at: 3)], for: ["a"])
        editing.accept([sample(2, at: 2)], for: ["a"])

        // Descending without start
        #expect(values(editing.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)) == [3, 2, 1])
        #expect(values(editing.tree(for: ["a"], from: nil, to: Date(timeIntervalSince1970: 2), depth: 0, limitPerNode: nil)) == [2, 1])
        // Ascending with start
        #expect(values(editing.tree(for: ["a"], from: Date(timeIntervalSince1970: 0), to: nil, depth: 0, limitPerNode: nil)) == [1, 2, 3])
        // Empty interval
        let time = Date(timeIntervalSince1970: 2)
        #expect(editing.tree(for: ["a"], from: time, to: time, depth: 0, limitPerNode: nil).samples.isEmpty)
        // Limit applies to the newest samples
        #expect(values(editing.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: 1)) == [3])
    }

    @Test("Changes replace base samples with the same timestamp")
    func uniqueTimestamps() {
        base.accept([sample(1, at: 1)], for: ["a"])
        editing.accept([sample(2, at: 1)], for: ["a"])
        #expect(values(editing.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)) == [2])

        editing.commit()
        #expect(values(base.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)) == [2])
    }

    @Test("Limited deletions remove the newest samples of the combined data")
    func limitedDelete() {
        base.accept([sample(1, at: 1), sample(3, at: 3)], for: ["a"])
        editing.accept([sample(2, at: 2)], for: ["a"])

        editing.delete(path: ["a"], from: nil, to: nil, depth: 0, limitPerNode: 1)
        #expect(values(editing.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)) == [2, 1])
        // Older base samples are still found when the newest is deleted
        #expect(values(editing.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: 1)) == [2])

        editing.delete(path: ["a"], from: nil, to: nil, depth: 0, limitPerNode: 1)
        #expect(values(editing.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)) == [1])
        // Data of the base storage is unchanged until committing
        #expect(values(base.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)) == [3, 1])

        editing.commit()
        #expect(values(base.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)) == [1])
    }

    @Test("A limit of zero deletes nothing")
    func zeroLimitDelete() {
        base.accept([sample(1, at: 1)], for: ["a"])
        editing.delete(path: ["a"], from: nil, to: nil, depth: nil, limitPerNode: 0)
        #expect(!editing.hasChanges)
        #expect(values(editing.tree(for: ["a"], from: nil, to: nil, depth: 0, limitPerNode: nil)) == [1])
    }
}
