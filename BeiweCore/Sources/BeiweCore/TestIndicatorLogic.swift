import Foundation

/// Pure logic of the dev-only test indicator (strip + QR). Times are plain unix seconds so tests need no Date.
public enum TestIndicatorLogic {
    public static let stripHeight = 34.0
    /// Red only when the last timer tick is strictly older than this.
    public static let staleTickSeconds = 30.0
    /// QR version 3, level L, byte mode.
    public static let qrMaxBytes = 53
    /// Events logged on every tick would always win "last event".
    public static let noiseEvents: Set<String> = ["set_timer"]

    static let maxJobLength = 8
    static let maxEventLength = 12
    static let maxAge = 999
    static let payloadMarker = "bw1"
    // byte-mode capacity at level L for QR versions 1...6
    static let byteCapacities = [17, 32, 53, 78, 106, 134]

    /// Debug-assert (-Onone) builds only, and only for the exact value "1": a Release build never shows it.
    public static func isEnabled(debugAssert: Bool, envValue: String?) -> Bool {
        return debugAssert && envValue == "1"
    }

    public static func isNoiseEvent(_ event: String) -> Bool {
        return noiseEvents.contains(event)
    }

    /// Whole seconds since the last tick; nil when none yet. Clamped at 0 so a clock set back never shows a minus.
    public static func tickAge(lastTick: TimeInterval?, now: TimeInterval) -> Int? {
        guard let lastTick = lastTick else {
            return nil
        }
        return Int(max(0, (now - lastTick).rounded(.down)))
    }

    /// Strict compare on the raw difference (not the floored age): exactly 30.0 s is still fine.
    /// Never ticked is not stale: onboarding screens run without the timer loop.
    public static func isStale(lastTick: TimeInterval?, now: TimeInterval) -> Bool {
        guard let lastTick = lastTick else {
            return false
        }
        return now - lastTick > staleTickSeconds
    }

    /// HH:mm:ss from a fixed UTC offset, no DateFormatter (locale and calendar free).
    public static func clockText(now: TimeInterval, utcOffsetSeconds: Int) -> String {
        let local = Int(now.rounded(.down)) + utcOffsetSeconds
        let secondOfDay = ((local % 86400) + 86400) % 86400
        return String(format: "%02d:%02d:%02d", secondOfDay / 3600, (secondOfDay % 3600) / 60, secondOfDay % 60)
    }

    /// Keeps `[A-Za-z0-9_.-]`, anything else (`;`, `=`, space, non-ASCII) becomes `_`, so the payload and the strip
    /// stay one parseable ASCII token. Empty becomes "?".
    public static func sanitize(_ s: String, maxLength: Int) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            if out.count >= maxLength {
                break
            }
            let v = scalar.value
            let allowed = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                || v == 0x5F || v == 0x2E || v == 0x2D
            out.append(allowed ? Character(scalar) : "_")
        }
        return out.isEmpty ? "?" : out
    }

    /// `<job> <HH:mm:ss> tick <N>s ev <name> <M>s`; `tick -` before the first tick, `ev -` without an event.
    public static func stripText(job: String?, now: TimeInterval, utcOffsetSeconds: Int, lastTick: TimeInterval?,
                                 lastEvent: String?, lastEventAt: TimeInterval?) -> String {
        let jobText = job.map { sanitize($0, maxLength: maxJobLength) } ?? "?"
        let clock = clockText(now: now, utcOffsetSeconds: utcOffsetSeconds)
        let tick = tickAge(lastTick: lastTick, now: now).map { "\(min($0, maxAge))s" } ?? "-"
        var event = "-"
        if let lastEvent = lastEvent {
            event = sanitize(lastEvent, maxLength: maxEventLength)
            if let age = tickAge(lastTick: lastEventAt, now: now) {
                event += " \(min(age, maxAge))s"
            }
        }
        return "\(jobText) \(clock) tick \(tick) ev \(event)"
    }

    /// `bw1;j=<job>;t=<unix s>;a=<tick age or ->;e=<event or ->`: fixed key order, ASCII, <= 53 bytes.
    public static func qrPayload(job: String?, now: TimeInterval, lastTick: TimeInterval?, lastEvent: String?) -> String {
        let jobText = job.map { sanitize($0, maxLength: maxJobLength) } ?? "?"
        let age = tickAge(lastTick: lastTick, now: now).map { String(min($0, maxAge)) } ?? "-"
        let event = lastEvent.map { sanitize($0, maxLength: maxEventLength) } ?? "-"
        return "\(payloadMarker);j=\(jobText);t=\(Int(now.rounded(.down)));a=\(age);e=\(event)"
    }

    /// Reader side for the agent helper: nil unless the marker matches and all four fields exist.
    public static func parsePayload(_ s: String) -> [String: String]? {
        let parts = s.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard parts.first == payloadMarker else {
            return nil
        }
        let names = ["j": "job", "t": "time", "a": "tickAge", "e": "event"]
        var fields: [String: String] = [:]
        for part in parts.dropFirst() {
            guard let eq = part.firstIndex(of: "=") else {
                continue
            }
            if let name = names[String(part[part.startIndex..<eq])] {
                fields[name] = String(part[part.index(after: eq)...])
            }
        }
        return fields.count == names.count ? fields : nil
    }

    /// Modules per side for the smallest version (1...6) that holds the bytes at level L; 0 = does not fit.
    public static func qrModuleCount(payloadBytes: Int) -> Int {
        guard let index = byteCapacities.firstIndex(where: { payloadBytes <= $0 }) else {
            return 0
        }
        return 21 + 4 * index
    }

    /// Whole device pixels per module that fit the side; at least 1 (the code stays drawn, maybe unreadable).
    public static func pixelsPerModule(modules: Int, maxSidePoints: Double, scale: Double) -> Int {
        guard modules > 0 else {
            return 0
        }
        return max(1, Int((maxSidePoints * scale / Double(modules)).rounded(.down)))
    }

    /// Whole-width strip flush with the screen bottom (the 34 pt gap ResearchKit leaves below its buttons).
    public static func stripRect(screenWidth: Double, screenHeight: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        return (0, screenHeight - stripHeight, screenWidth, stripHeight)
    }

    /// Right end of the strip, square.
    public static func qrCellRect(screenWidth: Double, screenHeight: Double) -> (x: Double, y: Double, width: Double, height: Double) {
        return (screenWidth - stripHeight, screenHeight - stripHeight, stripHeight, stripHeight)
    }

    /// Points to screenshot pixels, for the mask recipe.
    public static func pixelRect(_ r: (x: Double, y: Double, width: Double, height: Double), scale: Double)
        -> (x: Double, y: Double, width: Double, height: Double) {
        return (r.x * scale, r.y * scale, r.width * scale, r.height * scale)
    }
}
