import CoreBluetooth
import Foundation
import MusePointerCore

func uptime() -> Double { ProcessInfo.processInfo.systemUptime }

/// Finds the first Muse in range, streams its EEG, motion and battery packets into a
/// `MuseStream`, keeps the stream alive and reconnects after a drop. Runs on `queue`.
final class MuseLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let stream: MuseStream
    private let queue: DispatchQueue
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var control: CBCharacteristic?
    private var routes: [CBUUID: ([UInt8], Double) -> Void] = [:]
    /// The four EEG channels and both motion sensors. Battery reports are optional.
    private let required: Set<CBUUID>
    private var found: [CBUUID: CBCharacteristic] = [:]
    private var subscribed: Set<CBUUID> = []
    private var timer: DispatchSourceTimer?
    /// Increases with every attempt so late callbacks and delayed retries from an old one do nothing.
    private var attempt = 0
    private var connecting = false
    private var streaming = false
    /// Waiting for CoreBluetooth to confirm a disconnect we asked for, before the next attempt.
    private var cancelling = false
    private var stopped = false
    /// Control commands wait here until CoreBluetooth can take a write without response.
    private var outbox: [Data] = []
    private var lastEEG = 0.0, lastKeepalive = 0.0, connectedAt = 0.0
    private var failures = 0
    /// A short description for the menu, such as "Muse-1A2B · streaming".
    private(set) var status = "Starting Bluetooth…"

    init(stream: MuseStream, queue: DispatchQueue) {
        self.stream = stream
        self.queue = queue
        required = Set((Muse.eeg + [Muse.accelerometer, Muse.gyroscope]).map { CBUUID(string: $0) })
        super.init()
        for (channel, uuid) in Muse.eeg.enumerated() {
            routes[CBUUID(string: uuid)] = { [unowned self] bytes, now in
                lastEEG = now
                stream.eeg(channel: channel, payload: bytes, arrival: now)
            }
        }
        routes[CBUUID(string: Muse.accelerometer)] = { stream.accelerometer($0, arrival: $1) }
        routes[CBUUID(string: Muse.gyroscope)] = { stream.gyroscope($0, arrival: $1) }
        routes[CBUUID(string: Muse.telemetry)] = { stream.telemetry($0, arrival: $1) }
        central = CBCentralManager(delegate: self, queue: queue)
    }

    /// Halt the stream and disconnect. Call on `queue`.
    func stop() {
        stopped = true
        attempt += 1
        timer?.cancel()
        if let peripheral, let control, streaming {
            peripheral.writeValue(Muse.command("h"), for: control, type: .withoutResponse)
        }
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
    }

    // MARK: Manager state

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // Anything other than powered on invalidates the peripheral and pending work.
        attempt += 1
        timer?.cancel()
        if connecting || streaming { stream.endConnection(error: "Bluetooth is unavailable.") }
        connecting = false
        streaming = false
        cancelling = false
        outbox = []
        peripheral = nil
        control = nil
        switch central.state {
        case .poweredOn:
            status = "Searching for a Muse…"
            central.scanForPeripherals(withServices: nil)
        case .unauthorized: fail("Allow Bluetooth for Muse Pointer in System Settings.")
        case .poweredOff: fail("Turn on Bluetooth.")
        case .unsupported: fail("This Mac has no Bluetooth LE.")
        default: fail("Waiting for Bluetooth…")
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        guard self.peripheral == nil, !stopped, name.hasPrefix("Muse") else { return }
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        connect()
    }

    // MARK: One attempt

    private func connect() {
        guard let peripheral, central.state == .poweredOn, !stopped else { return }
        attempt += 1
        let current = attempt
        connecting = true
        streaming = false
        cancelling = false
        outbox = []
        control = nil
        found = [:]
        subscribed = []
        status = "Connecting to \(peripheral.name ?? "Muse")…"
        stream.beginConnection()
        central.connect(peripheral)
        // CoreBluetooth never times out a connection. Give the whole setup 20 seconds.
        queue.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, attempt == current, connecting else { return }
            abort("The Muse did not respond.")
        }
    }

    /// Callbacks can still arrive for a peripheral from an earlier attempt.
    private func isCurrent(_ peripheral: CBPeripheral) -> Bool { peripheral === self.peripheral }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard connecting, isCurrent(peripheral) else { return }
        peripheral.discoverServices(nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard connecting, isCurrent(peripheral) else { return }
        let services = peripheral.services ?? []
        if let error { return abort("Service discovery failed: \(error.localizedDescription)") }
        if services.isEmpty { return abort("The Muse reported no services.") }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard connecting, isCurrent(peripheral), error == nil else { return }
        for characteristic in service.characteristics ?? [] {
            found[characteristic.uuid] = characteristic
        }
        // Services can report in any order. Wait until every one has its characteristics.
        guard (peripheral.services ?? []).allSatisfy({ $0.characteristics != nil }), control == nil else { return }
        guard let control = found[CBUUID(string: Muse.control)], required.isSubset(of: found.keys) else {
            return abort("This device does not look like a Muse 2.")
        }
        self.control = control
        // Halt, then select preset p21: four EEG channels and motion, no extra electrode.
        send("h")
        send("p21")
        for (uuid, characteristic) in found where routes[uuid] != nil {
            peripheral.setNotifyValue(true, for: characteristic)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard connecting, isCurrent(peripheral), required.contains(characteristic.uuid),
              found[characteristic.uuid] === characteristic else { return }
        if let error { return abort("Subscription failed: \(error.localizedDescription)") }
        subscribed.insert(characteristic.uuid)
        guard subscribed == required, control != nil else { return }
        // Start streaming only after every required subscription is confirmed.
        send("d")
        send("k")
        let now = uptime()
        lastEEG = now
        lastKeepalive = now
        connectedAt = now
        connecting = false
        streaming = true
        stream.state = .stream
        stream.error = ""
        status = "\(peripheral.name ?? "Muse") · connected"
        watch()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard streaming, isCurrent(peripheral), found[characteristic.uuid] === characteristic,
              error == nil, let data = characteristic.value else { return }
        routes[characteristic.uuid]?([UInt8](data), uptime())
    }

    /// Send the keep-alive every 2 s. Drop the connection after 10 s without EEG.
    private func watch() {
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { [unowned self] in
            guard streaming else { return }
            let now = uptime()
            if now - lastEEG > 10 {
                abort("No EEG packets for 10 seconds.")
            } else if now - lastKeepalive >= 2 {
                send("k")
                lastKeepalive = now
            }
        }
        timer.resume()
        self.timer = timer
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        ended(peripheral, error?.localizedDescription ?? "The Muse disconnected.")
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        ended(peripheral, error?.localizedDescription ?? "The connection failed.")
    }

    private func ended(_ peripheral: CBPeripheral, _ reason: String) {
        guard isCurrent(peripheral) else { return }
        if cancelling {
            cancelling = false
            scheduleRetry()
        } else if end(reason) {
            scheduleRetry()
        }
    }

    /// End this attempt on our side. The next one starts after CoreBluetooth confirms the disconnect,
    /// or after two seconds if it never does, as with a connection that was still pending.
    private func abort(_ reason: String) {
        guard let peripheral, end(reason) else { return }
        cancelling = true
        central.cancelPeripheralConnection(peripheral)
        let current = attempt
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, attempt == current, cancelling else { return }
            cancelling = false
            scheduleRetry()
        }
    }

    /// Tear down the current attempt. Returns false if it already ended.
    private func end(_ reason: String) -> Bool {
        guard connecting || streaming, !stopped else { return false }
        timer?.cancel()
        connecting = false
        streaming = false
        control = nil
        outbox = []
        stream.endConnection(error: reason)
        if connectedAt > 0 && uptime() - connectedAt >= 30 { failures = 0 }
        connectedAt = 0
        failures += 1
        return true
    }

    private func scheduleRetry() {
        let delay = min(pow(2, Double(max(0, min(failures - 1, 4)))), 10)
        status = "Muse offline · retry in \(Int(delay)) s"
        let current = attempt
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, attempt == current else { return }
            connect()
        }
    }

    private func fail(_ message: String) {
        status = message
        stream.error = message
    }

    private func send(_ text: String) {
        outbox.append(Muse.command(text))
        flush()
    }

    private func flush() {
        guard let peripheral, let control else { return }
        while !outbox.isEmpty && peripheral.canSendWriteWithoutResponse {
            peripheral.writeValue(outbox.removeFirst(), for: control, type: .withoutResponse)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if isCurrent(peripheral) { flush() }
    }
}

/// Plays a saved packet stream in real time, in a loop, instead of a headset.
final class Replay {
    private let stream: MuseStream
    private let queue: DispatchQueue
    private let recording: Recording
    private(set) var status = "Replay · clicks and scrolling disabled"

    init(_ recording: Recording, stream: MuseStream, queue: DispatchQueue) {
        self.recording = recording
        self.stream = stream
        self.queue = queue
        queue.async { self.play() }
    }

    private func play() {
        stream.beginConnection()
        stream.state = .stream
        let start = uptime()
        for packet in recording.packets {
            queue.asyncAfter(deadline: .now() + packet.time) { [stream] in
                stream.receive(packet, at: start + packet.time)
            }
        }
        let end = (recording.packets.last?.time ?? 0) + 1
        queue.asyncAfter(deadline: .now() + end) { self.play() }
    }
}
