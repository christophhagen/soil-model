import Foundation
import Soil
import Testing
@testable import SoilModel

@MainActor
@Suite("Property options")
struct PropertyOptionsTests {

    let storage = InMemorySynchronousStorage()

    let context: ModelContext

    init() {
        context = ModelContext(storage: storage, root: ["app"], models: [Note.self])
    }

    @Test("Write strategy 'onChange' skips unchanged values")
    func onChange() {
        let note = context.create(Note.self, id: "n")
        note.title = "A"
        note.title = "A"
        note.title = "B"
        note.title = "B"
        #expect(note.$title.history().map(\.value) == ["A", "B"])

        // Properties without the strategy write all values
        note.isDone = true
        note.isDone = true
        #expect(note.$isDone.history().count == 2)
    }

    @Test("Persistence 'mostRecent' keeps only the last value")
    func mostRecent() {
        let note = context.create(Note.self, id: "n")
        note.state = "draft"
        note.state = "review"
        note.state = "done"
        #expect(note.state == "done")
        #expect(note.$state.history().map(\.value) == ["done"])
        #expect(storage.samples(for: note.path + ["state"]).count == 1)
    }

    @Test("Persistence 'ephemeral' keeps values only in the context")
    func ephemeral() throws {
        let note = context.create(Note.self, id: "n")
        let before = Timestamp.current()
        note.draft = "A"
        note.draft = "B"
        #expect(note.draft == "B")
        #expect(storage.value(for: note.path + ["draft"]) == nil)
        #expect(note.$draft.history().map(\.value) == ["A", "B"])
        #expect(note.$draft.value(at: before) == "")

        // Snapshots of the context show ephemeral values
        let snapshot = try #require(note.snapshot(at: .current()))
        #expect(snapshot.draft == "B")

        // Other contexts using the same storage don't see the value
        let other = ModelContext(storage: storage, root: ["app"], models: [Note.self])
        #expect(other.get(Note.self, id: "n")?.draft == "")

        note.purge()
        #expect(note.draft == "")
    }

    @Test("Write strategy 'debounced' writes after a delay")
    func debounced() async throws {
        let note = context.create(Note.self, id: "n")
        note.text = "H"
        note.text = "He"
        note.text = "Hey"
        #expect(note.text == "Hey")
        #expect(note.$text.hasPendingWrite)
        #expect(context.hasChanges)
        #expect(storage.value(for: note.path + ["text"]) == nil)

        try await Task.sleep(for: .milliseconds(300))
        #expect(!note.$text.hasPendingWrite)
        #expect(!context.hasChanges)
        #expect(note.text == "Hey")
        #expect(note.$text.history().map(\.value) == ["Hey"])
    }

    @Test("Debounced values are written when saving")
    func debouncedSave() {
        let note = context.create(Note.self, id: "n")
        let before = Timestamp.current()
        note.text = "Hello"
        let assigned = Timestamp.current()
        context.save()
        #expect(!note.$text.hasPendingWrite)
        #expect(storage.value(for: note.path + ["text"]) == .string("Hello"))

        // The sample uses the time of the assignment
        let time = note.$text.currentSample?.timestamp
        #expect(time.map { $0 >= before && $0 <= assigned } == true)

        // Unchanged values are not written again
        note.text = "Hello"
        context.save()
        #expect(note.$text.history().count == 1)
    }

    @Test("Debounced values can be discarded")
    func debouncedDiscard() async throws {
        let note = context.create(Note.self, id: "n")
        note.text = "Hello"
        context.discardChanges()
        #expect(note.text == "")
        try await Task.sleep(for: .milliseconds(300))
        #expect(storage.value(for: note.path + ["text"]) == nil)
    }

    @Test("Purging discards debounced values")
    func debouncedPurge() async throws {
        let note = context.create(Note.self, id: "n")
        note.text = "Hello"
        note.purge()
        try await Task.sleep(for: .milliseconds(300))
        #expect(storage.tree(for: note.path, from: nil, to: nil, depth: nil, limitPerNode: nil).isEmpty)
    }

    @Test("Snapshots include debounced values")
    func debouncedSnapshot() throws {
        let note = context.create(Note.self, id: "n")
        note.text = "Hello"
        let snapshot = try #require(note.snapshot(at: .current()))
        #expect(snapshot.text == "Hello")
    }

#if canImport(SwiftUI)
    @Test("Queries can filter by key path")
    func keyPathQuery() {
        // Key paths can be used as filter functions (SE-0249)
        _ = Query<Note>(filter: \.isDone)
        #expect(context.all(Note.self, where: \.isDone).isEmpty)
    }
#endif
}
