import BeiweCore
import EmitterKit
import Hakuba
import ResearchKit
import Sentry
import UIKit
import XLActionController

class MainViewController: UIViewController {
    // infrastructure
    var listeners: [Listener] = [] // Listeners are part of EmitterKit
    var hakuba: Hakuba!
    
    // a selected survey
    var selectedSurvey: ActiveSurvey?
    
    // labels and buttons
    @IBOutlet weak var haveAQuestionLabel: UILabel!
    @IBOutlet weak var callClinicianButton: UIButton!
    @IBOutlet weak var footerSeperator: UIView!
    @IBOutlet weak var surveyTableView: UITableView!
    @IBOutlet var activeSurveyHeader: UIView!
    @IBOutlet var emptySurveyHeader: UIView!

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationController?.presentTransparentNavigationBar()
        
        // ic-user is the outline of a person in the upper left corner.
        let leftImage: UIImage? = UIImage(named: "user-settings")!.withRenderingMode(.alwaysOriginal)
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: leftImage, style: UIBarButtonItem.Style.plain, target: self, action: #selector(self.userButton)
        )
        let rightImage: UIImage? = UIImage(named: "ic-info")!.withRenderingMode(.alwaysOriginal)
        self.navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: rightImage, style: UIBarButtonItem.Style.plain, target: self, action: #selector(self.infoButton)
        )
        navigationController?.navigationBar.tintColor = UIColor.white
        navigationItem.rightBarButtonItem = nil

        // Do any additional setup after loading the view.
        // set up the survey table view
        self.hakuba = Hakuba(tableView: self.surveyTableView)
        self.surveyTableView.backgroundView = nil
        self.surveyTableView.backgroundColor = UIColor.clear
        // hakuba.registerCell(SurveyCell)

        let clinicianText: String = (
            StudyManager.sharedInstance.currentStudy?.studySettings?.callClinicianText ?? NSLocalizedString("default_call_clinician_text", comment: "")
        )
        self.callClinicianButton.setTitle(clinicianText, for: UIControl.State())
        self.callClinicianButton.setTitle(clinicianText, for: UIControl.State.highlighted)
        self.callClinicianButton.setTitle(clinicianText, for: UIControl.State.focused)

        // Hide call button if it's disabled in the study settings
        if !(StudyManager.sharedInstance.currentStudy?.studySettings?.callClinicianButtonEnabled)! {
            self.haveAQuestionLabel.isHidden = true
            self.callClinicianButton.isHidden = true
            // BS21: isHidden (and the accessibility flags) left both in the XCUI/VoiceOver tree: take them out
            // of the view hierarchy (outlets are weak and never used again once disabled)
            self.haveAQuestionLabel.isAccessibilityElement = false
            self.haveAQuestionLabel.accessibilityElementsHidden = true
            self.callClinicianButton.isAccessibilityElement = false
            self.callClinicianButton.accessibilityElementsHidden = true
            self.haveAQuestionLabel.removeFromSuperview()
            self.callClinicianButton.removeFromSuperview()
        }
        
        // add the surveysUpdatedEvent to the listeners
        self.listeners += StudyManager.sharedInstance.surveysUpdatedEvent.on { [weak self] data in
            self?.refreshSurveys()
        }
        
        // if AppDelegate.sharedInstance().debugEnabled {
        //     self.addDebugMenu()
        // }
        // refresh surveys as last step of view load
        self.refreshSurveys()
        
        // SR3/CR4: a survey was force-closed, show its dialog once the screen is free; also when the app returns
        NotificationCenter.default.addObserver(
            self, selector: #selector(self.showPendingSurveyNotices), name: .surveyNoticesPending, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(self.showPendingSurveyNotices), name: UIApplication.didBecomeActiveNotification, object: nil)
    }
    
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        self.showPendingSurveyNotices()
    }
    
    /// SR3-Q4: the dialog waits for the foreground and for this screen to be free (survey screen gone, no other
    /// sheet); nothing is shown under SurveyLock. One dialog per message: OK shows the next.
    @objc func showPendingSurveyNotices() {
        guard UIApplication.shared.applicationState == .active, self.view.window != nil,
              self.presentedViewController == nil, self.navigationController?.topViewController ?? self === self,
              let notice = StudyManager.sharedInstance.pendingSurveyNotices.first else { return }
        StudyManager.sharedInstance.pendingSurveyNotices.removeFirst()
        // no title; the text is the whole message, one system-localized OK (SR3-Q2)
        let alert = UIAlertController(
            title: nil, message: NSLocalizedString(notice.messageKey, comment: "A survey was closed because the study changed it"),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("ok_button_text", comment: ""), style: .default) { [weak self] _ in
            DispatchQueue.main.async { self?.showPendingSurveyNotices() }
        })
        self.present(alert, animated: true)
    }
    
    
    /// sort ordering is as follows:
    /// - the first section is the triggered surveys, the second section are the always available surveys
    /// - inside a section: newest `changedAt` first, then survey name (surveyId for unnamed surveys)
    func getActiveSurveySorted() -> [(String, ActiveSurvey)] {
        var always_available: [(String, ActiveSurvey)] = []
        var always_available_unnamed: [(String, ActiveSurvey)] = []
        var triggered: [(String, ActiveSurvey)] = []
        var triggered_unnamed: [(String, ActiveSurvey)] = []
        
        // populate
        if let activeSurveys = SurveyLock.with({ StudyManager.sharedInstance.currentStudy?.activeSurveys }) {  // copy, background queues mutate it
            for (survey_id, active) in activeSurveys {
                if active.survey!.alwaysAvailable {
                    if let name = active.survey?.name, !name.isEmpty, name != ""  {
                        always_available.append((survey_id, active))
                    } else {
                        always_available_unnamed.append((survey_id, active))
                    }
                } else {
                    if let name = active.survey?.name, !name.isEmpty, name != ""  {
                        triggered.append((survey_id, active))
                    } else {
                        triggered_unnamed.append((survey_id, active))
                    }
                }
            }
        }
        
        // sort subsections: newest change first (SR3-Q7), then name (id for unnamed surveys)
        let byNameKey: ((String, ActiveSurvey), (String, ActiveSurvey)) -> Bool = {
            StudyManagerLogic.surveyListedBefore(
                changedAt: $0.1.changedAt, key: $0.1.survey!.name, otherChangedAt: $1.1.changedAt, otherKey: $1.1.survey!.name)
        }
        let byIdKey: ((String, ActiveSurvey), (String, ActiveSurvey)) -> Bool = {
            StudyManagerLogic.surveyListedBefore(
                changedAt: $0.1.changedAt, key: $0.0, otherChangedAt: $1.1.changedAt, otherKey: $1.0)
        }
        triggered.sort(by: byNameKey)
        triggered_unnamed.sort(by: byIdKey)
        always_available.sort(by: byNameKey)
        always_available_unnamed.sort(by: byIdKey)

        return triggered + triggered_unnamed + always_available + always_available_unnamed
    }
    
    /// updates the ui list of surveys
    func refreshSurveys() {
        // clean out the current list, add a new empty section at the beginning
        self.hakuba.removeAll()
        self.hakuba.insert(Section(), atIndex: 0).bump()

        var active_survey_count = 0
        if SurveyLock.with({ StudyManager.sharedInstance.currentStudy?.activeSurveys }) != nil {
            let sortedSurveys = getActiveSurveySorted()
            
            // because surveys do not have their state cleared when the done button is pressed, the buttons retain
            // the incomplete label and tapping on a finished always available survey results in loading to the "done" buttton on that survey.
            // (and creating a new file. see comments in StudyManager.swift for ~explination of this behavior.)
            for (_, active_survey) in sortedSurveys {
                // get every incomplete or always available survey to, att it as a SurveyCellModel to the hakuba table view.
                if !active_survey.isComplete || active_survey.survey?.alwaysAvailable ?? false {
                    let cellmodel = SurveyCellModel(activeSurvey: active_survey) { [weak self] (cell: Cell) in
                        cell.isSelected = false
                        if let strongSelf = self, let surveyCell = cell as? SurveyCell, let surveyId = surveyCell.cellmodel?.activeSurvey.survey?.surveyId {
                            strongSelf.presentSurvey(surveyId)
                        }
                    }
                    self.hakuba[0].append(cellmodel)
                    active_survey_count += 1
                }
            }
            // animation to updates display of list of surveys (of the cell element)
            // self.hakuba[0].bump(.fade) // this causes ui glitches
        }
        
        self.hakuba.bump(.fade) // this applies the animation to the list (hakuba section?) as a whole
        
        // set the scrollability based on active_survey_count of surveys, set header.
        // emptySurveyHeader is the box with the string "there are no active surveys to take at this time"
        if active_survey_count > 0 {
            self.footerSeperator.isHidden = false
            self.surveyTableView.tableHeaderView = self.activeSurveyHeader
            self.surveyTableView.isScrollEnabled = true
        } else {
            self.footerSeperator.isHidden = true
            self.surveyTableView.tableHeaderView = self.emptySurveyHeader
            self.surveyTableView.isScrollEnabled = false
        }
    }
    
    func presentSurvey(_ surveyId: String) {
        // confirm everything necessary is present for the survey button to work
        guard let activeSurvey = SurveyLock.with({ StudyManager.sharedInstance.currentStudy?.activeSurveys[surveyId] }),
              let survey = activeSurvey.survey,
              let surveyType = survey.surveyType
        else {
            return
        }

        switch surveyType {
        case .TrackingSurvey:
            TrackingSurveyPresenter(surveyId: surveyId, activeSurvey: activeSurvey, survey: survey).present(self)
        case .AudioSurvey:
            self.selectedSurvey = activeSurvey
            performSegue(withIdentifier: "audioQuestionSegue", sender: self)
            // AudioSurveyPresenter(surveyId: surveyId, activeSurvey: activeSurvey, survey: survey).present(self);
        }
    }

    /// This is the menu in the upper left of the main screen
    @objc func userButton() {
        // create the primary action controller
        let actionController = BWXLActionController()
        actionController.settings.cancelView.backgroundColor = AppColors.Beiwe3
        actionController.headerData = nil // no obvious effect
        actionController.addAction(
            Action(ActionData(title: NSLocalizedString("change_password_button", comment: "")), style: .default) { _action in
                DispatchQueue.main.async {
                    self.changePassword(self)
                }
            }
        )

        // Only add Call button if it's enabled by the study
        if (StudyManager.sharedInstance.currentStudy?.studySettings?.callResearchAssistantButtonEnabled)! {
            actionController.addAction(Action(ActionData(title: NSLocalizedString("call_research_assistant_button", comment: "")), style: .default) { _action in
                DispatchQueue.main.async {
                    confirmAndCallClinician(self, callAssistant: true)
                }
            })
        }
        // logout
        actionController.addAction(Action(ActionData(title: NSLocalizedString("logout_button", comment: "")), style: .default) { _action in
            DispatchQueue.main.async {
                self.logout(self)
            }
        })
        // leave study - disabled as of 2024-1-24
        // actionController.addAction(Action(ActionData(title: NSLocalizedString("unregister_button", comment: "")), style: .destructive) { _action in
        //     DispatchQueue.main.async {
        //         self.leaveStudy(self)
        //     }
        // })
        present(actionController, animated: true)
    }

    ///
    /// User Menu actions
    ///
    
    @IBAction func callClinician(_ sender: AnyObject) {
        confirmAndCallClinician(self) // Present modal...
    }

    @IBAction func changePassword(_ sender: AnyObject) {
        // this shares code with the forgot password action on the login screen.
        let changePasswordController = ChangePasswordViewController()
        changePasswordController.isForgotPassword = false
        present(changePasswordController, animated: true, completion: nil)
    }

    @IBAction func logout(_ sender: AnyObject) {
        AppDelegate.sharedInstance().isLoggedIn = false
        AppDelegate.sharedInstance().transitionToLoadedAppState()
    }

    // Navigation

    // In a storyboard-based application, you will often want to do a little preparation before navigation
    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        // Get the new view controller using segue.destinationViewController.
        // Pass the selected object to the new view controller.
        if segue.identifier == "audioQuestionSegue" {
            let questionController: AudioQuestionViewController = segue.destination as! AudioQuestionViewController
            questionController.activeSurvey = self.selectedSurvey
        }
    }
    
    ///
    /// Literally junk
    ///
    
    @objc func infoButton() {}
    
    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        // Dispose of any resources that can be recreated.
    }
    
    //##############################################################################################////
    //////////////////////////////////////////// Debug Menu ////////////////////////////////////////////
    //##############################################################################################////
    // func addDebugMenu() {
    //     // adds a debug command? (Keary never told us about this.)
    //     print("adding debugtap")
    //     let tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(self.debugTap))
    //     tapRecognizer.numberOfTapsRequired = 2
    //     tapRecognizer.numberOfTouchesRequired = 2
    //     view.addGestureRecognizer(tapRecognizer)
    // }
    //
    // // hey the debug button! I don't think its bound to anything.
    // @objc func debugTap(_ gestureRecognizer: UIGestureRecognizer) {
    //     print("debugtap!")
    //     if gestureRecognizer.state != .ended {
    //         print("return debug tap doing nothing")
    //         return
    //     }
    //
    //     self.refreshSurveys()
    //
    //     let actionController = BWXLActionController()
    //     actionController.settings.cancelView.backgroundColor = AppColors.highlightColor
    //
    //     actionController.headerData = nil
    //
    //     actionController.addAction(Action(ActionData(title: NSLocalizedString("upload_data_button", comment: "")), style: .default) { _action in
    //         DispatchQueue.main.async {
    //             self.Upload(self)
    //         }
    //     })
    //     actionController.addAction(Action(ActionData(title: NSLocalizedString("check_for_surveys_button", comment: "")), style: .default) { _action in
    //         DispatchQueue.main.async {
    //             self.checkSurveys(self)
    //         }
    //     })
    //
    //     present(actionController, animated: true) {}
    // }
    //
    // @IBAction func Upload(_ sender: AnyObject) {
    //     StudyManager.sharedInstance.upload(false)
    // }
    //
    // @IBAction func checkSurveys(_ sender: AnyObject) {
    //     StudyManager.sharedInstance.checkSurveys()
    // }
    
    ///
    /// Leave study funcitonality - disabled as of 2024-1-24
    ///
    // leave study menu option
    // @IBAction func leaveStudy(_ sender: AnyObject) {
    //     let alertController = UIAlertController(
    //         title: NSLocalizedString("unregister_alert_title", comment: ""),
    //         message: NSLocalizedString("unregister_alert_text", comment: ""),
    //         preferredStyle: .alert
    //     )
    //
    //     let cancelAction = UIAlertAction(title: NSLocalizedString("cancel_button_text", comment: ""), style: .cancel) { _ in }
    //     alertController.addAction(cancelAction)
    //
    //     let OKAction = UIAlertAction(title: NSLocalizedString("ok_button_text", comment: ""), style: .default) { _ in
    //         StudyManager.sharedInstance.leaveStudy().done { _ in
    //             AppDelegate.sharedInstance().isLoggedIn = false
    //             AppDelegate.sharedInstance().transitionToLoadedAppState()
    //         }
    //     }
    //     alertController.addAction(OKAction)
    //
    //     present(alertController, animated: true) {}
    // }
}
