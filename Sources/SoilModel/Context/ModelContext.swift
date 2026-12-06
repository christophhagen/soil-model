import Foundation
import Observation
import Soil

/**
 The context that connects models to a SOIL storage.

 A context manages the instances of models stored in a ``SynchronousStorage``.
 It ensures that only a single object exists for each instance, so that changes are visible to all observers.

 ```swift
 let storage = InMemorySynchronousStorage()
 let context = ModelContext(storage: storage, root: ["app"], models: [Person.self])

 let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
 let people = context.all(Person.self)
 ```

 All model data is placed below the `root` path of the context, which allows integrating the models into a larger SOIL tree.
 The storage can be shared with other SOIL components (e.g. `HostedObservableStorage`) to synchronize the data.
 Use ``receiver`` to feed external updates into the storage, so that models are notified about the changes.

 Changes can be collected in an editing context (see ``editingContext(isolated:)``), and written together using ``save()``.
 */
@MainActor
public final class ModelContext: nonisolated Observation.Observable {

    /// The storage containing the model data
    public let storage: any SynchronousStorage

    /// The storage for properties with ``PropertyPersistence/ephemeral`` persistence, which are only kept in memory
    let ephemeralStorage: any SynchronousStorage

    /// The path below which all model data is stored
    public let root: Path

    /// The point in time of the data, or `nil` for the current data.
    /// Contexts with a fixed time are read-only (see ``snapshot(at:)``).
    public let time: Timestamp?

    /// The registered model types, indexed by their model id
    private var registeredTypes: [PathComponent: Model.Type] = [:]

    /// The storages with the uncommitted changes and the parent context, if this is an editing context
    let editing: Editing?

    /// The registrar to track changes to the set of instances
    private let observationRegistrar = ObservationRegistrar()

    /// Values waiting to be written due to a debounced write strategy, indexed by the path relative to the root
    private var pendingWrites: [Path: PendingWrite] = [:]

    /// Weak references to all instance objects, to provide a single object for each instance
    private var instances: [InstanceKey: WeakModel] = [:]

    /// The number of instances created since the last removal of released objects
    private var insertionsSinceCleanup = 0

    /// The editing contexts based on this context, which are notified about changes, since they read from the same storage
    private var editingContexts: [WeakContext] = []

    /**
     Create a context.
     - Parameter storage: The storage containing the model data
     - Parameter root: The path below which all model data is stored
     - Parameter models: The model types to register (see ``register(_:)``)
     */
    public init(storage: any SynchronousStorage, root: Path = [], models: [Model.Type] = []) {
        self.storage = storage
        self.ephemeralStorage = InMemorySynchronousStorage()
        self.root = root
        self.time = nil
        self.editing = nil
        models.forEach(register)
    }

    private init(snapshotOf context: ModelContext, at time: Timestamp) {
        self.storage = context.storage
        self.ephemeralStorage = context.ephemeralStorage
        self.root = context.root
        self.time = time
        self.editing = nil
        self.registeredTypes = context.registeredTypes
    }

    /// Create an editing context, which collects all changes until they are saved to the parent context
    init(editing parent: ModelContext, isolated: Bool) {
        // Editing a snapshot starts from the state of the snapshot
        let baseTime = parent.time ?? (isolated ? .current() : nil)
        let editing = Editing(
            storage: EditingStorage(base: parent.storage, baseTime: baseTime),
            ephemeralStorage: EditingStorage(base: parent.ephemeralStorage, baseTime: baseTime),
            parent: parent)
        self.storage = editing.storage
        self.ephemeralStorage = editing.ephemeralStorage
        self.root = parent.root
        self.time = nil
        self.editing = editing
        self.registeredTypes = parent.registeredTypes
    }

    /// `true`, if the context is a read-only snapshot
    public var isReadOnly: Bool {
        time != nil
    }

    // MARK: Registration

    /**
     Register a model type.

     Registration is required to resolve references to subclasses of the declared reference type,
     and to forward external changes to observers of all instances.
     In debug builds, the model is also checked for duplicate property keys.
     - Parameter type: The model type to register
     */
    public func register(_ type: Model.Type) {
        let modelId = type.modelId
        if let existing = registeredTypes[modelId], existing != type {
            assertionFailure("Model id '\(modelId)' is used by \(existing) and \(type)")
        }
        registeredTypes[modelId] = type
#if DEBUG
        let keys = propertyKeys(of: type)
        assert(!keys.contains(""), "Empty property key in \(type)")
        assert(Set(keys).count == keys.count, "Duplicate property keys in \(type): \(keys.sorted())")
#endif
    }

    /// Collect the keys of all properties of a model (including superclasses) by reflecting a temporary instance
    func propertyKeys(of type: Model.Type) -> [PathComponent] {
        type.init(context: self, id: "").propertyKeys
    }

    // MARK: Instances

    /**
     Create a new instance.

     If an instance with the id already exists, it is marked as active and returned.
     - Parameter type: The model type of the instance
     - Parameter id: The unique id of the instance (defaults to a new UUID)
     - Parameter configure: A closure to set initial property values
     - Returns: The created instance
     */
    @discardableResult
    public func create<M: Model>(_ type: M.Type = M.self, id: PathComponent = UUID().uuidString, configure: (M) -> Void = { _ in }) -> M {
        let instance: M = object(M.self, id: id)
        setStatus(.active, of: instance)
        configure(instance)
        return instance
    }

    /**
     Get an instance by its id.
     - Note: This function also returns deleted instances. Use ``active(_:id:)`` to only get non-deleted instances.
     - Parameter type: The model type of the instance
     - Parameter id: The id of the instance
     - Returns: The instance, if it exists in the storage
     */
    public func get<M: Model>(_ type: M.Type = M.self, id: PathComponent) -> M? {
        let instance: M = object(M.self, id: id)
        return instance.status == .missing ? nil : instance
    }

    /**
     Get an instance by its id, if it is not deleted.
     - Parameter type: The model type of the instance
     - Parameter id: The id of the instance
     - Returns: The instance, if it exists in the storage and is active
     */
    public func active<M: Model>(_ type: M.Type = M.self, id: PathComponent) -> M? {
        let instance: M = object(M.self, id: id)
        return instance.status == .active ? instance : nil
    }

    /**
     Get all active instances of a model.

     When used within an observation scope (e.g. a SwiftUI view), the observer is notified when instances are created or deleted.
     - Parameter type: The model type
     - Parameter isIncluded: A filter to select instances
     - Returns: All active instances which match the filter
     */
    public func all<M: Model>(_ type: M.Type = M.self, where isIncluded: (M) -> Bool = { _ in true }) -> [M] {
        let modelId = M.modelId
        observationRegistrar.access(self, keyPath: \.[instancesOf: modelId])
        return storage.childValues(of: root + [modelId], beforeOrAt: time)
            .compactMap { id, value -> M? in
                guard InstanceStatus(value) == .active else {
                    return nil
                }
                let instance: M = object(M.self, id: id)
                return isIncluded(instance) ? instance : nil
            }
    }

    /**
     Create a read-only context which shows the data at a specific point in time.

     Models from the snapshot behave like normal models, but all modifications are ignored.
     - Parameter time: The point in time to show
     - Returns: A read-only context
     */
    public func snapshot(at time: Timestamp) -> ModelContext {
        // Write pending values, so that they are included in the snapshot
        flushPendingWrites()
        return ModelContext(snapshotOf: self, at: time)
    }

    // MARK: Internal access

    /**
     Get an instance for a path relative to the root.

     The path must consist of the model id and the instance id.
     If the model id differs from the requested type, the registered type is used, if it is a subclass.
     */
    func instance<M: Model>(at path: Path, as type: M.Type) -> M? {
        guard path.count == 2 else {
            return nil
        }
        let (modelId, id) = (path[0], path[1])
        if modelId == M.modelId {
            return object(M.self, id: id)
        }
        guard let registered = registeredTypes[modelId] else {
            return nil
        }
        return object(registered, id: id) as? M
    }

    /// The storage for the values of properties with a persistence
    func storage(for persistence: PropertyPersistence) -> any SynchronousStorage {
        persistence == .ephemeral ? ephemeralStorage : storage
    }

    /// Read the value at a path relative to the root, including values waiting to be written
    func value(at path: Path, persistence: PropertyPersistence = .history) -> Value? {
        if time == nil, let pending = pendingWrites[path] {
            return pending.sample.value
        }
        return storage(for: persistence).value(for: root + path, beforeOrAt: time)
    }

    /// Write a value at a path relative to the root, according to the options of a property
    func set(_ value: Value, at path: Path, options: PropertyOptions = .default) {
        guard !isReadOnly else {
            assertionFailure("Attempt to modify a read-only snapshot at \(path)")
            return
        }
        let sample = Sample(value: value, timestamp: .current())
        guard case .debounced(let delay) = options.writeStrategy else {
            // A direct write replaces any value waiting to be written
            pendingWrites.removeValue(forKey: path)?.task.cancel()
            write(sample, at: path, persistence: options.persistence)
            return
        }
        scheduleWrite(of: sample, at: path, persistence: options.persistence, after: delay)
    }

    /// Write a sample to the storage, removing older samples if needed
    private func write(_ sample: Sample, at path: Path, persistence: PropertyPersistence) {
        let storage = storage(for: persistence)
        let fullPath = root + path
        if persistence == .mostRecent {
            storage.delete(path: fullPath, from: nil, to: sample.time, depth: 0)
        }
        storage.accept(sample, for: fullPath)
        notifyEditingContexts { $0.storageDidChange(at: fullPath) }
    }

    /// Write an empty value to all properties of an instance, so that the default values are used
    func clearProperties(of instance: Model) {
        for property in instance.properties {
            let options = PropertyOptions(persistence: property.options.persistence, writeStrategy: .always)
            set(.null, at: instance.instancePath + [property.key], options: options)
        }
        instance.notifyAllChanges()
    }

    /// Set the status of an instance, and notify observers
    func setStatus(_ status: InstanceStatus, of instance: Model) {
        set(status.value, at: instance.instancePath)
        instance.notifyStatusChange()
        notifyInstancesChanged(of: type(of: instance).modelId)
    }

    /// Remove all data of an instance, and notify observers
    func purge(_ instance: Model) {
        guard !isReadOnly else {
            assertionFailure("Attempt to purge \(instance.instancePath) from a read-only snapshot")
            return
        }
        discardPendingWrites(below: instance.instancePath)
        storage.delete(path: instance.path, from: nil, to: nil, depth: nil)
        ephemeralStorage.delete(path: instance.path, from: nil, to: nil, depth: nil)
        notifyEditingContexts { $0.storageDidChange(at: instance.path) }
        instance.notifyAllChanges()
        notifyInstancesChanged(of: type(of: instance).modelId)
    }

    // MARK: Debounced writes

    /// A value waiting to be written
    private struct PendingWrite {

        /// The sample to write, with the time of the assignment
        let sample: Sample

        /// The persistence of the property
        let persistence: PropertyPersistence

        /// The task which writes the value after the delay
        let task: Task<Void, Never>
    }

    /// `true`, if values are waiting to be written due to a debounced write strategy
    var hasPendingWrites: Bool {
        !pendingWrites.isEmpty
    }

    /// Check if a value is waiting to be written for a path relative to the root
    func hasPendingWrite(at path: Path) -> Bool {
        pendingWrites[path] != nil
    }

    /// Schedule a write, replacing a previously scheduled write for the same path
    private func scheduleWrite(of sample: Sample, at path: Path, persistence: PropertyPersistence, after delay: Duration) {
        pendingWrites[path]?.task.cancel()
        // The task keeps the context alive until the value is written
        let task = Task {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            // A new value may have been assigned while waiting for the main actor
            guard !Task.isCancelled else {
                return
            }
            self.writePendingValue(at: path)
        }
        pendingWrites[path] = PendingWrite(sample: sample, persistence: persistence, task: task)
    }

    /// Write the value waiting for a path, if it differs from the stored value
    private func writePendingValue(at path: Path) {
        guard let pending = pendingWrites.removeValue(forKey: path) else {
            return
        }
        pending.task.cancel()
        guard storage(for: pending.persistence).value(for: root + path) != pending.sample.value else {
            return
        }
        write(pending.sample, at: path, persistence: pending.persistence)
    }

    /// Immediately write all values waiting to be written
    func flushPendingWrites() {
        for path in pendingWrites.keys {
            writePendingValue(at: path)
        }
    }

    /// Discard all values waiting to be written for paths with a prefix
    func discardPendingWrites(below prefix: Path = []) {
        for (path, pending) in pendingWrites where path.hasPrefix(prefix) {
            pending.task.cancel()
            pendingWrites[path] = nil
        }
    }

    // MARK: Observation

    /// A value to observe changes to the instances of a model
    subscript(instancesOf modelId: PathComponent) -> Void {
        ()
    }

    private func notifyInstancesChanged(of modelId: PathComponent) {
        observationRegistrar.withMutation(of: self, keyPath: \.[instancesOf: modelId]) { }
    }

    /// Notify observers of all instances and queries, e.g. after discarding changes
    func notifyAllInstancesChanged() {
        let objects = instances.values.compactMap(\.value)
        for object in objects {
            object.notifyAllChanges()
        }
        let modelIds = Set(registeredTypes.keys).union(objects.map { type(of: $0).modelId })
        for modelId in modelIds {
            notifyInstancesChanged(of: modelId)
        }
    }

    /**
     Notify observers about data changed or deleted below a path in the storage.
     - Parameter path: The full path of the changed node in the storage
     */
    func storageDidChange(at path: Path) {
        notifyEditingContexts { $0.storageDidChange(at: path) }
        guard path.hasPrefix(root) else {
            if root.hasPrefix(path) {
                notifyAllInstancesChanged()
            }
            return
        }
        let path = path.removing(prefix: root)
        guard path.count >= 2 else {
            notifyAllInstancesChanged()
            return
        }
        let modelId = path[0]
        guard let instance = cachedObject(model: modelId, id: path[1]) else {
            notifyInstancesChanged(of: modelId)
            return
        }
        if path.count == 2 {
            instance.notifyAllChanges()
            notifyInstancesChanged(of: modelId)
        } else {
            instance.notifyChange(of: path[2])
        }
    }

    /**
     Notify observers about changes to the data in the storage.

     This function is called by ``receiver`` for external updates.
     Call it manually if data is written to the storage without using the context or its receiver.
     Otherwise models continue to return their cached values (see ``Property``).
     - Parameter tree: The tree with the changed data
     - Parameter path: The full path of the tree in the storage
     */
    public func storageDidChange(_ tree: any SampleTree, at path: Path) {
        notifyEditingContexts { $0.storageDidChange(tree, at: path) }
        if path.hasPrefix(root) {
            notify(about: tree, at: path.removing(prefix: root))
            return
        }
        guard root.hasPrefix(path) else {
            // Unrelated data
            return
        }
        // Select the part of the tree below the root
        var current: (any SampleTree)? = tree
        for component in root.removing(prefix: path) {
            current = current?.children[component]
        }
        if let current {
            notify(about: current, at: [])
        }
    }

    /// Notify observers about changes, with the path relative to the root
    private func notify(about tree: any SampleTree, at path: Path) {
        switch path.count {
        case 0:
            for (modelId, child) in tree.children {
                notify(about: child, at: [modelId])
            }
        case 1:
            for (id, child) in tree.children {
                notify(about: child, at: path + [id])
            }
        case 2:
            let modelId = path[0]
            guard let instance = cachedObject(model: modelId, id: path[1]) else {
                // Notify queries, since a new instance may have been created
                if !tree.samples.isEmpty {
                    notifyInstancesChanged(of: modelId)
                }
                return
            }
            if !tree.samples.isEmpty {
                instance.notifyStatusChange()
                notifyInstancesChanged(of: modelId)
            }
            for key in tree.children.keys {
                instance.notifyChange(of: key)
            }
        default:
            // Changes to properties (or nested values of properties)
            cachedObject(model: path[0], id: path[1])?.notifyChange(of: path[2])
        }
    }

    // MARK: Editing contexts

    private struct WeakContext {
        weak var value: ModelContext?
    }

    /// Register an editing context, so that it is notified about changes to the storage
    func addEditingContext(_ context: ModelContext) {
        editingContexts = editingContexts.filter { $0.value != nil } + [WeakContext(value: context)]
    }

    /// Forward a notification to all editing contexts based on this context
    private func notifyEditingContexts(_ notify: (ModelContext) -> Void) {
        for context in editingContexts {
            if let context = context.value {
                notify(context)
            }
        }
    }

    // MARK: Object cache

    private struct InstanceKey: Hashable {
        let model: PathComponent
        let id: PathComponent
    }

    private struct WeakModel {
        weak var value: Model?
    }

    private func cachedObject(model: PathComponent, id: PathComponent) -> Model? {
        instances[InstanceKey(model: model, id: id)]?.value
    }

    /// Get the single object for an instance, or create it
    func object<M: Model>(_ type: M.Type, id: PathComponent) -> M {
        let key = InstanceKey(model: type.modelId, id: id)
        if let existing = instances[key]?.value as? M {
            return existing
        }
        let object = type.init(context: self, id: id)
        instances[key] = WeakModel(value: object)
        removeReleasedObjectsIfNeeded()
        return object
    }

    private func removeReleasedObjectsIfNeeded() {
        insertionsSinceCleanup += 1
        guard insertionsSinceCleanup >= 1000 else {
            return
        }
        insertionsSinceCleanup = 0
        instances = instances.filter { $0.value.value != nil }
    }
}
