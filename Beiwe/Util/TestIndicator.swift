import BeiweCore
import CoreImage
import UIKit

/// Dev-only test indicator: a strip with job, clock, last timer tick and last app event, plus a small QR of the
/// same state for agents reading screenshots. It lives in its own touch-through, accessibility-hidden window, so
/// the app's layout, first responder and XCUITest queries are unchanged. Design: build/briefs/mIN1-design.md.
/// Enabled only when: `-Onone` build (Release2 never) AND env BEIWE_TEST_INDICATOR=1, same shape as AppDelegate.keepScreenOn.
final class TestIndicator {
    static let enabled = TestIndicatorLogic.isEnabled(
        debugAssert: _isDebugAssertConfiguration(),
        envValue: ProcessInfo.processInfo.environment["BEIWE_TEST_INDICATOR"])

    private static let shared = TestIndicator()

    // Writers run on the timer / event queues ("not allowed to block"): one assignment under the lock, nothing else.
    private let lock = NSLock()
    private var lastTick: Date?
    private var lastEvent: String?
    private var lastEventAt: Date?

    private var window: IndicatorWindow?
    private var refreshTimer: Timer?
    private let job = ProcessInfo.processInfo.environment["BEIWE_TEST_JOB"]

    // MARK: hooks (no-ops when disabled)

    static func noteTick(_ now: Date) {
        guard enabled else { return }
        shared.lock.lock()
        shared.lastTick = now
        shared.lock.unlock()
    }

    static func noteEvent(_ event: String) {
        guard enabled, !TestIndicatorLogic.isNoiseEvent(event) else { return }
        shared.lock.lock()
        shared.lastEvent = event
        shared.lastEventAt = Date()
        shared.lock.unlock()
    }

    /// Called from SceneDelegate once the app window exists. Never makes the window key.
    static func attach(to scene: UIWindowScene) {
        guard enabled else { return }
        shared.install(in: scene)
    }

    // MARK: window

    private func install(in scene: UIWindowScene) {
        guard window?.windowScene !== scene else { return }
        let bounds = scene.screen.bounds
        let rect = TestIndicatorLogic.stripRect(screenWidth: Double(bounds.width), screenHeight: Double(bounds.height))
        let window = IndicatorWindow(windowScene: scene)
        window.frame = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        window.windowLevel = UIWindow.Level.alert + 1
        window.screenScale = scene.screen.scale
        window.isHidden = false  // not makeKeyAndVisible: the app window stays key
        self.window = window

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(stopTimer), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(startTimer), name: UIApplication.willEnterForegroundNotification, object: nil)
        startTimer()
    }

    @objc private func startTimer() {
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
        refresh()
    }

    @objc private func stopTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func refresh() {
        guard let window = self.window else { return }
        let now = Date()
        lock.lock()
        let tick = lastTick, event = lastEvent, eventAt = lastEventAt
        lock.unlock()
        let t = now.timeIntervalSince1970
        let text = TestIndicatorLogic.stripText(
            job: job, now: t, utcOffsetSeconds: TimeZone.current.secondsFromGMT(for: now),
            lastTick: tick?.timeIntervalSince1970, lastEvent: event, lastEventAt: eventAt?.timeIntervalSince1970)
        let stale = TestIndicatorLogic.isStale(lastTick: tick?.timeIntervalSince1970, now: t)
        let payload = TestIndicatorLogic.qrPayload(
            job: job, now: t, lastTick: tick?.timeIntervalSince1970, lastEvent: event)
        window.show(text: text, stale: stale, qr: Self.qrImage(payload: payload, scale: window.screenScale))
    }

    /// CIQRCodeGenerator gives 1 px per module and no quiet zone: scale by whole pixels, nearest neighbour (a blurred
    /// module edge can fail the decode). The white cell around it is the quiet zone.
    private static func qrImage(payload: String, scale: CGFloat) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("L", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let modules = Int(output.extent.width)
        let perModule = TestIndicatorLogic.pixelsPerModule(
            modules: modules, maxSidePoints: TestIndicatorLogic.stripHeight - 4, scale: Double(scale))
        guard perModule > 0 else { return nil }
        let scaled = output.samplingNearest().transformed(by: CGAffineTransform(scaleX: CGFloat(perModule), y: CGFloat(perModule)))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg, scale: scale, orientation: .up)
    }
}

/// Touch-through window: hitTest nil lets every touch fall to the app window below.
private final class IndicatorWindow: UIWindow {
    var screenScale: CGFloat = 1
    private let label = UILabel()
    private let qrCell = UIView()
    private let qrView = UIImageView()

    override init(windowScene: UIWindowScene) {
        super.init(windowScene: windowScene)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        isAccessibilityElement = false
        let root = UIViewController()
        root.view.isUserInteractionEnabled = false
        root.view.accessibilityElementsHidden = true
        root.view.isAccessibilityElement = false
        rootViewController = root

        label.font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        qrCell.backgroundColor = .white
        qrView.layer.magnificationFilter = .nearest
        qrView.layer.minificationFilter = .nearest
        qrCell.addSubview(qrView)
        root.view.addSubview(label)
        root.view.addSubview(qrCell)
        for view in [label, qrCell, qrView] {
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            view.accessibilityElementsHidden = true
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

    func show(text: String, stale: Bool, qr: UIImage?) {
        let w = bounds.width, cell = CGFloat(TestIndicatorLogic.stripHeight)
        rootViewController?.view.backgroundColor = stale ? .systemRed : .black
        // text in the top 18 pt: the home indicator lands in the bottom 14 pt on notch phones
        label.frame = CGRect(x: 6, y: 4, width: w - cell - 12, height: 14)
        label.text = text
        qrCell.frame = CGRect(x: w - cell, y: 0, width: cell, height: cell)
        qrView.image = qr
        if let qr = qr {
            // whole-pixel origin keeps module edges on the pixel grid
            let sidePx = qr.size.width * screenScale
            let originPx = ((cell * screenScale - sidePx) / 2).rounded(.down)
            qrView.frame = CGRect(x: originPx / screenScale, y: originPx / screenScale,
                                  width: qr.size.width, height: qr.size.height)
        }
    }
}
