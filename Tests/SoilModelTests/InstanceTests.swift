import Foundation
import Soil
import Testing
@testable import SoilModel

@MainActor
@Suite("Instances")
struct InstanceTests {

    let storage = InMemorySynchronousStorage()

    let context: ModelContext

    init() {
        context = ModelContext(storage: storage, root: ["app"], models: [Person.self, Animal.self, Dog.self, Note.self])
    }

    @Test("Public property keys")
    func propertyKeys() {
        let rex = context.create(Dog.self, id: "rex")
        #expect(Set(rex.propertyKeys) == ["name", "breed"])
        let note = context.create(Note.self, id: "n")
        #expect(Set(note.propertyKeys) == ["title", "state", "draft", "text", "isDone"])
    }

    @Test("Delete and clear properties")
    func deleteAndClear() {
        let alice = context.create(Person.self, id: "alice") {
            $0.name = "Alice"
            $0.age = 30
            $0.nickname = "Al"
            $0.friends = [$0]
        }
        let bob = context.create(Person.self, id: "bob")
        alice.partner = bob

        alice.deleteAndClearProperties()
        #expect(alice.status == .deleted)

        // Recreating the instance doesn't restore the previous values
        let recreated = context.create(Person.self, id: "alice")
        #expect(recreated.name == "")
        #expect(recreated.age == 18)
        #expect(recreated.nickname == nil)
        #expect(recreated.partner == nil)
        #expect(recreated.friends.isEmpty)

        // The history is kept
        #expect(storage.samples(for: alice.path + ["name"]).map(\.value) == [.string("Alice"), .null])
    }

    @Test("Clearing ephemeral and debounced properties")
    func clearOptions() {
        let note = context.create(Note.self, id: "n")
        note.draft = "Draft"
        note.text = "Text"
        note.deleteAndClearProperties()
        #expect(note.draft == "")
        #expect(note.text == "")
        #expect(!context.hasChanges)
    }

    @Test("Instance history")
    func history() {
        let alice = context.create(Person.self, id: "alice")
        let start = Timestamp.current()
        alice.name = "Alice"
        alice.age = 30
        alice.delete()

        let changes = alice.history()
        #expect(changes.map(\.key) == [nil, "name", "age", nil])
        #expect(changes.map(\.sample.value) == [.integer(1), .string("Alice"), .integer(30), .null])
        #expect(alice.history(after: start).map(\.key) == ["name", "age", nil])
    }

    @Test("Instance snapshot")
    func snapshot() throws {
        let alice = context.create(Person.self, id: "alice") { $0.name = "A" }
        let first = Timestamp.current()
        alice.name = "B"

        let old = try #require(alice.snapshot(at: first))
        #expect(old.name == "A")
        #expect(old.context.isReadOnly)
        #expect(alice.snapshot(at: .distantPast) == nil)
    }
}
