import Alamofire
import BackgroundTasks
import BeiweCore
import CoreMotion
import EmitterKit
import FirebaseCore
import FirebaseMessaging
import Foundation
import ObjectMapper
import ResearchKit
import Sentry
import UIKit
import XCGLogger


@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate, CLLocationManagerDelegate {
    // dev stuff
    var transition_count = 0
    let debugEnabled = false
    var lastAppStart = Date()
    var keepScreenOnTimer: Timer?
    
    // constants
    let gcmMessageIDKey = "gcm.message_id"
    
    // ui stuff
    var window: UIWindow? // set by SceneDelegate
    var pendingRootViewController: UIViewController? // root view requested before the scene connected
    var storyboard: UIStoryboard?
    var currentRootView: String? = "launchScreen"
    
    // app capability stuff (why do these need to be here? at all?)
    let motionManager = CMMotionManager()
    
    var canOpenTel = false
    var locationPermission = false
    let locManager: CLLocationManager = CLLocationManager()
    
    // app state
    var isLoggedIn: Bool = false
    var timeEnteredBackground: Date?
    var fcmToken = "" // we stash this in case the initial attempt doesn't work.
    
    // this is a weird location for an object, its used in powerstatemanager, unclear why this is here.
    let lockEvent = EmitterKit.Event<Bool>()
        
    // convenience handles
    static func sharedInstance() -> AppDelegate { UIApplication.shared.delegate as! AppDelegate }
    var currentTimestamp: String { timestampString() + " " + TimeZone.current.identifier }
    var currentStudy: Study? { StudyManager.sharedInstance.currentStudy }
    
    //##############################################################################################
    ///////////////////////////////////////// APPLICATION SETUP ////////////////////////////////////
    //##############################################################################################
    
    /// The AppDelegate started function
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        self.lastAppStart = Date()
        Ephemerals.lastAppStart = AppDelegateLogic.startTimeText(self.lastAppStart, timeZone: TimeZone.current)
        
        self.startKeepScreenOn()
        // UI tests set this so transitions do not add to XCUITest's wait-for-idle and event times (same condition as
        // BEIWE_KEEP_SCREEN_ON: -Onone only, Release2 never).
        if _isDebugAssertConfiguration(), ProcessInfo.processInfo.environment["BEIWE_UITEST_NO_ANIMATIONS"] == "1" {
            UIView.setAnimationsEnabled(false)
        }
        
        // runs operations that are part of ui setup, AppEventLog? - well that's a bug.
        self.initialSetup()
        // an unfinished recording in tmp can only come from a dead process (GH87); no AppEventManager here, see below
        AudioRecordingCleanup.removeOrphans(launchedAt: self.lastAppStart)
        #if UITEST_SEEDING
        self.seedUITestStudyIfRequested()
        #endif
        self.initialize_database()
        
        // we still have unnecessary app start setup that deals with waiting for the database to start
        self.setupBackgroundAppRefresh() // setupThatDependsOnDatabase calls scheduleHeartbeats.
        self.setupThatDependsOnDatabase(launchOptions)
        NetworkAccessMonitor.start_monitor()
        
        // start some background looping for core app functionality
        self.firebaseLoop()
        BACKGROUND_DEVICE_INFO_QUEUE.asyncAfter(deadline: .now() + DEVICE_INFO_UPDATE_PERIOD, execute: self.deviceInfoUpdateLoop)
                
        // self.isLoggedIn = true // uncomment to auto log in
        
        // just set's the launch time variable, but changing refactoring DataStorage causes
        // `AppEventManager.sharedInstance` to crash because the encryption key is not present yet.
        // TODO: finish refactoring app launch away from the old async garbage, work out where this can safely go.
        // TODO: WE ARE HANDED THE LAUNCH TIMESTAMP!? see like accelerometer for why we should use it - we can have coordinated timestamps across data streams.
        AppEventManager.sharedInstance.didLaunch(launchOptions: launchOptions)
        
        // self.isLoggedIn = true // uncomment to auto log in
        return true
    }
    
    /// Target for background app refresh:
    ///  https://developer.apple.com/documentation/uikit/uiapplication/1623031-beginbackgroundtask
    // """ A handler to be called shortly before the app’s remaining background time reaches 0. Use
    // this handler to clean up and mark the end of the background task. Failure to end the task
    // explicitly will result in the termination of the app. The system calls the handler
    // synchronously on the main thread, blocking the app’s suspension momentarily. """
    func beginBackgroundTask(
        withName taskName: String?, expirationHandler handler: (() -> Void)? = nil
    ) -> UIBackgroundTaskIdentifier {
        StudyManager.sharedInstance.trySendHeartbeat("beginBackgroundTask")
        return UIBackgroundTaskIdentifier(rawValue: 0)
    }
    
    /// BGTasks _DO NOT WORK OR RUN_ when the debugger is attached to the process.
    func setupBackgroundAppRefresh() {
        let tss = BGTaskScheduler.shared  // I assure you, this improves legibility
        // the normal BG task
        tss.register(forTaskWithIdentifier: BG_TASK_NAME_BGREFRESH, using: HEARTBEAT_QUEUE) {
            (task: BGTask) in
            handleBGRefresh(task: task as! BGAppRefreshTask)
        }
        
        // The BG _Processing_ task
        tss.register(forTaskWithIdentifier: BG_TASK_NAME_BGPROCESSING, using: HEARTBEAT_QUEUE) {
            (task: BGTask) in
            handleBGPRefresh(task: task as! BGProcessingTask)
        }
        
        // health tasks are not currently functional at all, claude may have fixed it, they still
        // don't really work for our use case anyway
        // if #available(iOS 17.0, *) {
        //     tss.register(forTaskWithIdentifier: BG_TASK_NAME_BGHEALTH, using: HEARTBEAT_QUEUE) {
        //         (task: BGTask) in
        //         handleBGHRefresh(task: task as! BGHealthResearchTask)
        //     }
        // }
        
        // iOS 26+ continued processing task, not yet enabled - see BeiweBackgroundTasks.swift
        // if #available(iOS 26.0, *) {
        //     tss.register(forTaskWithIdentifier: BG_TASK_NAME_CONTINUED, using: HEARTBEAT_QUEUE) {
        //         (task: BGTask) in
        //         handleBGCRefresh(task: task as! BGContinuedProcessingTask)
        //     }
        // }
    }
    
    func appStartLog() {
        // print("AppUUID: \(PersistentAppUUID.sharedInstance.uuid)")
        let uiDevice = UIDevice.current
        // let modelVersionId = UIDevice.current.model + "/" + UIDevice.current.systemVersion  // this used to be a (completely usused class variable)
        print("name: \(uiDevice.name)")
        print("systemName: \(uiDevice.systemName)")
        print("systemVersion: \(uiDevice.systemVersion)")
        print("model: \(uiDevice.model)")
        print("platform: \(platform())")
    }
    
    func setupLogging() {
        // Create a destination for the system console log (via NSLog), add the destination to the logger
        let systemLogDestination = AppleSystemLogDestination(owner: log, identifier: "advancedLogger.systemLogDestination")
        systemLogDestination.outputLevel = self.debugEnabled ? .debug : .warning
        systemLogDestination.showLogIdentifier = true
        systemLogDestination.showFunctionName = true
        systemLogDestination.showThreadName = true
        systemLogDestination.showLevel = true
        systemLogDestination.showFileName = true
        systemLogDestination.showLineNumber = true
        systemLogDestination.showDate = true
        log.add(destination: systemLogDestination)
    }
    
    func printLoadedStudyInfo() {
        print("\n\n\n")
        print("patient id: '\(String(describing: ApiManager.sharedInstance.patientId))'")
        print("fcmToken: '\(String(describing: ApiManager.sharedInstance.fcmToken))'")
        print("patientId: '\(String(describing: ApiManager.sharedInstance.patientId))'")
        print("customApiUrl: '\(String(describing: ApiManager.sharedInstance.customApiUrl))'")
        print("baseApiUrl: '\(String(describing: ApiManager.sharedInstance.baseApiUrl))'")
        print("firebase app: '\(String(describing: FirebaseApp.app()))'")
        print("\n\n\n")
    }
    
    /// These are the basics that we need to be able to Use The App At All (or Debug the app).
    /// If your setup does not require the database it can go in here.
    func initialSetup() {
        // initialize Sentry IMMEDIATELY
        self.setupSentry()
        self.setupLogging()
        // appStartLog()  // this is too verbose and usually unnecessary, uncomment if you want but don't commit.
        self.initializeUI()
        
        // determine whether phone call bump is available - its just a weird flag we should set early
        self.canOpenTel = UIApplication.shared.canOpenURL(URL(string: "tel:6175551212")!) // (should be true ios 10+? or is there a permission you have to ask for?)
    }
    
    func initialize_database() {
        Recline.shared.open()
        StudyManager.sharedInstance.loadDefaultStudy()
    }
        
    func setupThatDependsOnDatabase(_ launchOptions: [UIApplication.LaunchOptionsKey: Any]?) {
        // IF A NOTIFICATION WAS RECEIVED while app was in killed state there will be launch options!
        if launchOptions != nil {
            if let informationDictionary = launchOptions?[UIApplication.LaunchOptionsKey.remoteNotification] as? Dictionary<AnyHashable, Any> {
                self.handleSurveyNotification(informationDictionary)
            }
        }
        
        // get any (delivered) notifications
        UNUserNotificationCenter.current().getDeliveredNotifications { (notifications: [UNNotification]) in
            for notification in self.oldestFirst(notifications) {
                self.handleSurveyNotification(notification.request.content.userInfo)
            }
        }
        // okay we currently are blanket removing notifications, not ideal.
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        self.transitionToLoadedAppState()
        PhoneStateCollector.noteLaunch()  // dev-only phone-state report, after the database is up
    }
    
    /// Run this function once at app boot and it will rerun itself every minute,
    /// updating some stored values that are in turn reported to the server.
    func deviceInfoUpdateLoop() {
        // This takes an amount of time to run / must be run ~asynchronously
        UNUserNotificationCenter.current().getNotificationSettings(completionHandler: { settings in
            Ephemerals.notification_permission = switch settings.authorizationStatus {
            case .notDetermined: "not_determined"
            case .denied: "denied"
            case .authorized: "authorized"
            case .provisional: "provisional"
            case .ephemeral: "ephemeral"
            @unknown default: "unknown: '\(settings.authorizationStatus.rawValue)'"
            }
        })

        // locationServicesEnabledDescription and notification_permission are device info datapoints taht need to be checked on periiodically
        // because they require async calls to get their values, and we can't wait on them every time we do a network request.
        Ephemerals.locationServicesEnabledDescription = CLLocationManager.locationServicesEnabled().description
        Ephemerals.significantLocationChangeMonitoringAvailable = CLLocationManager.significantLocationChangeMonitoringAvailable().description
        
        // backgroundRefreshStatus needs to be run on the main thread, but we can do this asynchronously somehow? and that's better? hunh?
        DispatchQueue.main.async {
            Ephemerals.backgroundRefreshStatus = switch UIApplication.shared.backgroundRefreshStatus {
            case .available: "available"
            case .denied: "denied"
            case .restricted: "restricted"
            @unknown default: "unknown: '\(UIApplication.shared.backgroundRefreshStatus.rawValue)'"
            }
        }
        // print("UIApplication.shared.backgroundTimeRemaining:", UIApplication.shared.backgroundTimeRemaining)
        updateBackgroundTasksCount()
        
        BACKGROUND_DEVICE_INFO_QUEUE.asyncAfter(deadline: .now() + DEVICE_INFO_UPDATE_PERIOD, execute: self.deviceInfoUpdateLoop)
    }
    
    /// anything that depends on app state at initialization time needs to go after this has run
    func transitionToLoadedAppState() {
        self.transition_count += 1
        Ephemerals.transition_count = self.transition_count
        // print("transitionToLoadedAppState incremented to \(self.transition_count)")

        if let currentStudy = self.currentStudy {
            if currentStudy.participantConsented {
                StudyManager.sharedInstance.startStudyDataServices()
            }
            
            if !self.isLoggedIn {
                // Login view - [when the animation works] the main screen is visible briefly. This
                // is fine becausewe aren't really protecting any data here.
                self.changeRootViewControllerWithIdentifier("login")
            } else {
                // We are logged in, have completed onboarding: load main interface
                if currentStudy.participantConsented {
                    self.changeRootViewControllerWithIdentifier("mainView")
                } else { // otherwise load onboarding
                    self.changeRootViewController(ConsentManager().consentViewController)
                }
            }
            self.initializeFirebase()
            
            // schedule the heartbeats (after the database is ready, apparently, but there were a lot of race condition errors so this might not be necessary)
            scheduleAllHeartbeats()
        } else {
            // If there is no study loaded, then it's obvious.  We need the onboarding flow from the beginning.
            self.changeRootViewController(OnboardingManager().onboardingViewController)
        }
    }

    /// Compares password to the stored password, but also sets password if there is no password due a bug where
    /// the app (or keychain?) up and forgets the password. This app doesn't actually have any data to show the user,
    /// the password is for show/getting the app through the original IRB/participant security theater.
    func checkPasswordAndLogin(_ password: String) -> Bool {
        // uncomment these lines to make login always succeed, useful for debugging patterns.
        // ApiManager.sharedInstance.password = PersistentPasswordManager.sharedInstance.passwordForStudy() ?? ""
        // self.isLoggedIn = true
        // return true
        
        // 2.2.1: there was a bug where access of passwordForStudy using the optional-force operoter (then line 169), e.g.
        //    PersistentPasswordManager.sharedInstance.passwordForStudy()!
        // would error as null. Using the optional coalescing operator should fix it
        var storedPassword: String = PersistentPasswordManager.sharedInstance.passwordForStudy() ?? ""
        // print("incoming password: '\(password)'")
        // print("current password: '\(storedPassword)'")

        // If there is somehow a situation where no stored password is set, take the new password and set it.
        //  THIS EXISTS PURELY TO FIX A THEORETICAL BUG WHERE PASSWORDS WERE SOMEHOW RESET,
        //  BUT THE SOURCE OF THAT BUG WAS PROBABLY A CHANGE OF APP BUILD CREDENTIALS.
        let check = AppDelegateLogic.checkEnteredPassword(entered: password, stored: storedPassword)
        if let passwordToStore = check.passwordToStore {
            PersistentPasswordManager.sharedInstance.storePassword(passwordToStore)
            storedPassword = PersistentPasswordManager.sharedInstance.passwordForStudy()!
        }

        if check.passwordMatches {
            ApiManager.sharedInstance.password = storedPassword
            self.isLoggedIn = true
            Ephemerals.lastSuccessfulLogin = self.currentTimestamp
            return true
        }
        return false
    }

    //##############################################################################################
    ////////////////////////////////////// APPLICATION WILL X //////////////////////////////////////
    //##############################################################################################

    func applicationWillEnterForeground(_ application: UIApplication) {
        print("applicationWillEnterForeground")
        
        // Called as part of the transition from the background to the inactive (Eli does not know who wrote "inactive") state.
        // here you can undo many of the changes made on entering the background.
        UNUserNotificationCenter.current().getDeliveredNotifications {
            (notifications: [UNNotification]) in
            for notification in self.oldestFirst(notifications) {
                self.handleSurveyNotification(notification.request.content.userInfo)
            }
        }
        
        // clear any notification center items.
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        
        // logout timer check
        if let timeEnteredBackground = timeEnteredBackground,
            let study = self.currentStudy,
            let settings = study.studySettings
        {
            if self.isLoggedIn {
                let loginExpires = timeEnteredBackground.addingTimeInterval(Double(settings.secondsBeforeAutoLogout))
                // old incomprehensible code for identifying if the logout timer has passed. It works, just leave it
                if loginExpires.compare(Date()) == ComparisonResult.orderedAscending {
                    self.isLoggedIn = false
                    self.transitionToLoadedAppState()
                }
            }
        } else {
            self.isLoggedIn = false
        }
    }

    func application(
        _ application: UIApplication,
        willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        print("applicationWillFinishLaunchingWithOptions")
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        // Called when the application is about to terminate. Save data if appropriate. See also
        // applicationDidEnterBackground:.
        print("applicationWillTerminate")
        if let study = self.currentStudy {
            study.lastApplicationWillTerminate = self.currentTimestamp
            Recline.shared.save(study)
        }
        
        AppEventManager.sharedInstance.logAppEvent(event: "terminate", msg: "Application terminating")
        
        // StudyManager.stop() includes a call to TimerManager.stop(), which calls finishCollecting
        // on data services, which always includes a call to DataStorage.reset(), which will FLUSH,
        // retire, and move live files to the upload folder.
        // Survey and SurveyTimings files - should be left in the folder to be moved on next app
        // launch to the uploads folders - but they don't have background writes so that's fine.
        StudyManager.sharedInstance.stop()
        print("applicationWillTerminate exiting")
    }

    func applicationWillResignActive(_ application: UIApplication) {
        // Sent when the application is about to move from active to inactive state. This can occur
        // for certain types of temporary interruptions (such as an incoming phone call or SMS
        // message) or when the user quits the application and it begins the transition to the
        // background state. Use this method to pause ongoing tasks, disable timers, and throttle
        // down OpenGL ES frame rates. Games should use this method to pause the game.
        print("applicationWillResignActive")
    }

    // Test launches (dn8, un8, UI tests) pass BEIWE_KEEP_SCREEN_ON=1 so a test phone never auto-locks mid-run. No
    // DEBUG compilation condition is set for Debug2, so check for -Onone (debug assertions), which Release2 never is.
    var keepScreenOn: Bool {
        return _isDebugAssertConfiguration() && ProcessInfo.processInfo.environment["BEIWE_KEEP_SCREEN_ON"] == "1"
    }

    /// Set in didFinishLaunching only, before the scene is active, the flag did not hold (phone locked anyway);
    /// so it is set again on every activation and re-asserted every 15 s (audio surveys turn it off when done).
    func startKeepScreenOn() {
        guard self.keepScreenOn, self.keepScreenOnTimer == nil else { return }
        self.assertKeepScreenOn()
        self.keepScreenOnTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.assertKeepScreenOn()
        }
    }

    func assertKeepScreenOn() {
        guard self.keepScreenOn else { return }
        // false then true: UIKit skips a set to the value it thinks it already has
        UIApplication.shared.isIdleTimerDisabled = false
        UIApplication.shared.isIdleTimerDisabled = true
    }

    //##############################################################################################
    /////////////////////////////////////// APPLICATION DID X //////////////////////////////////////
    //##############################################################################################

    func applicationDidBecomeActive(_ application: UIApplication) {
        // Restart any tasks that were paused (or not yet started) while the application was inactive. If the application was previously in the background, optionally refresh the user interface.
        print("applicationDidBecomeActive")
        self.assertKeepScreenOn()
        Ephemerals.lastApplicationDidBecomeActive = self.currentTimestamp
        PhoneStateCollector.noteEvent("became_active")
        AppEventManager.sharedInstance.logAppEvent(event: "foreground", msg: "Application entered foreground")

        // Send FCM Token everytime the app launches
        if ApiManager.sharedInstance.patientId != "" /* && FirebaseApp.app() != nil*/ {
            if let token = Messaging.messaging().fcmToken {
                self.sendFCMToken(fcmToken: token)
            }
        }
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // Use this method to release shared resources, save user data, invalidate timers, and store
        // enough application state information to restore your application to its current state in
        // case it is terminated later. If your application supports background execution, this
        // method is called instead of applicationWillTerminate: when the user quits.
        print("applicationDidEnterBackground")
        Ephemerals.lastApplicationDidEnterBackground = self.currentTimestamp
        self.timeEnteredBackground = Date()
        PhoneStateCollector.noteEvent("entered_background")
        AppEventManager.sharedInstance.logAppEvent(event: "background", msg: "Application entered background")
    }

    func applicationDidReceiveMemoryWarning(_ application: UIApplication) {
        print("applicationDidReceiveMemoryWarning")
        Ephemerals.lastApplicationDidReceiveMemoryWarning = self.currentTimestamp
        PhoneStateCollector.noteEvent("memory_warning")
        AppEventManager.sharedInstance.logAppEvent(event: "memory_warn", msg: "Application received memory warning")
    }

    func applicationProtectedDataDidBecomeAvailable(_ application: UIApplication) {
        print("applicationProtectedDataDidBecomeAvailable")
        self.lockEvent.emit(false)
        PhoneStateCollector.noteEvent("protected_data_available")
        AppEventManager.sharedInstance.logAppEvent(event: "unlocked", msg: "Phone/keystore unlocked")
    }

    func applicationProtectedDataWillBecomeUnavailable(_ application: UIApplication) {
        print("applicationProtectedDataWillBecomeUnavailable")
        self.lockEvent.emit(true)
        PhoneStateCollector.noteEvent("protected_data_unavailable")
        AppEventManager.sharedInstance.logAppEvent(event: "locked", msg: "Phone/keystore locked")
    }

    //##############################################################################################
    ///////////////////////////////////////////// PERMISSIONS //////////////////////////////////////
    //##############################################################################################

    /// this function gets called when CLAuthorization status changes
    func locationManager(_ manager: CLLocationManager, didChangeAuthorization status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined:
            // If status has not yet been determied, ask for authorization
            manager.requestAlwaysAuthorization()
            break
        case .authorizedWhenInUse:
            // If authorized when in use
            self.locationPermission = false
            break
        case .authorizedAlways:
            // If always authorized
            self.locationPermission = true
            break
        case .restricted:
            // If restricted by e.g. parental controls. User can't enable Location Services
            self.locationPermission = false
            break
        case .denied:
            // If user denied your app access to Location Services, but can grant access from Settings.app
            self.locationPermission = false
            break
        default:
            break
        }
    }

    //##############################################################################################
    /////////////////////////////////////// REAL NOTIFICATION CODE /////////////////////////////////
    //##############################################################################################

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("Failed to register for notifications: \(error.localizedDescription)")
        AppEventManager.sharedInstance.logAppEvent(event: "push_notification", msg: "Failed to register for notifications: \(error.localizedDescription)")
    }

    // eventually called after the participant receives a notification while the participant is in the background
    // this callback will not be fired until the user taps on the notification launching the application.
    func application(_ application: UIApplication, didReceiveRemoteNotification messageInfo: [AnyHashable: Any]) {
        if let study = self.currentStudy {
            study.lastBackgroundPushNotificationReceived = self.currentTimestamp
            Recline.shared.save(study)
        }
        
        AppEventManager.sharedInstance.logAppEvent(event: "push_notification", msg: "Background push notification received")
        self.printMessageInfo(messageInfo)

        // if the notification is for a survey
        if messageInfo["survey_ids"] != nil {
            self.handleSurveyNotification(messageInfo)
        }
    }
    
    // called when receiving notification while app is in foreground
    /// If you are receiving a notification message while your app is in the background,
    /// this callback will not be fired until the user taps on the notification launching the application.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification messageInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        print("Foreground push notification received func application")
        if let study = self.currentStudy {
            study.lastForegroundPushNotificationReceived = self.currentTimestamp
            Recline.shared.save(study)
        }
        
        AppEventManager.sharedInstance.logAppEvent(
            event: "push_notification", msg: "Foreground push notification received")
        self.printMessageInfo(messageInfo)

        // if the notification is for a survey
        if messageInfo["survey_ids"] != nil {
            self.handleSurveyNotification(messageInfo)
        }
        completionHandler(UIBackgroundFetchResult.newData)
    }
    
    /// convenience print function when receiving a notification, uncomment body to print this in several useful locations.
    func printMessageInfo(_ messageInfo: [AnyHashable: Any]) {
        print("Push notification message contents:")
        print(messageInfo)
    }

    /// Alternate type that handles some casting, it works.
    func printMessageInfo(_ notificationRequest: UNNotificationRequest) {
        let messageInfoDict: [AnyHashable: Any] = notificationRequest.content.userInfo
        self.printMessageInfo(messageInfoDict)
    }
    
    /// The userNotificationCenter functions receive a UNNotification that has to be cast to a UNNotificationRequest and then a dict
    func handleSurveyNotification(_ notificationRequest: UNNotificationRequest) {
        let messageInfo: [AnyHashable: Any] = notificationRequest.content.userInfo
        self.handleSurveyNotification(messageInfo)
    }
    
    /// Delivered notifications arrive in no documented order; handle the backlog oldest sent_time first (BD23).
    func oldestFirst(_ notifications: [UNNotification]) -> [UNNotification] {
        return AppDelegateLogic.sortedBySentTime(notifications) { $0.request.content.userInfo["sent_time"] as? String }
    }

    /// Code to run when receiving a push notification with surveys in it. Called from an AppDelegate extension.
    /// Checks for any new surveys on the server and pops any survey notifications indicated in the push notificattion
    func handleSurveyNotification(_ messageInfo: Dictionary<AnyHashable, Any>) {
        #if UITEST_SEEDING
        // UI-test seam (Debug2 only): a push may carry a survey list that stands in for a successful download
        if let json = messageInfo["uitest_surveys_json"] as? String { StudyManager.sharedInstance.uitestReplaceSurveys(json: json) }
        #endif
        let sentTimeString: String? = messageInfo["sent_time"] as? String
        
        // payloads
        let surveyIdsString: String? = messageInfo["survey_ids"] as? String
        let notificationUUIDsJSONString: String? = messageInfo["survey_uuids_dict"] as? String

        // log uuids present - feature developed october 2021
        let survey_ids_to_notification_uuids = self.getAndUpdateRecievedNotificationDictUUIDs(notificationUUIDsJSONString)
        
        // unpack survey ids
        let surveyIds: [String] = self.jsonToSurveyIdArray(surveyIdsString)
        
        if surveyIds.isEmpty {
            // this is a backwards compatability / deterministic behavior to always hit the
            // backend for new surveys when receiving a notification.
            StudyManager.sharedInstance.checkForNewSurveys(surveyIds: [])
            return
        }
        
        // activate received notifications
        StudyManager.sharedInstance.checkForNewSurveys(
            surveyIds: surveyIds,
            sentTime: AppDelegateLogic.isoStringToTimeInterval(timeString: sentTimeString),  // stored as ActiveSurvey.received
            survey_ids_to_notification_uuids: survey_ids_to_notification_uuids
        )
    }
    
    /// Just json string to array of strings with debug print statements.
    func jsonToSurveyIdArray(_ json_string: String?) -> [String] {
        guard let json_string = json_string else {
            return []
        }
        // print("received survey_ids:, `\(json_string)`")
        // do we want to crash here on malformed data?
        // Yes. If we receives malformed data at this key value something is very wrong.
        let surveyIds = try! AppDelegateLogic.surveyIdsFromPushJson(json_string)
        
        for surveyId in surveyIds {
            let msg: String
            if !(self.currentStudy?.surveyExists(surveyId: surveyId) ?? false) {
                msg = "Received notification for new survey \(surveyId)"
            } else {
                msg = "Received notification for survey \(surveyId)"
            }
            AppEventManager.sharedInstance.logAppEvent(event: "push_notification", msg: msg)
        }
        return surveyIds
    }
    
    func getAndUpdateRecievedNotificationDictUUIDs(_ notificationIdsJsonListString: String?) -> [String: [String]] {
        guard let notificationIdsJsonListString = notificationIdsJsonListString else {
            // print("received no notification_uuids")
            return [:]
        }
        // print("received notification_uuids:, `\(notificationIdsJsonListString)`")
        
        // unpack the dict of [survey_uuid: notification_uuid
        let survey_ids_to_notification_uuids: [String: [String]] = try! JSONDecoder().decode(
            [String: [String]].self, from: Data(notificationIdsJsonListString.utf8)
        )
        
        let study = self.currentStudy!
        let receivedAt = dateFormatLocalWithMs(Date())
        SurveyLock.with {  // getDeliveredNotifications callbacks land here off main
            // weird but this is the appropriate location to initialize it.
            if study.surveyPushNotificationUUIDs == nil {
                study.surveyPushNotificationUUIDs = [String]()
            }
            
            // the historical list is sent to the backend, the backend only needs the notification uuid.
            study.surveyPushNotificationUUIDs!.append(contentsOf: AppDelegateLogic.notificationUuidsToRecord(
                receivedAt: receivedAt, surveyIdsToNotificationUuids: survey_ids_to_notification_uuids
            ))
        }
        return survey_ids_to_notification_uuids
    }
    
    //##############################################################################################
    //////////////////////////////////////////// Firebase Stuff ////////////////////////////////////
    //##############################################################################################

    func firebaseLoop() {
        // The app cannot register with firebase until it gets a token, which only occurs at registration time, and it needs access to the appDelegate.
        // This must be called after FirebaseApp.configure(), so we dispatch it and wait until the app is initialized from RegistrationViewController...
        GLOBAL_BACKGROUND_QUEUE.async {
            while !StudyManager.real_study_loaded {
                sleep(1) // print("waiting for study to load")
            }
            while FirebaseApp.app() == nil { // FirebaseApp.app() emits the firebase spam log
                sleep(1) // print("waiting firbase app to be ready")
            }
            // App crashes if this isn't called on main thread
            DispatchQueue.main.async {
                // the first Messaging.messaging() call builds the messaging component and its app delegate
                // swizzler, which read UIApplication.delegate (Main Thread Checker, GH58)
                Messaging.messaging().delegate = self
                UNUserNotificationCenter.current().delegate = self
                UIApplication.shared.registerForRemoteNotifications()
                if let token = Messaging.messaging().fcmToken {
                    self.sendFCMToken(fcmToken: token)
                }
            }
        }
    }

    func initializeFirebase() {
        // safely checks whether to start firebase.
        if ApiManager.sharedInstance.patientId != "" && FirebaseApp.app() == nil {
            self.checkFirebaseCredentials()
            let token = Messaging.messaging().fcmToken
            self.sendFCMToken(fcmToken: token ?? "")
        }
    }
    
    func configureFirebase(studySettings: StudySettings) {
        let options = FirebaseOptions(
            googleAppID: studySettings.googleAppID, gcmSenderID: studySettings.gcmSenderID)
        options.apiKey = studySettings.apiKey
        options.projectID = studySettings.projectID
        options.bundleID = studySettings.bundleID
        options.clientID = studySettings.clientID
        options.databaseURL = studySettings.databaseURL
        options.storageBucket = studySettings.storageBucket
        // firebase is pretty noisy, so we can squash the excess. (this does not squash the
        // "The default Firebase app has not yet been configured" error, wish it did.)
        FirebaseConfiguration.shared.setLoggerLevel(.min)

        // initialize Firebase on the main thread
        DispatchQueue.main.async {
            // this used to depend on what version of beiwe (with or without pre-filled server url)
            FirebaseApp.configure(options: options)
        }
    }

    func checkFirebaseCredentials() {
        // case: unregistered - return early
        guard let studySettings = self.currentStudy?.studySettings else {
            AppEventManager.sharedInstance.logAppEvent(
                event: "push_notification", msg: "Unable to configure Firebase App. No study found.")
            return
        }
        // case: the registered server did not have push notification credentials
        if studySettings.googleAppID == "" {
            return
        }
        // Configure firebase
        if FirebaseApp.app() == nil {
            self.configureFirebase(studySettings: studySettings)
            AppEventManager.sharedInstance.logAppEvent(
                event: "push_notification", msg: "Registered for push notifications with Firebase")
        }
    }

    /// dispatches the fcm update request, managing retry logic
    func sendFCMToken(fcmToken: String) {
        self.fcmToken = fcmToken
        if fcmToken != "" {
            let fcmTokenRequest = FCMTokenRequest(fcmToken: fcmToken)
            ApiManager.sharedInstance.makePostRequest(
                fcmTokenRequest, completion_handler: self.fcmToken_responseHandler)
        }
    }
    
    // the completion/retry logic for
    func fcmToken_responseHandler(_ response: DataResponse<String>) {
        var error_string = ""
        switch response.result {
        case .success:
            if let statusCode = response.response?.statusCode {
                // only 200 codes are valid.
                if statusCode < 200 || statusCode >= 300 {
                    error_string = "status code \(statusCode)"
                } // else clause here would trigger on real success
            } else {
                error_string = "unknown error"
            }
        case .failure:
            error_string = String(describing: response.error)
        }
        // retry in 30 minutes if this is was broken
        if error_string != "" {
            print("fcm request had an error (\(error_string)), retrying in 30 minutes")
            AppEventManager.sharedInstance.logAppEvent(
                event: "push_notification", msg: "Error registering FCM token: \(error_string)")
            GLOBAL_DEFAULT_QUEUE.asyncAfter(
                deadline: .now() + FCM_REFRESH_REQUEST_PERIOD, execute: { self.sendFCMToken(fcmToken: self.fcmToken) })
        }
    }
    
    //##############################################################################################
    /////////////////////////////////////////////// STUFF //////////////////////////////////////////
    //##############################################################################################

    func initializeUI() {
        // set up colors for researchkit, set the launch screen view.
        let rkAppearance: UIView = UIView.appearance(whenContainedInInstancesOf: [ORKTaskViewController.self])
        rkAppearance.tintColor = AppColors.tintColor
        // set core ui to load launch screen - this is only called at app-open, don't wrap in DispatchQueue.main.async
        self.storyboard = UIStoryboard(name: "Main", bundle: Bundle.main)
        // the window is created by SceneDelegate, see sceneDidCreateWindow.
    }
    
    // required starting is xcode 27
    /// Called by SceneDelegate when the window exists (after application(_:didFinishLaunchingWithOptions:)).
    func sceneDidCreateWindow(_ window: UIWindow) {
        StudyManager.sharedInstance.makeUploadDueOnForegroundLaunch(secondsSinceLaunch: Date().timeIntervalSince(self.lastAppStart))
        if let pending = self.pendingRootViewController {
            // a transition was requested before the window existed, honor it instead of the launch screen.
            self.pendingRootViewController = nil
            window.rootViewController = pending
        } else {
            window.rootViewController = UIStoryboard(
                name: "LaunchScreen", bundle: Bundle.main).instantiateViewController(withIdentifier: "launchScreen")
        }
        window.makeKeyAndVisible()
    }

    /// Helper function for setting root view controller by name
    func changeRootViewControllerWithIdentifier(_ identifier: String!) {
        if identifier == self.currentRootView {
            return
        }
        // the parentheses are required for the forced unwrap... why?
        let desiredViewController: UIViewController = (self.storyboard?.instantiateViewController(withIdentifier: identifier))!
        self.changeRootViewController(desiredViewController, identifier: identifier)
    }
    
    /// Encapsulates the rootviewcontroller update operation in a DispatchQueue.main.async, all transitions like this
    /// should be in one, the black screen bug was terrible.
    func changeRootViewController(_ desiredViewController: UIViewController, identifier: String? = nil) {
        // OK. I think we have a race condition somewhere that causes the black screen bug "here" (it might be the other thread).
        // The race condition we encountered was in the call to set the login screen when the login timer expires and the user.
        // This message always got printed when the bug occurred (I think always, could be wrong about that):
        //     This method can cause UI unresponsiveness if invoked on the main thread. Instead, consider waiting for the
        //       `-locationManagerDidChangeAuthorization:` callback and checking `authorizationStatus` first. """
        // (The referenced code is part of the check for location permissions.)
        // The fix is to wrap this rootview controller and animation in DispatchQueue.main.async.
        // This seems so critical and difficult to debug that we will just ALWAYS do it, I guess.
        // UPDATE:
        //   Based on review of my logs of old black screen bugs that I kept around it looks like the authorizationStatus message
        //   did NOT always co-occur.  If true (I definitely purged some lines from those logs) then we still have an unknown
        //   proximate cause / source of the thing I'm going to continue to call a race condition.
        DispatchQueue.main.async {
            self.currentRootView = identifier
            // the scene may not have connected yet, SceneDelegate will apply this once the window exists.
            // required starting is xcode 27
            guard let window = self.window else {
                self.pendingRootViewController = desiredViewController
                return
            }
            // snapshotView returns nil when the window hasn't been rendered (seen in the wild right at launch), in
            // which case there is nothing to animate, just swap the root.
            guard let snapshot: UIView = window.snapshotView(afterScreenUpdates: true) else {
                window.rootViewController = desiredViewController
                return
            }
            desiredViewController.view.addSubview(snapshot)
            window.rootViewController = desiredViewController
            // simple zoom animation for transitions
            UIView.animate(withDuration: 0.3, animations: { () in
                snapshot.layer.opacity = 0
                snapshot.layer.transform = CATransform3DMakeScale(1.5, 1.5, 1.5)
            }, completion: { (_: Bool) in
                snapshot.removeFromSuperview()
            })
        }
    }

    
    //##############################################################################################
    //////////////////////////////////////// SENTRY STUFF //////////////////////////////////////////
    //##############################################################################################
    
    // loads sentry key, prints an error if it doesn't work.
    func setupSentry() {
        #if UITEST_SEEDING
        if ProcessInfo.processInfo.environment[UITEST_STUDY_JSON_KEY] != nil || AppDelegate.fakeStudySeedFilePresent() {
            return // UI test and fake-study runs would flood the dev DSN
        }
        #endif
        // print("setupSentry")
        // only report errors from devices registered to the onnela lab domain - we have error
        // reporting limits that the devs have to pay for, and disclosure of arbitrary information
        // in an error report is a potential liability.
        // aaaaand the value isn't loaded because it has not been instantiated yet so this doesn't work at alllll...
        // if let studyURL = self.currentStudy?.customApiUrl {
        //     if studyURL.contains(Constants.FIRST_PARTY_SERVER_DOMAIN_FOR_ERROR_REPORTING) {
        //         print("1st party server, enabling sentry.")
        //     } else {
        //         print("3rd party server, disabling sentry.")
        //         return
        //     }
        // }
        
        do {
            let dsn_name = SentryConfiguration.sharedInstance.settings["sentry-dsn"] as? String ?? "dev"
            let dsn: String
            if dsn_name == "release" {
                dsn = SentryKeys.release_dsn
            } else if dsn_name == "dev" {
                dsn = SentryKeys.development_dsn
            } else { throw "Invalid Sentry configuration" }
            
            SentrySDK.start { (options: Options) in
                options.dsn = dsn
                options.debug = false // Enabled debug when first installing is always helpful
                options.releaseName = Constants.APP_INFO_SHORT
                options.swiftAsyncStacktraces = true
                options.enableCrashHandler = true
                // options.enableMetrics = true  // depricated
                // options.enableDefaultTagsForMetrics = true  // depricated
                // options.attachScreenshot = true // This adds a screenshot to the error events
                options.attachViewHierarchy = true // This adds the view hierarchy to the error events
                options.enableCaptureFailedRequests = false
            }
        } catch let error {
            print("Error loading Sentry DSN: \(error)\nSentry will not be enabled.")
        }
    }
    
    // we have a couple odd points in the app lifecycle that mean we can't default
    // these values in without some extra logic.
    func setupSentryTags() {
        // these are SentryScope objects
        if !StudyManager.real_study_loaded {
            SentrySDK.configureScope { (scope: Scope) in
                scope.setTags([
                    "user_id": "no study",
                    "server_url": "no study",
                ])
            }
            return
        }
        
        if let study = self.currentStudy {
            SentrySDK.configureScope { (scope: Scope) in
                scope.setTags([
                    "user_id": study.patientId ?? "nil",
                    "server_url": study.customApiUrl ?? "nil",
                ])
            }
        } else {
            SentrySDK.configureScope { (scope: Scope) in
                scope.setTags([
                    "user_id": "bad config",
                    "server_url": "bad config",
                ])
            }
        }
    }
}

// ios_10_message_handling
@available(iOS 10, *)
extension AppDelegate: UNUserNotificationCenterDelegate {
    // Receive displayed notifications for iOS 10 devices.
    // THIS ONE is called when RECEIVING a notification while app is in FOREGROUND.
    /// The method will be called on the delegate only if the application is in the foreground. If
    /// the method is not implemented or the handler is not called in a timely manner then the
    /// notification will not be presented. The application can choose to have the notification
    /// presented as a sound, badge, alert and/or in the notification list. This decision should be
    /// based on whether the information in the notification is otherwise visible to the user.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // print("Foreground push notification received in extension 1")
        AppEventManager.sharedInstance.logAppEvent(event: "push_notification", msg: "Foreground push notification received")
        self.printMessageInfo(notification.request)
        self.handleSurveyNotification(notification.request)
        completionHandler([]) // Change to preferred presentation option
    }

    // THIS ONE is called when TAPPING on notification when app is in BACKGROUND.
    /// The method will be called on the delegate when the user responded to the notification by
    /// opening the application, dismissing the notification, or choosing a UNNotificationAction.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        // print("Background push notification received in extension 2")
        AppEventManager.sharedInstance.logAppEvent(event: "push_notification", msg: "Background push notification received")
        self.printMessageInfo(response.notification.request)
        self.handleSurveyNotification(response.notification.request)
        completionHandler()
    }
}

// refresh_token code
extension AppDelegate: MessagingDelegate {
    func messaging(_ messaging: Messaging, didReceiveRegistrationToken fcmToken: String?) {
        let dataDict: [String: String] = ["token": fcmToken ?? ""]
        NotificationCenter.default.post(name: Notification.Name("FCMToken"), object: nil, userInfo: dataDict)
        // Note: This callback is fired at each app startup and whenever a new token is generated.

        // wait until user is registered to send FCM token, runs on background thread
        GLOBAL_BACKGROUND_QUEUE.async {
            while ApiManager.sharedInstance.patientId == "" {
                sleep(1)
            }
            self.sendFCMToken(fcmToken: fcmToken ?? "")
        }
    }
}

//##################################################################################################
///////////////////////////////////////////// UI TESTS ////////////////////////////////////////////
//##################################################################################################

#if UITEST_SEEDING
// Debug2 only (SWIFT_ACTIVE_COMPILATION_CONDITIONS); Release2 never compiles this.
let UITEST_STUDY_JSON_KEY = "BEIWE_UITEST_STUDY_JSON"
let UITEST_PASSWORD_KEY = "BEIWE_UITEST_PASSWORD"

// Seed file: fake-study runs without a debugger (BGTasks only run unattached). Tooling puts
// {"study": <Study JSON>, "password": "..."} in Documents; consumed once so a relaunch keeps the run's data.
let FAKESTUDY_SEED_FILE = "beiwe_fakestudy_seed.json"
let FAKESTUDY_SEED_CONSUMED_FILE = "beiwe_fakestudy_seed.consumed.json"

extension AppDelegate {
    private static func documentsFile(_ name: String) -> URL? {
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(name)
    }

    /// True when a seed file (pending or already consumed) is present; setupSentry uses it to stay quiet.
    static func fakeStudySeedFilePresent() -> Bool {
        return [FAKESTUDY_SEED_FILE, FAKESTUDY_SEED_CONSUMED_FILE].contains {
            documentsFile($0).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        }
    }

    /// Replaces the whole database with the study; normal routing then shows mainView.
    private func installSeedStudy(_ study: Study, password: String) {
        Recline.shared.deleteDatabaseForUITests()
        Recline.shared.open()
        Recline.shared.save(study)
        PersistentPasswordManager.sharedInstance.storePassword(password)
        self.isLoggedIn = true  // read by transitionToLoadedAppState
    }

    /// BeiweUITests launch with a Study JSON (registration + survey payload shapes) so they skip registration.
    /// Env wins over the seed file. Env path replaces the database every launch.
    func seedUITestStudyIfRequested() {
        let env = ProcessInfo.processInfo.environment
        if let json = env[UITEST_STUDY_JSON_KEY] {
            guard let study = Mapper<Study>().map(JSONString: json) else {
                fatalError("\(UITEST_STUDY_JSON_KEY) did not map to a Study")
            }
            installSeedStudy(study, password: env[UITEST_PASSWORD_KEY] ?? "uitest")
            return
        }
        seedFromFileIfPresent()
    }

    /// Bad file: leave it in place, log, no crash (a typo must not brick the app).
    private func seedFromFileIfPresent() {
        guard let url = AppDelegate.documentsFile(FAKESTUDY_SEED_FILE),
              FileManager.default.fileExists(atPath: url.path) else {
            return
        }
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let studyObj = obj["study"],
              let studyData = try? JSONSerialization.data(withJSONObject: studyObj),
              let studyJSON = String(data: studyData, encoding: .utf8),
              let study = Mapper<Study>().map(JSONString: studyJSON) else {
            NSLog("fakestudy seed: \(FAKESTUDY_SEED_FILE) is not {\"study\": <Study JSON>}; not seeding")
            return
        }
        // Only the file path is restricted; the env path is set by whoever launches the app.
        guard AppDelegateLogic.isFakeStudyHost(customApiUrl: study.customApiUrl) else {
            NSLog("fakestudy seed: customApiUrl host does not end in .invalid; not seeding")
            return
        }
        // Consume first, install second: if the move fails nothing was installed, so a relaunch cannot
        // reseed and wipe the database of a run in progress.
        guard let done = AppDelegate.documentsFile(FAKESTUDY_SEED_CONSUMED_FILE) else {
            return
        }
        try? FileManager.default.removeItem(at: done)
        do {
            try FileManager.default.moveItem(at: url, to: done)
        } catch {
            NSLog("fakestudy seed: could not rename the seed file; not seeding: \(error)")
            return
        }
        installSeedStudy(study, password: (obj["password"] as? String) ?? "uitest")
        NSLog("fakestudy seed: seeded from \(FAKESTUDY_SEED_FILE)")
    }
}
#endif
