import Foundation

/// BS25: ResearchKit's ORKOrderedTask throws on duplicate step ids, so a survey whose server content repeats a
/// question id (or uses our finish step id) must be cut down to one list before any step is built.
public enum QuestionIdLogic {
    /// Id of the app's own last step. Not a possible server id by convention; a question carrying it is dropped.
    public static let finishStepId = "__beiwe_finished"

    /// Indexes of the questions to keep: first copy of each id wins, order kept. `droppedIds` has one entry per
    /// dropped copy (three copies of "x" -> two entries), in list order. `reserved` ids are never kept.
    public static func dedup(ids: [String], reserved: Set<String>) -> (keptIndexes: [Int], droppedIds: [String]) {
        var seen = reserved
        var kept: [Int] = []
        var dropped: [String] = []
        for (i, id) in ids.enumerated() {
            if seen.insert(id).inserted {
                kept.append(i)
            } else {
                dropped.append(id)
            }
        }
        return (kept, dropped)
    }

    /// A stored step order is usable when every index is inside the question list and none repeats. A shorter
    /// order is fine (random subsets). Orders stored before the dedup can hold indexes of the longer list.
    public static func isStepOrderValid(_ order: [Int], questionCount: Int) -> Bool {
        guard order.count <= questionCount else { return false }
        var seen = Set<Int>()
        for index in order {
            guard index >= 0, index < questionCount, seen.insert(index).inserted else { return false }
        }
        return true
    }
}
