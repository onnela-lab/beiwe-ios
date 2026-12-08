import BeiweCore
import XCTest

private typealias Exit = AudioRecordingLogic.Exit
private typealias Outcome = AudioRecordingLogic.Outcome

private let realFileBytes: Int64 = 48_000
private let someSeconds = 3.5
private let recorderFileName = "0F8A3C52-91D4-4E7B-A1C6-2B5D9E3F7A10.mp4"

// exits whose outcome depends on file size and seconds only (not save, zero length, initial cancel)
private let keepingExits: [Exit] = [
    .cancelRecording, .cancelRecorded, .cancelPlaying, .reRecord, .recorderFailure, .encodeError,
    .playerInitFailure, .fail,
]

private func outcome(_ exit: Exit, bytes: Int64? = realFileBytes, seconds: Double = someSeconds) -> Outcome {
    return AudioRecordingLogic.outcome(exit: exit, fileSizeBytes: bytes, seconds: seconds)
}

class AudioRecordingLogicTests: XCTestCase {
    // GH87: leaving a take in any state must keep and upload it, not delete it
    func testCancelInEveryStateKeepsTheRecordingAsPartial() {
        AssertEqual(outcome(.cancelRecording), .keepPartial)
        AssertEqual(outcome(.cancelRecorded), .keepPartial)
        AssertEqual(outcome(.cancelPlaying), .keepPartial)
    }

    // cancel before any recording exists has no file, so nothing is uploaded
    func testCancelInInitialStateHasNothingToKeep() {
        AssertEqual(outcome(.cancelInitial, bytes: nil, seconds: 0), .nothingToKeep)
        AssertEqual(outcome(.cancelInitial, bytes: 0, seconds: 0), .nothingToKeep)
    }

    // re-record used to orphan the earlier take in tmp; it is kept as its own partial file (order oFAC30 default)
    func testReRecordKeepsTheEarlierTakeAsPartial() {
        AssertEqual(outcome(.reRecord), .keepPartial)
    }

    // a recorder that fails after writing audio still leaves a usable file the user spoke into
    func testRecorderFailureWithAudioKeepsPartial() {
        AssertEqual(outcome(.recorderFailure), .keepPartial)
    }

    // a recorder failure with nothing written has nothing worth uploading
    func testRecorderFailureWithoutAudioKeepsNothing() {
        AssertEqual(outcome(.recorderFailure, bytes: nil, seconds: 0), .nothingToKeep)
        AssertEqual(outcome(.recorderFailure, bytes: 0, seconds: 2), .nothingToKeep)
    }

    // an encode error after some audio keeps what was written; the app passes currentLength as seconds
    func testEncodeErrorWithAudioKeepsPartial() {
        AssertEqual(outcome(.encodeError), .keepPartial)
        AssertEqual(outcome(.encodeError, bytes: nil, seconds: 1), .nothingToKeep)
    }

    // the player cannot open a finished valid file; the take must still upload
    func testPlayerInitFailureKeepsTheFinishedFile() {
        AssertEqual(outcome(.playerInitFailure), .keepPartial)
    }

    // fail() (mic denied, bad format, recorder init error) leaves no file; a real file would still be kept
    func testFailKeepsOnlyARealFile() {
        AssertEqual(outcome(.fail, bytes: nil, seconds: 0), .nothingToKeep)
        AssertEqual(outcome(.fail, bytes: 0, seconds: 0), .nothingToKeep)
        AssertEqual(outcome(.fail), .keepPartial)
    }

    // shorter than the first timer tick: the recorder reports success with length 0 (DEFAULTED: nothing to keep)
    func testZeroLengthRecordingKeepsNothing() {
        AssertEqual(outcome(.zeroLength), .nothingToKeep)
        AssertEqual(outcome(.zeroLength, seconds: 0), .nothingToKeep)
    }

    // no file or an empty file is never uploaded, whatever the exit
    func testMissingOrEmptyFileKeepsNothing() {
        for exit in keepingExits {
            AssertEqual(outcome(exit, bytes: nil), .nothingToKeep, "\(exit) nil size")
            AssertEqual(outcome(exit, bytes: 0), .nothingToKeep, "\(exit) 0 bytes")
        }
    }

    // zero or negative recorded seconds means no audio, even if the container has header bytes
    func testNoRecordedSecondsKeepsNothing() {
        for exit in keepingExits {
            AssertEqual(outcome(exit, seconds: 0), .nothingToKeep, "\(exit) 0 s")
            AssertEqual(outcome(exit, seconds: -1), .nothingToKeep, "\(exit) negative")
        }
    }

    // Save is the saved path: unchanged, never counted as partial, whatever the file facts say
    func testSaveIsSavedNotPartial() {
        AssertEqual(outcome(.saved), .saved)
        AssertEqual(outcome(.saved, bytes: nil, seconds: 0), .saved)
    }

    // rule 2: only record + Save marks the audio survey done
    func testOnlySaveMarksTheSurveyDone() {
        AssertTrue(AudioRecordingLogic.marksSurveyDone(exit: .saved))
        let others: [Exit] = [.cancelInitial, .zeroLength] + keepingExits
        for exit in others {
            AssertFalse(AudioRecordingLogic.marksSurveyDone(exit: exit), "\(exit)")
        }
    }

    // rule 2: the survey stays listed after every exit but Save, even when a partial file was kept
    func testSurveyStaysListedAfterEveryExitButSave() {
        AssertFalse(AudioRecordingLogic.surveyStaysListed(exit: .saved))
        let others: [Exit] = [.cancelInitial, .zeroLength] + keepingExits
        for exit in others {
            AssertTrue(AudioRecordingLogic.surveyStaysListed(exit: exit), "\(exit)")
        }
    }

    // every exit is covered by the tests above; a new case added to Exit must be decided on purpose
    func testExitListIsComplete() {
        let all: [Exit] = [.cancelInitial, .zeroLength, .saved] + keepingExits
        AssertEqual(Set(all.map { $0.rawValue }).count, 11)
        AssertEqual(Set(all.map { $0.rawValue }), Set(Exit.allCases.map { $0.rawValue }))
    }

    // the exit reason is the msg field of the app event; the backend splits ios_log on commas
    func testExitReasonsAreSafeAppEventText() {
        for exit in Exit.allCases {
            AssertFalse(exit.rawValue.contains(","), exit.rawValue)
            AssertFalse(exit.rawValue.isEmpty)
        }
        AssertEqual(Exit.cancelRecording.rawValue, "cancel_recording")
        AssertEqual(AudioRecordingLogic.partialEventName, "audio_partial_save")
    }

    // rule 3: the recorder's own tmp file (UUID + suffix) left by a crash is deleted at launch
    func testRecorderTmpFilesAreOrphans() {
        AssertTrue(AudioRecordingLogic.isOrphanRecordingName(recorderFileName))
        AssertTrue(AudioRecordingLogic.isOrphanRecordingName("0F8A3C52-91D4-4E7B-A1C6-2B5D9E3F7A10.wav"))
    }

    // a crash during encrypt leaves the storage tmp file; it is an unfinished recording too (DEFAULTED, design note)
    func testUnfinishedEncryptedStorageFileIsAnOrphan() {
        AssertTrue(AudioRecordingLogic.isOrphanRecordingName("abc123_voiceRecording_survey9_1700000000000.mp4"))
        AssertTrue(AudioRecordingLogic.isOrphanRecordingName("abc123_voiceRecording_survey9_1700000000000.wav"))
    }

    // launch cleanup must never touch a finished data file or an unrelated name
    func testOtherNamesAreNotOrphans() {
        let names = [
            "abc123_accel_1700000000000.csv", "abc123_voiceRecording_survey9_1.csv", "x.mp4", "notes.txt", ".DS_Store",
            "0F8A3C52-91D4-4E7B-A1C6-2B5D9E3F7A10", "0F8A3C52-91D4-4E7B-A1C6-2B5D9E3F7A10.mp3", "", "abc_audio_1.mp4",
            "0F8A3C52-91D4-4E7B-A1C6-2B5D9E3F7A10.mp4.tmp", "a/0F8A3C52-91D4-4E7B-A1C6-2B5D9E3F7A10.mp4",
            "abc_voiceRecording_s_1.mp4/x",
        ]
        for name in names {
            AssertFalse(AudioRecordingLogic.isOrphanRecordingName(name), name)
        }
    }

    // pinned: matching is case sensitive like isUploadFileName; recorder names are upper case UUIDs
    func testOrphanMatchIsCaseSensitive() {
        AssertFalse(AudioRecordingLogic.isOrphanRecordingName("0F8A3C52-91D4-4E7B-A1C6-2B5D9E3F7A10.MP4"))
        AssertFalse(AudioRecordingLogic.isOrphanRecordingName("0f8a3c52-91d4-4e7b-a1c6-2b5d9e3f7a10.mp4"))
        AssertFalse(AudioRecordingLogic.isOrphanRecordingName("abc_VOICERECORDING_s_1.mp4"))
    }

    // the cleanup deletes exactly the selected names from a tmp listing, in listing order
    func testOrphanSelectionReturnsOnlyRecordingLeftovers() {
        let listing = [
            "notes.txt", recorderFileName, "abc_accel_1.csv", "abc_voiceRecording_s1_5.mp4", "x.mp4",
            "FFFFFFFF-0000-1111-2222-333333333333.wav",
        ]
        AssertEqual(AudioRecordingLogic.orphanRecordingNames(inListing: listing), [
            recorderFileName, "abc_voiceRecording_s1_5.mp4", "FFFFFFFF-0000-1111-2222-333333333333.wav",
        ])
        AssertEqual(AudioRecordingLogic.orphanRecordingNames(inListing: []), [])
    }
}
