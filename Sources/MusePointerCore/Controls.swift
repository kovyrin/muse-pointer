import CoreGraphics
import Foundation

/// Decides when a frame may send a real click. Off until armed; any stale or paused frame disarms it.
public struct ClickGate {
    private var enabledAt: Double?
    private var seen = 0
    private var lastClick = -Double.infinity
    public var live: Bool { enabledAt != nil }

    public init() {}

    public mutating func arm(now: Double, count: Int) {
        enabledAt = now
        seen = count
    }

    public mutating func stop() { enabledAt = nil }

    public mutating func accept(_ frame: Frame, now: Double, bounds: CGRect) -> CGPoint? {
        guard let enabledAt else { return nil }
        guard !frame.paused, frame.xy != nil, (0...0.2).contains(now - frame.sent), frame.count >= seen else {
            stop()
            return nil
        }
        guard frame.count > seen else { return nil }
        seen = frame.count
        // Only a new wink, seen within 120 ms, at least 0.6 s after arming and 0.8 s after the last click.
        guard frame.scroll == nil, frame.status.isEmpty, let ring = frame.ring,
              let age = frame.age, (0...0.12).contains(age),
              let onsetAge = frame.onsetAge, (0...0.8).contains(onsetAge),
              frame.sent - onsetAge >= enabledAt + 0.6, now - lastClick >= 0.8 else { return nil }
        guard bounds.contains(ring) else { return nil }
        lastClick = now
        return ring
    }

    public func canScroll(_ frame: Frame, now: Double) -> Bool {
        guard let enabledAt else { return false }
        return !frame.paused && frame.status.isEmpty && frame.ring == nil && frame.sent >= enabledAt + 0.6
            && (0...0.2).contains(now - frame.sent)
    }
}

/// Turns a scroll speed into whole-pixel wheel steps, carrying the remainder between frames.
public struct VerticalWheel {
    private var last: Double?
    private var fraction = 0.0

    public init() {}

    public mutating func pixels(_ frame: Frame, at now: Double, bounds: CGRect) -> (CGPoint, Int32)? {
        guard let rate = frame.scroll, rate.isFinite, let point = frame.xy else {
            self = VerticalWheel()
            return nil
        }
        let elapsed = now - (last ?? now)
        last = now
        guard rate != 0, elapsed > 0, elapsed <= 0.1, bounds.contains(point) else {
            fraction = 0
            return nil
        }
        if rate * fraction < 0 { fraction = 0 }
        fraction += max(-1050, min(1050, rate)) * elapsed
        let pixels = Int32(fraction)
        fraction -= Double(pixels)
        return pixels == 0 ? nil : (point, pixels)
    }
}
