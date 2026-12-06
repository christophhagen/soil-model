import Soil

/**
 A list of references to other model instances.

 ```swift
 final class Person: Model {

     @ReferenceList
     var friends: [Person]
 }
 ```

 The list is stored as a SOIL `.list` of reference values (see ``Reference``), each with the path of a referenced instance (relative to the context root).
 It can be used with all collections conforming to ``SequenceInitializable``, like `Array`, `ContiguousArray` and `Set`.
 Like ``Reference``, the list can contain instances of registered subclasses.

 - Note: Paths that can't be resolved to an instance of the element type are skipped.
 */
@propertyWrapper
public struct ReferenceList<S: SequenceInitializable> where S.Element: Model {

    /// The key of the property, or `nil` to use the property name
    let explicitKey: PathComponent?

    /// The options specifying how values are stored
    let options: PropertyOptions

    /**
     The wrapped value is accessed through the enclosing model.
     - Warning: Direct access is not possible, since the wrapper requires the context of the enclosing model.
     */
    @available(*, unavailable, message: "@ReferenceList can only be used within subclasses of `Model`")
    public var wrappedValue: S {
        get { fatalError() }
        set { fatalError() }
    }

    /**
     Create a reference list.
     - Parameter key: The unique key of the property within the model. Uses the property name, if `nil`.
     - Parameter persistence: How the values of the property are kept
     - Parameter writeStrategy: When new values are written
     */
    public init(_ key: PathComponent? = nil, persistence: PropertyPersistence = .history, writeStrategy: WriteStrategy = .always) {
        self.explicitKey = key
        self.options = PropertyOptions(persistence: persistence, writeStrategy: writeStrategy)
    }

    /**
     Read and write the list through the context of the enclosing model.
     */
    @MainActor
    public static subscript<M: Model>(
        _enclosingInstance instance: M,
        wrapped wrappedKeyPath: ReferenceWritableKeyPath<M, S>,
        storage storageKeyPath: ReferenceWritableKeyPath<M, Self>
    ) -> S {
        get {
            let wrapper = instance[keyPath: storageKeyPath]
            let key = wrapper.key(for: storageKeyPath)
            // The stored value is cached instead of the instances, to avoid strong references between models
            guard case .list(let values) = instance.read(key, options: wrapper.options, keyPath: wrappedKeyPath, convert: { $0 }) else {
                return S([])
            }
            return S(values.compactMap { instance.context.instance(referencedBy: $0, as: S.Element.self) })
        }
        set {
            let wrapper = instance[keyPath: storageKeyPath]
            let key = wrapper.key(for: storageKeyPath)
            let value: Value = .list(newValue.map(\.referenceValue))
            instance.write(value, key: key, options: wrapper.options, keyPath: wrappedKeyPath)
        }
    }
}

extension ReferenceList: PropertyKeyed { }
