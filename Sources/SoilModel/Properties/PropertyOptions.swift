import Soil

/**
 Specifies how the values of a property are kept.
 */
public enum PropertyPersistence: Sendable, Equatable {

    /// All values are kept in the storage, so that the full history is available (default)
    case history

    /// Only the most recent value is kept in the storage, older values are deleted with each write.
    /// - Note: The deletion of older values is not forwarded to other SOIL components through the ``ModelContext/receiver``.
    case mostRecent

    /// The values are only kept in memory by the context, and are neither persisted nor synchronized.
    case ephemeral
}

/**
 Specifies when new values of a property are written.
 */
public enum WriteStrategy: Sendable, Equatable {

    /// Each assignment writes a new sample, even if the value is unchanged (default)
    case always

    /// Assignments are only written if the value differs from the current value
    case onChange

    /**
     Assignments are only written once no new value was assigned for the given duration,
     e.g. for text entered in a text field.

     The new value is immediately visible through the model, but only written to the storage after the delay,
     using the time of the last assignment as the timestamp. Values equal to the stored value are not written.
     Call ``ModelContext/save()`` to write all pending values immediately, e.g. when the app moves to the background.
     */
    case debounced(Duration)
}

/**
 The options of a property wrapper.
 */
struct PropertyOptions: Sendable {

    /// The default options of properties
    static let `default` = PropertyOptions(persistence: .history, writeStrategy: .always)

    /// How the values of the property are kept
    let persistence: PropertyPersistence

    /// When new values are written
    let writeStrategy: WriteStrategy

    /// Keep the converted value in memory, until the value changes
    let isCached: Bool

    init(persistence: PropertyPersistence, writeStrategy: WriteStrategy, isCached: Bool = true) {
        self.persistence = persistence
        self.writeStrategy = writeStrategy
        self.isCached = isCached
    }
}
