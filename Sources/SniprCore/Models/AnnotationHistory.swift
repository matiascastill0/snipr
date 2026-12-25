import Foundation

/// Immutable value-type Undo/Redo stack for screenshot annotations.
///
/// Using a pure `struct` makes history snapshots thread-safe (`Sendable`),
/// trivially unit-testable, and free of reference-cycle leaks.
public struct AnnotationHistory: Equatable, Sendable {
    public private(set) var items: [AnnotationItem]
    private var redoStack: [AnnotationItem]

    public init(items: [AnnotationItem] = []) {
        self.items = items
        self.redoStack = []
    }

    public var canUndo: Bool { !items.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }

    /// Appends a new annotation and clears any invalidated redo branch.
    public mutating func push(_ item: AnnotationItem) {
        items.append(item)
        redoStack.removeAll(keepingCapacity: true)
    }

    /// Removes the most recent annotation and moves it onto the redo stack.
    @discardableResult
    public mutating func undo() -> Bool {
        guard let last = items.popLast() else { return false }
        redoStack.append(last)
        return true
    }

    /// Restores the most recently undone annotation.
    @discardableResult
    public mutating func redo() -> Bool {
        guard let restored = redoStack.popLast() else { return false }
        items.append(restored)
        return true
    }

    /// Clears all annotations and redo history.
    public mutating func clear() {
        items.removeAll()
        redoStack.removeAll()
    }
}
