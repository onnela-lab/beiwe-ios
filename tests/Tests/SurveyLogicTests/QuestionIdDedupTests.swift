import BeiweCore
import XCTest

private let finish = QuestionIdLogic.finishStepId

class QuestionIdDedupTests: XCTestCase {
    // BS25: a survey without duplicate ids must come through unchanged
    func testUniqueIdsAreAllKept() {
        let result = QuestionIdLogic.dedup(ids: ["a", "b", "c"], reserved: [finish])
        AssertEqual(result.keptIndexes, [0, 1, 2])
        AssertEqual(result.droppedIds, [])
    }

    // BS25: ORKOrderedTask throws on duplicate step ids, so only the first copy may reach it
    func testDuplicateIdKeepsFirstCopyAndOrder() {
        let result = QuestionIdLogic.dedup(ids: ["a", "dup", "b", "dup", "c"], reserved: [finish])
        AssertEqual(result.keptIndexes, [0, 1, 2, 4])
        AssertEqual(result.droppedIds, ["dup"])
    }

    // BS25: one dropped entry per dropped copy, so the log says how many copies were cut
    func testEveryDroppedCopyIsReportedInOrder() {
        let result = QuestionIdLogic.dedup(ids: ["x", "y", "x", "y", "x"], reserved: [finish])
        AssertEqual(result.keptIndexes, [0, 1])
        AssertEqual(result.droppedIds, ["x", "y", "x"])
    }

    // BS25: the app finish step is renamed, so a server question called "finished" no longer clashes
    func testQuestionNamedFinishedIsAnOrdinaryQuestion() {
        let result = QuestionIdLogic.dedup(ids: ["finished", "b"], reserved: [finish])
        AssertEqual(result.keptIndexes, [0, 1])
        AssertEqual(result.droppedIds, [])
        AssertNotEqual(finish, "finished")
    }

    // BS25: a question with the reserved finish id would clash with the app step, so it is dropped like a duplicate
    func testQuestionWithReservedFinishIdIsDropped() {
        let result = QuestionIdLogic.dedup(ids: ["a", finish, "b"], reserved: [finish])
        AssertEqual(result.keptIndexes, [0, 2])
        AssertEqual(result.droppedIds, [finish])
    }

    // BS25: an empty survey must not trip the dedup
    func testEmptyListKeepsNothing() {
        let result = QuestionIdLogic.dedup(ids: [], reserved: [finish])
        AssertEqual(result.keptIndexes, [])
        AssertEqual(result.droppedIds, [])
    }

    // BS25: a device that crashed on a duplicate survey stored an order with indexes of the full list
    func testStepOrderWithAllIndexesInRangeIsValid() {
        AssertTrue(QuestionIdLogic.isStepOrderValid([2, 0, 1], questionCount: 3))
        AssertTrue(QuestionIdLogic.isStepOrderValid([], questionCount: 0))
    }

    // BS25: after dedup the stored index may point past the shorter list, which would crash the presenter
    func testStepOrderWithIndexOutOfRangeIsInvalid() {
        AssertFalse(QuestionIdLogic.isStepOrderValid([0, 1, 2], questionCount: 2))
        AssertFalse(QuestionIdLogic.isStepOrderValid([-1], questionCount: 2))
    }

    // BS25: a repeated index would show one question twice and build duplicate steps
    func testStepOrderWithRepeatedIndexIsInvalid() {
        AssertFalse(QuestionIdLogic.isStepOrderValid([0, 0], questionCount: 2))
    }
}
