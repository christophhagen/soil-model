# ``SoilModel``

Define relational data models in Swift, and store them in a synchronous SOIL storage.

## Overview

SoilModel maps Swift classes to the hierarchical paths of a [SOIL](https://github.com/DLR-RB/soil-core-swift) storage.
Models subclass ``Model``, and annotate persisted properties with property wrappers:

```swift
import Soil
import SoilModel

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

let context = ModelContext(storage: InMemorySynchronousStorage(), root: ["app"], models: [Person.self])

let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
alice.age += 1
```

All values are stored as timestamped SOIL samples, so the full history of each property is available.
Models are observable using the `Observation` framework, and can be used directly in SwiftUI views.
Synchronization is handled by SOIL components, since the storage of a context can be shared with all of them.

The library requires no macros (and therefore no `swift-syntax`).

## Topics

### Essentials

- <doc:DefiningModels>
- <doc:WorkingWithInstances>
- <doc:StorageAndSynchronization>

### Models

- ``Model``
- ``InstanceStatus``
- ``ModelChange``

### Properties

- ``Property``
- ``Reference``
- ``ReferenceList``
- ``PropertyNode``
- ``Timestamped``

### Property Options

- ``PropertyPersistence``
- ``WriteStrategy``

### Contexts

- ``ModelContext``

### Values

- ``Defaultable``
- ``SequenceInitializable``

### SwiftUI

- ``Query``
