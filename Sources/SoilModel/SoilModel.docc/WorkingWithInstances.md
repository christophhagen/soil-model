# Working with Instances

Create, query and delete instances, access their history, and collect changes in editing contexts.

## Overview

Instances are managed by a ``ModelContext``, which ensures that only a single object exists for each instance:

```swift
let context = ModelContext(storage: InMemorySynchronousStorage(), root: ["app"], models: [Person.self])

let bob = context.create(Person.self)               // Random UUID as id
let alice = context.get(Person.self, id: "alice")   // Also returns deleted instances
let active = context.active(Person.self, id: "alice")
let adults = context.all(Person.self, where: { $0.age >= 18 })
```

### Deleting instances

Deleted instances keep their data, so they can be restored later:

```swift
alice.delete()   // Marks the instance as deleted, keeps all data
alice.restore()  // Undo the deletion
alice.purge()    // Removes all data, including the history

alice.deleteAndClearProperties() // Deletes, and resets all properties to their defaults (history is kept)
alice.propertyKeys               // The keys of all properties
```

### History

Every write is stored as a timestamped sample, so the history of each property is available
through the projected value of the property wrapper, a ``PropertyNode``:

```swift
alice.$name.path                 // ["app", "Person", "alice", "name"]
alice.$name.history()            // All values with timestamps
alice.$name.value(at: yesterday) // The value at a point in time

let snapshot = context.snapshot(at: yesterday) // A read-only context showing past data
let oldAlice = snapshot.get(Person.self, id: "alice")
let pastAlice = alice.snapshot(at: yesterday)  // Shorthand for the same

alice.history()                  // All changes of the instance (properties and status), oldest first
```

### Editing contexts

Changes can be collected in an editing context, and written together when ready:

```swift
let editor = context.editingContext()

let item = editor.create(Item.self) { $0.name = "New" }
let edited = alice.instance(in: editor) // Edit existing instances
edited.name = "Alicia"

editor.save()           // Writes all changes to `context`, and notifies its observers
editor.discardChanges() // Or drop them
```

Changes are not visible in the parent context until they are saved.
By default, the editing context shows later changes of the parent.
Use `editingContext(isolated: true)` to show the data at the time of creation instead.
Editing contexts can also be created from snapshots, to start from a past state.

> Note: Observers of an editing context are not notified about changes made to the parent while editing.

### SwiftUI

Models and contexts use the `Observation` framework, and can be used directly in views (on Apple platforms).
Use ``Query`` to fetch instances in a view:

```swift
struct PeopleView: View {

    @Query(filter: { $0.age >= 18 }, sortBy: \.name)
    var adults: [Person]

    var body: some View {
        List(adults) { person in
            Text(person.name)
        }
    }
}

PeopleView().environment(context)
```
