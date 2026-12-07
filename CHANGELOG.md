# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0]

The first release of SoilModel, based on SOIL 1.0.0.
Define relational data models as Swift classes with property wrappers, and store them as timestamped values in a synchronous SOIL storage.
All properties keep their history, models are observable and usable in SwiftUI,
and data is synchronized with other components through SOIL, without macros or custom sync layers.

### Added

- Model definitions with `@Property`, `@Reference` and `@ReferenceList`
- `ModelContext` to create, query, delete and restore model instances
- Property history and read-only snapshots
- `@Query` property wrapper for SwiftUI
- Property persistence modes (`.history`, `.mostRecent`, `.ephemeral`)
- Property write strategies (`.always`, `.onChange`, `.debounced`)
- Editing contexts with `editingContext(isolated:)`, `save()` and `discardChanges()`
- `Model.instance(in:)` to get an instance in another context
- `Model.deleteAndClearProperties()`, `Model.propertyKeys`, `Model.history()` and `Model.snapshot(at:)`
- Property values are cached after conversion, which can be disabled with `@Property(cached: false)`
- `ModelContext.receiver` to receive updates from other SOIL components, and `storageDidChange(_:at:)` to notify about external writes
- `SoilModelBenchmarks` executable to measure property access (`swift run -c release SoilModelBenchmarks`)
- DocC documentation, published on the Swift Package Index

Supports macOS 14+, iOS 17+, tvOS 17+, watchOS 10+, Linux and Windows (Swift 6.2+).

[1.0.0]: https://github.com/christophhagen/soil-model/releases/tag/1.0.0
