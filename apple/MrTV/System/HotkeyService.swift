import AppKit
import CoreGraphics

/// Phím toàn cục theo cài đặt trong `ShortcutStore`: fn, chạm hai lần, giữ, nhấn cùng lúc, hay tổ hợp.
///
/// fn, chạm hai lần, giữ và nhấn cùng lúc đọc từ một event tap chạy trên luồng riêng có run loop riêng,
/// để việc giao diện trên luồng chính (Cài đặt, HUD, menu) không bao giờ làm chậm phím của máy hay
/// kẹt phím tổng hợp của đường B. Có quyền Trợ năng thì dùng tap thường (vẫn cho mọi phím đi qua),
/// không thì tap chỉ nghe (cần quyền Giám sát đầu vào).
/// fn nhận ra theo keyCode 63, không theo cờ fn, vì phím mũi tên và F1–F12 cũng mang cờ này.
/// Tổ hợp có phím thường dùng Carbon (`ComboHotkeys`), không cần quyền.
final class HotkeyService: @unchecked Sendable {
    /// Một việc được gọi. Với "giữ", `began` là true khi bắt đầu giữ và false khi thả.
    @MainActor var onAction: ((ShortcutAction, _ began: Bool) -> Void)?

    private struct Config {
        var triggers: [ShortcutAction: Trigger] = [:]
        var resetToken = 0
    }

    private let config = Locked(Config())
    @MainActor private var thread: Thread?
    private let runLoopLock = Locked<CFRunLoop?>(nil)
    private let tapLock = Locked<CFMachPort?>(nil)
    // Chỉ dùng trên luồng của tap:
    private var tap: CFMachPort?
    private var detector = GestureDetector()
    private var appliedReset = 0
    private var holdTimer: CFRunLoopTimer?

    @MainActor init() {}

    @MainActor var isRunning: Bool { thread != nil }

    @MainActor
    func start() {
        syncConfig(reset: false)
        registerCombos()
        guard thread == nil, Permissions.accessibility || Permissions.inputMonitoring else { return }
        let options: CGEventTapOptions = Permissions.accessibility ? .defaultTap : .listenOnly
        let t = Thread { [weak self] in self?.runTap(options: options) }
        t.name = "dev.mrtung.mrtv.hotkeys"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    @MainActor
    func stop() {
        if let rl = runLoopLock.current { CFRunLoopStop(rl) }
        thread = nil
    }

    /// Phòng trường hợp macOS tắt âm thầm event tap phím toàn cục (ví dụ sau khi máy ngủ dậy).
    func ensureEnabled() {
        guard let port = tapLock.current, !CGEvent.tapIsEnabled(tap: port) else { return }
        Log.app.warning("Watchdog phát hiện event tap phím toàn cục bị tắt, đang bật lại")
        CGEvent.tapEnable(tap: port, enable: true)
    }

    /// Nạp lại sau khi người dùng đổi phím.
    @MainActor
    func reload() {
        syncConfig(reset: true)
        registerCombos()
    }

    @MainActor
    private func syncConfig(reset: Bool) {
        let triggers = ShortcutStore.shared.triggers
        config.withLock {
            $0.triggers = triggers
            if reset { $0.resetToken += 1 }
        }
    }

    @MainActor
    private func registerCombos() {
        for (i, action) in ShortcutAction.allCases.enumerated() {
            let id = UInt32(i + 1)
            if case .combo(let code, let mods, _) = ShortcutStore.shared.trigger(action) {
                ComboHotkeys.shared.register(id: id, keyCode: code, modifiers: mods) { [weak self] in
                    self?.onAction?(action, true)
                }
            } else {
                ComboHotkeys.shared.unregister(id)
            }
        }
    }

    // MARK: Luồng của tap

    private func runTap(options: CGEventTapOptions) {
        detector = GestureDetector()
        appliedReset = config.current.resetToken
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: options,
                                           eventsOfInterest: CGEventMask(mask), callback: { _, type, event, ctx in
            let service = Unmanaged<HotkeyService>.fromOpaque(ctx!).takeUnretainedValue()
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags
            let synthetic = event.getIntegerValueField(.eventSourceUserData) == TapMarker.value
            service.handle(type, keyCode: keyCode, flags: flags, synthetic: synthetic)
            return Unmanaged.passUnretained(event)
        }, userInfo: me) else {
            Log.app.error("Không tạo được event tap cho phím toàn cục")
            let ended = Thread.current
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if self.thread === ended { self.thread = nil }
                }
            }
            return
        }
        tap = port
        tapLock.withLock { $0 = port }
        let rl = CFRunLoopGetCurrent()
        runLoopLock.withLock { $0 = rl }
        let src = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(rl, src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        Log.app.info("Phím toàn cục đã chạy (\(options == .defaultTap ? "Trợ năng" : "Giám sát đầu vào"))")
        CFRunLoopRun()
        invalidateHoldTimer()
        CFMachPortInvalidate(port)
        tap = nil
        tapLock.withLock { $0 = nil }
        runLoopLock.withLock { $0 = nil }
        let ended = Thread.current
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if self.thread === ended { self.thread = nil }
            }
        }
    }

    private func handle(_ type: CGEventType, keyCode: Int64, flags: CGEventFlags, synthetic: Bool) {
        // Tự bật lại khi macOS tắt tap (chạy quá lâu hoặc người dùng nhập liệu đặc biệt).
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        let cfg = config.current
        if appliedReset != cfg.resetToken {
            invalidateHoldTimer()
            detector = GestureDetector()
            appliedReset = cfg.resetToken
        }
        if synthetic {
            // Gõ đè nuốt phím người dùng ở đầu hàng (tap này ở cuối nên không thấy phím gốc) rồi phát
            // phím tổng hợp thay vào: đó vẫn là đang gõ, nên huỷ cử chỉ đang chờ. ⌥, gõ w (ra ư), ⌥
            // không được tính là chạm ⌥ hai lần.
            if type == .keyDown {
                dispatch(detector.otherInput(), triggers: cfg.triggers)
                if detector.holdCandidate == nil { invalidateHoldTimer() }
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let events: [GestureDetector.Event]
        if type != .flagsChanged {
            events = detector.otherInput()
            if detector.holdCandidate == nil { invalidateHoldTimer() }
        } else if keyCode == 63 {
            events = detector.fn(down: flags.contains(.maskSecondaryFn))
        } else {
            events = detector.modifiers(Modifier.from(flags), at: now)
            scheduleHoldCheck()
        }
        dispatch(events, triggers: cfg.triggers)
    }

    private func invalidateHoldTimer() {
        if let t = holdTimer {
            CFRunLoopTimerInvalidate(t)
            holdTimer = nil
        }
    }

    private func scheduleHoldCheck() {
        invalidateHoldTimer()
        guard detector.holdCandidate != nil, let rl = runLoopLock.current else { return }
        let fireDate = CFAbsoluteTimeGetCurrent() + GestureDetector.holdAfter
        var ctx = CFRunLoopTimerContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                        retain: nil, release: nil, copyDescription: nil)
        guard let timer = CFRunLoopTimerCreate(nil, fireDate, 0, 0, 0, { _, info in
            guard let info else { return }
            let service = Unmanaged<HotkeyService>.fromOpaque(info).takeUnretainedValue()
            service.holdTimer = nil
            let cfg = service.config.current
            service.dispatch(service.detector.holdCheck(at: ProcessInfo.processInfo.systemUptime), triggers: cfg.triggers)
        }, &ctx) else { return }
        holdTimer = timer
        CFRunLoopAddTimer(rl, timer, .commonModes)
    }

    private func dispatch(_ events: [GestureDetector.Event], triggers: [ShortcutAction: Trigger]) {
        guard !events.isEmpty else { return }
        for event in events {
            let (trigger, began): (Trigger, Bool) = {
                switch event {
                case .fired(let t): return (t, true)
                case .holdBegan(let m): return (.hold(m), true)
                case .holdEnded(let m): return (.hold(m), false)
                }
            }()
            guard let action = ShortcutAction.allCases.first(where: { (triggers[$0] ?? $0.defaultTrigger) == trigger }) else { continue }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.onAction?(action, began) }
            }
        }
    }
}
