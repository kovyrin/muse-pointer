import Foundation

/// A saved packet stream: raw Muse 2 Bluetooth payloads with their arrival times.
/// The app can replay one with `--replay`, and the tests use one to check the engine.
public struct Recording {
    public enum Source { case eeg(Int), accelerometer, gyroscope, telemetry }
    public struct Packet { public var time: Double; public var source: Source; public var payload: [UInt8] }

    public var packets: [Packet]
    public var json: [String: Any]

    public init(data: Data) throws {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["packets"] as? [[Any]] else { throw CocoaError(.fileReadCorruptFile) }
        self.json = json
        var previous = 0.0
        packets = try rows.map { row in
            guard row.count == 3, let time = row[0] as? Double, time.isFinite, time >= previous,
                  let hex = row[2] as? String, hex.count % 2 == 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            previous = time
            let source: Source
            switch row[1] {
            case let channel as Int: source = .eeg(channel)
            case "accelerometer" as String: source = .accelerometer
            case "gyroscope" as String: source = .gyroscope
            default: source = .telemetry
            }
            var bytes: [UInt8] = []
            var i = hex.startIndex
            while i < hex.endIndex {
                let j = hex.index(i, offsetBy: 2)
                guard let byte = UInt8(hex[i..<j], radix: 16) else { throw CocoaError(.fileReadCorruptFile) }
                bytes.append(byte)
                i = j
            }
            return Packet(time: time, source: source, payload: bytes)
        }
    }
}

extension MuseStream {
    public func receive(_ packet: Recording.Packet, at arrival: Double) {
        switch packet.source {
        case .eeg(let channel): eeg(channel: channel, payload: packet.payload, arrival: arrival)
        case .accelerometer: accelerometer(packet.payload, arrival: arrival)
        case .gyroscope: gyroscope(packet.payload, arrival: arrival)
        case .telemetry: telemetry(packet.payload, arrival: arrival)
        }
    }
}
