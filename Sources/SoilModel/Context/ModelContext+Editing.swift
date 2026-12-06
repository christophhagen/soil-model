import Soil

extension ModelContext {

    /**
     The data of an editing context.
     */
    struct Editing {

        /// The collected changes of the model data
        let storage: EditingStorage

        /// The collected changes of ephemeral properties
        let ephemeralStorage: EditingStorage

        /// The context which receives the changes when saving
        weak var parent: ModelContext?
    }

    /// `true`, if the context collects changes until they are saved to a parent context (see ``editingContext(isolated:)``)
    public var isEditing: Bool {
        editing != nil
    }

    /**
     Create a context which collects changes, until they are written to this context using ``save()``.

     ```swift
     let editor = context.editingContext()
     let item = editor.create(Item.self) { $0.name = "New" }
     editor.save() // Writes the item to the storage of `context`
     ```

     Use ``Model/instance(in:)`` to edit existing instances in the editing context.
     Changes made in the editing context are not visible in this context until they are saved.
     If the editing context is released without saving, all changes are discarded.

     - Note: Observers of the editing context are not notified about changes made to this context while editing.
     - Parameter isolated: If `true`, the editing context shows the data at the time of its creation,
       so that later changes to this context are not visible. If this context is a snapshot, the editing context
       always starts from the state of the snapshot.
     - Returns: A new editing context
     */
    public func editingContext(isolated: Bool = false) -> ModelContext {
        // Write pending values, so that they are visible in the editing context
        flushPendingWrites()
        let context = ModelContext(editing: self, isolated: isolated)
        addEditingContext(context)
        return context
    }

    /**
     `true`, if the context contains changes which are not saved.

     These are the changes of an editing context, and values waiting to be written due to a ``WriteStrategy/debounced(_:)`` strategy.
     */
    public var hasChanges: Bool {
        guard !hasPendingWrites else {
            return true
        }
        guard let editing else {
            return false
        }
        return editing.storage.hasChanges || editing.ephemeralStorage.hasChanges
    }

    /**
     Save all changes.

     Writes all values waiting due to a ``WriteStrategy/debounced(_:)`` strategy.
     For editing contexts, all changes are then written to the parent context, and its observers are notified.
     */
    public func save() {
        flushPendingWrites()
        guard let editing else {
            return
        }
        let changes = [editing.storage.commit(), editing.ephemeralStorage.commit()]
        guard let parent = editing.parent else {
            return
        }
        for change in changes {
            for path in change.deletedPaths {
                parent.storageDidChange(at: path)
            }
            if !change.tree.isEmpty {
                parent.storageDidChange(change.tree, at: [])
            }
        }
    }

    /**
     Discard all changes which are not saved.

     Removes all values waiting due to a ``WriteStrategy/debounced(_:)`` strategy,
     and all changes of an editing context.
     */
    public func discardChanges() {
        discardPendingWrites()
        editing?.storage.discard()
        editing?.ephemeralStorage.discard()
        // Also notifies the editing contexts based on this context
        storageDidChange(at: root)
    }
}
