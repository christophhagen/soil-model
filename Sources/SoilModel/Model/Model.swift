import Foundation
import Observation
import Soil

/**
 The base class for all models stored in a SOIL storage.

 Subclass `Model` and annotate the persisted properties with ``Property``, ``Reference`` or ``ReferenceList``:

 ```swift
 final class Person: Model {

     @Property
     var name: String

     @Property
     var age: Int = 18

     @Reference
     var partner: Person?

     @ReferenceList
     var friends: [Person]
 }
 ```

 Each instance is stored in the SOIL tree of its ``ModelContext``:

 ```
 root + [modelId]                            all instances of the model
 root + [modelId, instanceId]                instance status (`.integer(1)`: active, `.null`: deleted)
 root + [modelId, instanceId, propertyKey]   property values
 ```

 Models are observable (using the `Observation` framework), and can be used directly in SwiftUI views.
 Instances should only be created through the context (e.g. ``ModelContext/create(_:id:configure:)``),
 which ensures that only a single object exists for each instance.
 */
@MainActor
open class Model: nonisolated Observation.Observable, nonisolated Identifiable, nonisolated Hashable {

    /**
     The unique id of the model type, used as the path component for all instances.

     Defaults to the name of the class. Override it to keep the stored data accessible when the class is renamed.

     ```swift
     final class Person: Model {
         override class var modelId: PathComponent { "person" }
     }
     ```
     */
    open nonisolated class var modelId: PathComponent {
        defaultModelIds.id(for: self)
    }

    /// The unique id of the instance among all instances of the model
    public nonisolated let id: PathComponent

    /// The context that manages the instance.
    /// The context only keeps weak references to its instances, so the strong reference creates no cycle.
    public let context: ModelContext

    /// The registrar to track access and changes to the properties
    let observationRegistrar = ObservationRegistrar()

    /// Functions to notify observers about external changes, indexed by property key.
    /// Filled when properties are accessed, since the key paths are only known at that point.
    private var propertyNotifications: [PathComponent: (Model) -> Void] = [:]

    /// The converted values of properties, indexed by property key.
    /// Entries are removed whenever observers of the property are notified about a change.
    var cachedValues: [PathComponent: AnyObject] = [:]

    /**
     Create a model instance.
     - Warning: Don't call this initializer directly. Use the functions of ``ModelContext`` to create or get instances.
     - Parameter context: The context which manages the instance
     - Parameter id: The unique id of the instance
     */
    public required init(context: ModelContext, id: PathComponent) {
        self.context = context
        self.id = id
        self.instancePath = [Self.modelId, id]
    }

    // MARK: Paths

    /// The path of the instance, relative to the root of the context
    public nonisolated let instancePath: Path

    /// The full path of the instance in the storage
    public var path: Path {
        context.root + instancePath
    }

    // MARK: Status

    /// The current status of the instance
    public var status: InstanceStatus {
        observationRegistrar.access(self, keyPath: \.status)
        return InstanceStatus(context.value(at: instancePath))
    }

    /**
     Mark the instance as deleted.

     The data of the instance is kept, so that the instance can be restored using ``restore()``.
     Deleted instances are not returned by ``ModelContext/all(_:where:)``.
     To also remove all data of the instance, use ``purge()``.
     */
    public func delete() {
        guard status == .active else { return }
        context.setStatus(.deleted, of: self)
    }

    /**
     Restore a deleted instance.
     */
    public func restore() {
        guard status == .deleted else { return }
        context.setStatus(.active, of: self)
    }

    /**
     Mark the instance as deleted, and reset all properties to their default values.

     The previous values remain in the history of the properties.
     Use this function if the instance id may be reused, and the previous values should not reappear.
     */
    public func deleteAndClearProperties() {
        context.clearProperties(of: self)
        delete()
    }

    /**
     Remove the instance and all of its data (including the history) from the storage.
     */
    public func purge() {
        context.purge(self)
    }

    // MARK: Properties

    /// The keys of all persisted properties of the model, including those of superclasses
    public var propertyKeys: [PathComponent] {
        properties.map(\.key)
    }

    /// The keys and options of all persisted properties, collected by reflecting the property wrappers
    var properties: [(key: PathComponent, options: PropertyOptions)] {
        var result: [(key: PathComponent, options: PropertyOptions)] = []
        var mirror: Mirror? = Mirror(reflecting: self)
        while let current = mirror {
            for child in current.children {
                guard let wrapper = child.value as? PropertyKeyed,
                      let key = wrapper.key(forLabel: child.label) else {
                    continue
                }
                result.append((key, wrapper.options))
            }
            mirror = current.superclassMirror
        }
        return result
    }

    // MARK: History and contexts

    /**
     Get all changes to the instance, including changes of the status.

     ```swift
     for change in alice.history() {
         print(change.key ?? "status", change.sample)
     }
     ```

     - Parameter start: The start of the interval (exclusive, `nil` meaning from beginning of time)
     - Parameter end: The end of the interval (inclusive, `nil` meaning up to the time of the context)
     - Returns: The changes in the interval, oldest first
     */
    public func history(after start: Timestamp? = nil, upTo end: Timestamp? = nil) -> [ModelChange] {
        // Use a start before all samples to force ascending order
        let start = start ?? .distantPast
        let end = end ?? context.time ?? .distantFuture
        var changes: [ModelChange] = []
        for storage in [context.storage, context.ephemeralStorage] {
            let tree = storage.tree(for: path, from: start, to: end, depth: 1, limitPerNode: nil)
            changes += tree.samples.map { ModelChange(key: nil, sample: $0) }
            for (key, child) in tree.children {
                changes += child.samples.map { ModelChange(key: key, sample: $0) }
            }
        }
        return changes.sorted { $0.sample.time < $1.sample.time }
    }

    /**
     Get the instance as it was at a specific point in time.

     The returned object belongs to a read-only snapshot (see ``ModelContext/snapshot(at:)``).
     - Parameter time: The point in time
     - Returns: The instance, or `nil`, if the instance didn't exist at the time
     */
    public func snapshot(at time: Timestamp) -> Self? {
        context.snapshot(at: time).get(Self.self, id: id)
    }

    /**
     Get the object for this instance in another context, e.g. to edit it in an editing context.

     ```swift
     let editor = context.editingContext()
     let editedAlice = alice.instance(in: editor)
     editedAlice.name = "Alicia"
     editor.save()
     ```

     - Parameter context: The context in which the instance is needed
     - Returns: The object for the instance in the context
     */
    public func instance(in context: ModelContext) -> Self {
        context.object(Self.self, id: id)
    }

    // MARK: Observation

    /**
     Register a key path for a property, so that external changes can be forwarded to observers.
     */
    func registerObservation<M: Model, T>(of key: PathComponent, keyPath: KeyPath<M, T>) {
        guard propertyNotifications[key] == nil else {
            return
        }
        propertyNotifications[key] = { model in
            let model = model as! M
            model.observationRegistrar.withMutation(of: model, keyPath: keyPath) { }
        }
    }

    /**
     Notify observers that a property has changed.
     */
    func notifyChange(of key: PathComponent) {
        cachedValues[key] = nil
        propertyNotifications[key]?(self)
    }

    /**
     Notify observers that the status has changed.
     */
    func notifyStatusChange() {
        observationRegistrar.withMutation(of: self, keyPath: \.status) { }
    }

    /**
     Notify observers that all properties have changed.
     */
    func notifyAllChanges() {
        cachedValues.removeAll()
        notifyStatusChange()
        for notify in propertyNotifications.values {
            notify(self)
        }
    }

    // MARK: Hashable

    public nonisolated static func == (lhs: Model, rhs: Model) -> Bool {
        lhs.instancePath == rhs.instancePath
    }

    public nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(instancePath)
    }
}

/// The default model ids, since determining the name of a class is expensive
private nonisolated let defaultModelIds = DefaultModelIds()

/**
 A cache for the default model ids, which are derived from the class names.
 */
private final class DefaultModelIds: @unchecked Sendable {

    private let lock = NSLock()

    /// The model ids, indexed by model type
    private var ids: [ObjectIdentifier: PathComponent] = [:]

    /// Get the default model id of a type
    func id(for type: Model.Type) -> PathComponent {
        lock.withLock {
            if let id = ids[ObjectIdentifier(type)] {
                return id
            }
            let id = String(describing: type)
            ids[ObjectIdentifier(type)] = id
            return id
        }
    }
}

/**
 A change to a model instance (see ``Model/history(after:upTo:)``).
 */
public struct ModelChange: Sendable {

    /// The key of the changed property, or `nil` for a change of the instance status
    public let key: PathComponent?

    /// The new value with the time of the change
    public let sample: Sample
}
