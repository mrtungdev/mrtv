import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Đường B: gõ bằng event tap cho các ứng dụng mà bộ gõ chuẩn hay bị gạch chân hoặc lệch chữ
/// (Chromium, Electron, JetBrains, Terminal). Chạy trên một luồng riêng có run loop riêng,
/// để việc giao diện trên luồng chính không làm chậm phím.
///
/// Chặn phím thật ở tầng HID (`.cghidEventTap`) và phát phím tổng hợp xuống tầng phiên
/// (`.cgSessionEventTap`): trong lúc nghỉ nhịp giữa phím xoá và chữ mới, phím tổng hợp đi thẳng
/// tới ứng dụng ngay lập tức, còn các phím thật người dùng gõ nối sau được giữ đúng thứ tự ở tầng HID
/// nên không bao giờ chen lên trước hay dồn cục cùng phím xoá.
///
/// Mọi phím tổng hợp đều phát từ đây (một bộ quyền Trợ năng duy nhất) và mang dấu `marker`
/// để không bị xử lý lần nữa.
final class TapTypist: @unchecked Sendable {
    static let shared = TapTypist()
    static let marker: Int64 = TapMarker.value

    private struct State {
        var path: TypingPath = .composing
        var mode: InputMode = .vietnamese
        /// Nguồn nhập đang chọn là Mr TV. Chọn U.S. hay bộ gõ khác (Telex của Apple, tiếng Nhật) thì tap
        /// để phím đi nguyên, như bộ gõ ở các ứng dụng gõ chuẩn: không gõ hai lần, không ứng dụng nào lệch.
        var sourceSelected = true
        var delay: useconds_t = 0
        var fixAutocomplete = false
        var charByChar = false
        /// Ứng dụng đang nhận phím: do bộ gõ báo, hoặc ứng dụng đứng trước.
        var client: String?
        var version = 0
        var needsReset = true
        var selection = SelectionTrace()
        var quickBarOpen = false
        var quickBarList = false
        var published: Bool?
    }

    /// Phân biệt "chưa hỏi" với "đã hỏi nhưng không đọc được", tránh hỏi Trợ năng lại trên từng phím dấu.
    private enum CachedField {
        case unchecked
        case known(AXContext.Field?)
    }

    private let state = Locked(State())
    private let threadLock = Locked<Thread?>(nil)
    private let runLoopLock = Locked<CFRunLoop?>(nil)
    private let tapLock = Locked<CFMachPort?>(nil)
    // Chỉ dùng trên luồng của tap:
    private var tap: CFMachPort?
    /// true khi chặn ở `.cghidEventTap` (phát phím tổng hợp xuống `.cgSessionEventTap` để chạy ngay trong lúc nghỉ nhịp).
    /// false khi phải lùi về `.cgSessionEventTap` (phát bằng `tapPostEvent(proxy)` để khỏi lặp lại vào chính tap).
    private var isHIDTap = false
    private var engine: TypingEngine?
    private var appliedVersion = -1
    private var appliedSettings: EngineSettings?
    /// Con trỏ có thể đã đổi chỗ (bấm chuột, phím mũi tên, đổi ứng dụng): phím chữ tới sẽ đọc từ
    /// trước con trỏ để sửa hay gõ nối tiếp. Chỉ dùng trên luồng của tap.
    private var needsContext = true
    /// Loại của ô đang gõ; `.unchecked` là chưa hỏi từ lần con trỏ đổi chỗ gần nhất. Chỉ dùng trên luồng của tap.
    private var field: CachedField = .unchecked
    /// Lúc có phím hay cú bấm chuột gần nhất.
    private var lastInput: TimeInterval = 0
    private var source: CGEventSource?
    /// Bộ gõ đang gõ dở một từ mà tap không thấy phím. Chỉ dùng trên luồng của tap.
    private var cover = Cover()
    private var coverFlag: SharedFlag?

    /// Phím 1, 2, 3, esc khi thanh gợi ý đang mở. Trả về true để nuốt phím. Gọi trên luồng của tap.
    /// Đối số thứ hai: đang mở danh sách đầy đủ (⌥⌥), nhận thêm 4–9, mũi tên và ↩.
    var quickBarKeys: (@Sendable (Int64, Bool) -> Bool)?

    private var observing = false

    var isRunning: Bool { threadLock.current != nil }

    /// Ứng dụng có ô đang nhận phím: ứng dụng đứng trước, hoặc ô mà bộ gõ báo (Spotlight và các bảng
    /// nổi nhận phím trong khi ứng dụng khác vẫn đứng trước).
    var client: String? { state.withLock { $0.client } }

    /// Đọc được từ luồng chính.
    var selection: SelectionTrace { state.withLock { $0.selection } }

    @MainActor
    func start() {
        guard threadLock.current == nil else { return }
        guard Permissions.accessibility else {
            publish(active: false)
            return
        }
        if !observing {
            observing = true
            DarwinNotice.settingsChanged.observe {
                TapTypist.shared.state.withLock { $0.version += 1 }
                // Cách gõ của ứng dụng đang dùng có thể vừa đổi (menu, Cài đặt): đọc lại hồ sơ ngay như bộ gõ.
                MainActor.assumeIsolated { TapTypist.shared.profileChanged() }
            }
            DarwinNotice.modeChanged.observe {
                MainActor.assumeIsolated { TapTypist.shared.frontAppChanged(bundleID: TapTypist.shared.state.current.client) }
            }
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { TapTypist.shared.inputSourceChanged() }
            }
        }
        inputSourceChanged()
        let started = threadLock.withLock { cur -> Thread? in
            guard cur == nil else { return nil }
            let t = Thread { [weak self] in self?.runTap() }
            t.name = "dev.mrtung.mrtv.tap"
            t.qualityOfService = .userInteractive
            cur = t
            return t
        }
        started?.start()
    }

    @MainActor
    func stop() {
        if let rl = runLoopLock.current { CFRunLoopStop(rl) }
        threadLock.withLock { $0 = nil }
        publish(active: false)
    }

    /// Phòng trường hợp macOS tắt âm thầm event tap mà không gửi thông báo về callback.
    func ensureEnabled() {
        guard let port = tapLock.current, !CGEvent.tapIsEnabled(tap: port) else { return }
        Log.app.warning("Watchdog phát hiện event tap đường B bị tắt, đang bật lại")
        state.withLock { $0.needsReset = true }
        CGEvent.tapEnable(tap: port, enable: true)
    }

    @MainActor
    func frontAppChanged(bundleID: String?) {
        let profile = SharedStore.profile(for: bundleID)
        let mode = SharedStore.mode(for: bundleID)
        state.withLock {
            // Zalo dựng lại ô nhập sau mỗi tin nên bộ gõ báo lại cùng ứng dụng: giữ nguyên, kẻo phím đầu
            // của tin sau đọc phải chữ của tin vừa gửi.
            if $0.client != bundleID || $0.mode != mode { $0.needsReset = true }
            $0.client = bundleID
            Self.apply(profile, to: &$0)
            $0.mode = mode
        }
    }

    @MainActor
    func inputSourceChanged(selected: Bool? = nil) {
        let isSelected = selected ?? InputSourceInstaller.isSelected
        state.withLock {
            if $0.sourceSelected != isSelected { $0.needsReset = true }
            $0.sourceSelected = isSelected
        }
    }

    /// Hồ sơ của ứng dụng đang dùng vừa đổi. Chỉ bỏ từ đang gõ khi cách gõ đổi.
    @MainActor
    func profileChanged() {
        let client = state.withLock { $0.client }
        let profile = SharedStore.profile(for: client)
        state.withLock { Self.apply(profile, to: &$0) }
    }

    private static func apply(_ profile: AppProfile, to s: inout State) {
        if s.path != profile.path { s.needsReset = true }
        s.path = profile.path
        s.delay = useconds_t((profile.delayMs ?? 0) * 1000)
        s.fixAutocomplete = profile.fixAutocomplete ?? false
        s.charByChar = profile.charByChar ?? false
    }

    func setQuickBarOpen(_ open: Bool, list: Bool = false) {
        state.withLock {
            $0.quickBarOpen = open
            $0.quickBarList = open && list
        }
    }

    /// Báo cho bộ gõ biết đường B có đang chạy không; chỉ báo khi trạng thái đổi.
    private func publish(active: Bool) {
        let changed = state.withLock { s -> Bool in
            guard s.published != active else { return false }
            s.published = active
            return true
        }
        guard changed else { return }
        SharedStore.defaults.set(active, forKey: "tapActive")
        DarwinNotice.settingsChanged.post()
    }

    // MARK: Luồng của tap

    private func runTap() {
        source = CGEventSource(stateID: .privateState)
        source?.userData = Self.marker
        let settings = SharedStore.engine
        let newEngine = TypingEngine(settings)
        newEngine.loadWordLists(macros: SharedStore.loadMacros(), exceptions: SharedStore.exceptions,
                                englishOff: SharedStore.englishOff)
        engine = newEngine
        appliedSettings = settings
        appliedVersion = state.current.version
        cover = Cover()
        coverFlag = SharedFlag(Cover.flagName)
        // Cả lúc thả chuột: kéo bôi đen một lúc rồi gõ ngay thì Chromium vẫn còn báo chỗ con trỏ cũ (xem `idle`).
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { proxy, type, event, ctx in
            let typist = Unmanaged<TapTypist>.fromOpaque(ctx!).takeUnretainedValue()
            return typist.handle(type, event, proxy)
        }
        // Ưu tiên tầng HID (`.cghidEventTap`): phím tổng hợp phát thẳng xuống `.cgSessionEventTap` trong lúc
        // nghỉ nhịp, không bị WindowServer dồn cục chờ callback kết thúc.
        var port = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: CGEventMask(mask), callback: callback, userInfo: me)
        isHIDTap = port != nil
        if port == nil {
            port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                     eventsOfInterest: CGEventMask(mask), callback: callback, userInfo: me)
        }
        guard let port else {
            Log.app.error("Không tạo được event tap cho đường B (thiếu quyền Trợ năng?)")
            publish(active: false)
            let ended = Thread.current
            threadLock.withLock { if $0 === ended { $0 = nil } }
            return
        }
        tap = port
        tapLock.withLock { $0 = port }
        let rl = CFRunLoopGetCurrent()
        runLoopLock.withLock { $0 = rl }
        CFRunLoopAddSource(rl, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        Log.app.info("Đường B đã chạy (tầng \(self.isHIDTap ? "HID" : "Session"))")
        publish(active: true)
        CFRunLoopRun()
        // Gỡ hẳn tap: còn để đó mà không ai trả lời thì mọi phím của máy bị treo.
        CFMachPortInvalidate(port)
        tap = nil
        tapLock.withLock { $0 = nil }
        runLoopLock.withLock { $0 = nil }
        publish(active: false)
        // Tap tự chết (không phải do `stop`): để lần kiểm tra sau bật lại.
        let ended = Thread.current
        threadLock.withLock { if $0 === ended { $0 = nil } }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent, _ proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        guard let engine else { return pass }
        let now = ProcessInfo.processInfo.systemUptime
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Lúc bị tắt có thể đã lỡ vài phím: từ đang nhớ không còn khớp với chữ trên màn hình.
            Log.app.warning("Event tap đường B bị tắt (type=\(type.rawValue)), đang bật lại")
            forget(engine)
            lastInput = now
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.marker { return pass }
        let idle = now - lastInput
        lastInput = now
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let modified = !event.flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        let shift = event.flags.contains(.maskShift)
        let st = state.withLock { s -> State in
            switch type {
            case .keyDown:
                s.selection.key(code: Int(keyCode), command: event.flags.contains(.maskCommand), modified: modified, shift: shift, time: now)
            case .leftMouseDown:
                s.selection.mouseDown(at: event.location, clicks: Int(event.getIntegerValueField(.mouseEventClickState)), shift: shift, time: now)
            case .leftMouseUp:
                s.selection.mouseUp(at: event.location, time: now)
            default: break
            }
            return s
        }
        if type != .keyDown {
            forget(engine)
            return pass
        }
        if let on = coverFlag?.changed() {
            cover.isOn = on
            forget(engine)
        }
        if st.quickBarOpen, let keys = quickBarKeys, keys(keyCode, st.quickBarList) {
            return nil
        }
        guard st.path == .tap, st.mode == .vietnamese, st.sourceSelected else { return pass }
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        if cover.take(InputKey(code: Int(keyCode), modified: modified, typed: String(utf16CodeUnits: chars, count: min(length, 4)))) {
            forget(engine)
            return pass
        }
        if state.withLock({ let reset = $0.needsReset; $0.needsReset = false; return reset }) {
            forget(engine)
        }
        if appliedVersion != st.version {
            // Chỉ nạp lại kiểu gõ khi nó đổi (nạp lại làm lõi bỏ từ đang gõ); rồi đọc lại chữ trước con trỏ.
            let settings = SharedStore.engine
            if settings != appliedSettings {
                engine.apply(settings)
                appliedSettings = settings
                needsContext = true
            }
            engine.loadWordLists(macros: SharedStore.loadMacros(), exceptions: SharedStore.exceptions,
                                 englishOff: SharedStore.englishOff)
            appliedVersion = st.version
        }
        if keyCode == 36 || keyCode == 76 || (keyCode == 48 && !modified) {
            // ↩ / Tab (cả ⌘↩ gửi tin, ⌥↩ xuống dòng) mở dòng hay ô mới, trước con trỏ không có từ nào để sửa tiếp.
            // Đừng đọc lại qua Trợ năng: Zalo (Electron) còn báo chữ của tin vừa gửi một lúc, phím đầu của tin
            // sau sẽ gõ lại chữ đó.
            forget(engine)
            needsContext = false
            return pass
        }
        if modified {
            forget(engine)
            return pass
        }
        switch keyCode {
        case 51:
            // Chỉ kiểm tra bôi đen gợi ý tự điền ở ô thật sự có gợi ý (thanh địa chỉ, ô Excel); trong trang web
            // và các ứng dụng khác thì xoá thẳng trong lõi, không gọi Trợ năng trên từng phím xoá.
            if st.fixAutocomplete && mayCheckSelectionOnBackspace(client: st.client) {
                if (AXContext.selectionLength() ?? 0) > 0 { return pass }
            }
            _ = engine.backspace()
            return pass
        case 53:
            // esc: trả lại phím gốc của từ đang gõ, hoặc lấy lại chữ tắt vừa bung.
            let edit = engine.escape()
            guard edit.consumed else {
                forget(engine)
                return pass
            }
            post(backspaces: edit.deleteKeys, text: edit.text, delay: st.delay,
                 fixAutocomplete: st.fixAutocomplete && mayShowCompletion(client: st.client),
                 charByChar: st.charByChar, idle: idle, proxy)
            lastInput = ProcessInfo.processInfo.systemUptime
            return nil
        case 71, 114, 115, 116, 117, 119, 121, 123, 124, 125, 126:
            forget(engine)
            return pass
        default:
            break
        }
        guard length == 1, let scalar = Unicode.Scalar(chars[0]), !Self.isNonTextScalar(scalar) else {
            forget(engine)
            return pass
        }
        if needsContext {
            needsContext = false
            if CharacterSet.alphanumerics.contains(scalar), let before = AXContext.textBeforeCaret(idle: idle) {
                engine.resume(before)
            }
        }
        let edit = engine.key(scalar)
        if edit.deleteKeys > 0 || !edit.text.isEmpty {
            post(backspaces: edit.deleteKeys, text: edit.text, delay: st.delay,
                 fixAutocomplete: st.fixAutocomplete && mayShowCompletion(client: st.client),
                 charByChar: st.charByChar, idle: idle, proxy)
            lastInput = ProcessInfo.processInfo.systemUptime
        }
        let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - now) * 1000)
        if elapsedMs > 80 {
            Log.app.warning("Đường B xử lý chậm (\(elapsedMs) ms, bs=\(edit.deleteKeys), len=\(edit.text.count), app=\(st.client ?? "nil"))")
        }
        // Phím không bị nuốt (dấu cách, dấu câu) đi tiếp ngay sau phần vừa sửa.
        return edit.consumed ? nil : pass
    }

    /// Phím chức năng (F1–F20) và ký tự điều khiển không phải chữ hay dấu câu: đừng coi là ranh giới từ
    /// (sẽ bung gõ tắt hoặc nhét ký tự rác vào lịch sử).
    private static func isNonTextScalar(_ s: Unicode.Scalar) -> Bool {
        s.value < 0x20 || s.value == 0x7F || (0xF700...0xF8FF).contains(s.value)
    }

    /// Bỏ từ đang gõ; phím chữ tới sẽ đọc lại chữ trước con trỏ.
    private func forget(_ engine: TypingEngine) {
        engine.reset()
        needsContext = true
        field = .unchecked
    }

    /// Chỉ dùng mẹo `U+202F` ở ô thật sự có gợi ý tự điền (thanh địa chỉ của trình duyệt, ô Excel),
    /// tuyệt đối không gửi vào trang web (nơi `U+202F` dễ bị bộ soạn thảo từ chối làm mất chữ hoặc kích hoạt dấu cách).
    private func mayShowCompletion(client: String?) -> Bool {
        switch currentField() {
        case .nativeAutocomplete:
            return true
        case .gecko(isTextField: true):
            return (AXContext.selectionLength() ?? 0) > 0
        case .nativeOther:
            return client == "com.microsoft.Excel"
        case .chromium, .webkit, .gecko(isTextField: false), nil:
            return false
        }
    }

    private func mayCheckSelectionOnBackspace(client: String?) -> Bool {
        switch currentField() {
        case .nativeAutocomplete, .gecko(isTextField: true):
            return true
        case .nativeOther:
            return client == "com.microsoft.Excel"
        case .chromium, .webkit, .gecko(isTextField: false), nil:
            return false
        }
    }

    private func currentField() -> AXContext.Field? {
        switch field {
        case .known(let f):
            return f
        case .unchecked:
            let f = AXContext.focusedField()
            field = .known(f)
            return f
        }
    }

    /// Xoá rồi gõ lại với nhịp nghỉ đã tính sẵn theo ứng dụng và tổng thời gian giới hạn để không bị macOS tắt tap.
    private func post(backspaces: Int, text: String, delay: useconds_t, fixAutocomplete: Bool,
                      charByChar: Bool, idle: TimeInterval, _ proxy: CGEventTapProxy) {
        let chunks = charByChar ? SyntheticText.keys(text) : SyntheticText.chunks(text)
        let prefix = fixAutocomplete && backspaces > 0
        let totalBackspaces = backspaces + (prefix ? 1 : 0)
        let pacing = SyntheticPacing.plan(delay: delay, backspaces: totalBackspaces,
                                          chunkCount: chunks.count, hasPrefix: prefix, idle: idle)

        if pacing.preBackspace > 0 { pause(pacing.preBackspace) }
        if prefix {
            // Thanh địa chỉ đang bôi đen phần gợi ý ("vie|tnamnet.vn"): phím xoá đầu tiên chỉ xoá phần gợi ý.
            // Gõ một ký tự giả để thay phần đó, rồi xoá thêm một lần.
            postKey(0, [0x202F], proxy)
            pause(pacing.backspaceStep)
        }
        for i in 0..<totalBackspaces {
            if i > 0 { pause(pacing.backspaceStep) }
            postKey(51, nil, proxy)
        }
        if totalBackspaces > 0 { pause(pacing.afterBackspaces) }
        for (i, chunk) in chunks.enumerated() {
            if i > 0 { pause(pacing.chunkStep) }
            postKey(0, chunk, proxy)
        }
        pause(pacing.afterText)
    }

    /// Nghỉ đủ `us` micro giây, không bị tín hiệu hệ thống (`EINTR`) cắt sớm như `usleep`.
    private func pause(_ us: useconds_t) {
        guard us > 0 else { return }
        var req = timespec(tv_sec: Int(us) / 1_000_000, tv_nsec: (Int(us) % 1_000_000) * 1_000)
        var rem = timespec()
        while nanosleep(&req, &rem) == -1 && errno == EINTR { req = rem }
    }

    /// Khi chặn ở tầng HID (`.cghidEventTap`), phát thẳng xuống tầng phiên (`.cgSessionEventTap`) để sự kiện
    /// đi tới ứng dụng ngay trong lúc nghỉ nhịp thay vì bị dồn cục chờ callback trả về; chỉ dùng `tapPostEvent`
    /// khi buộc phải chạy ở tầng phiên.
    private func postKey(_ code: CGKeyCode, _ text: [UInt16]?, _ proxy: CGEventTapProxy) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            e.flags = [.maskNonCoalesced]
            if let text { e.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            e.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            if isHIDTap {
                e.post(tap: .cgSessionEventTap)
            } else {
                e.tapPostEvent(proxy)
            }
        }
    }
}
