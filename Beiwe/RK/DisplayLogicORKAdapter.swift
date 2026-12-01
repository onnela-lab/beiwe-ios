import BeiweCore
import ResearchKit

// Forwarding only: the display-logic rules live in BeiweCore. Keep these one-liners, nothing here is unit tested.

extension ORKTaskResult: LogicTaskResult {
    public func logicStepResult(forStepIdentifier identifier: String) -> LogicStepResult? {
        return stepResult(forStepIdentifier: identifier)
    }
}

extension ORKStepResult: LogicStepResult {
    public var logicResults: [Any]? { return results }
}

extension ORKChoiceQuestionResult: LogicChoiceResult {
    public var logicChoiceAnswers: [Any]? { return choiceAnswers }
}

extension ORKScaleQuestionResult: LogicScaleResult {
    public var logicScaleAnswer: NSNumber? { return scaleAnswer }
}

extension ORKQuestionResult: LogicQuestionResult {
    public var logicAnswer: Any? { return answer }
}
