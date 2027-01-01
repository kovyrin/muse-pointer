import AppKit
import Carbon.HIToolbox
import IOKit.ps
import MusePointerCore

private let slate = NSColor(srgbRed: 0.075, green: 0.18, blue: 0.23, alpha: 1)
private let teal = NSColor(srgbRed: 0.16, green: 0.94, blue: 0.81, alpha: 1)
private let gold = NSColor(srgbRed: 1, green: 0.79, blue: 0.33, alpha: 1)

/// The click-through layer over the main display: pointer, wink ring, scroll arrows and prompts.
final class Display: NSView {
    override var isFlipped: Bool { true }
    var hasShortcut = false
    var live = false { didSet { if oldValue != live { needsDisplay = true } } }
    var state: Frame? {
        didSet {
            if oldValue?.status != state?.status || oldValue?.paused != state?.paused {
                needsDisplay = true
            } else {
                for point in [oldValue?.xy, oldValue?.ring, state?.xy, state?.ring].compactMap({ $0 }) {
                    setNeedsDisplay(NSRect(x: point.x - 70, y: point.y - 44, width: 140, height: 88))
                }
            }
        }
    }

    func circle(_ p: CGPoint, _ radius: CGFloat, _ color: NSColor, _ width: CGFloat = 0) {
        let path = NSBezierPath(ovalIn: NSRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
        color.set()
        if width == 0 { path.fill() } else { path.lineWidth = width; path.stroke() }
    }

    func label(_ text: String, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
        let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        s.draw(at: NSPoint(x: (bounds.width - s.size().width) / 2, y: y))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)
        guard let f = state, !f.paused else { return }
        if let ring = f.ring, let age = f.age {
            let t = min(1, age / 0.65)
            let r = 14 + 23 * (1 - pow(1 - t, 3))
            circle(ring, r, slate.withAlphaComponent(1 - t * t), 5)
            circle(ring, r, gold.withAlphaComponent(1 - t * t), 3)
        }
        if let xy = f.xy {
            if let speed = f.scroll {
                for sign: CGFloat in [-1, 1] {
                    let chevron = NSBezierPath()
                    chevron.move(to: NSPoint(x: xy.x - 7, y: xy.y + sign * 8))
                    chevron.line(to: NSPoint(x: xy.x, y: xy.y + sign * 15))
                    chevron.line(to: NSPoint(x: xy.x + 7, y: xy.y + sign * 8))
                    chevron.lineCapStyle = .round
                    chevron.lineJoinStyle = .round
                    chevron.lineWidth = 7
                    slate.setStroke()
                    chevron.stroke()
                    chevron.lineWidth = 3.5
                    (sign * speed < 0 ? gold : teal).setStroke()
                    chevron.stroke()
                }
            } else {
                circle(xy, 11, .white, 6)
                circle(xy, 11, slate, 4.5)
                circle(xy, 11, teal, 2.5)
            }
            circle(xy, 3.8, slate)
            circle(xy, 2.2, teal)
            if live {
                let x = xy.x > bounds.width - 65 ? xy.x - 60 : xy.x + 16
                let y = min(max(3, xy.y - 10), bounds.height - 23)
                let tag = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: 43, height: 20), xRadius: 5, yRadius: 5)
                NSColor(srgbRed: 0.65, green: 0.12, blue: 0.16, alpha: 1).setFill()
                tag.fill()
                NSColor.white.setStroke()
                tag.stroke()
                ("LIVE" as NSString).draw(at: NSPoint(x: x + 8, y: y + 3), withAttributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.white])
            }
        }
        if !f.status.isEmpty {
            let top = max(55, round(bounds.height * 0.31) - 52)
            let box = NSRect(x: bounds.midX - 228, y: top, width: 456, height: 104)
            slate.setFill()
            NSBezierPath(roundedRect: box, xRadius: 17, yRadius: 17).fill()
            label("Muse Pointer   ·   " + (live ? "Live controls" : "Ghost mode"), top + 13,
                  .systemFont(ofSize: 13, weight: .semibold), teal)
            label(f.status, top + 36, .systemFont(ofSize: 19, weight: .semibold), .white)
            let pause = hasShortcut ? "⌃⌥G   Pause" : "Pause in the menu"
            label((live ? "Clicks paused" : "No clicks or scrolling") + "    ·    " + pause, top + 71,
                  .systemFont(ofSize: 13), NSColor(white: 0.88, alpha: 1))
        }
    }
}

func leftClick(at point: CGPoint) -> [CGEvent] {
    guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
          let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
    else { return [] }
    for event in [down, up] {
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: 1)
    }
    return [down, up]
}

func scrollEvent(at point: CGPoint, pixels: Int32) -> CGEvent? {
    let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: pixels, wheel2: 0, wheel3: 0)
    wheel?.flags = []
    wheel?.location = point
    return wheel
}

/// "battery", "external" or nil for a Mac without a battery. A charger can add electrical noise.
func macPower() -> String? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    let hasBattery = list.contains { source in
        let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
        return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
    }
    guard hasBattery, let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return nil }
    return type == "Battery Power" ? "battery" : "external"
}

/// Owns the Muse stream and the engine on one serial queue; the UI runs on the main queue.
final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let queue = DispatchQueue(label: "muse", qos: .userInteractive)
    let stream = MuseStream()
    var engine: Engine?
    var link: MuseLink?
    var replay: Replay?
    var ticker: DispatchSourceTimer?

    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let display = Display()
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var shortcut: EventHotKeyRef?
    // Info lines start empty; a bare NSMenuItem() would show "NSMenuItem" as its title.
    let device = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let power = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let signal = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let notice = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let toggleItem = NSMenuItem()
    let clicksItem = NSMenuItem()
    let testWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
    var testCount = 0
    var gate = ClickGate()
    var wheel = VerticalWheel()
    var inMenu = false
    /// The last time the menu, a mouse button or a modifier key held input back.
    var heldUntil = -Double.infinity
    var wasHeld = false
    var lastUpdate = uptime()
    var charge: Double?
    var source = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = display
        buildMenu()
        installShortcut()
        panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(resize),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        let arguments = CommandLine.arguments
        if let i = arguments.firstIndex(of: "--replay"), i + 1 < arguments.count {
            do {
                let recording = try Recording(data: Data(contentsOf: URL(fileURLWithPath: arguments[i + 1])))
                replay = Replay(recording, stream: stream, queue: queue)
            } catch {
                notice.title = "Cannot read the replay file."
            }
        } else {
            queue.async { self.link = MuseLink(stream: self.stream, queue: self.queue) }
        }
        resize()
        startTicker()
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            if uptime() - self.lastUpdate > 0.5 {
                self.disarm()
                self.display.state = nil
                self.item.button?.title = " Ghost · Wait"
            }
            self.updateInfo(power: macPower())
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        queue.sync { link?.stop() }
    }

    /// About 50 frames a second from the engine to the overlay.
    func startTicker() {
        let ticker = DispatchSource.makeTimerSource(queue: queue)
        ticker.schedule(deadline: .now(), repeating: 0.02)
        ticker.setEventHandler { [unowned self] in
            guard let engine else { return }
            let now = uptime()
            let frame = engine.frame(now)
            let charge = stream.charge(now: now)
            let source = replay?.status ?? link?.status ?? ""
            DispatchQueue.main.async {
                self.charge = charge
                self.source = source
                self.show(frame)
            }
        }
        ticker.resume()
        self.ticker = ticker
    }

    func buildMenu() {
        item.button?.image = NSImage(systemSymbolName: "dot.scope", accessibilityDescription: "Muse Pointer")
        item.button?.imagePosition = .imageLeading
        item.button?.title = " Ghost"
        menu.delegate = self
        menu.autoenablesItems = false
        for info in [device, power, signal, notice] { info.isEnabled = false; menu.addItem(info) }
        menu.addItem(.separator())
        clicksItem.title = "Enable clicks and scrolling"
        clicksItem.target = self
        clicksItem.action = #selector(changeMode)
        menu.addItem(clicksItem)
        let warning = menu.addItem(withTitle: "A wink can click or scroll in any app.", action: nil, keyEquivalent: "")
        warning.isEnabled = false
        menu.addItem(withTitle: "Open click test", action: #selector(openTest), keyEquivalent: "").target = self
        menu.addItem(.separator())
        toggleItem.target = self
        toggleItem.action = #selector(toggle)
        menu.addItem(toggleItem)
        menu.addItem(withTitle: "Calibrate again", action: #selector(calibrate), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Clicks only (skip the scroll eye)", action: #selector(clickOnly), keyEquivalent: "").target = self
        let shake = menu.addItem(withTitle: "Shake your head “no” to recenter.", action: nil, keyEquivalent: "")
        shake.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Muse Pointer", action: #selector(quit), keyEquivalent: "q").target = self
        item.menu = menu
    }

    @objc func resize() {
        disarm()
        guard let frame = NSScreen.screens.first?.frame else { return }
        panel.setFrame(frame, display: true)
        display.frame = NSRect(origin: .zero, size: frame.size)
        let (w, h) = (Double(frame.width), Double(frame.height))
        queue.async {
            if let engine = self.engine { engine.resize(width: w, height: h, uptime()) }
            else { self.engine = Engine(stream: self.stream, width: w, height: h, now: uptime()) }
        }
    }

    func installShortcut() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handler: EventHandlerUPP = { _, _, _ in
            (NSApp.delegate as? Controller)?.toggle()
            return noErr
        }
        guard InstallEventHandler(GetApplicationEventTarget(), handler, 1, &event, nil, nil) == noErr else { return }
        let id = EventHotKeyID(signature: 0x4D555345, id: 1)
        if RegisterEventHotKey(UInt32(kVK_ANSI_G), UInt32(controlKey | optionKey), id,
                               GetApplicationEventTarget(), 0, &shortcut) == noErr {
            display.hasShortcut = true
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        inMenu = true
        for info in [device, power, signal, notice] { info.isHidden = info.title.isEmpty }
    }
    func menuDidClose(_ menu: NSMenu) {
        inMenu = false
        heldUntil = uptime()
    }

    func disarm() {
        if display.live { notice.title = "Clicks and scrolling off." }
        gate.stop()
        wheel = VerticalWheel()
        display.live = false
        clicksItem.title = "Enable clicks and scrolling"
    }

    @objc func changeMode() {
        if gate.live { disarm(); return }
        // A replay plays scripted winks. It must never click or scroll in real apps.
        guard replay == nil else {
            clicksItem.title = "Clicks and scrolling are off during a replay"
            return
        }
        guard CGPreflightPostEventAccess() else {
            let os = ProcessInfo.processInfo.operatingSystemVersion
            let pane = (os.majorVersion, os.minorVersion) >= (27, 3) ? "System & App Protection Override" : "Accessibility"
            notice.title = "Allow Muse Pointer in Privacy & Security → \(pane), then restart it."
            _ = CGRequestPostEventAccess()
            clicksItem.title = "Check permission and enable controls"
            return
        }
        guard let f = display.state, f.xy != nil, !f.paused, f.status.isEmpty,
              shortcut != nil, uptime() - lastUpdate < 0.3 else {
            clicksItem.title = shortcut == nil ? "Pause shortcut unavailable" : "Finish calibration to enable controls"
            return
        }
        gate.arm(now: uptime(), count: f.count)
        display.live = true
        clicksItem.title = "Disable clicks and scrolling"
        notice.title = "Live. ⌃⌥G stops clicks and scrolling."
    }

    @objc func openTest() {
        testWindow.isReleasedWhenClosed = false
        testWindow.title = "Muse Pointer · Click test"
        if testWindow.contentView?.subviews.isEmpty == true {
            let button = NSButton(title: "Test click · 0", target: self, action: #selector(testClick))
            button.frame = NSRect(x: 32, y: 32, width: 336, height: 136)
            button.bezelStyle = .regularSquare
            button.font = .monospacedDigitSystemFont(ofSize: 23, weight: .semibold)
            testWindow.contentView?.addSubview(button)
        }
        testWindow.center()
        NSApp.activate(ignoringOtherApps: true)
        testWindow.makeKeyAndOrderFront(nil)
    }

    @objc func testClick(_ sender: NSButton) {
        testCount += 1
        sender.title = "Test click · \(testCount)"
    }

    @objc func toggle() { disarm(); queue.async { self.engine?.togglePause(uptime()) } }
    @objc func calibrate() { disarm(); queue.async { self.engine?.calibrate(uptime()) } }
    @objc func clickOnly() { disarm(); queue.async { self.engine?.useClicksOnly(uptime()) } }
    @objc func quit() { NSApp.terminate(nil) }

    func updateInfo(power: String?) {
        let battery = charge.map { "Muse \(Int($0))%" + ($0 <= 10 ? " · critical" : $0 <= 20 ? " · low" : "") } ?? "Muse charge unknown"
        let mac = power == "battery" ? "Mac on battery" : power == "external" ? "Mac on charger" : nil
        let text = ([battery] + (mac.map { [$0] } ?? [])).joined(separator: "   ·   ")
        if self.power.title != text { self.power.title = text }
        if device.title != source { device.title = source }
    }

    func show(_ f: Frame) {
        let now = uptime()
        if now - lastUpdate > 0.5 { disarm() }
        lastUpdate = now
        let point = gate.accept(f, now: now, bounds: display.bounds)
        let clear = !inMenu && NSEvent.pressedMouseButtons == 0 &&
            NSEvent.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty
        // Also mark the first clear frame: a key released between frames held input back until then.
        if !clear || wasHeld { heldUntil = now }
        wasHeld = !clear
        // A wink that started while input was held back never clicks, even if it is reported later.
        let fresh = f.onsetAge.map { f.sent - $0 > heldUntil } ?? false
        if clear && gate.canScroll(f, now: now) {
            if let (at, pixels) = wheel.pixels(f, at: now, bounds: display.bounds) {
                if CGPreflightPostEventAccess() { scrollEvent(at: at, pixels: pixels)?.post(tap: .cghidEventTap) }
                else { disarm() }
            }
        } else {
            wheel = VerticalWheel()
        }
        if let point, clear, fresh {
            if CGPreflightPostEventAccess() {
                for event in leftClick(at: point) { event.post(tap: .cghidEventTap) }
            } else {
                disarm()
            }
        }
        if display.live && !gate.live { disarm() }
        display.state = f
        let detail = f.scroll == nil ? String(f.count) : "Scroll"
        let title = f.paused ? " Ghost · Paused" : (gate.live ? " LIVE · " : " Ghost · ") + detail
        if item.button?.title != title { item.button?.title = title }
        let toggle = (f.paused ? "Resume" : "Pause") + (shortcut == nil ? "" : "    ⌃⌥G")
        if toggleItem.title != toggle { toggleItem.title = toggle }
        let status = f.status.isEmpty ? (f.scroll == nil ? "Pointer active" : "Scroll mode") : f.status
        if signal.title != status { signal.title = status }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = Controller()
app.delegate = controller
app.run()
