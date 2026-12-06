import Foundation
import Observation
import Soil
import Testing
@testable import SoilModel

@MainActor
@Suite("Editing contexts")
struct EditingTests {

    let storage = InMemorySynchronousStorage()

    let context: ModelContext

    init() {
        context = ModelContext(storage: storage, root: ["app"], models: [Person.self, Animal.self, Dog.self, Note.self])
    }

    @Test("Changes are only visible after saving")
    func save() throws {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        let editor = context.editingContext()
        #expect(editor.isEditing)
        #expect(!context.isEditing)
        #expect(!editor.hasChanges)

        let edited = alice.instance(in: editor)
        #expect(edited !== alice)
        #expect(edited.name == "Alice")
        edited.name = "Alicia"
        let bob = editor.create(Person.self, id: "bob") { $0.partner = edited }

        #expect(editor.hasChanges)
        #expect(alice.name == "Alice")
        #expect(context.get(Person.self, id: "bob") == nil)
        #expect(editor.all(Person.self).map(\.id).sorted() == ["alice", "bob"])
        #expect(bob.partner === edited)

        editor.save()
        #expect(!editor.hasChanges)
        #expect(alice.name == "Alicia")
        let savedBob = try #require(context.get(Person.self, id: "bob"))
        #expect(savedBob.partner === alice)
        #expect(context.all(Person.self).count == 2)
        // The editing context continues to show the saved data
        #expect(edited.name == "Alicia")
        #expect(edited.$name.history().map(\.value) == ["Alice", "Alicia"])
    }

    @Test("Discarding changes")
    func discard() {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        let editor = context.editingContext()
        let edited = alice.instance(in: editor)
        edited.name = "Alicia"
        editor.create(Person.self, id: "bob")
        editor.discardChanges()
        #expect(!editor.hasChanges)
        #expect(edited.name == "Alice")
        #expect(editor.all(Person.self).map(\.id) == ["alice"])
        editor.save()
        #expect(alice.name == "Alice")
        #expect(context.get(Person.self, id: "bob") == nil)
    }

    @Test("Purging in an editing context")
    func purge() {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        let editor = context.editingContext()
        let edited = alice.instance(in: editor)
        edited.purge()
        #expect(edited.status == .missing)
        #expect(edited.name == "")
        #expect(editor.all(Person.self).isEmpty)
        #expect(alice.status == .active)

        editor.save()
        #expect(alice.status == .missing)
        #expect(storage.tree(for: alice.path, from: nil, to: nil, depth: nil, limitPerNode: nil).isEmpty)
    }

    @Test("Purge and recreate in an editing context")
    func purgeAndRecreate() {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        let editor = context.editingContext()
        alice.instance(in: editor).purge()
        let recreated = editor.create(Person.self, id: "alice")
        #expect(recreated.name == "")
        recreated.age = 40
        editor.save()
        #expect(alice.status == .active)
        #expect(alice.name == "")
        #expect(alice.age == 40)
    }

    @Test("Non-isolated contexts show changes of the parent")
    func nonIsolated() {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        let editor = context.editingContext()
        alice.name = "Changed"
        #expect(alice.instance(in: editor).name == "Changed")
    }

    @Test("Isolated contexts hide later changes of the parent")
    func isolated() {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        let editor = context.editingContext(isolated: true)
        alice.name = "Changed"
        context.create(Person.self, id: "bob")
        let edited = alice.instance(in: editor)
        #expect(edited.name == "Alice")
        #expect(edited.$name.history().map(\.value) == ["Alice"])
        #expect(editor.all(Person.self).map(\.id) == ["alice"])

        // Saving writes the edited values with new timestamps
        edited.age = 30
        editor.save()
        #expect(alice.name == "Changed")
        #expect(alice.age == 30)
    }

    @Test("Editing a snapshot")
    func editSnapshot() {
        let alice = context.create(Person.self, id: "alice") { $0.name = "A" }
        let first = Timestamp.current()
        alice.name = "B"
        let editor = context.snapshot(at: first).editingContext()
        #expect(!editor.isReadOnly)
        let edited = alice.instance(in: editor)
        #expect(edited.name == "A")
        edited.age = 20
        editor.save()
        #expect(alice.age == 20)
    }

    @Test("Ephemeral and debounced properties in editing contexts")
    func options() {
        let note = context.create(Note.self, id: "n")
        let editor = context.editingContext()
        let edited = note.instance(in: editor)
        edited.draft = "Draft"
        edited.text = "Text"
        #expect(note.draft == "")
        editor.save()
        #expect(!editor.hasChanges)
        #expect(note.draft == "Draft")
        #expect(note.text == "Text")
        #expect(storage.value(for: note.path + ["draft"]) == nil)
    }

    @Test("Nested editing contexts")
    func nested() {
        let alice = context.create(Person.self, id: "alice")
        let outer = context.editingContext()
        let inner = outer.editingContext()
        alice.instance(in: inner).name = "Inner"
        inner.save()
        #expect(alice.instance(in: outer).name == "Inner")
        #expect(alice.name == "")
        outer.save()
        #expect(alice.name == "Inner")
    }

    @Test("Observers of the parent are notified when saving")
    func observation() {
        let alice = context.create(Person.self, id: "alice")
        let editor = context.editingContext()
        alice.instance(in: editor).name = "Alice"
        editor.create(Person.self, id: "bob")

        let nameChanged = Flag()
        let instancesChanged = Flag()
        withObservationTracking { _ = alice.name } onChange: { nameChanged.set() }
        withObservationTracking { _ = context.all(Person.self) } onChange: { instancesChanged.set() }
        editor.save()
        #expect(nameChanged.isSet)
        #expect(instancesChanged.isSet)
    }

    @Test("Observers of the parent are notified about purges")
    func purgeObservation() {
        let alice = context.create(Person.self, id: "alice")
        let editor = context.editingContext()
        alice.instance(in: editor).purge()

        let statusChanged = Flag()
        withObservationTracking { _ = alice.status } onChange: { statusChanged.set() }
        editor.save()
        #expect(statusChanged.isSet)
    }
}
