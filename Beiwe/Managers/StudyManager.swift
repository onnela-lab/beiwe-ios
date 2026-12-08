import Alamofire
import BeiweCore
import EmitterKit
import FirebaseCore
import FirebaseInstallations
import FirebaseMessaging
import Foundation
import ObjectMapper
import Reachability
import Sentry
import SwiftyRSA

extension Notification.Name {
    /// SR3/CR4: `pendingSurveyNotices` has a new entry; the main screen shows it when it can.
    static let surveyNoticesPending = Notification.Name("org.beiwe.surveyNoticesPending")
}

/// Contains all sorts of miiscellaneous study related functionality - this is badly factored and should be refactored into classes that contain their own well-defirned things
class StudyManager {
    static let sharedInstance = StudyManager() // singleton reference
    // General code assets
    
    let appDelegate = UIApplication.shared.delegate as! AppDelegate
    let calendar = Calendar.current
    
    // Really critical app components
    // read from main, HEARTBEAT_QUEUE and background queues, written by stop/loadDefaultStudy: the lock covers only
    // the reference get/set and is never held across a call. Own lock, not SurveyLock (that one covers survey state).
    private let currentStudyLock = NSLock()
    private var _currentStudy: Study?
    var currentStudy: Study? {
        get {
            currentStudyLock.lock()
            defer { currentStudyLock.unlock() }
            return _currentStudy
        }
        set {
            currentStudyLock.lock()
            defer { currentStudyLock.unlock() }
            _currentStudy = newValue
        }
    }
    /// BS6: id of the survey open on screen, so a push for it keeps the object the presenter holds.
    /// Read and written under SurveyLock. Memory only, never saved: a killed app has nothing open.
    private var _openSurveyId: String?
    var openSurveyId: String? {
        get { SurveyLock.with { _openSurveyId } }
        set { SurveyLock.with { _openSurveyId = newValue } }
    }
    /// SR3/CR4: the open survey screen registers a closer; it closes only when it still holds `old` (never a newer object
    /// opened for the same id). Main thread only. Returns true when it closed.
    var openSurveyCloser: ((ActiveSurvey, SurveyNotice) -> Bool)?
    /// Force-close requests queued under SurveyLock by the survey refresh; delivered to main by `deliverForceCloseRequests`.
    private var forceCloseRequests: [(old: ActiveSurvey, notice: SurveyNotice)] = []
    /// Dialogs waiting for the survey screen to be gone and the app in the foreground. Main thread only.
    var pendingSurveyNotices: [SurveyNotice] = []
    
    /// Call under SurveyLock, right after `old` was replaced or removed. No-op unless `old` is open and not submitted.
    private func requestForceCloseIfOpen(_ old: ActiveSurvey, surveyId: String, notice: SurveyNotice) {
        guard self.openSurveyId == surveyId, !old.isComplete else { return }
        self.forceCloseRequests.append((old: old, notice: notice))
    }
    
    #if UITEST_SEEDING
    /// UI-test seam (Debug2 only), see AppDelegate.handleSurveyNotification: the same state a successful survey download
    /// leaves (study.surveys replaced and saved); the refresh that follows every push then sees the change.
    func uitestReplaceSurveys(json: String) {
        guard let study = currentStudy, let surveys = Mapper<Survey>().mapArray(JSONString: json) else { return }
        SurveyLock.with { study.surveys = surveys }
        Recline.shared.save(study)
    }
    #endif
    
    /// Runs after the survey refresh released SurveyLock: on main, close the survey screen, then queue the dialog.
    /// The dialog is never shown here (lock-free, and only once the survey screen is gone).
    func deliverForceCloseRequests() {
        let requests = SurveyLock.with { () -> [(old: ActiveSurvey, notice: SurveyNotice)] in
            let taken = self.forceCloseRequests
            self.forceCloseRequests = []
            return taken
        }
        if requests.isEmpty { return }
        DispatchQueue.main.async {
            for request in requests {
                guard let closer = self.openSurveyCloser, closer(request.old, request.notice) else { continue }
                self.pendingSurveyNotices = StudyManagerLogic.enqueueNotice(self.pendingSurveyNotices, request.notice)
            }
            NotificationCenter.default.post(name: .surveyNoticesPending, object: nil)
        }
    }
    
    /// BS6 safety net for the finish paths: the stored object should be the one being finished. If not, log it; the
    /// caller still writes its answers.
    func logIfActiveSurveyReplaced(surveyId: String, finishing: ActiveSurvey) {
        let stored = SurveyLock.with { self.currentStudy?.activeSurveys[surveyId] }
        if stored !== finishing {
            AppEventManager.sharedInstance.logAppEvent(
                event: "survey finished on replaced object", msg: "survey_id: \(surveyId)",
                d1: stored == nil ? "no stored survey" : "stored survey is a different object")
        }
    }
    var timerManager: TimerManager = TimerManager()
    var gpsManager: GPSManager? // gps manager is slightly special because we use it to keep the app open in the background
    
    // the participant's RSA key
    // TODO: refactor keyRef to be the PublicKey object, we are reinstantiating it in Crppto
    private var publicKey: PublicKey?
    private var keyRef: SecKey?
    
    // State tracking variables
    var sensorsStartedEver = false
    var heartbeatTimer: DispatchSourceTimer?
    let surveysUpdatedEvent: EmitterKit.Event<Int> = EmitterKit.Event<Int>() // I don't know what this is. sometimes we emit events, like when closing a survey
    // read by AppDelegate.firebaseLoop (1 s poll, background queue) and setupSentryTags, written by
    // loadDefaultStudy / stop(): the lock covers only the Bool get/set (a caller's sleep or call is outside it).
    private static let realStudyLoadedLock = NSLock()
    private static var _realStudyLoaded = false
    static var real_study_loaded: Bool {
        get {
            realStudyLoadedLock.lock()
            defer { realStudyLoadedLock.unlock() }
            return _realStudyLoaded
        }
        set {
            realStudyLoadedLock.lock()
            defer { realStudyLoadedLock.unlock() }
            _realStudyLoaded = newValue
        }
    }
    
    var isStudyLoaded: Bool { // returns true if self.currentStudy is populated
        return self.currentStudy != nil
    }
    
    // Common getters
    
    /// the public key used to encrypt the encryption key
    func getSecKey() -> SecKey {
        if let keyRef = self.keyRef {
            return keyRef
        }
        fatalError("studymanager.keyRef was nil.")
    }
    
    /// getters, mutators all the ids of active surveys - not used (anymore?
    func getActuallyActiveSurveyIds() -> [String] {
        guard let study = self.currentStudy else {
            return []
        }
        // completed active surveys are not "actually active"
        SurveyLock.lock(); defer { SurveyLock.unlock() }  // setDefaultParameters calls this off main
        var activeSurveyIds: [String] = []
        for (survey_id, active_survey) in study.activeSurveys where active_survey.isComplete == false {
            activeSurveyIds.append(survey_id)
        }
        return activeSurveyIds
    }
    
    /// iterates over all the surveys IN THE DATABASE, gives you survey ids
    func getAllSurveyIds() -> [String] {
        guard let study = self.currentStudy else {
            return []
        }
        var allSurveyIds: [String] = []
        SurveyLock.lock(); defer { SurveyLock.unlock() }
        for survey in study.surveys where survey.surveyId != nil { // this comes from a mappable in RecLine
            allSurveyIds.append(survey.surveyId!)
        }
        return allSurveyIds
    }
    
    /// saves study data....?
    /// FIXME: I need to work out what these emmitters are
    func emit_survey_updates_save_study_data() {
        guard let study = self.currentStudy else {
            return
        }
        // print("emit_survey_updates_save_study_data got called")
        self.surveysUpdatedEvent.emit(0) // what is this?
        Recline.shared.save(study)
    }
    
    //##############################################################################################
    ///////////////////////////////////// Setup and UnSetup ////////////////////////////////////////
    //##############################################################################################
    
    func loadDefaultStudy() {
        defer { AppDelegate.sharedInstance().setupSentryTags() } // tags don't survive relaunch
        self.currentStudy = nil
        self.gpsManager = nil // this seems like a bug waiting to happen
        let studies: [Study] = Recline.shared.queryAll() // its a list of studies
        if studies.count > 1 {
            log.warning("Multiple Studies: \(studies)") // should we now error on this??
        }
        if studies.count < 1 {
            return // participant not registered.
        }
        self.currentStudy = studies[0]
        StudyManager.real_study_loaded = true
        self.updateActiveSurveys()
    }
    
    private static var launchUploadCheckDone = false

    /// BDU1/BDU2: called on main by the first scene connect of the process (AppDelegate.sceneDidCreateWindow), once
    /// per process: the first call uses the flag up whatever it decides, so a later foreground entry or a
    /// registration adds no pass. UIApplication.applicationState cannot tell the launch kinds apart (it is
    /// .background at didFinishLaunching under the scene lifecycle, also for a user launch), so: a scene that
    /// connects within `launchForegroundWindowSeconds` of the launch is a user launch; BGTask / silent push /
    /// location launches have no scene until the user opens the app later. In memory, the first tick's pass saves
    /// the new schedule.
    func makeUploadDueOnForegroundLaunch(secondsSinceLaunch: TimeInterval) {
        let done = StudyManager.launchUploadCheckDone
        StudyManager.launchUploadCheckDone = true
        guard let study = self.currentStudy else { return }
        study.nextUploadCheck = StudyManagerLogic.uploadCheckForLaunch(
            stored: study.nextUploadCheck, now: Int64(Date().timeIntervalSince1970), launchPassDone: done,
            launchedInBackground: StudyManagerLogic.launchedInBackground(secondsSinceLaunch: secondsSinceLaunch))
    }

    /// pretty much an initializer for data services, for some reason gpsManager is the test if we are already initialized
    func startStudyDataServices() {
        // if there is no study return immediately (this should probably throw an error, such an app state is too invalid to support)
        if !self.isStudyLoaded {
            return
        }
        self.setApiCredentials()
        DataStorageManager.sharedInstance.dataStorageManagerInit()
        self.prepareDataServices() // prepareDataServices was 90% of the function body
        NotificationCenter.default.addObserver(self, selector: #selector(self.reachabilityChanged), name: .networkBecameAvailable, object: nil)
        
        self.setupHeartbeatOnDispatchQueue()
    }
    
    /// Offsets are made lazily so fuzzing turned on after registration still fuzzes; also runs on a settings change
    private func applyGpsFuzzOffsets(fuzzOn: Bool) {
        guard let study = self.currentStudy else { return }
        let offsets = GPSManagerLogic.ensureGpsFuzzOffsets(lat: study.fuzzGpsLatitudeOffset, lng: study.fuzzGpsLongitudeOffset, fuzzOn: fuzzOn)
        if offsets.generated {
            study.fuzzGpsLatitudeOffset = offsets.lat
            study.fuzzGpsLongitudeOffset = offsets.lng
            Recline.shared.save(study)
        }
        self.gpsManager?.fuzzGpsLatitudeOffset = offsets.lat
        self.gpsManager?.fuzzGpsLongitudeOffset = offsets.lng
    }
    
    /// ACTUAL initialization - initializes the weirdly complex self.gpsManager and everything else
    private func prepareDataServices() {
        // current study and study settings are null of course
        guard let studySettings: StudySettings = self.currentStudy?.studySettings else {
            return // this should probably be a crash...
        }
        
        if self.sensorsStartedEver {
            self.timerManager.clearServicesTimer()
            self.timerManager.stop_all_services() // it's a little weird but the Timers actually holds the list of data services
            self.timerManager.clear()
        }
        
        DataStorageManager.sharedInstance.ensureDirectoriesExist() // required on first run
        
        // There may be files in the current data directory, this should only happen if the app crashed,
        // move those files to the upload directory where the backend can identify if they have any data
        // and will tell the app to delete them.
        DataStorageManager.sharedInstance.moveUnknownJunkToUpload()
        
        // GPS, Check if gps fuzzing is enabled for currentStudy
        self.gpsManager = GPSManager()
        self.gpsManager?.enableGpsFuzzing = studySettings.fuzzGps ? true : false
        self.applyGpsFuzzOffsets(fuzzOn: studySettings.fuzzGps)
        
        // iOS Log (app events)
        self.timerManager.addDataService(AppEventManager.sharedInstance)
        
        // every sensor, which for unfathomable reasons are contained inside the gps manager, activate them
        if studySettings.gps && studySettings.gpsOnDurationSeconds > 0 {
            self.timerManager.addDataService(on_duration: studySettings.gpsOnDurationSeconds, off_duration: studySettings.gpsOffDurationSeconds, dataService: self.gpsManager!)
        }
        if studySettings.accelerometer && studySettings.accelerometerOnDurationSeconds > 0 {
            self.timerManager.addDataService(on_duration: studySettings.accelerometerOnDurationSeconds, off_duration: studySettings.accelerometerOffDurationSeconds, dataService: AccelerometerManager())
        }
        if studySettings.powerState {
            self.timerManager.addDataService(PowerStateManager())
        }
        if studySettings.proximity {
            self.timerManager.addDataService(ProximityManager())
        }
        if studySettings.reachability {
            self.timerManager.addDataService(ReachabilityManager())
        }
        if studySettings.gyro && studySettings.gyroOnDurationSeconds > 0 {
            self.timerManager.addDataService(on_duration: studySettings.gyroOnDurationSeconds, off_duration: studySettings.gyroOffDurationSeconds, dataService: GyroManager())
        }
        if studySettings.magnetometer && studySettings.magnetometerOnDurationSeconds > 0 {
            self.timerManager.addDataService(on_duration: studySettings.magnetometerOnDurationSeconds, off_duration: studySettings.magnetometerOffDurationSeconds, dataService: MagnetometerManager())
        }
        if studySettings.motion && studySettings.motionOnDurationSeconds > 0 {
            self.timerManager.addDataService(on_duration: studySettings.motionOnDurationSeconds, off_duration: studySettings.motionOffDurationSeconds, dataService: DeviceMotionManager())
        }
        
        self.gpsManager!.startGps()
        self.timerManager.start()
        self.sensorsStartedEver = true
    }
    
    //##############################################################################################
    /////////////////////////////////// Active Survey State Logic //////////////////////////////////
    //##############################################################################################
    
    /// updates the list of surveys in the app ui based on the study timers,
    /// updates the badge count, submits completed surveys, and updates the relevant survey timer.
    /// Called from, AudioQuestionsViewController.saveButtonPressed, StudyManager.checkSurveys,
    ///  and inside TrackingSurveyPresenter when the survey is completed.
    func updateActiveSurveys(_ forceSave: Bool = false) {
        guard currentStudy != nil else {
            return
        }
        printTimer("updateActiveSurveys, forceSave: \(forceSave)")
        // logic that refreshes survey list
        let activeSurveysModified_1 = self.clear_out_completed_surveys()
        let activeSurveysModified_2 = self.ensure_always_and_trigger_surveys()
        let activeSurveysModified_3 = self.remove_deleted_surveys()
        let activeSurveysModified_4 = self.update_any_changed_active_surveys() // should go last
        self.updateBadgerCount()
        
        // CR3: a replaced or snapshot-updated survey must reach the button list and the database
        if activeSurveysModified_1 || activeSurveysModified_2 || activeSurveysModified_3 || activeSurveysModified_4 || forceSave {
            self.emit_survey_updates_save_study_data()
        }
        self.deliverForceCloseRequests()  // SR3/CR4, after the lock is released
    }
    
    /// Removes completed surveys from study.activeSurveys, resets completed always-available
    /// surveys, implements magic (OBSCURE, it's not great) logic for trigger-on-download surveys.
    func clear_out_completed_surveys() -> Bool {
        guard let study = currentStudy else {
            return false
        }
        printTimer("clear_out_completed_surveys")
        SurveyLock.lock(); defer { SurveyLock.unlock() }
        // For all active surveys that aren't complete, but have expired, submit them. (id is a string)
        var surveyDataModified = false
        var surveys_to_remove = [String]()
        // the reason for this != nill case has been lost to time.
        for activeSurvey in study.activeSurveys.values where activeSurvey.survey != nil {
            // case: always available survey
            // reset the survey, behavior if we don't is the survey stays in the "done" stage
            // you can't retake it. (It loads the survey to the done page, which will resave a
            // new version of the data in a file.)
            // THIS IS ALSO THE OBSCURE LOCATION WHERE WE HANDLE A CRITICAL DETAIL OF TRIGGER
            // ON FIRST DOWNLOAD SURVEYS.
            // To make trigger on first download surveys not identical in behavior to always-
            // available surveys we ... never remove them from the active surveys list.
            // Yup, that's how we implement them. It's Terrible.
            switch StudyManagerLogic.completedSurveyAction(
                isComplete: activeSurvey.isComplete,
                alwaysAvailable: activeSurvey.survey!.alwaysAvailable,
                triggerOnFirstDownload: activeSurvey.survey!.triggerOnFirstDownload
            ) {
            case .resetForRetake:
                activeSurvey.reset(activeSurvey.survey!)
                surveyDataModified = true
            case .removeFromActiveSurveys:
                surveys_to_remove.append(activeSurvey.survey!.surveyId!)
                surveyDataModified = true
            case .keepAsIs:
                break
            }
        }
        
        // delete them (don't mutate the list you are iterating over)
        for surveyId in surveys_to_remove {
            study.activeSurveys.removeValue(forKey: surveyId)
        }
        return surveyDataModified
    }
    
    /// Checks the database for surveys that should exist, removes active surveys that
    /// are not in that list.
    // FIXME: This does not do anything if surveys are not removed from the database
    // when the app checks for new surveys. NEED TO TEST.
    func remove_deleted_surveys() -> Bool {
        guard let study = self.currentStudy else {
            return false
        }
        printTimer("remove_deleted_surveys")
        SurveyLock.lock(); defer { SurveyLock.unlock() }
        var surveyDataModified = false
        let allSurveyIds = self.getAllSurveyIds() // from the database
        // if the survey no longer exists in the database, remove it
        for surveyId in StudyManagerLogic.deletedActiveSurveyIds(activeSurveyIds: Array(study.activeSurveys.keys), existingSurveyIds: allSurveyIds) {
            // CR4: an open survey is force-closed with the removal dialog; its saved state goes with the object
            if let old = study.activeSurveys.removeValue(forKey: surveyId) {
                self.requestForceCloseIfOpen(old, surveyId: surveyId, notice: .removed)
            }
            surveyDataModified = true
        }
        return surveyDataModified
    }
    
    /// 1) These ActiveSurveys in study.activeSurveys are _persistent objects_, they are restored
    ///     when the app is reopened. They are ~never removed.
    /// 2) AlwaysAvailable surveys _do not get disabled_ over in `clear_out_completed_surveys`.
    /// 3) triggerOnFirstDownload surveys don't get unloaded, they just don't get reactivated.
    ///     over in over in `clear_out_completed_surveys`
    func ensure_always_and_trigger_surveys() -> Bool {
        guard let study = self.currentStudy else {
            return false
        }
        printTimer("ensure_always_and_trigger_surveys")
        SurveyLock.lock(); defer { SurveyLock.unlock() }
        
        var surveyDataModified = false
        // for each survey, check on its availability, insert (and forcibly overwrite data)
        for survey in study.surveys {
            // If a survey does not have a surveyId... I don't even know, but kill it
            if let survey_id = survey.surveyId {
                // we only care about trigger and always available surveys here
                if !(survey.triggerOnFirstDownload || survey.alwaysAvailable) {
                    // printTimer("ensure_always_and_trigger_surveys - skipping survey '\(survey.name)', it is not trigger or always available.")
                    continue
                }
                
                // not stored yet: insert. Stored: CR3 (content change replaces, anything else updates the snapshot only;
                // a finished trigger-only survey stays finished, BS4), see applyDownloadedSurvey.
                if let existing = study.activeSurveys[survey_id] {
                    if self.applyDownloaded(survey, to: existing, study: study) { surveyDataModified = true }
                } else if let inserted = activeSurveyReplacement(existing: nil, downloaded: survey) {
                    study.activeSurveys[survey_id] = inserted
                    surveyDataModified = true
                }
            }
        }
        return surveyDataModified
    }
    
    /// Finds surveys that have changed and replaces them. Has obscure handling for trigger
    /// on first download surveys.
    func update_any_changed_active_surveys() -> Bool {
        guard let study = self.currentStudy else {
            return false
        }
        var any_surveys_updated = false
        printTimer("update_any_changed_active_surveys")
        SurveyLock.lock(); defer { SurveyLock.unlock() }
        
        for target_survey in study.surveys {
            if target_survey.surveyId == nil {
                continue // just skip, probably not reachable
            }
            let survey_id = target_survey.surveyId!
            if study.activeSurveys[survey_id] == nil {
                continue // survey not an active survey
            }
            
            // get the corresponding active survey -
            let activesurvey = study.activeSurveys[survey_id]!
            let activesurvey_survey = activesurvey.survey!
            
            /// !!!! TriggerOnFirstDownload and Always surveys are retained in activeSurveys[]
            /// - always-available surveys get reset here, which keeps them visible.
            /// - trigger surveys do not, they just stay invisible.
            /// again). The only way for a completed trigger-survey to be reloaded is through a
            /// new push notification via activate_surveys, which will reload it from scratch.
            /// Surveys that are trigger AND always-available are treated as normal.)
            if StudyManagerLogic.isCompletedTriggerSurvey(
                isComplete: activesurvey.isComplete,
                alwaysAvailable: activesurvey_survey.alwaysAvailable,
                triggerOnFirstDownload: activesurvey_survey.triggerOnFirstDownload
            ) {
                // printTimer("update_any_changed_active_surveys - survey '\(target_survey.name)' is a trigger survey and is complete, skipping.")
                continue
            }
            
            // run the full survey comparison, update as appropriate (CR3).
            if self.applyDownloaded(target_survey, to: activesurvey, study: study) {
                self.debug_print_activate_changed(target_survey)
                any_surveys_updated = true
            } else {
                self.debug_print_activate_not_changed(target_survey)
            }
        }
        return any_surveys_updated
    }
    
    /// CR3 for one survey, under SurveyLock: content change -> fresh object stored (and, if it was open, a force-close is
    /// queued, SR3); anything else -> snapshot only. True when something was stored.
    private func applyDownloaded(_ survey: Survey, to existing: ActiveSurvey, study: Study) -> Bool {
        guard let surveyId = survey.surveyId else { return false }
        switch applyDownloadedSurvey(to: existing, downloaded: survey) {
        case .unchanged:
            return false
        case .snapshotUpdated:
            return true
        case .replaced(let fresh):
            study.activeSurveys[surveyId] = fresh
            self.requestForceCloseIfOpen(existing, surveyId: surveyId, notice: .contentChanged)
            return true
        }
    }
    
    func debug_print_activate_changed(_ survey: Survey) {
        // printTimer("update_any_changed_active_surveys - survey '\(survey.name)' changed.")
    }
    
    func debug_print_activate_not_changed(_ survey: Survey) {
        // printTimer("update_any_changed_active_surveys - survey '\(survey.name)' did not change.")
    }
    
    /// loads a list of surveys into active surveys so that they will be displayed.
    func activate_surveys(
        surveyIds: [String], sentTime: TimeInterval, survey_ids_to_notification_uuids: [String: [String]]?
    ) -> Bool {
        guard let study = self.currentStudy else {
            return false
        }
        if surveyIds.count == 0 {
            return false // if there are no surveys don't do anything
        }
        
        // check every survey we have stored in the database against the passed in surveyIds
        // (this function runs after the surveys have been updated in most cases, and the case
        // of not having a survey but receiving that notification is virtually zero.)
        // (this loop is weird, whatever.)
        var updated_survey_state = false
        SurveyLock.with {  // released before the emit and save below
            // BD23: a survey whose notification uuids are all applied already is left alone (keeps part-answered
            // answers and a submitted survey); a push with no uuids counts as new.
            let idsToActivate = StudyManagerLogic.surveyIdsToActivate(
                surveyIds: surveyIds, notificationUuids: survey_ids_to_notification_uuids, applied: study.appliedSurveyEventIds
            )
            for survey in study.surveys {
                if idsToActivate.contains(survey.surveyId!) {
                    let surveyId = survey.surveyId!
                    let eventIds = survey_ids_to_notification_uuids?[surveyId] ?? []
                    let existing = study.activeSurveys[surveyId]
                    let outcome = StudyManagerLogic.surveyEventOutcome(
                        existing: existing != nil, isOpen: self.openSurveyId == surveyId,
                        isSubmitted: existing?.isComplete ?? false, eventIds: eventIds,
                        appliedIds: study.appliedSurveyEventIds?[surveyId] ?? []
                    )
                    if outcome == .ignore { continue }
                    if outcome == .keepAndRetag, let open = existing {
                        // SR1: same object (the presenter holds it), answers stay; ids and time as for a new survey
                        open.received = sentTime
                        if survey_ids_to_notification_uuids?[surveyId] != nil {
                            open.mostRecentNotificationUUIDs = eventIds.joined(separator: ",")
                        }
                        updated_survey_state = true
                        study.appliedSurveyEventIds = StudyManagerLogic.recordApplied(
                            study.appliedSurveyEventIds, surveyId: surveyId, uuids: eventIds
                        )
                        continue
                    }
                    let activeSurvey = ActiveSurvey(survey: survey)
                    activeSurvey.received = sentTime // the push's sent_time, stored as received; not used for sorting.
                    
                    // update the survey notification
                    if let notification_uuids = survey_ids_to_notification_uuids?[survey.surveyId!] {
                        // print("\nupdating notification_uuids on survey \(survey.surveyId!) to \(notification_uuids.joined(separator: ","))\n")
                        activeSurvey.mostRecentNotificationUUIDs = notification_uuids.joined(separator: ",")
                    }
                    
                    // this action clears out the prior state of the survey.
                    study.activeSurveys[survey.surveyId!] = activeSurvey
                    updated_survey_state = true
                    // BS11-Q1 A: recorded only now; a survey missing from the downloaded list stays unapplied for the retry.
                    study.appliedSurveyEventIds = StudyManagerLogic.recordApplied(
                        study.appliedSurveyEventIds, surveyId: survey.surveyId!,
                        uuids: survey_ids_to_notification_uuids?[survey.surveyId!] ?? []
                    )
                }
            }
        }
        
        StudyManager.sharedInstance.surveysUpdatedEvent.emit(0)
        Recline.shared.save(study) // this is critical new app state, save database.
        return updated_survey_state
    }
    
    /// Set the badger count - a count of untaken surveys, excluding always-available surveys.
    func updateBadgerCount() {
        guard let study = self.currentStudy else {
            return
        }
        
        var bdgrCnt = 0
        SurveyLock.with {  // not held while touching UIApplication
            bdgrCnt = StudyManagerLogic.unfinishedSurveyBadgeCount(
                study.activeSurveys.values.compactMap { activeSurvey in
                    activeSurvey.survey.map { (isComplete: activeSurvey.isComplete, alwaysAvailable: $0.alwaysAvailable) }
                }
            )
        }
        // print("updateBadgerCount - Setting badge count to: \(bdgrCnt)")
        UIApplication.shared.applicationIconBadgeNumber = bdgrCnt
    }
    
    //##############################################################################################
    //////////////////////////////////////// Timer Checks //////////////////////////////////////////
    //##############################################################################################
    
    let persistentTimerActionsLock = NSLock()
    
    /// TODO: move this over to TimerManager
    /// TODO: convert to store as doubles and use Dates in logic.
    /// These operations all happen to be network operations, and we want them to run
    /// as soon as a network connection is available, which means we need to handle
    /// the case of the app closing.
    /// (currently reverted to easier strategy would return a date with a reasonable next time for timer logic to check.)
    func persistentTimerActions(_ now_date: Date) {
        // THIS IS A PERIODIC TIMER TASK AND IS NOT ALLOWED TO BLOCK
        
        // fail early logic, get study settings and study.
        guard let currentStudy = currentStudy, let studySettings = currentStudy.studySettings else {
            return
        }
        
        self.persistentTimerActionsLock.lock()
        let now_int: Int64 = Int64(now_date.timeIntervalSince1970)
        var do_save = false
        
        let due = StudyManagerLogic.persistentActionsDue(
            now: now_int,
            nextSurveyCheck: currentStudy.nextSurveyCheck,
            nextUploadCheck: currentStudy.nextUploadCheck,
            nextDeviceSettingsCheck: currentStudy.nextDeviceSettingsCheck,
            surveyIntervalSeconds: Int64(studySettings.checkForNewSurveysFreqSeconds),
            uploadIntervalSeconds: Int64(studySettings.uploadDataFileFrequencySeconds),
            deviceSettingsIntervalSeconds: DEVICE_SETTINGS_INTERVAL,
            uploadOverCellular: studySettings.uploadOverCellular,
            networkState: NetworkAccessMonitor.state
        )

        // logic for checking for surveys
        if due.checkForSurveys {
            do_save = true
            self.setNextSurveyTime()
            self.checkForNewSurveys() // asynchronous, returns ~immediately
        }

        // logic for running uploads code
        // a pass skipped for the network leaves the schedule and the database alone: the next tick (and a network change) retries
        if due.advanceUploadSchedule {
            do_save = true
            self.setNextUploadTime()
            UPLOAD_DISPATCH_QUEUE.async {
                self.upload() // long running operation
            }
        }

        // logic for updating the study's device settings.
        if due.updateDeviceSettings {
            do_save = true
            // print("Checking for updated device settings...")
            self.setNextDeviceSettingsTime()
            self.updateDeviceSettings() // asynchronous, returns ~immediately
        }
        
        if do_save {
            Recline.shared.save(currentStudy)
        }
        self.persistentTimerActionsLock.unlock()
    }
    
    // to reduce calls to save there is a single save call in persistentTimerActions
    // instead of one in each of these setnext functions.
    
    /// The Persistant timers, these get set and are checked even across app termination.
    func setNextUploadTime() {
        guard let study = currentStudy, let studySettings = study.studySettings else {
            return
        }
        // if let t = study.nextUploadCheck { print("previous study.nextUploadCheck:", study.nextUploadCheck!, Date(timeIntervalSince1970: Double(t))) }
        study.nextUploadCheck = StudyManagerLogic.nextPersistentCheckTime(now: Date(), intervalSeconds: Int64(studySettings.uploadDataFileFrequencySeconds))
        // if let t = study.nextUploadCheck { print("updated study.nextUploadCheck:", study.nextUploadCheck!, Date(timeIntervalSince1970: Double(t))) }
    }
    
    func setNextSurveyTime() {
        guard let study = currentStudy, let studySettings = study.studySettings else {
            return
        }
        // if let t = study.nextSurveyCheck { print("previous study.nextSurveyCheck:", study.nextSurveyCheck!, Date(timeIntervalSince1970: Double(t))) }
        study.nextSurveyCheck = StudyManagerLogic.nextPersistentCheckTime(now: Date(), intervalSeconds: Int64(studySettings.checkForNewSurveysFreqSeconds))
        // if let t = study.nextSurveyCheck { print("updated study.nextSurveyCheck:", study.nextSurveyCheck!, Date(timeIntervalSince1970: Double(t))) }
    }
    
    func setNextDeviceSettingsTime() {
        guard let study = currentStudy else {
            return
        }
        // if let t = study.nextDeviceSettingsCheck { print("previous study.nextDeviceSettingsCheck:", study.nextDeviceSettingsCheck!, Date(timeIntervalSince1970: Double(t))) }
        study.nextDeviceSettingsCheck = StudyManagerLogic.nextPersistentCheckTime(now: Date(), intervalSeconds: DEVICE_SETTINGS_INTERVAL)
        // if let t = study.nextDeviceSettingsCheck { print("updated study.nextDeviceSettingsCheck:", study.nextDeviceSettingsCheck!, Date(timeIntervalSince1970: Double(t))) }
    }
    
    //##############################################################################################
    //////////////////////////////////// Network Operations Kinda //////////////////////////////////
    //##############################################################################################
    
    /// The network came up (see NetworkAccessMonitor): run the persistent actions now, so an upload pass that was
    /// skipped for the network does not wait for the next tick. Not runTimerServices: that also toggles services,
    /// rotates files and re-arms the services timer, all off-tick.
    @objc func reachabilityChanged(_ notification: Notification) {
        // posted on the NWPath queue, which must not block
        BACKGROUND_DEVICE_INFO_QUEUE.async {
            // same condition as runTimerServices: nothing before the services run
            guard self.timerManager.areServicesRunning else { return }
            self.persistentTimerActions(Date())
        }
    }
    
    /// A repeating "heartbeat" timer that pings the backend, uses HEARTBEAT_QUEUE.
    /// Must check if already exists because we create it under multiple conditions.
    /// Testing indicates no loss of reliability when paired with GPS to run in the background.
    func setupHeartbeatOnDispatchQueue() {
        HEARTBEAT_QUEUE.async { [self] in
            if self.heartbeatTimer != nil { return } // already running
            
            // print("Scheduling dispatchqueue heartbeat...")
            let timer = DispatchSource.makeTimerSource(queue: HEARTBEAT_QUEUE)
            timer.schedule(
                deadline: .now() + Constants.HEARTBEAT_INTERVAL,
                repeating: Constants.HEARTBEAT_INTERVAL,
                leeway: .seconds(5)  // sure.
            )
            timer.setEventHandler { [weak self] in
                printTimer("running heartbeat on dispatch queue \(Date())")
                self?.trySendHeartbeat("DispatchQueue")
            }
            self.heartbeatTimer = timer
            timer.resume()
        }
    }
    
    // // this in literally just the old way we did this, part of debugging.
    // func setupHeartbeatOnDispatchQueueOld() {
    //     // print("Scheduling dispatchqueue heartbeat...")
    //     HEARTBEAT_QUEUE.asyncAfter(deadline: .now() + Constants.HEARTBEAT_INTERVAL, execute: {
    //         // printTimer("running heartbeat on dispatch queue \(Date())")
    //         self.trySendHeartbeat("DispatchQueue")
    //         self.setupHeartbeatOnDispatchQueueOld()
    //     })
    // }
    
    /// dispatches and rate limits the heartbeat message to the server
    func trySendHeartbeat(_ message: String) {
        let seconds_since_prior = Date().timeIntervalSince1970 - Ephemerals.lastHeartbeat
        // print("heartbeat - seconds since prior heartbeat: \(seconds_since_prior)")
        
        // we allow 1 second of earliness to account for the case of us being at 299.999 seconds
        // which would otherwise result in 1 2*HEARTBEAT_INTERVAL periodicity.
        if seconds_since_prior < (Constants.HEARTBEAT_INTERVAL - 1) { return }
        
        // update the timer and send
        Ephemerals.lastHeartbeat = Date().timeIntervalSince1970
        ApiManager.sharedInstance.extremelySimplePostRequest("/mobile-heartbeat/", extra_parameters: [:])
    }
    
    /// Runs the api call for downloading survey data, and _then_ adds any provided surveys to
    /// to self.activeSurveys. (Adding the new active surveys is guaranteed to run even if the
    /// network request fails.)
    /// This implementation is desireable because it isn't uncommon (especially when testing)
    /// to update a survey and send the survey notification via the button on the Beiwe website.
    /// Also it is just safer to 99% of the time have all the relevant survey info.)
    func checkForNewSurveys(
        surveyIds: [String] = [],
        sentTime: TimeInterval? = nil,
        survey_ids_to_notification_uuids: [String: [String]]? = nil,
    ) {
        guard let study = currentStudy else {
            return
        }
        
        let sentTime: TimeInterval = sentTime ?? 0
        printTimer("checkForNewSurveys")
               
        ApiManager.sharedInstance.makePostRequest(
            GetSurveysRequest(), completion_handler: { (response: DataResponse<String>) in
                var error_message = ""
                switch response.result {
                case .success:
                    if let statusCode = response.response?.statusCode {
                        // valid 200 range response
                        if statusCode >= 200 && statusCode < 300 {
                            let body_response = BodyResponse(body: response.result.value)
                            if let body_string = body_response.body {
                                if let newSurveys: [Survey] = Mapper<Survey>().mapArray(JSONString: body_string) {
                                    // we have survey data!
                                    SurveyLock.with { study.surveys = newSurveys }  // save below must run unlocked
                                    Recline.shared.save(study)
                                } else {
                                    error_message = "download surveys: \(response) - but body was nil"
                                }
                            }
                        } else { // all non-200 error codes
                            error_message = "download surveys: statuscode: \(statusCode), value/body: \(String(describing: response.result.value))"
                        }
                    } else { // no error code?
                        error_message = "download surveys: no status code?"
                    }
                case .failure: // general failure?
                    error_message = "download surveys - error: \(String(describing: response.error))"
                }
                
                if error_message != "" {
                    log.error(error_message)
                    AppEventManager.sharedInstance.logAppEvent(event: "survey_download", msg: error_message)
                }
                
                // if received any surveys to this call
                if !surveyIds.isEmpty {
                    _ = self.activate_surveys(
                        surveyIds: surveyIds,
                        sentTime: sentTime,
                        survey_ids_to_notification_uuids: survey_ids_to_notification_uuids
                    )
                }
                
                // even if we didn't get new surveys we need to call setActiveSurveys with the survey ids
                self.updateActiveSurveys()
            }
        )
    }
    
    //##############################################################################################
    /////////////////////////////// UPDATE DEVICE SETTINGS /////////////////////////////////////////
    //##############################################################################################
    
    /// Queries the server for new study settings, hand off to completion handler
    func updateDeviceSettings() {
        // assert that these are instantiated
        guard let _ = self.currentStudy, let _ = self.currentStudy?.studySettings else {
            return
        }
        // make the post request, convert to json, convert to a JustStudySettings mapper
        ApiManager.sharedInstance.makePostRequest(
            UpdateDeviceSettingsRequest(), completion_handler: self.updateSettingsCompletionHandler)
    }

    /// callback for the updateDeviceSettings function, handles output of the post request, determines if we have any input data.
    func updateSettingsCompletionHandler(response: DataResponse<String>) {
        var error_message = ""
        
        // this could be cleaned up, but don't bother? it is tested and works.
        // All the error cases are "fine", we just try again later regardless of current success,
        // so we only print the error type.
        switch response.result {
        case .success:
            if let statusCode = response.response?.statusCode {
                if statusCode >= 200 && statusCode < 300 {
                    // 200 codes
                    let body_response = BodyResponse(body: response.result.value)
                    if let body_string = body_response.body {
                        // use the custom-purpose JustStudySettings class
                        if let newSettings: JustStudySettings = Mapper<JustStudySettings>().map(JSONString: body_string) {
                            self.updateSettings(newSettings: newSettings)
                        } else {
                            error_message = "update settings response: \(response) - but body was nil"
                        }
                    }
                } else {
                    // all other status codes
                    error_message = "update settings response: \(response) , statuscode: \(statusCode), value/body: \(String(describing: response.result.value))"
                }
            } else {
                // no status code
                error_message = "update settings response: \(response) - no status code?"
            }
        case .failure:
            // general failure
            error_message = "update settings response: \(response) - error: \(String(describing: response.error))"
        }
        
        if error_message != "" {
            log.error(error_message)
        }
    }
    
    /// This abomination of a function updates study settings if they have changed
    func updateSettings(newSettings: JustStudySettings) {
        // Check EVERY SETTING, record if anything changed, assign any new values
        var anything_changed: Bool = false
        
        // TODO: find a way to make this introspective (BUT SAFE) and less verbose.
        // I encountered problems using anything other than "self.currentStudy?.studySettings?.accelerometer"
        // to access and update the study settings for the device
        if self.currentStudy?.studySettings?.accelerometer != newSettings.accelerometer {
            anything_changed = true
            self.currentStudy?.studySettings?.accelerometer = newSettings.accelerometer
            // print("accelerometer changed to: \(newSettings.accelerometer)")
        }
        if self.currentStudy?.studySettings?.accelerometerOffDurationSeconds != newSettings.accelerometerOffDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.accelerometerOffDurationSeconds = newSettings.accelerometerOffDurationSeconds
            // print("accelerometerOffDurationSeconds changed to: \(newSettings.accelerometerOffDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.accelerometerOnDurationSeconds != newSettings.accelerometerOnDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.accelerometerOnDurationSeconds = newSettings.accelerometerOnDurationSeconds
            // print("accelerometerOnDurationSeconds changed to: \(newSettings.accelerometerOnDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.accelerometerFrequency != newSettings.accelerometerFrequency {
            anything_changed = true
            self.currentStudy?.studySettings?.accelerometerFrequency = newSettings.accelerometerFrequency
            // print("accelerometerFrequency changed to: \(newSettings.accelerometerFrequency)")
        }
        if self.currentStudy?.studySettings?.aboutPageText != newSettings.aboutPageText {
            anything_changed = true
            self.currentStudy?.studySettings?.aboutPageText = newSettings.aboutPageText
            // print("aboutPageText changed to: \(newSettings.aboutPageText)")
        }
        if self.currentStudy?.studySettings?.callClinicianText != newSettings.callClinicianText {
            anything_changed = true
            self.currentStudy?.studySettings?.callClinicianText = newSettings.callClinicianText
            // print("callClinicianText changed to: \(newSettings.callClinicianText)")
        }
        if self.currentStudy?.studySettings?.consentFormText != newSettings.consentFormText {
            anything_changed = true
            self.currentStudy?.studySettings?.consentFormText = newSettings.consentFormText
            // print("consentFormText changed to: \(newSettings.consentFormText)")
        }
        if self.currentStudy?.studySettings?.checkForNewSurveysFreqSeconds != newSettings.checkForNewSurveysFreqSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.checkForNewSurveysFreqSeconds = newSettings.checkForNewSurveysFreqSeconds
            // print("checkForNewSurveysFreqSeconds changed to: \(newSettings.checkForNewSurveysFreqSeconds)")
        }
        if self.currentStudy?.studySettings?.createNewDataFileFrequencySeconds != newSettings.createNewDataFileFrequencySeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.createNewDataFileFrequencySeconds = newSettings.createNewDataFileFrequencySeconds
            // print("createNewDataFileFrequencySeconds changed to: \(newSettings.createNewDataFileFrequencySeconds)")
        }
        if self.currentStudy?.studySettings?.gps != newSettings.gps {
            anything_changed = true
            self.currentStudy?.studySettings?.gps = newSettings.gps
            // print("gps changed to: \(newSettings.gps)")
        }
        if self.currentStudy?.studySettings?.gpsOffDurationSeconds != newSettings.gpsOffDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.gpsOffDurationSeconds = newSettings.gpsOffDurationSeconds
            // print("gpsOffDurationSeconds changed to: \(newSettings.gpsOffDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.gpsOnDurationSeconds != newSettings.gpsOnDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.gpsOnDurationSeconds = newSettings.gpsOnDurationSeconds
            // print("gpsOnDurationSeconds changed to: \(newSettings.gpsOnDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.powerState != newSettings.powerState {
            anything_changed = true
            self.currentStudy?.studySettings?.powerState = newSettings.powerState
            // print("powerState changed to: \(newSettings.powerState)")
        }
        if self.currentStudy?.studySettings?.secondsBeforeAutoLogout != newSettings.secondsBeforeAutoLogout {
            anything_changed = true
            self.currentStudy?.studySettings?.secondsBeforeAutoLogout = newSettings.secondsBeforeAutoLogout
            // print("secondsBeforeAutoLogout changed to: \(newSettings.secondsBeforeAutoLogout)")
        }
        if self.currentStudy?.studySettings?.submitSurveySuccessText != newSettings.submitSurveySuccessText {
            anything_changed = true
            self.currentStudy?.studySettings?.submitSurveySuccessText = newSettings.submitSurveySuccessText
            // print("submitSurveySuccessText changed to: \(newSettings.submitSurveySuccessText)")
        }
        if self.currentStudy?.studySettings?.uploadDataFileFrequencySeconds != newSettings.uploadDataFileFrequencySeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.uploadDataFileFrequencySeconds = newSettings.uploadDataFileFrequencySeconds
            // print("uploadDataFileFrequencySeconds changed to: \(newSettings.uploadDataFileFrequencySeconds)")
        }
        if self.currentStudy?.studySettings?.voiceRecordingMaxLengthSeconds != newSettings.voiceRecordingMaxLengthSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.voiceRecordingMaxLengthSeconds = newSettings.voiceRecordingMaxLengthSeconds
            // print("voiceRecordingMaxLengthSeconds changed to: \(newSettings.voiceRecordingMaxLengthSeconds)")
        }
        if self.currentStudy?.studySettings?.wifi != newSettings.wifi {
            anything_changed = true
            self.currentStudy?.studySettings?.wifi = newSettings.wifi
            // print("wifi changed to: \(newSettings.wifi)")
        }
        if self.currentStudy?.studySettings?.wifiLogFrequencySeconds != newSettings.wifiLogFrequencySeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.wifiLogFrequencySeconds = newSettings.wifiLogFrequencySeconds
            // print("wifiLogFrequencySeconds changed to: \(newSettings.wifiLogFrequencySeconds)")
        }
        if self.currentStudy?.studySettings?.proximity != newSettings.proximity {
            anything_changed = true
            self.currentStudy?.studySettings?.proximity = newSettings.proximity
            // print("proximity changed to: \(newSettings.proximity)")
        }
        if self.currentStudy?.studySettings?.magnetometer != newSettings.magnetometer {
            anything_changed = true
            self.currentStudy?.studySettings?.magnetometer = newSettings.magnetometer
            // print("magnetometer changed to: \(newSettings.magnetometer)")
        }
        if self.currentStudy?.studySettings?.magnetometerOffDurationSeconds != newSettings.magnetometerOffDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.magnetometerOffDurationSeconds = newSettings.magnetometerOffDurationSeconds
            // print("magnetometerOffDurationSeconds changed to: \(newSettings.magnetometerOffDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.magnetometerOnDurationSeconds != newSettings.magnetometerOnDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.magnetometerOnDurationSeconds = newSettings.magnetometerOnDurationSeconds
            // print("magnetometerOnDurationSeconds changed to: \(newSettings.magnetometerOnDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.gyro != newSettings.gyro {
            anything_changed = true
            self.currentStudy?.studySettings?.gyro = newSettings.gyro
            // print("gyro changed to: \(newSettings.gyro)")
        }
        if self.currentStudy?.studySettings?.gyroOffDurationSeconds != newSettings.gyroOffDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.gyroOffDurationSeconds = newSettings.gyroOffDurationSeconds
            // print("gyroOffDurationSeconds changed to: \(newSettings.gyroOffDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.gyroOnDurationSeconds != newSettings.gyroOnDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.gyroOnDurationSeconds = newSettings.gyroOnDurationSeconds
            // print("gyroOnDurationSeconds changed to: \(newSettings.gyroOnDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.gyroFrequency != newSettings.gyroFrequency {
            anything_changed = true
            self.currentStudy?.studySettings?.gyroFrequency = newSettings.gyroFrequency
            // print("gyroFrequency changed to: \(newSettings.gyroFrequency)")
        }
        if self.currentStudy?.studySettings?.motion != newSettings.motion {
            anything_changed = true
            self.currentStudy?.studySettings?.motion = newSettings.motion
            // print("motion changed to: \(newSettings.motion)")
        }
        if self.currentStudy?.studySettings?.motionOffDurationSeconds != newSettings.motionOffDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.motionOffDurationSeconds = newSettings.motionOffDurationSeconds
            // print("motionOffDurationSeconds changed to: \(newSettings.motionOffDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.motionOnDurationSeconds != newSettings.motionOnDurationSeconds {
            anything_changed = true
            self.currentStudy?.studySettings?.motionOnDurationSeconds = newSettings.motionOnDurationSeconds
            // print("motionOnDurationSeconds changed to: \(newSettings.motionOnDurationSeconds)")
        }
        if self.currentStudy?.studySettings?.reachability != newSettings.reachability {
            anything_changed = true
            self.currentStudy?.studySettings?.reachability = newSettings.reachability
            // print("reachability changed to: \(newSettings.reachability)")
        }
        if self.currentStudy?.studySettings?.consentSections != newSettings.consentSections {
            anything_changed = true
            self.currentStudy?.studySettings?.consentSections = newSettings.consentSections
            // print("consentSections changed to: \(newSettings.consentSections)")
        }
        if self.currentStudy?.studySettings?.uploadOverCellular != newSettings.uploadOverCellular {
            anything_changed = true
            self.currentStudy?.studySettings?.uploadOverCellular = newSettings.uploadOverCellular
            // print("uploadOverCellular changed to: \(newSettings.uploadOverCellular)")
        }
        if self.currentStudy?.studySettings?.fuzzGps != newSettings.fuzzGps {
            anything_changed = true
            self.currentStudy?.studySettings?.fuzzGps = newSettings.fuzzGps
            // print("fuzzGps changed to: \(newSettings.fuzzGps)")
        }
        if self.currentStudy?.studySettings?.callClinicianButtonEnabled != newSettings.callClinicianButtonEnabled {
            anything_changed = true
            self.currentStudy?.studySettings?.callClinicianButtonEnabled = newSettings.callClinicianButtonEnabled
            // print("callClinicianButtonEnabled changed to: \(newSettings.callClinicianButtonEnabled)")
        }
        if self.currentStudy?.studySettings?.callResearchAssistantButtonEnabled != newSettings.callResearchAssistantButtonEnabled {
            anything_changed = true
            self.currentStudy?.studySettings?.callResearchAssistantButtonEnabled = newSettings.callResearchAssistantButtonEnabled
            // print("callResearchAssistantButtonEnabled changed to: \(newSettings.callResearchAssistantButtonEnabled)")
        }
        
        // accedentally tested it like this outside of if anything_changed, it's fine.
        Recline.shared.save(self.currentStudy!)
        
        // if anything changed, reset all data services.
        if anything_changed {
            self.prepareDataServices()
        }
    }
    
    //##############################################################################################
    //////////////////////////////////////// Data Upload ///////////////////////////////////////////
    //##############################################################################################
    ///
    /// Notes:
    ///
    /// It is possible for AlamoFire to say that an upload failed due to a timeout, but the server
    /// still somehow fully accepts the file - here is an example of what the data looks like for
    /// a random test participant that had this occur - this code gets the uploaded file
    /// and compares it to the other instance of it, the files were the same:
    ///
    /// In [30]: list(p.upload_trackers.filter(file_path__icontains="f37twhxm/devicemotion/1708719536932").values())
    /// Out[30]:
    /// [{'id': 7913053,
    ///   'file_path': 'f37twhxm/devicemotion/1708719536932.csv',
    ///   'file_size': 41907,
    ///   'timestamp': datetime.datetime(2024, 2, 23, 21, 42, 56, 147142, tzinfo=<UTC>),
    ///   'participant_id': 1557},
    ///  {'id': 7913088,
    ///   'file_path': 'f37twhxm/devicemotion/1708719536932.csv-duplicate-7wglblddmt',
    ///   'file_size': 41907,
    ///   'timestamp': datetime.datetime(2024, 2, 23, 21, 48, 46, 335498, tzinfo=<UTC>),
    ///   'participant_id': 1557}]
    ///
    /// In [31]: a,b = p.upload_trackers.filter(file_path__icontains="f37twhxm/devicemotion/1708719536932")
    ///
    /// In [32]: a.s3_retrieve() == b.s3_retrieve()
    /// Out[32]: True
    ///
    /// It would be _nice_ if we could fix this, but it shouldn't be a huge issue.
    
    // after sticking upload dispatch on a queue (with a file-in-flight count maximum) we no longer
    // need this list to block overlapping runs by caching the names, could use a counter. But,
    // then we have no info?
    let upload_slots = UploadSlots(limit: UPLOAD_MAX_IN_FLIGHT, maxAge: UPLOAD_SLOT_MAX_AGE) // the files we are currently trying to upload.
    var files_with_encoding_errors = [String]()
    let upload_error_tally = UploadErrorTally()
    
    /// This function always runs on the POST_UPLOAD_QUEUE
    /// Beiwe servers only respond with statuscodes on data upload. 200 means it was uploaded
    /// and we should delete the file, everything else means it didn't work and we should try again.
    func uploadAttemptResponseHandler(
        _ dataResponse: DataResponse<String>, filename: String, filePath: URL
    ) {
        var error_message = ""
        switch StudyManagerLogic.uploadAttemptOutcome(
            requestSucceeded: dataResponse.result.isSuccess,
            statusCode: dataResponse.response?.statusCode,
            body: dataResponse.result.value,
            errorDescription: String(describing: dataResponse.error),
            filename: filename
        ) {
        case .uploaded(let body_response_string):
            if !body_response_string.contains("upload successful") {
                print("Success uploading: \(filename) with message '\(body_response_string)'.")
            }
            AppEventManager.sharedInstance.logAppEvent(
                event: "uploaded", msg: "Uploaded data file", d1: filename, d2: body_response_string)
            AppEventManager.sharedInstance.logAppEvent(
                event: "upload_complete", msg: "Upload Complete")
            
            do {
                try FileManager.default.removeItem(at: filePath) // ok I guess this can fail...?
            } catch {
                let minipath = filePath.path.split(separator: "/").last!
                
                // this seems to happen whenever we have overlapping runs of uploading the same file.
                print("Error deleting file '\(minipath)': \(error)")
                // fatalError("could not delete a file??")
            }
        case .failed(let message):
            // timeouts and other normal network errors land here, as do non-2xx status codes.
            error_message = message
        }
        
        if error_message != "" {
            print("Upload error message: ", error_message)
            // BD17: tallied, one ios_log row per pass (written by writeUploadErrorRow)
            upload_error_tally.recordFailure(message: error_message, filename: filename)
        }
    }
    
    /// Called after a completion released its slot, and at the end of the dispatch loop.
    func writeUploadErrorRow(_ row: UploadLogLogic.Row?) {
        guard let row = row else { return }
        AppEventManager.sharedInstance.logAppEvent(event: row.event, msg: row.msg, d1: row.d1)
    }
    
    /// business logic of the upload.
    /// processOnly means don't upload (it's based on reachability)
    func upload() {
        Ephemerals.start_last_upload = dateFormat(Date())
        upload_error_tally.beginPass()
        defer { writeUploadErrorRow(upload_error_tally.endPass(inFlight: upload_slots.count)) }
        DataStorageManager.sharedInstance.moveLeftBehindFilesToUpload()
        
        // if we can't enumerate files, that's insane, crash.
        var fileEnumerator: FileManager.DirectoryEnumerator =
            FileManager.default.enumerator(atPath: DataStorageManager.uploadDataDirectory().path)!
        
        var message = "all files:"
        fileEnumerator.allObjects.forEach { message += " \($0)" }
        printTimer("Checking for uploads", Date())
        // printTimer("Checking for uploads ", Date(), " ...", message)
        
        // (we exhausted the iterator)
        fileEnumerator = FileManager.default.enumerator(atPath: DataStorageManager.uploadDataDirectory().path)!
        
        // loop over all and check if each file can be uploaded. Random order: with only 3 slots, 3 files
        // the server keeps rejecting must not sit first in every pass and starve the rest.
        for filename in (fileEnumerator.allObjects as? [String] ?? []).shuffled() {
            // print("uploading:", filename)
            if DataStorageManager.sharedInstance.isUploadFile(filename) {
                if self.upload_slots.contains(filename) {
                    let just_the_filename = filename.split(separator: "/").last!
                    print("skipping \(just_the_filename) because its already being uploaded right now")
                    continue
                }
                // no free slot: stop here, the rest goes out when an upload finishes or on the next pass.
                // (many parallel uploads time out inside Alamofire, and some of those still upload.)
                if !self.dispatch_upload(filename) { break }
            }
        }
        Ephemerals.end_last_upload = dateFormat(Date())
        printTimer("Done with uploads.")
    }
    
    /// false when no slot is free (the file stays for a later pass). The slot is taken before the
    /// request starts and given back exactly once on every completion path.
    func dispatch_upload(_ filename: String) -> Bool {
        if !self.upload_slots.begin(filename) { return false }
        let filePath: URL = DataStorageManager.uploadDataDirectory().appendingPathComponent(filename)
        let uploadRequest = UploadRequest(fileName: filename, filePath: filePath.path)
        
        // do an upload - this does not block. it dispatches the upload operation onto the
        // AlamoFire root queue, and then eventually our callbacks get called.
        ApiManager.sharedInstance.makeMultipartUploadRequest(
            uploadRequest,
            file: filePath,
            completionQueue: POST_UPLOAD_QUEUE,
            httpSuccessCompletionHandler: { (dataResponse: DataResponse<String>) in
                self.uploadAttemptResponseHandler(dataResponse, filename: filename, filePath: filePath)
                self.upload_slots.end(filename)
                self.writeUploadErrorRow(self.upload_error_tally.completed(inFlight: self.upload_slots.count))
                self.uploadNextAfterFinish(filePath)
            },
            encodingErrorHandler: { (error: Error) in
                AppEventManager.sharedInstance.logAppEvent(
                    event: "upload_file_failed", msg: "Failed Uploaded data file", d1: filename)
                log.error("Encoding error?: \(error)")
                
                // we don't know when this error happens, but the upload has failed, free the slot
                self.upload_slots.end(filename)
                self.writeUploadErrorRow(self.upload_error_tally.completed(inFlight: self.upload_slots.count))
                
                // report this error to Sentry (but only once per app launch, by checking/appending
                // file name to a list)
                if !self.files_with_encoding_errors.contains(filename) {
                    SentrySDK.capture(message: "Encountered encoding error while uploading file") { (scope: Scope) in
                        // grab the snapshot of the stack trace, add the extras, send
                        scope.setExtras([
                            "error": "\(error)",
                            "filename": filename,
                            "user_id": self.currentStudy?.patientId ?? "nil",
                        ])
                    }
                    self.files_with_encoding_errors.append(filename)
                }
            }
        )
        return true
    }
    
    /// A finished upload frees a slot, and passes only run every upload_data_files_frequency_seconds
    /// (default 3600 s): start the next pass now so a backlog drains. Only when the file is gone, so
    /// every chained pass means one file less (no hot loop on a failing or undeletable file).
    func uploadNextAfterFinish(_ filePath: URL) {
        if FileManager.default.fileExists(atPath: filePath.path) { return }
        // same network rule as the timed pass in persistentTimerActions
        guard let settings = self.currentStudy?.studySettings,
              StudyManagerLogic.uploadNetworkAllowed(state: NetworkAccessMonitor.state, uploadOverCellular: settings.uploadOverCellular) else { return }
        UPLOAD_DISPATCH_QUEUE.async {
            if self.upload_slots.count < UPLOAD_MAX_IN_FLIGHT { self.upload() }
        }
    }
    
    //##############################################################################################
    ////////////////////////////////////////// Registration ////////////////////////////////////////
    //##############################################################################################
    
    /// sets the study as consented, sets api credentials
    func setConsented() {
        // fail if current study or study settings are null
        guard let study = currentStudy, let studySettings = study.studySettings else {
            return
        }
        // finalize setting up sentry
        AppDelegate.sharedInstance().setupSentryTags()
        // api setup
        self.setApiCredentials()
        let currentTime: Int64 = Int64(Date().timeIntervalSince1970)
        // kick off survey timers
        study.nextUploadCheck = currentTime + Int64(studySettings.uploadDataFileFrequencySeconds)
        study.nextSurveyCheck = currentTime + Int64(studySettings.checkForNewSurveysFreqSeconds)
        // set consented to true (checked over in AppDelegate)
        study.participantConsented = true
        // some io stuff
        DataStorageManager.sharedInstance.dataStorageManagerInit()
        DataStorageManager.sharedInstance.ensureDirectoriesExist()
        // update study stuff?
        Recline.shared.save(study)
        self.checkForNewSurveys()
    }
    
    /// Sets up the password (api) credential for backend calls
    func setApiCredentials() {
        // if there is no study.... don't do this.
        guard let currentStudy: Study = self.currentStudy else {
            return
        }
        // Setup APIManager's security
        // Why is this EVER allowed to be the empty string? that's silent failure FOREVER
        ApiManager.sharedInstance.password = PersistentPasswordManager.sharedInstance.passwordForStudy() ?? ""
        ApiManager.sharedInstance.customApiUrl = currentStudy.customApiUrl
    
        // why is this allowed to have a null participant id...
        // set the api participant id (why is that there?) and the RSA encryption key.
        if let patientId = currentStudy.patientId {
            ApiManager.sharedInstance.patientId = patientId
            if let clientPublicKey = currentStudy.studySettings?.clientPublicKey {
                let publicKey = Encryption.publicKey(base64Encoded: clientPublicKey)
                self.keyRef = publicKey.reference
                self.publicKey = publicKey
            } else {
                fatalError("you can't not have the public key, its required.")
            }
        }
    }
    
    //##############################################################################################///////////////////////
    /////////////////////////////////////////////// The Leave Study Code //////////////////////////////////////////////////
    //##############################################################################################///////////////////////
    
    // The reason this code is still present is because we need to handle the case of a user dismissing or exiting the
    // app during the registration or consent sections stage of registration.  We would probably be fine without it,
    // but this is some free safety so until it becomes a maintenance burden we will keep it.
    
    /// the bulk of the leave study feature.
    func leaveStudy() {
        // disable gps - gps is special because it interacts with app persistence
        if self.gpsManager != nil {
            self.gpsManager!.stopGps()
        }
        // stop all timers
        self.timerManager.stop_all_services()
        self.timerManager.clear()
        
        // kill notifications
        NotificationCenter.default.removeObserver(self, name: .networkBecameAvailable, object: nil)
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        
        // clear out remaining active study objects
        self.gpsManager = nil
        self.timerManager.clear() // this may deallocate all sensors.  I think.
        self.purgeStudies()
        
        // delete upload diirectory using ugly code
        var enumerator = FileManager.default.enumerator(atPath: DataStorageManager.uploadDataDirectory().path)
        if let enumerator = enumerator {
            while let filename = enumerator.nextObject() as? String {
                if true /* filename.hasSuffix(DataStorageManager.dataFileSuffix) */ {
                    let filePath = DataStorageManager.uploadDataDirectory().appendingPathComponent(filename)
                    do {
                        try FileManager.default.removeItem(at: filePath)
                    } catch {
                        log.error("(1) Failed to delete file: \(filename) with error \(error)")
                    }
                }
            }
        }
        
        // delete data directory using ugly code
        enumerator = FileManager.default.enumerator(atPath: DataStorageManager.currentDataDirectory().path)
        if let enumerator = enumerator {
            while let filename = enumerator.nextObject() as? String {
                let filePath = DataStorageManager.currentDataDirectory().appendingPathComponent(filename)
                do {
                    try FileManager.default.removeItem(at: filePath)
                } catch {
                    log.error("(2) Failed to delete file: \(filename) with error \(error)")
                }
            }
        }
        
        // clear the study, patient id
        self.currentStudy = nil // self.isStudyLoaded will now fail
        StudyManager.real_study_loaded = false
        AppDelegate.sharedInstance().setupSentryTags() // don't keep naming the old participant
        ApiManager.sharedInstance.patientId = ""
    }
    
    /// deletes all studies - used in registration for some reason
    func purgeStudies() {
        let studies = Recline.shared.queryAll() // this returns a list of studies, ignore the templated type
        for study in studies {
            Recline.shared.purge(study)
        }
    }
    
    ///
    /// Miscellaneous utility functions
    ///
    
    /// only called from AppDelegate.applicationWillTerminate
    func stop() {
        // this is the reference to the object attached to StudyManager, need to dereference
        if self.gpsManager != nil {
            self.gpsManager!.stopGps()
            self.gpsManager = nil
        }
        
        // stop all recording, clear registered timer events
        self.timerManager.stop_all_services()
        self.timerManager.clear()
        
        // clear currentStudy - this originally ran on the default background queue inside a promisekit promise,
        // but it was only called in applicationWillTerminate, so we can just run it on the main thread?
        self.currentStudy = nil
        StudyManager.real_study_loaded = false
        AppDelegate.sharedInstance().setupSentryTags()
    }
}
