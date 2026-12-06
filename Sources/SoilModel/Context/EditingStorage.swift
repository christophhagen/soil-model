import Foundation
import Soil

/**
 A storage that collects changes on top of a base storage, until they are committed.

 Reads combine the data of the base storage with the collected changes.
 Writes and deletions are only applied to the changes, and are applied to the base storage with ``commit()``.
 If a base time is set, data of the base storage after that time is hidden, so that later changes to the base are not visible.
 */
final class EditingStorage: SynchronousStorage, @unchecked Sendable {

    /// A deletion that is applied to the base storage when committing
    private struct Deletion {
        let path: Path
        let start: Timestamp?
        let end: Timestamp?
        let depth: Int?

        /// Check if the deletion covers a sample at a path
        func covers(_ sample: Sample, at samplePath: Path) -> Bool {
            guard samplePath.hasPrefix(path) else {
                return false
            }
            if let depth, samplePath.count - path.count > depth {
                return false
            }
            let time = sample.time
            if let start, let end, start > end {
                // Reversed interval, handled like the storages of SOIL
                return time >= end && time < start
            }
            // `start` is exclusive and `end` inclusive
            return (start.map { time > $0 } ?? true) && (end.map { time <= $0 } ?? true)
        }
    }

    /// The storage which is edited
    let base: any SynchronousStorage

    /// The point in time after which data of the base storage is hidden, or `nil` to show all data
    let baseTime: Timestamp?

    /// The collected changes
    private let changes = InMemorySynchronousStorage()

    /// The collected deletions, protected by `lock`
    private var deletions: [Deletion] = []

    /// The lock to synchronize access to `deletions`
    private let lock = NSLock()

    init(base: any SynchronousStorage, baseTime: Timestamp?) {
        self.base = base
        self.baseTime = baseTime
    }

    /// `true`, if there are changes which are not committed
    var hasChanges: Bool {
        lock.withLock { !deletions.isEmpty } || !changedTree.isEmpty
    }

    /// The tree of all collected changes
    private var changedTree: any SampleTree {
        changes.tree(for: [], from: nil, to: nil, depth: nil, limitPerNode: nil)
    }

    /**
     Apply all changes to the base storage.
     - Returns: The written tree (relative to the storage root), and the paths of all deletions
     */
    @discardableResult
    func commit() -> (tree: any SampleTree, deletedPaths: [Path]) {
        let deletions = lock.withLock { self.deletions }
        // Deletions were already applied to the changes, so they must be applied to the base first
        for deletion in deletions {
            base.delete(path: deletion.path, from: deletion.start, to: deletion.end, depth: deletion.depth)
        }
        let tree = changedTree
        if !tree.isEmpty {
            base.accept(tree, for: [])
        }
        discard()
        return (tree, deletions.map(\.path))
    }

    /// Remove all collected changes
    func discard() {
        lock.withLock { deletions.removeAll() }
        changes.delete(path: [], from: nil, to: nil, depth: nil)
    }

    // MARK: SynchronousStorage

    func tree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any SampleTree {
        let changed = changes.tree(for: path, from: start, to: end, depth: depth, limitPerNode: limitPerNode)
        let descending = end != nil && (start.map { $0 >= end! } ?? true)
        let deletions = lock.withLock { self.deletions }
        let original = baseTree(for: path, from: start, to: end, depth: depth, limitPerNode: limitPerNode)
        return merge(original, changed, at: path, deletions: deletions, descending: descending, limit: limitPerNode)
    }

    @discardableResult
    func accept(_ tree: any SampleTree, for path: Path) -> any Request {
        changes.accept(tree, for: path)
    }

    @discardableResult
    func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?) -> any Request {
        lock.withLock {
            deletions.append(Deletion(path: path, start: start, end: end, depth: depth))
        }
        return changes.delete(path: path, from: start, to: end, depth: depth)
    }

    // MARK: Merging

    /// Read the tree from the base storage, limited to the base time
    private func baseTree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any SampleTree {
        guard let baseTime else {
            return base.tree(for: path, from: start, to: end, depth: depth, limitPerNode: limitPerNode)
        }
        if start == nil, let end {
            // Descending up to `end`, the common case for current values: Limit the end, and keep the limit
            return base.tree(for: path, from: nil, to: min(end, baseTime), depth: depth, limitPerNode: limitPerNode)
        }
        // Other intervals: Request all samples, which are filtered and limited after merging
        return base.tree(for: path, from: start, to: end, depth: depth, limitPerNode: nil)
    }

    /// Merge a tree of the base storage with a tree of changes, hiding deleted samples and samples after the base time
    private func merge(_ original: any SampleTree, _ changed: any SampleTree, at path: Path, deletions: [Deletion], descending: Bool, limit: Int?) -> any SampleTree {
        var samples = original.samples.filter { sample in
            if let baseTime, sample.time > baseTime {
                return false
            }
            return !deletions.contains { $0.covers(sample, at: path) }
        }
        samples += changed.samples
        samples.sort { descending ? $0.time > $1.time : $0.time < $1.time }
        if let limit, samples.count > limit {
            samples = Array(samples.prefix(limit))
        }
        let originalChildren = original.children
        let changedChildren = changed.children
        var children: [PathComponent: any SampleTree] = [:]
        for name in Set(originalChildren.keys).union(changedChildren.keys) {
            children[name] = merge(
                originalChildren[name] ?? ImmutableSampleTree(),
                changedChildren[name] ?? ImmutableSampleTree(),
                at: path + [name],
                deletions: deletions,
                descending: descending,
                limit: limit)
        }
        return ImmutableSampleTree(samples: samples, children: children)
    }
}
