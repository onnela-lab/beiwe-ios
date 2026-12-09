import Foundation
import ObjectMapper

// survey state is hit from main, network and heartbeat threads. recursive; never hold it across IO, UI or queue.sync
enum SurveyLock {
    private static let mutex = NSRecursiveLock()
    static func lock() { mutex.lock() }
    static func unlock() { mutex.unlock() }
    static func with<T>(_ body: () throws -> T) rethrows -> T {
        mutex.lock()
        defer { mutex.unlock() }
        return try body()
    }
}

class Study: ReclineObject {
    // StudySettings is (probably?) saved recursively as it is a mappable - if that's how Recline works
    var studySettings: StudySettings?
    
    // constants (these should not change after registration)
    var participantConsented: Bool = false
    var patientId: String?
    var patientPhoneNumber: String = "" // uh, I don't think this is used?
    var clinicianPhoneNumber: String?
    var raPhoneNumber: String?
    var customApiUrl: String?
    var fuzzGpsLongitudeOffset: Double = 0.0
    var fuzzGpsLatitudeOffset: Double = 0.0
    var registerDate: Int64?
    
    // app state
    var nextUploadCheck: Int64?
    var nextSurveyCheck: Int64?
    var nextDeviceSettingsCheck: Int64?
    var lastBadgeCnt = 0
    var submittedAudioSurveys: Int = 0 // These are counters that state the total number of submitted surveys
    var submittedTrackingSurveys: Int = 0
    var surveyPushNotificationUUIDs: [String]?
    /// BD23: survey id -> notification uuids already applied by `activate_surveys`. Kept forever; lives here and not on
    /// ActiveSurvey so it survives submission. nil on installs from before the field = empty. Read and written under SurveyLock.
    var appliedSurveyEventIds: [String: [String]]?
    
    // app state tracking - default value is "never_populated"
    var lastBackgroundPushNotificationReceived = Constants.DEFAULT_UNPOPULATED_APPINFO
    var lastForegroundPushNotificationReceived = Constants.DEFAULT_UNPOPULATED_APPINFO
    var lastApplicationWillTerminate = Constants.DEFAULT_UNPOPULATED_APPINFO
    
    // Survey app state
    var surveys: [Survey] = []
    var activeSurveys: [String: ActiveSurvey] = [:]
    // randomize_with_memory: survey id -> question ids already shown this round (Android "<surveyId>-questionIds")
    var surveyQuestionMemory: [String: [String]] = [:]

    init(patientPhone: String, patientId: String, studySettings: StudySettings, apiUrl: String?) {
        super.init()
        self.patientPhoneNumber = patientPhone
        self.studySettings = studySettings
        self.patientId = patientId
        self.registerDate = Int64(Date().timeIntervalSince1970)
        self.customApiUrl = apiUrl
    }

    required init?(map: Map) {
        super.init(map: map)
    }

    // Mappable
    override func mapping(map: Map) {
        SurveyLock.lock(); defer { SurveyLock.unlock() }  // <- is inout even when saving, so serializing writes too
        super.mapping(map: map)
        self.patientPhoneNumber <- map["phoneNumber"]
        self.studySettings <- map["studySettings"]
        self.patientId <- map["patientId"]
        self.participantConsented <- map["participantConsented"]
        self.clinicianPhoneNumber <- map["clinicianPhoneNumber"]
        self.raPhoneNumber <- map["raPhoneNumber"]
        self.nextSurveyCheck <- (map["nextSurveyCheck"], TransformOf<Int64, NSNumber>(fromJSON: { $0?.int64Value }, toJSON: { $0.map { NSNumber(value: $0) } }))
        self.nextUploadCheck <- (map["nextUploadCheck"], TransformOf<Int64, NSNumber>(fromJSON: { $0?.int64Value }, toJSON: { $0.map { NSNumber(value: $0) } }))
        self.surveys <- map["surveys"]
        self.activeSurveys <- map["active_surveys"]
        self.surveyQuestionMemory <- map["survey_question_memory"]
        self.registerDate <- (map["registerDate"], TransformOf<Int64, NSNumber>(fromJSON: { $0?.int64Value }, toJSON: { $0.map { NSNumber(value: $0) } }))
        self.submittedAudioSurveys <- map["submittedAudioSurveys"]
        self.submittedTrackingSurveys <- map["submittedTrackingSurveys"]
        self.customApiUrl <- map["customApiUrl"]
        self.fuzzGpsLongitudeOffset <- map["fuzzGpsLongitudeOffset"]
        self.fuzzGpsLatitudeOffset <- map["fuzzGpsLatitudeOffset"]
        
        // this is so stupid. The way this works and What On Earth Recline is and how this mapping function I define could even possibly
        // magically be a 2-way binding for data simply isn't documented anywhere.  It just magically exists and is saved without explanaition.
        self.lastBackgroundPushNotificationReceived <- map["lastBackgroundPushNotificationReceived"]
        self.lastForegroundPushNotificationReceived <- map["lastForegroundPushNotificationReceived"]
        self.lastApplicationWillTerminate <- map["lastApplicationWillTerminate"]
        self.surveyPushNotificationUUIDs <- map["surveyPushNotificationUUIDs"]
        self.appliedSurveyEventIds <- map["appliedSurveyEventIds"]
    }

    func surveyExists(surveyId: String?) -> Bool {
        SurveyLock.lock(); defer { SurveyLock.unlock() }
        for survey in self.surveys {
            if survey.surveyId == surveyId {
                return true
            }
        }
        return false
    }
}
