import Foundation
import Soil
import SoilModel

/**
 Benchmarks for reading model properties.

 Run in release mode:

 ```
 swift run -c release SoilModelBenchmarks
 ```
 */

struct Address: Codable, Equatable, ValueConvertible {
    var street: String
    var city: String
    var tags: [String]
}

final class Person: Model {

    @Property
    var name: String

    @Property
    var age: Int = 18

    @Property(cached: false)
    var score: Int

    @Property
    var address: Address?

    @ReferenceList
    var friends: [Person]
}

/// Prevents the optimizer from removing unused results
nonisolated(unsafe) var sink = 0

@MainActor
func measure(_ name: String, operations: Int, _ block: () -> Void) {
    // Warm up, then take the best of several runs
    block()
    var best = Duration.seconds(1000)
    for _ in 0..<5 {
        let duration = ContinuousClock().measure(block)
        best = min(best, duration)
    }
    let nanoseconds = Double(best.components.seconds) * 1e9 + Double(best.components.attoseconds) / 1e9
    let perOperation = nanoseconds / Double(operations)
    print(name.padding(toLength: 44, withPad: " ", startingAt: 0), String(format: "%10.1f ns/op", perOperation))
}

@MainActor
func run() {
    let instanceCount = 2000
    let readsPerInstance = 10
    let reads = instanceCount * readsPerInstance

    let storage = InMemorySynchronousStorage()
    let context = ModelContext(storage: storage, root: ["app"], models: [Person.self])
    var people: [Person] = []
    for index in 0..<instanceCount {
        let person = context.create(Person.self, id: "p\(index)") {
            $0.name = "Person \(index)"
            $0.age = index % 90
            $0.address = Address(street: "Street \(index)", city: "City", tags: ["a", "b", "c"])
            // Add some history, so that lookups have to select the most recent sample
            $0.age = index % 80
            $0.score = index
        }
        people.append(person)
    }
    for (index, person) in people.enumerated() {
        person.friends = (1...10).map { people[(index + $0) % instanceCount] }
    }

    print("Instances: \(instanceCount), reads per measurement: \(reads)")
    print()

    measure("Int property", operations: reads) {
        for person in people {
            for _ in 0..<readsPerInstance {
                sink &+= person.age
            }
        }
    }

    measure("Int property (uncached)", operations: reads) {
        for person in people {
            for _ in 0..<readsPerInstance {
                sink &+= person.score
            }
        }
    }

    measure("String property", operations: reads) {
        for person in people {
            for _ in 0..<readsPerInstance {
                sink &+= person.name.utf8.count
            }
        }
    }

    measure("Codable property", operations: reads) {
        for person in people {
            for _ in 0..<readsPerInstance {
                sink &+= person.address?.tags.count ?? 0
            }
        }
    }

    measure("Reference list (10 elements)", operations: reads) {
        for person in people {
            for _ in 0..<readsPerInstance {
                sink &+= person.friends.count
            }
        }
    }

    measure("Raw storage lookup", operations: reads) {
        for person in people {
            let path = person.path + ["age"]
            for _ in 0..<readsPerInstance {
                if case .integer(let value) = storage.value(for: path) {
                    sink &+= Int(value)
                }
            }
        }
    }

    measure("all(where:) + sort (per instance)", operations: instanceCount) {
        let result = context.all(Person.self) { $0.age > 40 }
            .sorted { $0.name < $1.name }
        sink &+= result.count
    }

    let editor = context.editingContext()
    let edited = people.map { $0.instance(in: editor) }
    for person in edited.prefix(instanceCount / 2) {
        person.age += 1
    }
    measure("Int property (editing context)", operations: reads) {
        for person in edited {
            for _ in 0..<readsPerInstance {
                sink &+= person.age
            }
        }
    }

    let snapshot = context.snapshot(at: .current())
    let snapshotted = people.map { $0.instance(in: snapshot) }
    measure("Int property (snapshot)", operations: reads) {
        for person in snapshotted {
            for _ in 0..<readsPerInstance {
                sink &+= person.age
            }
        }
    }

    print()
    print("(\(sink))")
}

MainActor.assumeIsolated {
    run()
}
