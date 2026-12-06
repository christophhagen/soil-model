# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Model definitions with `@Property`, `@Reference` and `@ReferenceList`
- `ModelContext` to create, query, delete and restore model instances
- Property history and read-only snapshots
- `@Query` property wrapper for SwiftUI
- `SynchronousStorage` protocol and `InMemorySynchronousStorage`
- Property persistence modes (`.history`, `.mostRecent`, `.ephemeral`)
- Property write strategies (`.always`, `.onChange`, `.debounced`)
- Editing contexts with `editingContext(isolated:)`, `save()` and `discardChanges()`
- `Model.instance(in:)` to get an instance in another context
- `Model.deleteAndClearProperties()`, `Model.propertyKeys`, `Model.history()` and `Model.snapshot(at:)`
- Property values are cached after conversion, which can be disabled with `@Property(cached: false)`
- `SoilModelBenchmarks` executable to measure property access (`swift run -c release SoilModelBenchmarks`)

### Changed

- Models keep a strong reference to their context
- Data written directly to the storage is only visible after calling `storageDidChange(_:at:)`, since property values are cached
- Default model ids and instance paths are computed once, instead of on each property access

### Fixed

- Editing contexts are notified about changes to their parent context
- Saving an editing context notifies observers of ephemeral properties in the parent context
