# Defining Models

Declare models, their properties and their relationships.

## Overview

Models subclass ``Model``, and annotate persisted properties with property wrappers:

- ``Property`` for all types conforming to `ValueConvertible`
- ``Reference`` for links to other models (stored as the instance path, a `.path` value)
- ``ReferenceList`` for lists of links (stored as a `.list` of instance paths)

```swift
final class Person: Model {

    @Property
    var name: String

    @Reference
    var partner: Person?

    @ReferenceList
    var friends: [Person]
}
```

### Storage layout

All data of a ``ModelContext`` is stored below its ``ModelContext/root`` path:

| Path | Content |
| --- | --- |
| `root + [modelId]` | The node containing all instances of a model |
| `root + [modelId, instanceId]` | The instance status: `.integer(1)` (active) or `.null` (deleted) |
| `root + [modelId, instanceId, propertyKey]` | The property values |

For a context with the root `["app"]`, the name of a person with the id `alice` is stored at `["app", "Person", "alice", "name"]`.
The model id defaults to the class name, and can be overridden to keep data accessible when renaming the class:

```swift
final class Person: Model {
    override class var modelId: String { "person" }
}
```

### Property keys

By default, the name of the Swift property is used as the key.
Provide an explicit key to choose a different name, or to keep the stored path when renaming a property:

```swift
@Property("nick")
var nickname: String? // Stored at `root + ["Person", id, "nick"]`
```

> Important: Renaming a property without an explicit key changes its path, so previously stored values are no longer found.

Keys are inferred from the key path of the wrapper storage (e.g. `\Person._name` becomes `name`),
which relies on the reflection metadata that Swift includes by default.
If reflection metadata is stripped (`-disable-reflection-metadata`), the name can't be determined,
and the program stops with an error asking for an explicit key.

Keys must be unique within a model. In debug builds, ``ModelContext/register(_:)`` checks for duplicate keys.

### Values

Values are converted using the `ValueConvertible` protocol of SOIL, which maps them to native SOIL values,
so other SOIL components can read them:

| Swift type | SOIL value |
| --- | --- |
| `Int` (and all fixed-width integers) | `.integer` (values larger than `Int.max` can't be stored) |
| `Bool` | `.integer` (`0` or `1`) |
| `Double`, `Float` | `.double` |
| `String` | `.string` |
| `Data` | `.data` |
| `Date` | `.double` (seconds since 1970) |
| `UUID`, `URL` | `.string` |
| `Optional` | `.null` for `nil` |
| `Array`, `Set` | `.list` |
| `[String: T]` | `.map` |

Enums with raw values and `Codable` types only need to declare conformance:

```swift
enum Priority: Int, ValueConvertible {
    case low, high
}

struct Address: Codable, ValueConvertible {
    var street: String
    var city: String
}
```

`Codable` types are stored as `.map` / `.list` values using the `ValueEncoder` and `ValueDecoder` of SOIL.

### Default values

Each property has a default value, which is used if no (valid) value is stored.
It can be omitted for optionals (`nil`) and types conforming to ``Defaultable`` (e.g. `0`, `""`, `[]`).

### Persistence and write strategy

Each wrapper accepts a ``PropertyPersistence`` and a ``WriteStrategy``, to control how values are stored:

```swift
@Property(writeStrategy: .debounced(.seconds(1)))
var notes: String // Written once typing has paused for one second

@Property(persistence: .mostRecent, writeStrategy: .onChange)
var lastSeen: Date? // No history, and unchanged values are skipped
```

| Persistence | Behaviour |
| --- | --- |
| `.history` (default) | All values are kept, so the full history is available |
| `.mostRecent` | Older values are deleted with each write (deletions are not forwarded to other SOIL components) |
| `.ephemeral` | Values are only kept in memory by the context, and are neither persisted nor synchronized |

| Write strategy | Behaviour |
| --- | --- |
| `.always` (default) | Each assignment writes a new sample |
| `.onChange` | Assignments are skipped if the value is unchanged |
| `.debounced(Duration)` | Values are visible immediately, but only written after no new value was assigned for the duration |

Debounced values are written with the time of the last assignment, and only if they differ from the stored value.
Use ``ModelContext/save()`` to write them immediately (e.g. when the app moves to the background),
or ``ModelContext/discardChanges()`` to drop them.

### Caching

Property values are cached after conversion, and the cache is cleared when the context is notified about a change.
Use `@Property(cached: false)` for properties which should always be read from the storage, e.g. very large values.

### References

References can point to subclasses of the declared type, if the subclass is registered with the context:

```swift
class Animal: Model { }
final class Dog: Animal { }

final class Person: Model {
    @Reference
    var pet: Animal? // Can hold a `Dog`
}
```
