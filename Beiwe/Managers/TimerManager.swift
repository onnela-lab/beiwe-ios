import BeiweCore
import Darwin
import Foundation

/// For some unfathomable, incomprehensible reason, this logic was attached to the GpsManager
// It may be the case that the GPS updates are how the app stays open (there is disabled logic to record when the app vas opened that checks
// for the presense of some location service *stuff* over in AppEventManager), in which case my best guess for that old, _terrible_ factoring
// is that Keary thought he would need to hook everything into those GPS details.


func default_interval_from_now() -> Date {
    return Date(timeIntervalSince1970: Date().timeIntervalSince1970 + DEFAULT_NEXT_STATE_CHECK_INTERVAL)
}

/// this class is not a data recording class, it is a manager for the timers that run on the app as a whole.
class TimerManager {
    // state
    var dataCollectionServices: [DataServiceStatus] = []
    var areServicesRunning = false
    
    // timer stuff () the app ~only keeps track of the next timer event to occur, and updates it
    // accordingly.  (I don't know why it is spread across 2 variables.)
    var timer: Timer = Timer()
    var expected_wakeup: Date = Date(timeIntervalSince1970: 0)
    var nextSurveyDisplayUpdate: Date = Date(timeIntervalSince1970: 0)
    var nextDataServicesCheck: Date = Date(timeIntervalSince1970: 0)
    // var nextHeartbeat: Date = Date(timeIntervalSince1970: 0)
    var nextNewFiles: Date = Date(timeIntervalSince1970: 0)
    var nextPersistentTasks: Date = Date(timeIntervalSince1970: 0)
    
    /// a core function that enables many sensor managers (DataServiceProtocols)
    func addDataService(on_duration: Int, off_duration: Int, dataService: DataServiceProtocol) {
        let dataServiceStatus = DataServiceStatus(
            onDurationSeconds: on_duration, offDurationSeconds: off_duration, dataService: dataService
        )
        if dataService.initCollecting() {
            self.dataCollectionServices.append(dataServiceStatus)
        }
    }
    
    /// a core function that enables the other half of the data services (data streams with no timers)
    func addDataService(_ dataService: DataServiceProtocol) {
        self.addDataService(on_duration: 1, off_duration: 0, dataService: dataService)
    }
    
    ///
    /// Timer control
    ///
    
    /// enables the timer
    func start() {
        self.areServicesRunning = true
        // a restart (settings change) re-adds every service; the old +10 s check time would keep them all off (BU4)
        self.nextDataServicesCheck = Date(timeIntervalSince1970: 0)
        // this value is purely to differentiate from a +1.0 seconds value for clarity when debugging.
        self.startServicesTimer(1.5)
    }
    
    /// stops timers for everything
    func stop_all_services() {
        self.areServicesRunning = false
        self.clearServicesTimer()
        // call finishCollecting on every collection service in dataCollectionServices
        for dataStatus in self.dataCollectionServices {
            // print("global timer stop, calling finishCollecting on \(dataStatus.dataService.self)")
            dataStatus.dataService.finishCollecting()
        }
        self.dataCollectionServices.removeAll() // clear out the registered services entirely
    }
    
    // hit the new files function on all running services
    func all_services_new_files() {
        for dataStatus in self.dataCollectionServices {
            // print("calling new files on \(dataStatus.dataService.self)")
            dataStatus.dataService.createNewFile() // should call flush if necessary
        }
    }
    
    /// used in unregistering
    func clear() {
        self.dataCollectionServices = []
    }
    
    /// clear a Services timer safely
    func clearServicesTimer() {
        self.timer.invalidate()
        self.timer = Timer() // clear out the old timer object, make a new one
    }
    
    func nextCreateNewFilesCheck(_ now: Date) {
        // THIS IS A PERIODIC TIMER TASK AND IS NOT ALLOWED TO BLOCK
        // FIXME: this one probably blocks a bit inside io tasks
        
        // reset files periodically - exact behavior varies by data stream.
        // (900 is also the hardcoded default on createNewDataFileFrequencySeconds)
        let interval = StudyManager.sharedInstance.currentStudy?.studySettings?.createNewDataFileFrequencySeconds ?? 900
        if let next = TimerManagerLogic.nextNewFilesTimeIfDue(now: now, scheduledAt: self.nextNewFiles, intervalSeconds: interval) {
            self.all_services_new_files()
            self.nextNewFiles = next
        }
    }
    
    // TODO: if we ever get weekly survey logic implemented put it here. Currently this just
    // checks if the current displayed surveys are correct, returns the 5 minute timer.
    func nextSurveyAvailabilityCheck(_ now: Date) {
        // THIS IS A PERIODIC TIMER TASK AND IS NOT ALLOWED TO BLOCK
        if now > self.nextSurveyDisplayUpdate {
            StudyManager.sharedInstance.updateActiveSurveys()
            self.nextSurveyDisplayUpdate = default_interval_from_now()
        }
    }
    
    func checkDataCollectionServicesToggleLogic(_ now: Date) {
        if TimerManagerLogic.dataServicesCheckDue(now: now, nextCheck: self.nextDataServicesCheck, tickSeconds: DATA_COLLECTION_TIMER_INVERVAL) {
            self.nextDataServicesCheck = self.runDataCollectionServicesToggleLogic(now)
        }
    }
    
    /// Starts or stops every data service, returns the time interval until the next event.
    /// called in self.pollServices, which assigns to self
    func runDataCollectionServicesToggleLogic(_ now: Date) -> Date {
        // THIS IS A PERIODIC TIMER TASK AND IS NOT ALLOWED TO BLOCK
        
        // print("ToggleLogic")
        let now_interval = now.timeIntervalSince1970
        var next_toggle_check = now_interval + DATA_COLLECTION_TIMER_INVERVAL
        
        // for every data service: turn it on or off when due (the decision is toggleServiceIfDue in BeiweCore),
        // and find the soonest time any of them wants a check.
        for dataStatus in self.dataCollectionServices {
            // nextToggleTime starts at the current time at initialization, e.g. it always starts "in the past".
            let step = TimerManagerLogic.toggleServiceIfDue(
                ServiceToggleState(
                    currentlyOn: dataStatus.currentlyOn,
                    nextToggleTime: dataStatus.nextToggleTime?.timeIntervalSince1970,
                    onDurationSeconds: dataStatus.onDurationSeconds,
                    offDurationSeconds: dataStatus.offDurationSeconds
                ),
                now: now_interval
            )
            switch step.action {
            case .pause: dataStatus.dataService.pauseCollecting()
            case .start: dataStatus.dataService.startCollecting()
            case .none: break
            }
            dataStatus.currentlyOn = step.state.currentlyOn
            dataStatus.nextToggleTime = step.state.nextToggleTime.map { Date(timeIntervalSince1970: $0) }
            if let wantedCheckTime = step.wantedCheckTime, wantedCheckTime < next_toggle_check {
                next_toggle_check = wantedCheckTime
            }
        }
        
        // print("=========== next_toggle_check determined to be \(smartformat(next_toggle_check)) (in \(next_toggle_check - now) seconds) ==========")
        return Date(timeIntervalSince1970: next_toggle_check)
    }
    
    ///
    /// Timers
    ///
    
    let timerServicesLock = NSLock()
        
    /// Runs StudyManaager.periodicNetworkTransfers, sets next survey update, starts another timer.
    /// When this function doesn't find anything to do it takes miniscule fractions of a second,
    /// When it does find stuff to do, like dispatch 30 file uploads, it takes a half second.
    /// (profiled on an iphone 15 pro max).
    @objc func runTimerServices() {
        
        // let t1 = Date().timeIntervalSince1970 - self.expected_wakeup.timeIntervalSince1970
        // if t1 > 0 {
        //     // print("pollservices was late by \(String(format: "%.3f", t1.timeIntervalSince1970 - self.expected_wakeup.timeIntervalSince1970)) seconds")
        //     print("pollservices was late by \(String(format: "%.3f", t1)) seconds")
        //     
        // } else {
        //     // print("pollservices was early by \(String(format: "%.3f", self.expected_wakeup.timeIntervalSince1970 - t1.timeIntervalSince1970)) seconds")
        //     print("pollservices was early by \(String(format: "%.3f", t1)) seconds")
        // }
        
        let now = Date() // from before the network tasks execute
        TestIndicator.noteTick(now)  // dev-only test indicator stamp
        PhoneStateCollector.noteTick(now)  // dev-only phone-state report, compiled out of Release
        
        if !self.areServicesRunning {  // return early if services are not running (yet)
            setTheNextServicesTimer(now)
            return
        }
        
        timerServicesLock.lock() // one at a time, as a precaution
        
        // these functions all handle the check for the rate-limiting of the individual "services"
        self.checkDataCollectionServicesToggleLogic(now)
        // self.nextHeartbeat = self.heartbeatTimerCheck(now)
        self.nextCreateNewFilesCheck(now)
        self.nextSurveyAvailabilityCheck(now)
        
        // Determines which persistent actions (actions that have some state persisting across
        // app launches) to run and runs them,
        StudyManager.sharedInstance.persistentTimerActions(now)
        // update timer
        self.setTheNextServicesTimer(now) // it's literally the next function, keeping function clean.
        
        // var t2 = Date()
        // print("pollServices took \(String(format: "%.3f", t2.timeIntervalSince(t1))) seconds")
        timerServicesLock.unlock()
    }
    
    /// This logic is currently disabled, we are going to try a 10 second timer - having difficulty
    /// getting the nextPersistentTasks to not return a value before now, but I think that's actually
    /// normal because those can be skipped and it uses a "missed" flag, which is meh. It also has
    /// integer-based time where everytihng else has Float or Date() time.
    func setTheNextServicesTimer(_ now: Date) {
        // if self.nextDataServicesCheck < now {
        //     fatalError("self.nextDataServicesCheck (\(nextDataServicesCheck)) was set to a time before now (\(now))")
        // }
        // if self.nextHeartbeat < now {
        //     fatalError("self.nextHeartbeat (\(nextHeartbeat)) was set to a time before now (\(now))")
        // }
        // if self.nextNewFiles < now {
        //     fatalError("self.nextNewFiles (\(nextNewFiles)) was set to a time before now (\(now))")
        // }
        // BUG: this logic trips, I didn't undestand this situation when trying to debug, I think it might be
        // normal for persistent tasks to return the timer value of a missed ~upload event.
        // if self.nextPersistentTasks < now {
        //     fatalError("self.nextPersistentTasks (\(nextPersistentTasks)) was set to a time before now (\(now))")
        // }
        // if self.nextSurveyDisplayUpdate < now {
        //     fatalError("self.nextSurveyDisplayUpdate (\(nextSurveyDisplayUpdate)) was set to a time before now (\(now))")
        // }
        
        // earliest next time
        // let next_check: Date = min(
        //     self.nextDataServicesCheck,
        //     self.nextHeartbeat,
        //     self.nextNewFiles,
        //     self.nextPersistentTasks,
        //     self.nextSurveyDisplayUpdate
        // print("self.nextPersistentTasks:", self.nextPersistentTasks.timeIntervalSince1970 - now.timeIntervalSince1970)
        // )
        
        // print("self.nextDataServicesCheck:", self.nextDataServicesCheck.timeIntervalSince1970 - now.timeIntervalSince1970)
        // print("self.nextHeartbeat:", self.nextHeartbeat.timeIntervalSince1970 - now.timeIntervalSince1970)
        // print("self.nextNewFiles:", self.nextNewFiles.timeIntervalSince1970 - now.timeIntervalSince1970)
        // print("self.nextSurveyDisplayUpdate:", self.nextSurveyDisplayUpdate.timeIntervalSince1970 - now.timeIntervalSince1970)
        
        // self.expected_wakeup = next_check
        // self.startPollTimer(next_check.timeIntervalSince1970 - now.timeIntervalSince1970)
        
        // get whichever is soonest, get the number of seconds between then and now.
        // let next_seconds = min(nextSurveyUpdate_seconds, nextDataServicesCheck_seconds) - now_seconds
        // print("now: \(smartformat(now_seconds))")
        // print("nextSurveyUpdate: \(smartformat(self.nextSurveyUpdate)), (\(nextSurveyUpdate_seconds - now_seconds) seconds)")
        // print("nextServicesCheck: \(smartformat(self.nextDataServicesCheck)), (\(nextDataServicesCheck_seconds - now_seconds) seconds)")
        // print("self.nextSettingsUpdate: \(self.nextSettingsUpdate), \(now - self.nextSettingsUpdate)")
        
        // expected_wakeup is only used in the logging code above
        self.expected_wakeup = Date(timeIntervalSinceNow: 10.0)
        self.startServicesTimer(10.0)
    }

    /// start the poll timer - called in start (1.5 seconds), and in setTheNextPolltimer.
    func startServicesTimer(_ seconds: Double) {
        self.clearServicesTimer()
        self.timer = Timer.scheduledTimer(
            timeInterval: seconds, target: self, selector: #selector(self.runTimerServices),
            userInfo: nil, repeats: false
        )
        // print("The Timer was set for: \(seconds) seconds")
        AppEventManager.sharedInstance.logAppEvent(
            event: "set_timer", msg: "Set timer for \(seconds) seconds", d1: String(seconds))
    }
}
