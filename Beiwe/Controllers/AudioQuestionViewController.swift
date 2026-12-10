import AVFoundation
import BeiweCore
import PKHUD
import UIKit

class AudioQuestionViewController: UIViewController, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    enum AudioState {
        case initial
        case recording
        case recorded
        case playing
    }

    var activeSurvey: ActiveSurvey!
    var maxLen: Int = 60
    var recordingSession: AVAudioSession!
    var recorder: AVAudioRecorder?
    var player: AVAudioPlayer?
    var filename: URL?
    var state: AudioState = .initial
    var timer: Timer?
    var currentLength: Double = 0
    var suffix = ".mp4"

    @IBOutlet weak var maxLengthLabel: UILabel!
    @IBOutlet weak var currentLengthLabel: UILabel!
    @IBOutlet weak var promptLabel: UILabel!
    @IBOutlet weak var recordPlayButton: UIButton!
    @IBOutlet weak var reRecordButton: BWButton!
    @IBOutlet weak var saveButton: BWButton!

    override func viewDidLoad() {
        super.viewDidLoad()
        
        // Do any additional setup after loading the view.
        // empty questions (backend default content '[]') or no prompt -> Android's default text; no clinician button on iOS
        self.promptLabel.text = self.activeSurvey.survey?.questions.first?.prompt ?? NSLocalizedString(
            "audio_survey_default_prompt",
            value: "We would like to know how your day is going.  When you are ready, please press \"Record\" and speak for about 2 minutes.  Press \"Stop\" when you are finished. The recording will stop automatically after 4 minutes. Remember, researchers will not review and analyze your data until the end of the study.",
            comment: "Shown on an audio survey whose server content has no prompt")
        
        // sets the ui element for the back button, which says "Study", to "cancel".
        // Used to set to trash can, that is not accessible to a screen reader.
        self.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(self.cancelButton))
        
        StudyManager.sharedInstance.openSurveyId = self.activeSurvey.survey?.surveyId // BS6, cleared in cleanupAndDismiss
        StudyManager.sharedInstance.openSurveyCloser = { [weak self] old, notice in
            guard let self = self, self.activeSurvey === old else { return false }
            self.forceClose(notice)
            return true
        }
        self.reset()
        self.recordingSession = AVAudioSession.sharedInstance()

        do {
            try self.recordingSession.setCategory(AVAudioSession.Category.playAndRecord)
            try self.recordingSession.setActive(true)
            self.recordingSession.requestRecordPermission { [unowned self] (allowed: Bool) in
                DispatchQueue.main.async {
                    if !allowed {
                        self.fail()
                    }
                }
            }
        } catch {
            self.fail()
        }
        self.updateRecordButton()
        self.recorder = nil

        if let study = StudyManager.sharedInstance.currentStudy {
            // Just need to put any old answer in here...
            SurveyLock.with { self.activeSurvey.bwAnswers["A"] = "A" }  // the heartbeat save could be serializing this object
            Recline.shared.save(study)
            log.info("Saved.")
        }
    }

    /// Leaving the screen: stop audio first so the file is finalized, then keep-or-remove the take, then pop.
    /// Only saveButtonPressed marks the survey done; every other exit leaves it listed (GH87).
    func cleanupAndDismiss(exit: AudioRecordingLogic.Exit = .fail) {
        let seconds = max(self.recorder?.currentTime ?? 0, self.currentLength)
        self.recorder?.delegate = nil
        self.player?.delegate = nil
        self.recorder?.stop()
        self.player?.stop()
        self.player = nil
        self.recorder = nil
        self.keepOrRemoveTake(exit: exit, seconds: seconds)
        StudyManager.sharedInstance.openSurveyId = nil
        StudyManager.sharedInstance.openSurveyCloser = nil
        StudyManager.sharedInstance.surveysUpdatedEvent.emit(0)
        self.navigationController?.popViewController(animated: true)
    }

    /// SR3-Q5, CR4: the survey changed under the participant. Main thread. Stops the recorder and discards the take
    /// (cancelInitial = nothing kept, nothing uploaded), then leaves like a cancel; the dialog comes after the pop.
    func forceClose(_ notice: SurveyNotice) {
        AppEventManager.sharedInstance.logAppEvent(
            event: notice == .removed ? "survey closed: removed" : "survey closed: content changed",
            msg: "survey_id: \(self.activeSurvey.survey?.surveyId ?? "")")
        self.cleanupAndDismiss(exit: .cancelInitial)
        if let coordinator = self.navigationController?.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in
                NotificationCenter.default.post(name: .surveyNoticesPending, object: nil)
            }
        } else {
            NotificationCenter.default.post(name: .surveyNoticesPending, object: nil)
        }
    }

    /// Applies AudioRecordingLogic's decision to the current take, then deletes the unencrypted tmp file (never left
    /// readable). Callers stopped the recorder and player first. Drops `filename`.
    func keepOrRemoveTake(exit: AudioRecordingLogic.Exit, seconds: Double) {
        guard let url = self.filename else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        let outcome = AudioRecordingLogic.outcome(exit: exit, fileSizeBytes: size, seconds: seconds)
        if outcome == .keepPartial, let uploadName = self.saveEncryptedAudio(partial: true) {
            AppEventManager.sharedInstance.logAppEvent(
                event: AudioRecordingLogic.partialEventName, msg: exit.rawValue, d1: uploadName, d2: String(seconds))
        }
        try? FileManager.default.removeItem(at: url)
        self.filename = nil
    }

    @objc func cancelButton() {
        let exit: AudioRecordingLogic.Exit
        switch self.state {
        case .initial: exit = .cancelInitial
        case .recording: exit = .cancelRecording
        case .recorded: exit = .cancelRecorded
        case .playing: exit = .cancelPlaying
        }
        self.cleanupAndDismiss(exit: exit)
    }

    func fail() {
        let alertController = UIAlertController(title: NSLocalizedString("recording_alert_title", comment: ""), message: NSLocalizedString("microphone_permission_error", comment: ""), preferredStyle: .alert)

        let OKAction = UIAlertAction(title: NSLocalizedString("ok_button_text", comment: ""), style: .default) { action in
            DispatchQueue.main.async {
                self.cleanupAndDismiss()
            }
        }
        alertController.addAction(OKAction)

        self.present(alertController, animated: true) {
        }
    }

    func updateLengthLabel() {
        self.currentLengthLabel.text = "Length: \(self.currentLength) seconds"
    }

    @objc func recordingTimer() {
        if let recorder = recorder, recorder.currentTime > 0 {
            self.currentLength = round(recorder.currentTime * 10) / 10
            if self.currentLength >= Double(self.maxLen) {
                self.currentLength = Double(self.maxLen)
                if recorder.isRecording {
                    self.resetTimer()
                    recorder.stop()
                }
            }
        }
        self.updateLengthLabel()
    }

    func startRecording() {
        var settings: [String: AnyObject]
        let format = self.activeSurvey.survey?.audioSurveyType ?? "compressed"
        let bitrate = self.activeSurvey.survey?.audioBitrate ?? 64000
        let samplerate = self.activeSurvey.survey?.audioSampleRate ?? 44100

        if format == "compressed" {
            self.suffix = ".mp4"
            settings = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC) as AnyObject,
                // AVEncoderBitRateKey: bitrate,
                AVEncoderBitRatePerChannelKey: bitrate as AnyObject,
                AVSampleRateKey: Double(samplerate) as AnyObject,
                AVNumberOfChannelsKey: 1 as NSNumber,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue as AnyObject,
            ]
        } else if format == "raw" {
            self.suffix = ".wav"
            settings = [
                AVFormatIDKey: Int(kAudioFormatLinearPCM) as AnyObject,
                // AVEncoderBitRateKey: bitrate * 1024,
                AVSampleRateKey: Double(samplerate) as AnyObject,
                AVNumberOfChannelsKey: 1 as NSNumber,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue as AnyObject,
            ]
        } else {
            return self.fail()
        }

        self.filename = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString + self.suffix)

        do {
            // 5
            log.info("Beginning recording")
            self.recorder = try AVAudioRecorder(url: self.filename!, settings: settings)
            self.recorder?.delegate = self
            self.currentLength = 0
            self.state = .recording
            self.updateLengthLabel()
            self.currentLengthLabel.isHidden = false
            self.recorder?.record()
            self.resetTimer()
            self.disableIdleTimer()
            self.timer = Timer.scheduledTimer(timeInterval: 0.1, target: self, selector: #selector(self.recordingTimer), userInfo: nil, repeats: true)
        } catch let error as NSError {
            log.error("Err: \(error)")
            fail()
        }
        self.updateRecordButton()
    }

    func stopRecording() {
        if let recorder = recorder {
            self.resetTimer()
            recorder.stop()
        }
    }

    func playRecording() {
        if let player = player {
            self.state = .playing
            player.play()
            self.updateRecordButton()
        }
    }

    func stopPlaying() {
        if let player = player {
            self.state = .recorded
            player.stop()
            player.currentTime = 0.0
            self.updateRecordButton()
        }
    }

    @IBAction func recordCancelPressed(_ sender: AnyObject) {
        switch self.state {
        case .initial:
            self.startRecording()
        case .recording:
            self.stopRecording()
        case .recorded:
            self.playRecording()
        case .playing:
            self.stopPlaying()
        }
    }

    /// Encrypts the tmp take into the upload dir; returns the upload file name (nil only for a partial with an unreadable file).
    @discardableResult
    func saveEncryptedAudio(partial: Bool = false) -> String? {
        let study = StudyManager.sharedInstance.currentStudy!  // There's a study. excellent use of optionals here, really. 🙄
        
        // deal with file, name the file.
        var fileHandle: FileHandle
        do {
            fileHandle = try FileHandle(forReadingFrom: self.filename!)
        } catch {
            if partial {
                log.error("Could not open partial audio file: \(error)")
                return nil
            }
            fatalError("Could not open file for reading?? \(error)")
        }
        let surveyId = self.activeSurvey.survey?.surveyId
        let name = "voiceRecording" + "_" + surveyId!
        let encFile = DataStorageManager.sharedInstance.createEncryptedFile(type: name, suffix: self.suffix)
        
        // open the file, write the file, close the file, close the file but different
        encFile.open()
        self.writeEncryptedData(fileHandle, encFile: encFile)
        encFile.close()
        fileHandle.closeFile()
        return encFile.eventualFilename.lastPathComponent
    }
    
    func writeEncryptedData(_ handle: FileHandle, encFile: EncryptedStorage) {
        var data: Data = handle.readDataToEndOfFile()
        while data.count > 0 {
            encFile.write(data as NSData, writeLen: data.count)
            data = handle.readDataToEndOfFile()
        }
        /* We're done... */
        AppEventManager.sharedInstance.logAppEvent(event: "audio_save_closing", msg: "Closing audio file", d1: encFile.eventualFilename.lastPathComponent)
    }

    @IBAction func saveButtonPressed(_ sender: AnyObject) {
        PKHUD.sharedHUD.dimsBackground = true
        PKHUD.sharedHUD.userInteractionOnUnderlyingViewsEnabled = false

        HUD.show(.labeledProgress(title: "Saving", subtitle: ""))
        AppEventManager.sharedInstance.logAppEvent(event: "audio_save", msg: "Save audio pressed")
        
        // this used to be in a promise structure with a catch clause, now it is syncronous code and doesn't actually have throw clauses
        do {
            self.saveEncryptedAudio()
            if let surveyId = self.activeSurvey.survey?.surveyId {
                StudyManager.sharedInstance.logIfActiveSurveyReplaced(surveyId: surveyId, finishing: self.activeSurvey)
            }
            SurveyLock.with { self.activeSurvey.isComplete = true }
            StudyManager.sharedInstance.updateActiveSurveys(true)
            HUD.flash(.success, delay: 0.5)
            StudyManager.sharedInstance.currentStudy?.submittedAudioSurveys =
                (StudyManager.sharedInstance.currentStudy?.submittedAudioSurveys ?? 0) + 1
            self.cleanupAndDismiss(exit: .saved)
        } catch {
            // IDE should say that this is unreachable.
            AppEventManager.sharedInstance.logAppEvent(event: "audio_save_fail", msg: "Save audio failed", d1: String(describing: error))
            // HUD.flash is not visible to screen readers - not reachable code, don't care
            HUD.flash(.labeledError(title: NSLocalizedString("audio_survey_error_saving_title", comment: ""), subtitle: NSLocalizedString("audio_survey_error_saving_text", comment: "")), delay: 2.0) { finished in
                self.cleanupAndDismiss(exit: .saved)
            }
        }
    }

    func updateRecordButton() {
        /*
         var imageName: String;
         switch(state) {
         case .Initial:
             imageName = "record"
         case .Playing, .Recording:
             imageName = "stop"
         case .Recorded:
             imageName = "play"
         }

         let image = UIImage(named: imageName)
         recordPlayButton.setImage(image, forState: .Highlighted)
         recordPlayButton.setImage(image, forState: .Normal)
         recordPlayButton.setImage(image, forState: .Disabled)
         */
        var text: String
        switch self.state {
        case .initial:
            text = NSLocalizedString("audio_survey_record_button", comment: "")
        case .playing, .recording:
            text = NSLocalizedString("audio_survey_stop_button", comment: "")
        case .recorded:
            text = NSLocalizedString("audio_survey_play_button", comment: "")
        }
        self.recordPlayButton.setTitle(text, for: .highlighted)
        self.recordPlayButton.setTitle(text, for: UIControl.State())
        self.recordPlayButton.setTitle(text, for: .disabled)
    }

    func resetTimer() {
        if let timer = timer {
            timer.invalidate()
            self.timer = nil
        }
    }

    func reset() {
        self.resetTimer()
        self.filename = nil
        self.player = nil
        self.recorder = nil
        self.state = .initial
        // saveButton.enabled = false
        self.saveButton.isHidden = true
        self.reRecordButton.isHidden = true
        self.maxLen = StudyManager.sharedInstance.currentStudy?.studySettings?.voiceRecordingMaxLengthSeconds ?? 60
        // maxLen = 5
        self.maxLengthLabel.text = "Maximum length \(self.maxLen) seconds"
        self.currentLengthLabel.isHidden = true
        self.updateRecordButton()
    }

    @IBAction func reRecordButtonPressed(_ sender: AnyObject) {
        // only shown in .recorded/.playing: recorder is nil and the earlier take is a finished file, kept as a partial
        self.player?.stop()
        self.keepOrRemoveTake(exit: .reRecord, seconds: self.currentLength)
        self.reset()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        // Dispose of any resources that can be recreated.
    }

    func enableIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func disableIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        log.debug("recording finished, success: \(flag), len: \(self.currentLength)")
        self.resetTimer()
        self.enableIdleTimer()
        if flag && self.currentLength > 0.0 {
            self.recorder = nil
            self.state = .recorded
            // saveButton.enabled = true
            self.saveButton.isHidden = false
            self.reRecordButton.isHidden = false
            do {
                self.player = try AVAudioPlayer(contentsOf: self.filename!)
                self.player?.delegate = self
            } catch {
                self.keepOrRemoveTake(exit: .playerInitFailure, seconds: self.currentLength)
                self.reset()
            }
            self.updateRecordButton()
        } else {
            // flag true with length 0: stopped before the first timer tick, nothing to keep
            self.keepOrRemoveTake(exit: flag ? .zeroLength : .recorderFailure, seconds: self.currentLength)
            self.reset()
        }
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        log.error("Error received in audio recorded: \(String(describing: error))")
        self.enableIdleTimer()
        self.resetTimer()
        // currentTime reads 0 after stop(), take it first
        let seconds = max(self.recorder?.currentTime ?? 0, self.currentLength)
        self.recorder?.delegate = nil
        self.recorder?.stop()
        self.keepOrRemoveTake(exit: .encodeError, seconds: seconds)
        self.reset()
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if self.state == .playing {
            self.state = .recorded
            self.updateRecordButton()
        }
    }
    
    /*
     // MARK: - Navigation

     // In a storyboard-based application, you will often want to do a little preparation before navigation
     override func prepareForSegue(segue: UIStoryboardSegue, sender: AnyObject?) {
         // Get the new view controller using segue.destinationViewController.
         // Pass the selected object to the new view controller.
     }
     */
}

/// Crash leftovers (GH87): an unfinished recording in the temp dir is deleted at the next launch. Temp dir only, so a
/// partial already moved to uploaddata/ is never touched.
enum AudioRecordingCleanup {
    static func removeOrphans(launchedAt: Date) {
        BACKGROUND_DEVICE_INFO_QUEUE.async {
            let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path)) ?? []
            var removed = 0
            LEFT_BEHIND_FILES_LOCK.lock()
            let waiting = LEFT_BEHIND_FILES  // finished recordings waiting for a move retry (BU2)
            LEFT_BEHIND_FILES_LOCK.unlock()
            for name in AudioRecordingLogic.orphanRecordingNames(inListing: names, waitingForMove: waiting) {
                let url = tmp.appendingPathComponent(name)
                // belt and braces: anything made by this process is not a leftover
                let made = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
                if let made = made, made >= launchedAt { continue }
                if (try? FileManager.default.removeItem(at: url)) != nil { removed += 1 }
            }
            if removed > 0 { log.info("Removed \(removed) unfinished audio recording(s) left by a crash.") }
        }
    }
}

// Helper function inserted by Swift 4.2 migrator.
fileprivate func convertFromAVAudioSessionCategory(_ input: AVAudioSession.Category) -> String {
    return input.rawValue
}
