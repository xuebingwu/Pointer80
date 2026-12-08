import Foundation
import AppKit
import IOKit.hid
import ApplicationServices

struct Q80Gesture {
    static let tapDuration: TimeInterval = 0.3

    enum Action: Equatable {
        case scheduleRestore
        case restoreCursor
        case move(Int, Int)
        case hideCursor
        case click
    }

    private var pressedAt: TimeInterval?
    private var restoredForPress = false
    private var moved = false

    mutating func update(held: Bool, dx: Int, dy: Int, at time: TimeInterval) -> [Action] {
        if held {
            let justPressed = pressedAt == nil
            if justPressed { pressedAt = time }

            guard dx != 0 || dy != 0 else {
                return justPressed ? [.scheduleRestore] : []
            }

            moved = true
            if restoreIfHeld() { return [.restoreCursor, .move(dx, dy)] }
            return [.move(dx, dy)]
        }

        guard let pressedAt else { return [] }
        let didMove = moved
        let isTap = !restoredForPress && time - pressedAt < Self.tapDuration
        self = Q80Gesture()
        if didMove { return [.hideCursor] }
        return isTap ? [.click] : []
    }

    mutating func restoreIfHeld() -> Bool {
        guard pressedAt != nil, !restoredForPress else { return false }
        restoredForPress = true
        return true
    }
}

struct Q80PointerHistory {
    private static let edgeMargin: CGFloat = 24
    private var lastPoint: CGPoint?
    private var lastDisplay: CGDirectDisplayID?

    mutating func remember(_ point: CGPoint, on display: CGDirectDisplayID?) {
        lastPoint = point
        if let display { lastDisplay = display }
    }

    func destination(
        current: CGPoint?,
        mainDisplay: CGDirectDisplayID,
        displayAt: (CGPoint) -> CGDirectDisplayID?,
        activeBounds: (CGDirectDisplayID) -> CGRect?
    ) -> CGPoint? {
        if let point = lastPoint ?? current, let display = displayAt(point), let bounds = activeBounds(display) {
            let distanceToEdge = min(point.x - bounds.minX, bounds.maxX - point.x,
                                     point.y - bounds.minY, bounds.maxY - point.y)
            return distanceToEdge > Self.edgeMargin ? point : CGPoint(x: bounds.midX, y: bounds.midY)
        }

        let bounds = lastDisplay.flatMap(activeBounds)
            ?? current.flatMap(displayAt).flatMap(activeBounds)
            ?? activeBounds(mainDisplay)
        return bounds.map { CGPoint(x: $0.midX, y: $0.midY) }
    }
}

final class Q80Controller {
    private let vendorID = 0x25A7
    private let productID = 0x1048
    private let sensitivity: CGFloat = 1.0

    private let postedEventTag: Int64 = 0x503830
    private var manager: IOHIDManager?
    private var attemptedMovementObserver = false
    private var movementTap: CFMachPort?
    private var movementTapSource: CFRunLoopSource?
    private final class Receiver {
        let buffer: UnsafeMutablePointer<UInt8>
        let bufferLength: Int
        var gesture = Q80Gesture()
        var restoreTimer: Timer?

        func cancelRestoreTimer() {
            restoreTimer?.invalidate()
            restoreTimer = nil
        }

        init(bufferLength: Int) {
            self.bufferLength = bufferLength
            buffer = .allocate(capacity: bufferLength)
        }

        deinit { buffer.deallocate() }
    }

    private var receivers: [IOHIDDevice: Receiver] = [:]

    enum ReceiverStatus {
        case waitingForAccessibility
        case disconnected
        case couldNotClaim(IOReturn)
        case active
    }
    private var pointerHistory = Q80PointerHistory()
    private var cursorHidden = false
    private lazy var backgroundCursorEnabled = Self.enableBackgroundCursor()

    private static func enableBackgroundCursor() -> Bool {
        // Core Graphics cursor hiding normally requires the foreground app.
        // Resolve the WindowServer option dynamically so the rest of the app
        // can still work if a future macOS version removes it.
        typealias MainConnection = @convention(c) () -> Int32
        typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let symbols = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connectionSymbol = dlsym(symbols, "CGSMainConnectionID")
                ?? dlsym(symbols, "_CGSDefaultConnection"),
              let propertySymbol = dlsym(symbols, "CGSSetConnectionProperty") else { return false }
        let connection = unsafeBitCast(connectionSymbol, to: MainConnection.self)()
        let setProperty = unsafeBitCast(propertySymbol, to: SetProperty.self)
        return connection != 0 &&
            setProperty(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }

    private func startMovementObserver() {
        let movementTypes: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let mask = movementTypes.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<Q80Controller>.fromOpaque(context).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    controller.showCursor()
                    if let tap = controller.movementTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                } else if event.getIntegerValueField(.eventSourceUserData) != controller.postedEventTag {
                    controller.showCursor()
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: context
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return }
        movementTap = tap
        movementTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func hideCursor() {
        guard !cursorHidden, let movementTap, CGEvent.tapIsEnabled(tap: movementTap),
              backgroundCursorEnabled else { return }
        cursorHidden = CGDisplayHideCursor(CGMainDisplayID()) == .success
    }

    private func showCursor() {
        guard cursorHidden else { return }
        if CGDisplayShowCursor(CGMainDisplayID()) == .success {
            cursorHidden = false
        }
    }

    var observesPointerMovement: Bool {
        guard let movementTap else { return false }
        return CGEvent.tapIsEnabled(tap: movementTap)
    }

    private func makeManager() -> IOHIDManager {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: vendorID,
            kIOHIDProductIDKey as String: productID,
            kIOHIDPrimaryUsagePageKey as String: 1,
            kIOHIDPrimaryUsageKey as String: 2
        ]

        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)

        let context = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, device in
            guard let context else { return }
            let controller = Unmanaged<Q80Controller>.fromOpaque(context).takeUnretainedValue()
            controller.release(device)
        }, context)

        IOHIDManagerScheduleWithRunLoop(
            mgr,
            CFRunLoopGetMain(),
            CFRunLoopMode.defaultMode.rawValue
        )

        return mgr
    }

    func refresh() -> ReceiverStatus {
        guard AXIsProcessTrusted() else {
            if manager != nil { stop() }
            return .waitingForAccessibility
        }

        let mgr = manager ?? makeManager()
        manager = mgr
        let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> ?? []

        // Device discovery does not imply exclusive access. Check each open
        // result so a permission failure cannot look like an active receiver.
        var openError: IOReturn?
        for device in devices where receivers[device] == nil {
            let result = claim(device)
            if result != kIOReturnSuccess {
                openError = result
            }
        }

        if let openError { return .couldNotClaim(openError) }
        guard !receivers.isEmpty else { return .disconnected }
        if movementTap == nil, CGPreflightListenEventAccess() || !attemptedMovementObserver {
            attemptedMovementObserver = true
            startMovementObserver()
        }
        return .active
    }

    private func claim(_ device: IOHIDDevice) -> IOReturn {
        let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
        guard result == kIOReturnSuccess else { return result }

        let reportedLength = IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? NSNumber
        let receiver = Receiver(bufferLength: max(reportedLength?.intValue ?? 0, 64))
        receivers[device] = receiver
        IOHIDDeviceRegisterInputReportCallback(
            device, receiver.buffer, receiver.bufferLength,
            Self.receiveReport, Unmanaged.passUnretained(self).toOpaque()
        )
        return kIOReturnSuccess
    }

    private static let receiveReport: IOHIDReportCallback = { context, result, sender, _, reportID, report, length in
        guard result == kIOReturnSuccess, let context, let sender else { return }
        let controller = Unmanaged<Q80Controller>.fromOpaque(context).takeUnretainedValue()
        let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue()
        controller.handleReport(from: device, reportID: reportID, report: report, length: length)
    }

    private func release(_ device: IOHIDDevice) {
        guard let receiver = receivers.removeValue(forKey: device) else { return }
        receiver.cancelRestoreTimer()
        withExtendedLifetime(receiver) {
            IOHIDDeviceRegisterInputReportCallback(
                device, receiver.buffer, receiver.bufferLength,
                nil, Unmanaged.passUnretained(self).toOpaque()
            )
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        showCursor()
    }

    func stop() {
        showCursor()
        for device in Array(receivers.keys) { release(device) }
        attemptedMovementObserver = false
        if let source = movementTapSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            movementTapSource = nil
        }
        if let tap = movementTap {
            CFMachPortInvalidate(tap)
            movementTap = nil
        }
        guard let mgr = manager else { return }
        IOHIDManagerUnscheduleFromRunLoop(
            mgr,
            CFRunLoopGetMain(),
            CFRunLoopMode.defaultMode.rawValue
        )
        manager = nil
    }

    private func handleReport(from device: IOHIDDevice, reportID: UInt32,
                              report: UnsafeMutablePointer<UInt8>, length: CFIndex) {
        guard reportID == 4, length >= 4, let receiver = receivers[device] else { return }

        let bytes = UnsafeBufferPointer(start: report, count: length)

        // Q80 Report 4 layout:
        // [0] report ID (04)
        // [1] buttons
        // [2] X (signed Int8)
        // [3] Y (signed Int8)
        // [4] wheel
        let mouseButtonHeld = (bytes[1] & 0x01) != 0

        let dx = Int(Int8(bitPattern: bytes[2]))
        let dy = Int(Int8(bitPattern: bytes[3]))
        if !mouseButtonHeld { receiver.cancelRestoreTimer() }
        let actions = receiver.gesture.update(held: mouseButtonHeld, dx: dx, dy: dy,
                                              at: ProcessInfo.processInfo.systemUptime)
        var restoredPoint: CGPoint?
        for action in actions {
            switch action {
            case .scheduleRestore:
                scheduleRestore(for: receiver)
            case .restoreCursor:
                receiver.cancelRestoreTimer()
                restoredPoint = restoreCursor()
            case let .move(dx, dy):
                moveCursor(dx: dx, dy: dy, from: restoredPoint)
            case .hideCursor:
                hideCursor()
            case .click:
                showCursor()
                clickCursor()
            }
        }
    }

    private func scheduleRestore(for receiver: Receiver) {
        let timer = Timer(timeInterval: Q80Gesture.tapDuration, repeats: false) { [weak self, weak receiver] _ in
            guard let receiver else { return }
            receiver.restoreTimer = nil
            if receiver.gesture.restoreIfHeld() {
                _ = self?.restoreCursor()
            }
        }
        receiver.restoreTimer = timer
        RunLoop.main.add(timer, forMode: .default)
    }

    private func display(containing point: CGPoint) -> CGDirectDisplayID? {
        var match: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &match, &count) == .success, count > 0 else { return nil }
        return match
    }

    private func restoreCursor() -> CGPoint? {
        defer { showCursor() }

        let current = CGEvent(source: nil)?.location
        guard let target = pointerHistory.destination(
            current: current,
            mainDisplay: CGMainDisplayID(),
            displayAt: display(containing:),
            activeBounds: { display in
                guard CGDisplayIsActive(display) != 0 else { return nil }
                let bounds = CGDisplayBounds(display)
                return bounds.isEmpty ? nil : bounds
            }
        ) else { return nil }

        if target != current, CGWarpMouseCursorPosition(target) != .success { return nil }
        pointerHistory.remember(target, on: display(containing: target))
        return target
    }

    private func moveCursor(dx: Int, dy: Int, from restoredPoint: CGPoint?) {
        guard let current = restoredPoint ?? CGEvent(source: nil)?.location else { return }

        let newPoint = CGPoint(
            x: current.x + CGFloat(dx) * sensitivity,
            y: current.y + CGFloat(dy) * sensitivity
        )

        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: .mouseMoved,
            mouseCursorPosition: newPoint,
            mouseButton: .left
        ) else { return }

        post(event)
        pointerHistory.remember(newPoint, on: display(containing: newPoint))
    }

    private func clickCursor() {
        guard let point = CGEvent(source: nil)?.location,
              let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: .left) else { return }
        for event in [down, up] {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            post(event)
        }
    }

    private func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: postedEventTag)
        event.post(tap: .cghidEventTap)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var receiverInfo: NSMenuItem!
    private var refreshTimer: Timer?
    private let controller = Q80Controller()

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        requestAccessibilityIfNeeded()
        refreshReceiverStatus()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.refreshReceiverStatus()
        }
        refreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
        controller.stop()
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "P80"
        statusItem.button?.toolTip = "Pointer80"

        let menu = NSMenu()

        receiverInfo = NSMenuItem(title: "Connecting to Q80…", action: nil, keyEquivalent: "")
        receiverInfo.isEnabled = false
        menu.addItem(receiverInfo)

        menu.addItem(.separator())

        let permissions = NSMenuItem(
            title: "Open Accessibility Settings…",
            action: #selector(openAccessibilitySettings),
            keyEquivalent: ""
        )
        permissions.target = self
        menu.addItem(permissions)

        let input = NSMenuItem(title: "Open Input Monitoring Settings…",
                               action: #selector(openInputMonitoringSettings), keyEquivalent: "")
        input.target = self
        menu.addItem(input)

        let quit = NSMenuItem(title: "Quit Pointer80", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        statusItem.menu = menu
    }

    private func refreshReceiverStatus() {
        let active: Bool
        let message: String
        switch controller.refresh() {
        case .waitingForAccessibility:
            active = false
            message = "Allow Pointer80 in Accessibility"
        case .disconnected:
            active = false
            message = "Connect the Q80 USB receiver"
        case .couldNotClaim(kIOReturnNotPermitted), .couldNotClaim(kIOReturnNotPrivileged):
            active = false
            message = "Allow Pointer80 in Input Monitoring"
        case let .couldNotClaim(error):
            active = false
            let code = String(UInt32(bitPattern: error), radix: 16)
            message = "Q80 control unavailable (0x\(code))"
        case .active:
            active = true
            message = "Q80 active. Tap to click, hold to point."
        }
        receiverInfo.title = message
        statusItem.button?.toolTip = message
        statusItem.button?.title = active ? "P80" : "P80!"
    }

    private func requestAccessibilityIfNeeded() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openInputMonitoringSettings() {
        if !controller.observesPointerMovement {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

#if !POINTER80_TEST
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
#endif
