# Storage and Synchronization

Choose a storage for a context, and share its data with other SOIL components.

## Overview

A ``ModelContext`` requires a `SynchronousStorage`, which is a SOIL `Storage` with synchronous reads.
The protocol is defined in SOIL, which also provides `InMemorySynchronousStorage` for testing and prototyping.
Persistent storages are implemented in separate packages.

Large values (e.g. images) are stored like all other values. Storages may keep them separately (e.g. in files),
but must return the full values, so that models and SOIL synchronization are not affected.

> Note: In asynchronous contexts, the compiler prefers SOIL's `async` overloads of `tree(for:...)` and `samples(for:)`,
> so these calls need to be marked with `await`.

### Receiving updates

Since a `SynchronousStorage` is a SOIL `Storage`, it can be shared with all SOIL components, e.g. using `HostedObservableStorage`.
To receive updates from other components, use the ``ModelContext/receiver`` of the context.
It stores incoming data and notifies the affected models:

```swift
let remote = await RemoteObservableStorage(connection: connection)
await remote.setReceiver(context.receiver).wait()
await remote.include(context.root, depth: nil).wait()
```

### Writing to the storage directly

If data is written to the storage by other means, call ``ModelContext/storageDidChange(_:at:)`` to notify observers.
Models cache the converted property values until they are notified about a change,
so data written without notification is not visible.
Use `@Property(cached: false)` for properties which should always be read from the storage.
