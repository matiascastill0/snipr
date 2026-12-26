import Foundation

/// Immutable value-type Undo/Redo history for screenshot annotations.
///
/// Stores bounded snapshots of `[AnnotationItem]` so pushing, moving, resizing,
/// editing text, changing style, and deleting individual annotations are all
/// atomically undoable and redoable with `⌘Z` / `⇧⌘Z`.
public struct AnnotationHistory: Equatable, Sendable {
    public private(set) var items: [AnnotationItem]
    private var undoStack: [[AnnotationItem]]
    private var redoStack: [[AnnotationItem]]

    private static let maxSnapshots = 100

    public init(items: [AnnotationItem] = []) {
        self.items = items
        self.undoStack = []
        self.redoStack = []
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }

    /// Appends a new annotation and clears any invalidated redo branch.
    public mutating func push(_ item: AnnotationItem) {
        recordUndoSnapshot()
        items.append(item)
        redoStack.removeAll(keepingCapacity: true)
    }

    /// Replaces an existing annotation by `id`, recording one undoable step if it changed.
    @discardableResult
    public mutating func update(_ item: AnnotationItem) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            return false
        }
        guard items[index] != item else {
            return false
        }
        recordUndoSnapshot()
        items[index] = item
        redoStack.removeAll(keepingCapacity: true)
        return true
    }

    /// Removes an annotation by `id`, recording one undoable step.
    @discardableResult
    public mutating func remove(id: UUID) -> AnnotationItem? {
        guard let index = items.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        recordUndoSnapshot()
        let removed = items.remove(at: index)
        redoStack.removeAll(keepingCapacity: true)
        return removed
    }

    /// Reverts to the previous snapshot and moves the current state onto the redo stack.
    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(items)
        items = previous
        return true
    }

    /// Restores the most recently undone snapshot.
    @discardableResult
    public mutating func redo() -> Bool {
        guard let restored = redoStack.popLast() else { return false }
        undoStack.append(items)
        items = restored
        return true
    }

    /// Clears all annotations as well as undo and redo history.
    public mutating func clear() {
        items.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private mutating func recordUndoSnapshot() {
        undoStack.append(items)
        if undoStack.count > Self.maxSnapshots {
            undoStack.removeFirst(undoStack.count - Self.maxSnapshots)
        }
    }
}
