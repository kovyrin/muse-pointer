import Foundation

typealias V3 = SIMD3<Double>
typealias V2 = SIMD2<Double>

func dot(_ a: V3, _ b: V3) -> Double { (a * b).sum() }
func dot(_ a: V2, _ b: V2) -> Double { (a * b).sum() }
func norm(_ v: V3) -> Double { dot(v, v).squareRoot() }
func norm(_ v: V2) -> Double { dot(v, v).squareRoot() }
func unit(_ v: V3) -> V3 { v / norm(v) }
func unit(_ v: V2) -> V2 { v / norm(v) }
func cross(_ a: V3, _ b: V3) -> V3 {
    V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
func degrees(_ r: Double) -> Double { r * 180 / .pi }

func mean(_ x: [Double]) -> Double { x.reduce(0, +) / Double(x.count) }
func median(_ x: [Double]) -> Double {
    let s = x.sorted(), n = s.count
    return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
}
/// Population standard deviation.
func std(_ x: [Double]) -> Double {
    let m = mean(x)
    return (x.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(x.count)).squareRoot()
}
func diff(_ x: [Double]) -> [Double] { zip(x.dropFirst(), x).map { $0 - $1 } }

public struct PointerError: Error { public let message: String }

/// Turns gyroscope rates into a smoothed head angle. Gravity corrects pitch but not yaw.
final class Pointer {
    var bias: V3
    var up: V3
    let left: V3
    let forward: V3
    var yaw = 0.0, pitch = 0.0, x = 0.0, y = 0.0

    init(acc: [V3], gyro: [V3]) throws {
        let gravity = acc.reduce(V3.zero, +) / Double(acc.count)
        bias = V3(median(gyro.map(\.x)), median(gyro.map(\.y)), median(gyro.map(\.z)))
        let b = bias
        guard 0.86 < norm(gravity), norm(gravity) < 1.14, norm(bias) <= 6,
              gyro.map({ norm($0 - b) }).max()! <= 4 else { throw PointerError(message: "Keep your head still.") }
        up = unit(gravity)
        let side = cross(up, V3(1, 0, 0))
        guard norm(side) >= 0.3 else { throw PointerError(message: "Check the position of the Muse.") }
        left = unit(side)
        forward = cross(left, up)
    }

    func move(gravity: V3, samples: [V3]) -> (Double, Double) {
        let g = norm(gravity)
        let good = 0.91 < g && g < 1.09
        var tilt = 0.0
        if good {
            let vertical = gravity / g
            up = unit(0.87 * up + 0.13 * vertical)
            tilt = degrees(asin(min(1, max(-1, -dot(vertical, forward)))))
        }
        // Correct slow changes in the zero rate only near rest.
        let b = bias
        if good && samples.map({ norm($0 - b) }).max()! < 1.4 {
            bias += 0.035 * (samples.reduce(V3.zero, +) / Double(samples.count) - bias)
        }
        for sample in samples {
            let rate = sample - bias
            var dx = dot(rate, up), dy = -dot(rate, left)
            if abs(dx) < 0.55 { dx = 0 }
            if abs(dy) < 0.32 { dy = 0 }
            yaw += dx / Muse.motionRate
            pitch += dy / Muse.motionRate
            if good { pitch += (tilt - pitch) * 2.4 / Muse.motionRate }
            // Reduce small movements. Give faster movements a shorter delay.
            let k = 1 - exp(-min(55, 12 + 2 * hypot(dx, dy)) / Muse.motionRate)
            x += k * (yaw - x)
            y += k * (pitch - y)
        }
        return (x, y)
    }
}

struct WinkEvent {
    var onset: Double
    var peak: Double
    var common: Double
    var fast: Double
    var direction: V2
    var reason: String
    var returnOnset: Double?
}

/// Detects a wink from the left-right voltage difference at the forehead.
/// A blink moves both sides together, so it cannot pass as a wink.
final class Wink {
    private struct Row { var stamp, af7, af8, lateral0, lateral1, common: Double }

    private(set) var examples: [(peak: Double, direction: V2, fast: Double)] = []
    private(set) var fastFloor = 0.0
    private(set) var reference: (peak: Double, direction: V2)?
    private var recent: [Row] = []
    private var base: SIMD4<Double>?
    private var smooth = SIMD4<Double>.zero
    var start: Double?
    var block = 0.0
    private(set) var readyAt = 0.0
    private var peak = 0.0, count = 0, common = 0.0
    private var direction = V2.zero

    init() { reset() }

    func reset() {
        recent.removeAll()
        base = nil
        start = nil
        block = 0
        readyAt = 0
        peak = 0
        count = 0
    }

    func threshold(_ sensitivity: Double) -> Double {
        if let reference { return max(50, reference.peak * 0.80 / sensitivity) }
        return max(45, 50 / sensitivity)
    }

    private static func fastSignal(_ rows: ArraySlice<Row>) -> Double {
        (std(diff(rows.map(\.af7))) + std(diff(rows.map(\.af8)))) / 2
    }

    /// A weak wink can have a larger return pulse in the opposite direction.
    private func weakStart(_ history: [Row], threshold: Double, sensitivity: Double) -> (onset: Double, returnOnset: Double)? {
        guard let reference, let start, dot(direction, reference.direction) <= -0.94,
              abs(direction.x) >= 2 * abs(direction.y),
              peak >= max(65, 0.55 * threshold, 0.4 * common) else { return nil }
        // Examine 60 samples before the return pulse. Exclude the last 6 samples.
        let before = history.dropLast(count)
        let lead = before.dropLast(6).suffix(60)
        guard lead.count >= 60, start - lead.first!.stamp <= 0.35 else { return nil }
        let sign: Double = reference.direction.x > 0 ? 1 : reference.direction.x < 0 ? -1 : 0
        let forehead = lead.map { $0.lateral0 * sign }
        guard forehead.map(abs).max()! < threshold else { return nil }
        let matches = zip(lead, forehead).filter { row, f in
            f >= max(24, 0.15 * threshold) && f >= 2 * abs(row.lateral1) && f >= 0.32 * row.common
        }
        guard matches.count >= 32 else { return nil }
        guard Self.fastSignal(lead) >= max(10, 2 * fastFloor) / sensitivity else { return nil }
        return (matches[0].0.stamp, start)
    }

    func feed(_ stamp: Double, _ sample: SIMD4<Double>, sensitivity: Double) -> WinkEvent? {
        if base == nil { base = sample; smooth = sample }
        smooth = 0.72 * smooth + 0.28 * sample
        let delta = smooth - base!
        let (left, a, b, right) = (delta[0], delta[1], delta[2], delta[3])
        let lateral = V2(a - b, left - right)
        let commonNow = abs((a + b - left - right) / 2)
        recent.append(Row(stamp: stamp, af7: sample[1], af8: sample[2],
                          lateral0: lateral.x, lateral1: lateral.y, common: commonNow))
        if recent.count > 128 { recent.removeFirst(recent.count - 128) }
        // During calibration and for weak winks, ear noise must not start a pulse.
        let weak = reference == nil || reference!.peak < 70
        let level = weak ? abs(a - b) : norm(lateral)
        if start == nil {
            base! += 0.027 * delta
            if stamp < block || level < max(32, threshold(sensitivity) * 0.45) { return nil }
            start = stamp
            peak = 0
            count = 0
        }
        count += 1
        if level > peak {
            peak = level
            direction = unit(lateral)
            common = commonNow
        }
        if count < 58 && (count < 12 || level > peak * 0.42) { return nil }
        let threshold = threshold(sensitivity)
        // Compare rapid voltage changes with the calibration examples.
        let fast = Self.fastSignal(recent.suffix(count + 23))
        var reason = ""
        if peak < threshold {
            reason = "Weak pulse"
        } else if peak < 0.24 * common {
            reason = "Both eyes"
        } else if abs(direction.x) < 2 * abs(direction.y) {
            reason = "Ear signal"
        } else if weak && peak < 70 && fast < 6 / sensitivity {
            reason = "Weak fast signal"
        } else if peak < 1.4 * threshold && fast < fastFloor / sensitivity {
            reason = "Weak fast signal"
        } else if let reference, dot(direction, reference.direction) < 0.85 {
            reason = "Different direction"
        }
        var event = WinkEvent(onset: start!, peak: peak, common: common, fast: fast,
                              direction: direction, reason: reason)
        if !reason.isEmpty, let weak = weakStart(recent, threshold: threshold, sensitivity: sensitivity) {
            event.onset = weak.onset
            event.returnOnset = weak.returnOnset
            event.reason = ""
        }
        start = nil
        base = smooth
        block = stamp + (event.reason.isEmpty ? 0.85 : 0.09)
        if event.reason.isEmpty { readyAt = block }
        return event
    }

    func learn(_ event: WinkEvent) {
        if let first = examples.first, dot(first.direction, event.direction) < 0.85 { examples.removeAll() }
        examples.append((event.peak, event.direction, event.fast))
        if examples.count == 2 {
            fastFloor = min(5, 0.38 * examples.map(\.fast).min()!)
            reference = (examples.map(\.peak).min()!, unit(examples.map(\.direction).reduce(V2.zero, +)))
        }
    }
}

/// A "no" head shake: a turn, two changes of direction, then a still interval.
final class CenterGesture {
    private var strokes: [(start: Double, angle: Double, top: Double)] = []
    private var last: Double?
    private var armed: Double?
    private var still: Double?

    func update(_ stamp: Double, speed: Double, isStill: Bool) -> String {
        if let armed {
            if stamp - armed > 4 { clear(); return "Cancel" }
            if !isStill {
                still = nil
            } else if let still {
                if stamp - still >= 0.35 { clear(); return "Center" }
            } else {
                still = stamp
            }
            return "Face the center and keep still"
        }
        if let last, stamp - last > 0.23 { strokes.removeAll() }
        if abs(speed) < 15 { return "" }
        last = stamp
        if strokes.isEmpty || speed * strokes[strokes.count - 1].angle < 0 {
            strokes.append((stamp, 0, 0))
            if strokes.count > 3 { strokes.removeFirst() }
        }
        strokes[strokes.count - 1].angle += speed / Muse.motionRate
        strokes[strokes.count - 1].top = max(strokes[strokes.count - 1].top, abs(speed))
        if strokes.count == 3 {
            let (first, middle, last) = (strokes[0], strokes[1], strokes[2])
            if stamp - first.start <= 1.15 && abs(first.angle) >= 5 && abs(middle.angle) >= 13
                && abs(last.angle) >= 4 && strokes.map(\.top).min()! >= 32 {
                armed = stamp
                return "Face the center and keep still"
            }
        }
        return ""
    }

    private func clear() {
        strokes.removeAll()
        last = nil
        armed = nil
        still = nil
    }
}

struct Track { var time, x, y, path: Double }

struct Position { var x, y, rms: Double }

/// The pointer position just before a pulse. The last 100 ms is excluded because
/// the head moves with the wink.
func anchor(_ history: [Track], onset: Double) -> Position? {
    let rows = history.filter { onset - 0.32 <= $0.time && $0.time <= onset - 0.10 }
    guard rows.count >= 3, rows.last!.time >= onset - 0.21 else { return nil }
    return Position(x: median(rows.map(\.x)), y: median(rows.map(\.y)),
                    rms: hypot(std(rows.map(\.x)), std(rows.map(\.y))))
}
