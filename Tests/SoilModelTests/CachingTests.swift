import Foundation
import Observation
import Soil
import Testing
@testable import SoilModel

@MainActor
@Suite("Value caching")
struct CachingTests {

    let storage = InMemorySynchronousStorage()

    let context: ModelContext

    init() {
        context = ModelContext(storage: storage, root: ["app"], models: [Person.self, Document.self])
    }

    private func observe(_ access: @escaping () -> Void) -> Flag {
        let flag = Flag()
        withObservationTracking(access) { flag.set() }
        return flag
    }

    @Test("Values are cached until observers are notified")
    func cachedUntilNotified() {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        #expect(alice.name == "Alice")

        // Writing to the storage without notifying the context keeps the cached value
        let sample = Sample(value: .string("Alicia"), timestamp: .current())
        storage.accept(sample, for: alice.path + ["name"])
        #expect(alice.name == "Alice")

        context.storageDidChange(ImmutableSampleTree(samples: [sample]), at: alice.path + ["name"])
        #expect(alice.name == "Alicia")
    }

    @Test("Uncached properties read from the storage")
    func uncached() {
        let document = context.create(Document.self, id: "doc") {
            $0.title = "Title"
            $0.content = "Content"
        }
        #expect(document.title == "Title")
        #expect(document.content == "Content")

        storage.accept(Sample(value: .string("New title"), timestamp: .current()), for: document.path + ["title"])
        storage.accept(Sample(value: .string("New content"), timestamp: .current()), for: document.path + ["content"])
        #expect(document.title == "Title")
        #expect(document.content == "New content")
    }

    @Test("Local writes replace cached values")
    func localWrites() {
        let alice = context.create(Person.self, id: "alice")
        #expect(alice.address == nil)
        let address = Address(street: "Main Street", city: "Berlin")
        alice.address = address
        #expect(alice.address == address)
        alice.address = nil
        #expect(alice.address == nil)
        alice.age += 1
        alice.age += 1
        #expect(alice.age == 20)
    }

    @Test("Cached references don't keep instances alive")
    func weakReferences() {
        let alice = context.create(Person.self, id: "alice")
        weak var weakBob: Person?
        do {
            let bob = context.create(Person.self, id: "bob")
            alice.partner = bob
            alice.friends = [bob]
            #expect(alice.partner === bob)
            #expect(alice.friends.first === bob)
            weakBob = bob
        }
        #expect(weakBob == nil)
        #expect(alice.partner?.id == "bob")
        #expect(alice.friends.map(\.id) == ["bob"])
    }

    @Test("External changes clear the cache")
    func externalChanges() async {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        #expect(alice.name == "Alice")
        let tree = ImmutableSampleTree(children: ["name": ImmutableSampleTree(value: .string("Alicia"))])
        await context.receiver.accept(tree, for: alice.path).wait()
        #expect(alice.name == "Alicia")
    }

    @Test("Editing contexts show changes of the parent context")
    func editingContextChanges() async {
        let alice = context.create(Person.self, id: "alice") { $0.name = "Alice" }
        let editor = context.editingContext()
        let edited = alice.instance(in: editor)
        #expect(edited.name == "Alice")
        let nameChanged = observe { _ = edited.name }

        alice.name = "Alicia"
        #expect(nameChanged.isSet)
        #expect(edited.name == "Alicia")

        // External changes of the parent
        let tree = ImmutableSampleTree(children: ["name": ImmutableSampleTree(value: .string("Ali"))])
        await context.receiver.accept(tree, for: alice.path).wait()
        #expect(edited.name == "Ali")

        // Changes saved by another editing context
        let other = context.editingContext()
        alice.instance(in: other).name = "Al"
        other.save()
        #expect(edited.name == "Al")

        // Purging in the parent
        alice.purge()
        #expect(edited.name == "")
    }

    @Test("Nested editing contexts show changes of their parents")
    func nestedEditingContexts() {
        let alice = context.create(Person.self, id: "alice") { $0.age = 30 }
        let editor = context.editingContext()
        let nested = editor.editingContext()
        let edited = alice.instance(in: nested)
        #expect(edited.age == 30)

        alice.age = 31
        #expect(edited.age == 31)

        alice.instance(in: editor).age = 32
        #expect(edited.age == 32)

        editor.discardChanges()
        #expect(edited.age == 31)
    }

    @Test("Isolated editing contexts don't show later changes")
    func isolatedEditingContext() {
        let alice = context.create(Person.self, id: "alice") { $0.age = 30 }
        let editor = context.editingContext(isolated: true)
        let edited = alice.instance(in: editor)
        #expect(edited.age == 30)
        alice.age = 31
        #expect(edited.age == 30)
    }

    @Test("Default model ids")
    func modelIds() {
        let alice = context.create(Person.self, id: "alice")
        #expect(Person.modelId == "Person")
        #expect(alice.instancePath == ["Person", "alice"])
        #expect(Set([alice, context.object(Person.self, id: "alice")]).count == 1)
    }
}
