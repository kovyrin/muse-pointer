import Foundation

/// Muse 2 Bluetooth protocol: characteristic UUIDs, commands and packet layouts.
public enum Muse {
    public static let control = "273E0001-4C4D-454D-96BE-F03BAC821358"
    public static let telemetry = "273E000B-4C4D-454D-96BE-F03BAC821358"
    public static let gyroscope = "273E0009-4C4D-454D-96BE-F03BAC821358"
    public static let accelerometer = "273E000A-4C4D-454D-96BE-F03BAC821358"
    /// TP9 (left ear), AF7 (left forehead), AF8 (right forehead), TP10 (right ear).
    public static let eeg = [
        "273E0003-4C4D-454D-96BE-F03BAC821358",
        "273E0004-4C4D-454D-96BE-F03BAC821358",
        "273E0005-4C4D-454D-96BE-F03BAC821358",
        "273E0006-4C4D-454D-96BE-F03BAC821358",
    ]
    public static let channelNames = ["TP9", "AF7", "AF8", "TP10"]

    public static let motionRate = 52.0
    public static let eegRate = 256.0
    static let accelerometerScale = 0.0000610352  // g per count
    static let gyroscopeScale = 0.0074768  // degrees per second per count

    /// Control commands are ASCII with a trailing newline, prefixed by their length.
    public static func command(_ text: String) -> Data {
        let body = Array((text + "\n").utf8)
        return Data([UInt8(body.count)] + body)
    }

    /// Twelve 12-bit samples after a 16-bit counter, converted to microvolts.
    public static func unpackEEG(_ p: [UInt8]) -> (counter: Int, values: [Double])? {
        guard p.count == 20 else { return nil }
        var values = [Double](repeating: 0, count: 12)
        for i in 0..<6 {
            let a = Int(p[2 + 3 * i]), b = Int(p[3 + 3 * i]), c = Int(p[4 + 3 * i])
            values[2 * i] = Double((a << 4) | (b >> 4))
            values[2 * i + 1] = Double(((b & 15) << 8) | c)
        }
        return (Int(p[0]) << 8 | Int(p[1]), values.map { ($0 - 2048) * (125.0 / 256.0) })
    }

    /// Three XYZ samples of signed 16-bit values after a 16-bit counter.
    public static func unpackMotion(_ p: [UInt8], scale: Double) -> (counter: Int, rows: [SIMD3<Double>])? {
        guard p.count == 20 else { return nil }
        func value(_ i: Int) -> Double { Double(Int16(bitPattern: UInt16(p[2 + 2 * i]) << 8 | UInt16(p[3 + 2 * i]))) * scale }
        let rows = (0..<3).map { SIMD3(value(3 * $0), value(3 * $0 + 1), value(3 * $0 + 2)) }
        return (Int(p[0]) << 8 | Int(p[1]), rows)
    }

    /// The second 16-bit word of a telemetry packet gives the charge.
    public static func batteryPercent(_ p: [UInt8]) -> Double? {
        guard p.count == 10 || p.count == 20 else { return nil }
        let percent = Double(Int(p[2]) << 8 | Int(p[3])) / 512
        return percent <= 100 ? percent : nil
    }
}

func mod(_ a: Int, _ n: Int) -> Int { ((a % n) + n) % n }

/// Twelve samples from all four channels with the same packet counter.
public struct Chunk {
    public var samples: [SIMD4<Double>]  // NaN for a missing channel
    public var counter: Int
    public var arrival: Double
}

/// Joins the four channel packets by counter. Missing channels stay NaN.
struct PacketAssembler {
    private var pending: [Int: [Int: [Double]]] = [:]
    private var highest: Int?
    private var lastEmitted: Int?
    private var lastArrival = 0.0

    mutating func feed(channel: Int, payload: [UInt8], arrival: Double) -> [Chunk] {
        guard (0..<4).contains(channel), let (counter, values) = Muse.unpackEEG(payload) else { return [] }
        let index: Int
        if let highest {
            index = highest + mod(counter - mod(highest, 65536) + 32768, 65536) - 32768
            self.highest = max(index, highest)
        } else {
            index = counter
            highest = index
        }
        if let lastEmitted, index <= lastEmitted { return [] }
        if pending[index]?[channel] != nil { return [] }
        pending[index, default: [:]][channel] = values
        lastArrival = arrival
        return drain(final: false)
    }

    mutating func drain(final: Bool) -> [Chunk] {
        var chunks: [Chunk] = []
        while let index = pending.keys.min(), let group = pending[index] {
            if !final && group.count != 4 && highest! - index < 8 { break }
            var samples = [SIMD4<Double>](repeating: SIMD4(repeating: .nan), count: 12)
            for (channel, values) in group {
                for i in 0..<12 { samples[i][channel] = values[i] }
            }
            chunks.append(Chunk(samples: samples, counter: mod(index, 65536), arrival: lastArrival))
            lastEmitted = index
            pending[index] = nil
        }
        return chunks
    }
}

public struct MotionPacket {
    public var arrival: Double
    public var counter: Int
    public var rows: [SIMD3<Double>]
}

/// The recent Muse data the pointer reads. One connection attempt at a time.
public final class MuseStream {
    public enum State { case connect, stream, retry }

    public private(set) var chunks: [Chunk] = []
    public private(set) var totalSamples = 0
    public private(set) var lastArrival = 0.0
    public private(set) var accelerometer: [MotionPacket] = []
    public private(set) var gyroscope: [MotionPacket] = []
    public private(set) var connectionAttempts = 0
    public var state = State.connect
    public var error = ""
    private var battery: (percent: Double, time: Double, attempt: Int)?
    private var assembler = PacketAssembler()

    public init() {}

    /// Clear the buffers for a new Bluetooth connection.
    public func beginConnection() {
        assembler = PacketAssembler()
        chunks.removeAll()
        accelerometer.removeAll()
        gyroscope.removeAll()
        lastArrival = 0
        connectionAttempts += 1
        state = .connect
    }

    /// Flush the packets still waiting for other channels when a connection ends.
    public func endConnection(error: String) {
        for chunk in assembler.drain(final: true) { append(chunk) }
        self.error = error
        state = .retry
    }

    public func eeg(channel: Int, payload: [UInt8], arrival: Double) {
        for chunk in assembler.feed(channel: channel, payload: payload, arrival: arrival) { append(chunk) }
    }

    public func accelerometer(_ payload: [UInt8], arrival: Double) {
        guard let (counter, rows) = Muse.unpackMotion(payload, scale: Muse.accelerometerScale) else { return }
        Self.push(&accelerometer, MotionPacket(arrival: arrival, counter: counter, rows: rows))
    }

    public func gyroscope(_ payload: [UInt8], arrival: Double) {
        guard let (counter, rows) = Muse.unpackMotion(payload, scale: Muse.gyroscopeScale) else { return }
        Self.push(&gyroscope, MotionPacket(arrival: arrival, counter: counter, rows: rows))
    }

    public func telemetry(_ payload: [UInt8], arrival: Double) {
        if let percent = Muse.batteryPercent(payload) { battery = (percent, arrival, connectionAttempts) }
    }

    /// The charge from the current connection, if reported in the last 15 seconds.
    public func charge(now: Double) -> Double? {
        guard let battery, state == .stream, battery.attempt == connectionAttempts,
              now - battery.time < 15 else { return nil }
        return battery.percent
    }

    private static func push(_ list: inout [MotionPacket], _ packet: MotionPacket) {
        list.append(packet)
        if list.count > 80 { list.removeFirst(list.count - 80) }
    }

    private func append(_ chunk: Chunk) {
        chunks.append(chunk)
        if chunks.count > 128 { chunks.removeFirst(chunks.count - 128) }
        totalSamples += 12
        lastArrival = chunk.arrival
    }
}
