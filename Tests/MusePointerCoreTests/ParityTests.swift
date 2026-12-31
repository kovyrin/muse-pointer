import XCTest
@testable import MusePointerCore

/// `Fixtures/session.json` holds a scripted synthetic session: raw Muse 2 packets and the frames
/// the original Python implementation produced from them, 50 times a second. The session calibrates
/// both eyes, clicks twice, ignores a normal blink and an ear artifact, recenters with a head shake,
/// scrolls with a nod, pauses, and clicks once more with a faint wink.
/// The Swift engine must produce the same frames.
final class ParityTests: XCTestCase {
    func testEngineReproducesReferenceFrames() throws {
        let url = Bundle.module.url(forResource: "session", withExtension: "json", subdirectory: "Fixtures")!
        let recording = try Recording(data: Data(contentsOf: url))
        let expected = recording.json["frames"] as! [[String: Any]]
        let tick = recording.json["tick"] as! Double
        let stream = MuseStream()
        stream.beginConnection()
        stream.state = .stream
        var engine: Engine?
        var next = 0
        var checked = 0
        var clicks: [CGPoint] = []
        var scrolled = false

        for step in 0..<expected.count {
            let t = (Double(step) * tick * 1e6).rounded() / 1e6
            while next < recording.packets.count, recording.packets[next].time <= t {
                stream.receive(recording.packets[next], at: recording.packets[next].time)
                next += 1
            }
            if engine == nil {
                engine = Engine(stream: stream, width: 1440, height: 900, now: t)
            } else if t == 21.0 || t == 21.5 {
                engine!.togglePause(t)
            }
            let frame = engine!.frame(t)
            let want = expected[step]
            XCTAssertEqual(want["t"] as! Double, t, accuracy: 1e-9)
            let at = "t=\(t)"
            XCTAssertEqual(frame.status, want["status"] as! String, at)
            XCTAssertEqual(frame.count, want["count"] as! Int, at)
            XCTAssertEqual(frame.paused, want["paused"] as! Bool, at)
            assertPoint(frame.xy, want["xy"], at)
            assertPoint(frame.ring, want["ring"], at)
            if let scroll = want["scroll"] as? Double {
                XCTAssertEqual(frame.scroll ?? .nan, scroll, accuracy: 1e-6 * max(1, abs(scroll)), at)
                scrolled = scrolled || abs(scroll) > 100
            } else {
                XCTAssertNil(frame.scroll, at)
            }
            if let ring = frame.ring, frame.count > clicks.count { clicks.append(ring) }
            checked += 1
            if testRun!.failureCount > 20 { break }
        }
        XCTAssertEqual(checked, 1300)
        // The scenario itself: a click at the left edge, one higher up, a faint wink recognized from
        // its return pulse after recentering, and a real scroll.
        XCTAssertEqual(clicks.count, 3)
        XCTAssertLessThan(clicks.first?.x ?? 999, 100)
        XCTAssertLessThan(clicks.dropFirst().first?.y ?? 999, 200)
        XCTAssertEqual(clicks.last?.x ?? 0, 720, accuracy: 1)
        XCTAssertTrue(scrolled)
    }

    /// Losing the EEG packet right after a wink must cancel that wink's click and switch live input off.
    func testLostPacketAfterWinkDoesNotClick() throws {
        let url = Bundle.module.url(forResource: "session", withExtension: "json", subdirectory: "Fixtures")!
        let recording = try Recording(data: Data(contentsOf: url))
        let baseline = replay(recording.packets)
        let ring = try XCTUnwrap(baseline.firstIndex { $0.frame.ring != nil })
        // Drop the next EEG packet and deliver the one after it in the same Bluetooth burst,
        // so the engine sees the gap in the frame right after it detected the wink.
        let lost = (baseline[ring].counter! + 1) % 65536
        func counter(_ packet: Recording.Packet) -> Int? {
            guard case .eeg = packet.source else { return nil }
            return Int(packet.payload[0]) << 8 | Int(packet.payload[1])
        }
        var packets = recording.packets.filter { counter($0) != lost }
        XCTAssertEqual(packets.count, recording.packets.count - 4)
        for i in packets.indices where counter(packets[i]) == (lost + 1) % 65536 {
            packets[i].time = baseline[ring].t + 0.01
        }
        packets.sort { $0.time < $1.time }

        // Returns the click times and whether live input was still on at the end.
        func clicks(_ run: [(t: Double, frame: Frame, counter: Int?)]) -> ([Double], Bool) {
            var gate = ClickGate()
            let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let times = run.prefix { $0.t < 15 }.compactMap { step -> Double? in
                if step.t == 11.0 { gate.arm(now: step.t, count: step.frame.count) }
                return gate.accept(step.frame, now: step.t, bounds: screen) == nil ? nil : step.t
            }
            return (times, gate.live)
        }
        let t = baseline[ring].t
        let (before, liveBefore) = clicks(baseline)
        XCTAssertEqual(before.filter { abs($0 - t) < 0.2 }.count, 1)
        XCTAssertTrue(liveBefore)
        let (after, liveAfter) = clicks(replay(packets))
        XCTAssertEqual(after.filter { abs($0 - t) < 0.2 }.count, 0)
        // The lost packet switches live input off; the second wink at 14 s must not click.
        XCTAssertFalse(liveAfter)
        XCTAssertEqual(after, [])
    }

    private func replay(_ packets: [Recording.Packet]) -> [(t: Double, frame: Frame, counter: Int?)] {
        let stream = MuseStream()
        stream.beginConnection()
        stream.state = .stream
        var engine: Engine?
        var next = 0
        var out: [(t: Double, frame: Frame, counter: Int?)] = []
        for step in 0..<1300 {
            let t = (Double(step) * 0.02 * 1e6).rounded() / 1e6
            while next < packets.count, packets[next].time <= t {
                stream.receive(packets[next], at: packets[next].time)
                next += 1
            }
            if engine == nil { engine = Engine(stream: stream, width: 1440, height: 900, now: t) }
            out.append((t, engine!.frame(t), stream.chunks.last?.counter))
        }
        return out
    }

    private func assertPoint(_ got: CGPoint?, _ want: Any?, _ message: String) {
        guard let want = want as? [Double] else {
            XCTAssertNil(got, message)
            return
        }
        XCTAssertNotNil(got, message)
        XCTAssertEqual(got?.x ?? .nan, want[0], accuracy: 1e-6, message)
        XCTAssertEqual(got?.y ?? .nan, want[1], accuracy: 1e-6, message)
    }
}
