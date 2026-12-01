import BeiweCore
import XCTest

private func outcome(ok: Bool = true, status: Int? = 200, body: String? = "upload successful", error: String = "timeout") -> UploadAttemptOutcome {
    return StudyManagerLogic.uploadAttemptOutcome(requestSucceeded: ok, statusCode: status, body: body, errorDescription: error, filename: "f.csv")
}

class UploadAttemptOutcomeTests: XCTestCase {
    // 200 is the only answer the server gives for a stored file; the caller deletes the file on it
    func testStatus200IsUploaded() {
        AssertEqual(outcome(), .uploaded(bodyMessage: "upload successful"))
    }

    // any 2xx counts as stored, the range is 200..<300
    func testTheWholeTwoHundredRangeIsUploaded() {
        AssertEqual(outcome(status: 299), .uploaded(bodyMessage: "upload successful"))
        AssertEqual(outcome(status: 204, body: nil), .uploaded(bodyMessage: "(no message)"))
    }

    // an empty body is logged as "(no message)" so the log column is never blank
    func testEmptyBodyBecomesNoMessage() {
        AssertEqual(outcome(body: ""), .uploaded(bodyMessage: "(no message)"))
    }

    // non-2xx keeps the file for retry, and the text carries status, file and body for the ios_log event
    func testBadStatusCodeIsAFailureWithTheServerMessage() {
        AssertEqual(outcome(status: 500, body: "oops"), .failed(errorMessage: "bad statuscode: 500 for file f.csv with message 'oops'"))
        AssertEqual(outcome(status: 199, body: nil), .failed(errorMessage: "bad statuscode: 199 for file f.csv with message '(no message)'"))
        AssertEqual(outcome(status: 300, body: ""), .failed(errorMessage: "bad statuscode: 300 for file f.csv with message '(no message)'"))
    }

    // a transport failure (timeout, offline) fails with the error text, whatever status or body came along
    func testTransportFailureIsAFailureWithTheErrorText() {
        AssertEqual(outcome(ok: false, status: 200, body: "x", error: "Optional(timed out)"),
                    .failed(errorMessage: "upload ERROR: Optional(timed out) for file f.csv"))
    }

    // the request succeeded but no HTTP status came back; treated as a failure, not as an upload
    func testMissingStatusCodeIsAFailure() {
        AssertEqual(outcome(status: nil), .failed(errorMessage: "upload failed - not a status code or other .failure case? for file f.csv"))
    }
}
