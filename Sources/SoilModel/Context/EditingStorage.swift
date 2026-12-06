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
    private enum Deletion {

        /// All samples in an interval, up to a depth below the path
        case interval(path: Path, start: Timestamp?, end: Timestamp?, depth: Int?)

        /// A single sample at a path, identified by its timestamp (`nil` for a sample without timestamp)
        case sample(path: Path, timestamp: Timestamp?)

        /// The path targeted by the deletion
        var path: Path {
            switch self {
            case .interval(let path, _, _, _), .sample(let path, _):
                return path
            }
        }

        /// Check if the deletion covers a sample at a path
        func covers(_ sample: Sample, at samplePath: Path) -> Bool {
            switch self {
            case .sample(let path, let timestamp):
                return samplePath == path && sample.timestamp == timestamp
            case .interval(let path, let start, let end, let depth):
                guard samplePath.hasPrefix(path) else {
                    return false
                }
                if let depth, samplePath.count - path.count > depth {
                    return false
                }
                let time = sample.sortTime
                if let start, let end, start > end {
                    // Reversed interval, handled like the storages of SOIL
                    return time >= end && time < start
                }
                // `start` is exclusive and `end` inclusive
                return (start.map { time > $0 } ?? true) && (end.map { time <= $0 } ?? true)
            }
        }

        /**
         Apply the deletion to a storage.
         - Parameter storage: The storage to delete the samples from
         - Parameter isChanges: `true`, if the storage contains the changes, which only contain samples with timestamps
         */
        func apply(to storage: any SynchronousStorage, isChanges: Bool) {
            switch self {
            case .interval(let path, let start, let end, let depth):
                storage.delete(path: path, from: start, to: end, depth: depth)
            case .sample(let path, let timestamp?):
                // Select exactly the timestamp (`start` is exclusive, `end` inclusive)
                let before = Timestamp(timeIntervalSinceReferenceDate: timestamp.timeIntervalSinceReferenceDate.nextDown)
                storage.delete(path: path, from: before, to: timestamp, depth: 0)
            case .sample(let path, nil):
                // A sample without timestamp is the newest sample of a node.
                // The changes only contain samples with timestamps, so the sample must be in the base storage
                guard !isChanges else {
                    return
                }
                storage.delete(path: path, from: nil, to: nil, depth: 0, limitPerNode: 1)
            }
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
    private var changedTree: SampleTree {
        changes.tree(for: [], from: nil, to: nil, depth: nil, limitPerNode: nil)
    }

    /**
     Apply all changes to the base storage.
     - Returns: The written tree (relative to the storage root), and the paths of all deletions
     */
    @discardableResult
    func commit() -> (tree: SampleTree, deletedPaths: [Path]) {
        let deletions = lock.withLock { self.deletions }
        // Deletions were already applied to the changes, so they must be applied to the base first
        for deletion in deletions {
            deletion.apply(to: base, isChanges: false)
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

    func tree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> SampleTree {
        // Negative limits are treated as zero
        let limit = limitPerNode.map { max(0, $0) }
        let changed = changes.tree(for: path, from: start, to: end, depth: depth, limitPerNode: limit)
        // Descending (newest first) without `start`, or for reversed intervals
        let descending = start.map { start in end.map { start > $0 } ?? false } ?? true
        let deletions = lock.withLock { self.deletions }
        let original = baseTree(for: path, from: start, to: end, depth: depth, limitPerNode: limit, hasDeletions: !deletions.isEmpty)
        return merge(original, changed, at: path, deletions: deletions, descending: descending, limit: limit)
    }

    @discardableResult
    func accept(_ tree: SampleTree, for path: Path) -> any Request {
        changes.accept(tree, for: path)
    }

    @discardableResult
    func delete(path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?) -> any Request {
        let newDeletions: [Deletion]
        if let limitPerNode {
            // The limit selects samples of the combined data, which may change before committing,
            // so the selected samples are resolved now, and deleted individually
            let selected = tree(for: path, from: start, to: end, depth: depth, limitPerNode: limitPerNode)
            newDeletions = sampleDeletions(in: selected, at: path)
        } else {
            newDeletions = [.interval(path: path, start: start, end: end, depth: depth)]
        }
        lock.withLock {
            deletions.append(contentsOf: newDeletions)
        }
        for deletion in newDeletions {
            deletion.apply(to: changes, isChanges: true)
        }
        return CompletedRequest()
    }

    /// Create the deletions of all individual samples in a tree
    private func sampleDeletions(in tree: SampleTree, at path: Path) -> [Deletion] {
        var result: [Deletion] = tree.samples.map { .sample(path: path, timestamp: $0.timestamp) }
        for (name, child) in tree.children {
            result += sampleDeletions(in: child, at: path + [name])
        }
        return result
    }

    // MARK: Merging

    /// Read the tree from the base storage, limited to the base time
    private func baseTree(for path: Path, from start: Timestamp?, to end: Timestamp?, depth: Int?, limitPerNode: Int?, hasDeletions: Bool) -> SampleTree {
        // Deleted samples are removed after reading, so the limit can only be applied after merging
        let limit = hasDeletions ? nil : limitPerNode
        guard let baseTime else {
            return base.tree(for: path, from: start, to: end, depth: depth, limitPerNode: limit)
        }
        if start == nil {
            // Descending up to `end`, the common case for current values: Limit the end, and keep the limit
            return base.tree(for: path, from: nil, to: min(end ?? baseTime, baseTime), depth: depth, limitPerNode: limit)
        }
        // Other intervals: Request all samples, which are filtered and limited after merging
        return base.tree(for: path, from: start, to: end, depth: depth, limitPerNode: nil)
    }

    /// Merge a tree of the base storage with a tree of changes, hiding deleted samples and samples after the base time
    private func merge(_ original: SampleTree, _ changed: SampleTree, at path: Path, deletions: [Deletion], descending: Bool, limit: Int?) -> SampleTree {
        // A node holds at most one sample per timestamp, so changes replace samples of the base with the same timestamp
        let changedTimestamps = Set(changed.samples.map(\.timestamp))
        var samples = original.samples.filter { sample in
            if let baseTime, sample.sortTime > baseTime {
                return false
            }
            if changedTimestamps.contains(sample.timestamp) {
                return false
            }
            return !deletions.contains { $0.covers(sample, at: path) }
        }
        samples += changed.samples
        samples.sort { descending ? $0 > $1 : $0 < $1 }
        if let limit, samples.count > limit {
            samples = Array(samples.prefix(limit))
        }
        let originalChildren = original.children
        let changedChildren = changed.children
        var children: [PathComponent: SampleTree] = [:]
        for name in Set(originalChildren.keys).union(changedChildren.keys) {
            children[name] = merge(
                originalChildren[name] ?? SampleTree(),
                changedChildren[name] ?? SampleTree(),
                at: path + [name],
                deletions: deletions,
                descending: descending,
                limit: limit)
        }
        return SampleTree(samples: samples, children: children)
    }
}

private extension Sample {

    /// The time used to select and sort the sample, where a missing timestamp is treated as "end of time"
    var sortTime: Timestamp {
        timestamp ?? .distantFuture
    }
}
