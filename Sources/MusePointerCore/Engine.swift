import CoreGraphics
import Foundation

/// What the overlay shows and what the click gate checks, produced about 50 times a second.
public struct Frame {
    public var status = ""
    public var count = 0
    public var paused = false
    public var xy: CGPoint?
    /// The click position, for 0.65 s after a wink.
    public var ring: CGPoint?
    public var age: Double?
    public var onsetAge: Double?
    /// Vertical scroll speed in pixels per second, in scroll mode.
    public var scroll: Double?
    public var sent = 0.0
}

func verticalSpeed(_ pitch: Double) -> Double {
    // Keep a quiet interval of 1.5 degrees on each side of the initial angle.
    let distance = max(0, abs(pitch) - 1.5)
    return copysign(min(1050, 85 * distance + 12 * distance * distance), pitch)
}

/// Head motion moves the pointer. A wink with the click eye clicks; a wink with the
/// other eye switches scroll mode. All times are seconds on one monotonic clock.
public final class Engine {
    private enum Phase { case quiet, blink, play }
    private struct Feedback { var text: String; var time: Double; var onset = 0.0; var x = 0.0, y = 0.0 }

    private let stream: MuseStream
    private var w: Double, h: Double
    private let sensitivity = 1.0
    private var phase = Phase.quiet
    private var wink = Wink()
    private var other = Wink()
    private var clickOnly = false
    private var pointer: Pointer?
    private var centering = CenterGesture()
    private var history: [Track] = []
    private var angles: [Track] = []
    private var xy: (Double, Double)
    private var pathPx = 0.0
    private var clicks = 0
    private var feedback: Feedback?
    private var prompt = "", pendingGesture = ""
    private var since = 0.0, block = 0.0, shown = 0.0
    private var counter: Int?, gyro: Int?
    private var total = 0
    private var warning = ""
    private var scrollAt: (Double, Double)?
    private var neutral = 0.0, scrollStart = 0.0
    /// Set when an EEG packet goes missing, so the next frame drops the pointer for one frame.
    private var dropout = false
    public private(set) var paused = false
    private var connection: Int

    public init(stream: MuseStream, width: Double, height: Double, now: Double) {
        self.stream = stream
        w = width
        h = height
        xy = (width / 2, height / 2)
        connection = stream.connectionAttempts
        calibrate(now)
    }

    // MARK: Commands

    public func togglePause(_ now: Double) {
        paused.toggle()
        feedback = nil
        reset(now)
        if !paused { phase = .quiet }
    }

    public func calibrate(_ now: Double) {
        paused = false
        other = Wink()
        clickOnly = false
        phase = .quiet
        wink = Wink()
        feedback = nil
        xy = (w / 2, h / 2)
        reset(now)
    }

    /// Skip the scroll eye. Only the click eye is used.
    public func useClicksOnly(_ now: Double) {
        clickOnly = true
        if phase == .blink && wink.reference != nil { field(now) }
        scrollAt = nil
    }

    public func resize(width: Double, height: Double, _ now: Double) {
        w = width
        h = height
        phase = .quiet
        reset(now)
    }

    // MARK: Frame

    public func frame(_ now: Double) -> Frame {
        var frame = Frame(count: clicks, paused: paused, sent: now)
        if paused {
            frame.status = "Paused"
            return frame
        }
        if connection != stream.connectionAttempts {
            connection = stream.connectionAttempts
            calibrate(now)
        }
        let problem = issue(now)
        update(problem, now)
        if !problem.isEmpty {
            frame.status = problem
            return frame
        }
        if dropout {
            // One frame without a position: the click gate switches live input off.
            dropout = false
            return frame
        }
        if phase == .quiet {
            frame.status = "Face the center. Keep still."
            return frame
        }
        if phase == .blink {
            if wink.reference != nil && (other.reference != nil || clickOnly) {
                // Keep the two examples after a pause. Only the center changes.
                field(now)
            } else if now < max(block, wink.readyAt, other.readyAt) {
                frame.status = "Keep still."
                return frame
            } else if wink.reference != nil {
                frame.status = other.examples.isEmpty ? "Wink with the other eye." : "Use the scroll eye again."
                return frame
            } else {
                frame.status = wink.examples.isEmpty ? "Wink once for clicks." : "Use the click eye again."
                return frame
            }
        }
        push(&angles, Track(time: now, x: 0, y: pointer!.y, path: 0), limit: 120)
        frame.status = prompt
        if let scrollAt, prompt.isEmpty {
            frame.xy = CGPoint(x: scrollAt.0, y: scrollAt.1)
            frame.scroll = now >= scrollStart ? verticalSpeed(pointer!.y - neutral) : 0
            return frame
        }
        if let feedback, now - feedback.time < 0.65, prompt.isEmpty {
            if feedback.text == "Wink" {
                frame.ring = CGPoint(x: feedback.x, y: feedback.y)
                frame.age = now - feedback.time
                frame.onsetAge = now - feedback.onset
            } else {
                frame.status = feedback.text
            }
        }
        frame.xy = CGPoint(x: xy.0, y: xy.1)
        return frame
    }

    // MARK: Signal checks

    private func issue(_ now: Double) -> String {
        if stream.state != .stream || now - stream.lastArrival >= 0.6 {
            return stream.error.isEmpty ? "Wait for the Muse signal." : "Muse offline. Reconnecting…"
        }
        if stream.chunks.isEmpty { return "Wait for samples." }
        let samples = Array(stream.chunks.suffix(24).flatMap(\.samples).suffix(256))
        if samples.count < 256 { return "Check the signal…" }
        let failed = (0..<4).filter { c in
            let values = samples.map { $0[c] }
            return values.contains { !$0.isFinite || abs($0) >= 990 } || std(values) < 0.1
        }
        if !failed.isEmpty {
            return "Check the signal at " + failed.map { Muse.channelNames[$0] }.joined(separator: ", ") + "."
        }
        for packets in [stream.accelerometer, stream.gyroscope] {
            guard let last = packets.last, now - last.arrival <= 0.35 else { return "Wait for both motion sensors." }
        }
        let forehead = stream.chunks.suffix(64).flatMap(\.samples).suffix(764)
        if forehead.count < 764 || forehead.contains(where: { !$0[1].isFinite || !$0[2].isFinite }) {
            return "Wait for three seconds of forehead signals."
        }
        return ""
    }

    // MARK: Tracking

    private func reset(_ now: Double) {
        centering = CenterGesture()
        prompt = ""
        pendingGesture = ""
        wink.reset()
        since = now
        block = now + 0.6
        counter = nil
        gyro = nil
        total = stream.totalSamples
        history.removeAll()
        wink.block = block
        other.reset()
        other.block = block
        angles.removeAll()
        scrollAt = nil
    }

    private func field(_ now: Double) {
        reset(now)
        if !clickOnly && other.reference == nil {
            phase = .blink
            block = now + 1
            other.block = block
            return
        }
        phase = .play
        shown = now
        feedback = nil
    }

    private static func rows(_ packets: [MotionPacket]) -> [V3] {
        packets.suffix(18).flatMap(\.rows)
    }

    private func center(_ now: Double) throws {
        let acc = Self.rows(stream.accelerometer), gyr = Self.rows(stream.gyroscope)
        guard acc.count >= 48, gyr.count >= 48 else { throw PointerError(message: "Wait for both motion sensors.") }
        pointer = try Pointer(acc: acc, gyro: gyr)
        xy = (w / 2, h / 2)
        reset(now)
        gyro = stream.gyroscope.last!.counter
    }

    private func motion() throws {
        let packets = stream.gyroscope
        guard let pointer, let newest = packets.last else { return }
        if gyro == nil { gyro = newest.counter }
        if gyro == newest.counter { return }
        let accRows = Self.rows(stream.accelerometer).suffix(6)
        let gravity = accRows.reduce(V3.zero, +) / Double(accRows.count)
        let last = packets.firstIndex { $0.counter == gyro } ?? -1
        var dx = 0.0, dy = 0.0
        for packet in packets[(last + 1)...] {
            guard mod(packet.counter - gyro!, 65536) == 1 else {
                throw PointerError(message: "Motion gap. Keep your head still.")
            }
            gyro = packet.counter
            (dx, dy) = pointer.move(gravity: gravity, samples: packet.rows)
            if phase == .play {
                for (i, row) in packet.rows.enumerated() {
                    let rate = row - pointer.bias
                    let action = centering.update(packet.arrival + Double(i - 2) / Muse.motionRate,
                                                  speed: dot(rate, pointer.up), isStill: norm(rate) < 4)
                    if !action.isEmpty { pendingGesture = action }
                }
            }
            xy = (max(0, min(w, w * (0.5 - dx / 31))), max(0, min(h, h * (0.5 - dy / 20))))
        }
    }

    /// The "no" shake sets the horizontal center. Pointer input pauses during the gesture.
    private func handsFree(_ now: Double, previous: (Double, Double)) -> Bool {
        prompt = pendingGesture
        if prompt.isEmpty { return false }
        xy = previous
        total = stream.totalSamples
        if prompt == "Center" || prompt == "Cancel" {
            if prompt == "Center", let pointer {
                pointer.yaw = 0
                pointer.x = 0
                xy = (w / 2, xy.1)
                feedback = Feedback(text: "Horizontal center set", time: now)
            }
            reset(now)
        }
        return true
    }

    private func update(_ issue: String, _ now: Double) {
        if issue != warning {
            feedback = nil
            warning = issue
            reset(now)
        }
        if !issue.isEmpty { return }
        if phase == .quiet {
            if now - since < 2 { return }
            do {
                try center(now)
            } catch let error as PointerError {
                feedback = Feedback(text: error.message, time: now)
                return
            } catch { return }
            phase = .blink
            return
        }
        let previous = xy
        do { try motion() } catch {
            calibrate(now)
            return
        }
        if handsFree(now, previous: previous) { return }
        let count = stream.totalSamples - total
        total = stream.totalSamples
        let chunks = count > 0 ? Array(stream.chunks.suffix(Int((Double(count) / 12).rounded(.up)))) : []
        for chunk in chunks {
            if let counter, mod(chunk.counter - counter, 65536) != 1 {
                // A wink just before a lost packet must not click after it, and live input stops.
                feedback = nil
                dropout = true
                reset(now)
                return
            }
            counter = chunk.counter
            for (i, sample) in chunk.samples.enumerated() {
                winkSample(chunk.arrival - Double(11 - i) / 256, sample, now)
            }
        }
        if let last = history.last { pathPx += hypot(xy.0 - last.x, xy.1 - last.y) }
        push(&history, Track(time: now, x: xy.0, y: xy.1, path: pathPx), limit: 120)
    }

    // MARK: Winks

    private func winkSample(_ stamp: Double, _ sample: SIMD4<Double>, _ now: Double) {
        if clickOnly || wink.reference == nil {
            if let event = wink.feed(stamp, sample, sensitivity: sensitivity) { winkEvent(event, now) }
            return
        }
        if phase == .blink {
            if let event = other.feed(stamp, sample, sensitivity: sensitivity), event.reason.isEmpty,
               // Require the opposite sign before the second eye can control the mode.
               event.direction.x * wink.reference!.direction.x < 0 {
                other.learn(event)
                if other.reference != nil { field(now) }
            }
            return
        }
        var click = wink.feed(stamp, sample, sensitivity: sensitivity)
        var toggle = other.feed(stamp, sample, sensitivity: sensitivity)
        if click?.reason.isEmpty == false { click = nil }
        if toggle?.reason.isEmpty == false { toggle = nil }
        if click == nil && toggle == nil { return }
        // Both eyes share one pause. A return pulse cannot issue another command.
        for eye in [wink, other] {
            eye.start = nil
            eye.block = stamp + 0.85
        }
        if click != nil && toggle != nil {
            // Prefer the earlier pulse if a detector also found its return.
            if click!.returnOnset != nil {
                toggle = nil
            } else if toggle!.returnOnset != nil {
                click = nil
            } else {
                return
            }
        }
        if let toggle {
            toggleScroll(onset: toggle.onset, now)
        } else if scrollAt == nil, let click {
            winkEvent(click, now)
        }
    }

    private func winkEvent(_ event: WinkEvent, _ now: Double) {
        let training = phase == .blink
        let position = anchor(history, onset: event.onset)
        var reason = event.reason
        if !training && reason.isEmpty {
            if position == nil || event.onset < shown {
                reason = "No recent position"
            } else if position!.rms > 15 {
                reason = "Hold the pointer still"
            }
        }
        if !reason.isEmpty {
            if reason == "Hold the pointer still" { feedback = Feedback(text: reason, time: now) }
            return
        }
        if training {
            wink.learn(event)
            if wink.reference != nil { field(now) }
            return
        }
        clicks += 1
        feedback = Feedback(text: "Wink", time: now, onset: event.onset, x: position!.x, y: position!.y)
    }

    private func toggleScroll(onset: Double, _ now: Double) {
        if scrollAt == nil {
            guard let pos = anchor(history, onset: onset), let tilt = anchor(angles, onset: onset),
                  pos.rms <= 15 else {
                feedback = Feedback(text: "Hold the pointer still", time: now)
                return
            }
            scrollAt = (pos.x, pos.y)
            neutral = tilt.y
            scrollStart = now + 0.35
        } else {
            scrollAt = nil
        }
        feedback = nil
        history.removeAll()
        shown = now
    }

    private func push(_ list: inout [Track], _ row: Track, limit: Int) {
        list.append(row)
        if list.count > limit { list.removeFirst(list.count - limit) }
    }
}
