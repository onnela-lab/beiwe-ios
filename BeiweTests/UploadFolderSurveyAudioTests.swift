import XCTest
@testable import Beiwe2

// P5 layer 2, survey and audio streams.
// Survey answers and timings go through a real TrackingSurveyPresenter built without a screen (it needs a UI parent
// only to present; `closeSurvey` / `forceClose` skip the dismissal when `parent` is nil). Audio is written through
// `createEncryptedFile` -> `open` -> `write` -> `close`, the calls `saveEncryptedAudio` makes; no microphone, no screen.

final class UploadFolderSurveyAudioTests: UploadFolderTestCase {
    private var surveyId: String { StressStudy.surveyId("basic") }

    /// A presenter for the seeded always-available survey, built as the survey screen builds it.
    private func makePresenter() throws -> TrackingSurveyPresenter {
        let study = UploadStudy.seed(activeKeys: ["basic"])
        let active = try XCTUnwrap(study.activeSurveys[surveyId], "seeded active survey missing")
        let survey = try XCTUnwrap(active.survey)
        return TrackingSurveyPresenter(surveyId: surveyId, activeSurvey: active, survey: survey)
    }

    // MARK: survey answers

    func testSurveyAnswersFileReachesUploadFolder() throws {
        let presenter = try makePresenter()
        presenter.finalizeSurveyAnswers()
        let name = try XCTUnwrap(assertLanded(stream: "surveyAnswers", surveyId: surveyId))
        // the presenter built its timings store too, but no row was written: no timings file exists
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name])
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [])
        let lines = csvLines(name)
        XCTAssertEqual(lines.first, TrackingSurveyPresenter.headers.joined(separator: ","))
        XCTAssertGreaterThan(lines.count, 1, "no answer rows: \(lines)")
    }

    // MARK: survey timings

    func testSurveyTimingsFileReachesUploadFolderOnCloseSurvey() throws {
        let presenter = try makePresenter()
        presenter.addTimingsEvent("Survey first rendered", question: nil)
        presenter.closeSurvey()
        try assertTimings(expectedEvent: "Survey first rendered")
    }

    func testSurveyTimingsFileReachesUploadFolderOnForceClose() throws {
        let presenter = try makePresenter()
        presenter.addTimingsEvent("Survey first rendered", question: nil)
        presenter.forceClose(.removed)
        try assertTimings(expectedEvent: "Survey first rendered")
        // a force-closed survey writes no answers
        presenter.finalizeSurveyAnswers()
        XCTAssertEqual(UploadFolders.files(UploadFolders.upload, stream: "surveyAnswers", surveyId: surveyId), [])
    }

    private func assertTimings(expectedEvent: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let name = try XCTUnwrap(assertLanded(stream: "surveyTimings", surveyId: surveyId, file: file, line: line),
                                 file: file, line: line)
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name], file: file, line: line)
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [], file: file, line: line)
        let lines = csvLines(name, file: file, line: line)
        XCTAssertEqual(lines.first, TrackingSurveyPresenter.timingsHeaders.joined(separator: ","), file: file, line: line)
        XCTAssertTrue(lines.last?.hasSuffix(expectedEvent) == true, "event row missing: \(lines)", file: file, line: line)
    }

    // MARK: audio

    func testAudioFileReachesUploadFolderAndTempIsEmpty() throws {
        UploadStudy.seed()
        let audio = Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let type = "voiceRecording_" + surveyId
        let encFile = DataStorageManager.sharedInstance.createEncryptedFile(type: type, suffix: ".mp4")
        encFile.open()
        XCTAssertTrue(FileManager.default.fileExists(atPath: encFile.filename.path), "encrypted file lives in the temp dir while open")
        encFile.write(audio as NSData, writeLen: audio.count)  // one write: a stream cryptor takes exactly one
        encFile.close()

        let name = try XCTUnwrap(assertLanded(stream: "voiceRecording", surveyId: surveyId, ext: "mp4"))
        XCTAssertEqual(name, encFile.eventualFilename.lastPathComponent)
        XCTAssertEqual(UploadFolders.names(UploadFolders.upload), [name])
        XCTAssertEqual(UploadFolders.names(UploadFolders.current), [], "audio never touches currentdata/")
        XCTAssertEqual(UploadFolders.tempNames(), [], "nothing left in the temp dir")
        let plain = try backendDecryptFile(Data(contentsOf: UploadFolders.upload.appendingPathComponent(name)),
                                           privateKey: UploadRsa.privateKey)
        XCTAssertEqual(plain, audio, "the backend decrypts the recording back to the bytes that were written")
    }

    func testWavAudioFileReachesUploadFolder() throws {
        UploadStudy.seed()
        let type = "voiceRecording_" + surveyId
        let encFile = DataStorageManager.sharedInstance.createEncryptedFile(type: type, suffix: ".wav")
        encFile.open()
        encFile.write(Data(repeating: 7, count: 100) as NSData, writeLen: 100)
        encFile.close()
        assertLanded(stream: "voiceRecording", surveyId: surveyId, ext: "wav")
    }
}
