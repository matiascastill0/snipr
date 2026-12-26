import CoreGraphics
import Testing
@testable import SniprCore

@Suite("AnnotationHistory")
struct AnnotationHistoryTests {

    private func makeRectItem(x: CGFloat) -> AnnotationItem {
        AnnotationItem(
            kind: .rectangle(
                origin: CGPoint(x: x, y: 10),
                end: CGPoint(x: x + 40, y: 50)
            ),
            color: .red,
            strokeWidth: .medium
        )
    }

    @Test("Initial history starts empty with undo/redo disabled")
    func initialStateIsEmpty() {
        let history = AnnotationHistory()
        #expect(history.isEmpty)
        #expect(history.count == 0)
        #expect(history.items.isEmpty)
        #expect(!history.canUndo)
        #expect(!history.canRedo)
    }

    @Test("Push appends items in order and enables undo")
    func pushAppendsItemsAndEnablesUndo() {
        var history = AnnotationHistory()
        let first = makeRectItem(x: 10)
        let second = makeRectItem(x: 60)

        history.push(first)
        history.push(second)

        #expect(!history.isEmpty)
        #expect(history.count == 2)
        #expect(history.items == [first, second])
        #expect(history.canUndo)
        #expect(!history.canRedo)
    }

    @Test("Undo and redo restore exact order")
    func undoAndRedoRestoreExactOrder() {
        var history = AnnotationHistory()
        let first = makeRectItem(x: 10)
        let second = makeRectItem(x: 60)
        history.push(first)
        history.push(second)

        let firstUndo = history.undo()
        #expect(firstUndo)
        #expect(history.items == [first])
        #expect(history.canUndo)
        #expect(history.canRedo)

        let secondUndo = history.undo()
        #expect(secondUndo)
        #expect(history.items.isEmpty)
        #expect(!history.canUndo)
        #expect(history.canRedo)

        let firstRedo = history.redo()
        #expect(firstRedo)
        #expect(history.items == [first])
        #expect(history.canUndo)
        #expect(history.canRedo)

        let secondRedo = history.redo()
        #expect(secondRedo)
        #expect(history.items == [first, second])
        #expect(history.canUndo)
        #expect(!history.canRedo)
    }

    @Test("Pushing after undo invalidates redo branch")
    func pushAfterUndoInvalidatesRedoBranch() {
        var history = AnnotationHistory()
        let first = makeRectItem(x: 10)
        let second = makeRectItem(x: 60)
        let third = makeRectItem(x: 110)

        history.push(first)
        history.push(second)
        let didUndo = history.undo()
        #expect(didUndo)
        #expect(history.canRedo)

        // Pushing a new annotation must discard the undone redo branch.
        history.push(third)
        #expect(history.items == [first, third])
        #expect(!history.canRedo)
        let didRedo = history.redo()
        #expect(!didRedo)
    }

    @Test("Empty undo and redo are safe no-ops")
    func emptyUndoAndRedoAreSafeNoOps() {
        var history = AnnotationHistory()

        let emptyUndo = history.undo()
        let emptyRedo = history.redo()
        #expect(!emptyUndo)
        #expect(!emptyRedo)
        #expect(history.isEmpty)

        let item = makeRectItem(x: 10)
        history.push(item)
        let redoAfterPush = history.redo()
        #expect(!redoAfterPush)
        #expect(history.items == [item])
    }

    @Test("Clear empties both undo and redo stacks")
    func clearResetsBothStacks() {
        var history = AnnotationHistory()
        history.push(makeRectItem(x: 10))
        history.push(makeRectItem(x: 60))
        let didUndo = history.undo()
        #expect(didUndo)

        #expect(history.canUndo)
        #expect(history.canRedo)

        history.clear()

        #expect(history.isEmpty)
        #expect(history.count == 0)
        #expect(!history.canUndo)
        #expect(!history.canRedo)
        let undoAfterClear = history.undo()
        let redoAfterClear = history.redo()
        #expect(!undoAfterClear)
        #expect(!redoAfterClear)
    }

    @Test("Update records single undoable snapshot and preserves item order")
    func updateIsUndoableAndPreservesOrder() {
        var history = AnnotationHistory()
        let first = makeRectItem(x: 10)
        let second = makeRectItem(x: 60)
        history.push(first)
        history.push(second)

        var movedFirst = first
        movedFirst.kind = .rectangle(origin: CGPoint(x: 120, y: 80), end: CGPoint(x: 160, y: 120))
        movedFirst.color = .blue

        let didUpdate = history.update(movedFirst)
        #expect(didUpdate)
        #expect(history.items == [movedFirst, second])

        // No-op update must not add a redundant undo snapshot.
        let didNoOpUpdate = history.update(movedFirst)
        #expect(!didNoOpUpdate)

        let didUndoUpdate = history.undo()
        #expect(didUndoUpdate)
        #expect(history.items == [first, second])

        let didRedoUpdate = history.redo()
        #expect(didRedoUpdate)
        #expect(history.items == [movedFirst, second])
    }

    @Test("Remove deletes specific item by ID and is undoable")
    func removeSpecificItemIsUndoable() {
        var history = AnnotationHistory()
        let first = makeRectItem(x: 10)
        let second = makeRectItem(x: 60)
        let third = makeRectItem(x: 110)
        history.push(first)
        history.push(second)
        history.push(third)

        let removed = history.remove(id: second.id)
        #expect(removed == second)
        #expect(history.items == [first, third])

        let didUndoRemove = history.undo()
        #expect(didUndoRemove)
        #expect(history.items == [first, second, third])

        let didRedoRemove = history.redo()
        #expect(didRedoRemove)
        #expect(history.items == [first, third])
    }
}
