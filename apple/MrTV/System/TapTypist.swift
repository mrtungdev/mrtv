import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Đường B: gõ bằng event tap cho các ứng dụng mà bộ gõ chuẩn hay bị gạch chân hoặc lệch chữ
/// (Chromium, Electron, JetBrains, Terminal). Chạy trên một luồng riêng có run loop riêng,
/// để việc giao diện trên luồng chính không làm chậm phím.
///
/// Mọi phím tổng hợp đều phát từ đây (một bộ quyền Trợ năng duy nhất) và mang dấu `marker`
/// để không bị xử lý lần nữa.
final class TapTypist: @unchecked Sendable {
    static let shared = TapTypist()
    static let marker: Int64 = 0x4D52_5456 // "MRTV"

    private struct State {
        var path: TypingPath = .composing
        var mode: InputMode = .vietnamese
        /// Nguồn nhập đang chọn là Mr TV. Chọn U.S. hay bộ gõ khác (Telex của Apple, tiếng Nhật) thì tap
        /// để phím đi nguyên, như bộ gõ ở các ứng dụng gõ chuẩn: không gõ hai lần, không ứng dụng nào lệch.
        var sourceSelected = true
        var delay: useconds_t = 0
        var fixAutocomplete = false
        /// Ứng dụng đang nhận phím: do bộ gõ báo, hoặc ứng dụng đứng trước.
        var client: String?
        var version = 0
        var needsReset = true
        var selection = SelectionTrace()
        var quickBarOpen = false
        var quickBarList = false
        var published: Bool?
    }

    private let state = Locked(State())
    private var thread: Thread?
    // Chỉ dùng trên luồng của tap:
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?
    private var engine: TypingEngine?
    private var appliedVersion = -1
    private var appliedSettings: EngineSettings?
    /// Con trỏ có thể đã đổi chỗ (bấm chuột, phím mũi tên, đổi ứng dụng): phím chữ tới sẽ đọc từ
    /// trước con trỏ để sửa hay gõ nối tiếp. Chỉ dùng trên luồng của tap.
    private var needsContext = true
    /// Loại của ô đang gõ; nil là chưa hỏi từ lần con trỏ đổi chỗ gần nhất. Chỉ dùng trên luồng của tap.
    private var field: AXContext.Field?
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

    var isRunning: Bool { thread != nil }

    /// Ứng dụng có ô đang nhận phím: ứng dụng đứng trước, hoặc ô mà bộ gõ báo (Spotlight và các bảng
    /// nổi nhận phím trong khi ứng dụng khác vẫn đứng trước).
    var client: String? { state.withLock { $0.client } }

    /// Đọc được từ luồng chính.
    var selection: SelectionTrace { state.withLock { $0.selection } }

    @MainActor
    func start() {
        guard thread == nil else { return }
        guard Permissions.accessibility else {
            publish(active: false)
            return
        }
        if !observing {
            observing = true
            DarwinNotice.settingsChanged.observe {
                TapTypist.shared.state.withLock { $0.version += 1 }
                // Cách gõ của ứng dụng đang dùng có thể vừa đổi (menu, Cài đặt): đọc lại hồ sơ ngay như bộ gõ.
                Task { @MainActor in TapTypist.shared.profileChanged() }
            }
            DarwinNotice.modeChanged.observe {
                Task { @MainActor in TapTypist.shared.frontAppChanged(bundleID: TapTypist.shared.state.current.client) }
            }
            DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
            ) { _ in
                MainActor.assumeIsolated { TapTypist.shared.inputSourceChanged() }
            }
        }
        inputSourceChanged()
        let t = Thread { [weak self] in self?.runTap() }
        t.name = "dev.mrtung.mrtv.tap"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    @MainActor
    func stop() {
        if let rl = runLoop { CFRunLoopStop(rl) }
        thread = nil
        publish(active: false)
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
    func inputSourceChanged() {
        let selected = InputSourceInstaller.isSelected
        state.withLock {
            if $0.sourceSelected != selected { $0.needsReset = true }
            $0.sourceSelected = selected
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
        engine = TypingEngine(SharedStore.engine)
        cover = Cover()
        coverFlag = SharedFlag(Cover.flagName)
        // Cả lúc thả chuột: kéo bôi đen một lúc rồi gõ ngay thì Chromium vẫn còn báo chỗ con trỏ cũ (xem `idle`).
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: CGEventMask(mask), callback: { proxy, type, event, ctx in
            let typist = Unmanaged<TapTypist>.fromOpaque(ctx!).takeUnretainedValue()
            return typist.handle(type, event, proxy)
        }, userInfo: me) else {
            Log.app.error("Không tạo được event tap cho đường B (thiếu quyền Trợ năng?)")
            publish(active: false)
            DispatchQueue.main.async { TapTypist.shared.thread = nil }
            return
        }
        tap = port
        runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        publish(active: true)
        CFRunLoopRun()
        // Gỡ hẳn tap: còn để đó mà không ai trả lời thì mọi phím của máy bị treo.
        CFMachPortInvalidate(port)
        publish(active: false)
        // Tap tự chết (không phải do `stop`): để lần kiểm tra sau bật lại.
        let ended = Thread.current
        DispatchQueue.main.async {
            if TapTypist.shared.thread === ended { TapTypist.shared.thread = nil }
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent, _ proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        guard let engine else { return pass }
        let now = ProcessInfo.processInfo.systemUptime
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // Lúc bị tắt có thể đã lỡ vài phím: từ đang nhớ không còn khớp với chữ trên màn hình.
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
        if st.needsReset {
            forget(engine)
            state.withLock { $0.needsReset = false }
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
            // Ô có gợi ý tự điền (thanh địa chỉ, Excel): đang bôi đen phần gợi ý thì phím xoá chỉ xoá phần đó,
            // chữ đã gõ vẫn nguyên ("hoa|ngdan" ⌫ còn "hoa"), lõi giữ nguyên từ.
            switch st.fixAutocomplete ? AXContext.selectionLength() : 0 {
            case 0?: _ = engine.backspace()
            case .some: break
            case nil: forget(engine)
            }
            return pass
        case 53:
            // esc: trả lại phím gốc của từ đang gõ, hoặc lấy lại chữ tắt vừa bung.
            let edit = engine.escape()
            guard edit.consumed else {
                forget(engine)
                return pass
            }
            // Trang web của Chromium không biết được là có gợi ý hay không (xem `mayShowCompletion`): esc xoá cả câu gõ tắt,
            // xoá dư một chữ ở ô đã đầy là mất chữ người dùng.
            post(backspaces: edit.deleteKeys, text: edit.text, delay: st.delay,
                 fixAutocomplete: st.fixAutocomplete && currentField() != .chromium, proxy)
            return nil
        case 115, 116, 117, 119, 121, 123, 124, 125, 126:
            forget(engine)
            return pass
        default:
            break
        }
        guard length == 1, let scalar = Unicode.Scalar(chars[0]) else {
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
        post(backspaces: edit.deleteKeys, text: edit.text, delay: st.delay, fixAutocomplete: st.fixAutocomplete, proxy)
        // Phím không bị nuốt (dấu cách, dấu câu) đi tiếp ngay sau phần vừa sửa.
        return edit.consumed ? nil : pass
    }

    /// Bỏ từ đang gõ; phím chữ tới sẽ đọc lại chữ trước con trỏ.
    private func forget(_ engine: TypingEngine) {
        engine.reset()
        needsContext = true
        field = nil
    }

    /// Ô đang gõ có thể đang bôi đen phần gợi ý tự điền. Trang web trong Safari đọc được chắc chắn nên không có là không:
    /// ký tự giả làm mất chữ ở ô đã đầy (`maxlength`). Ở nơi khác gợi ý có thể vừa hiện ra, cứ coi là có.
    private func mayShowCompletion() -> Bool {
        currentField() != .webkit || (AXContext.selectionLength() ?? 0) > 0
    }

    private func currentField() -> AXContext.Field? {
        if field == nil { field = AXContext.focusedField() }
        return field
    }

    /// Xoá rồi gõ lại. Chỉ chờ một lần giữa loạt phím xoá và chữ mới (ứng dụng nào cần), không chờ
    /// sau từng phím xoá: chờ từng phím làm chữ hiện chậm thấy rõ khi sửa dấu ở từ dài.
    private func post(backspaces: Int, text: String, delay: useconds_t, fixAutocomplete: Bool, _ proxy: CGEventTapProxy) {
        var backspaces = backspaces
        if fixAutocomplete && backspaces > 0 && mayShowCompletion() {
            // Thanh địa chỉ đang bôi đen phần gợi ý ("vie|tnamnet.vn"): phím xoá đầu tiên chỉ xoá phần gợi ý.
            // Gõ một ký tự giả để thay phần đó, rồi xoá thêm một lần.
            postText("\u{202F}", delay: 0, proxy)
            backspaces += 1
        }
        for _ in 0..<backspaces { postKey(51, nil, proxy) }
        if backspaces > 0 && delay > 0 { usleep(delay) }
        postText(text, delay: delay, proxy)
    }

    private func postText(_ text: String, delay: useconds_t, _ proxy: CGEventTapProxy) {
        // Câu gõ tắt dài: cứ 20 ký tự nghỉ một nhịp cho ứng dụng kịp nhận, cả câu nghỉ tối đa 100 ms: giữ phím lâu quá
        // một giây là macOS tắt tap.
        let pause = min(max(delay, 1000), 100_000 / useconds_t(text.count / 20 + 1))
        for (i, key) in SyntheticText.keys(text).enumerated() {
            if i > 0 && i % 20 == 0 { usleep(pause) }
            postKey(0, key, proxy)
        }
    }

    /// Phát ngay tại chỗ của tap, trước mọi phím người dùng đang chờ sau nó. `CGEventPost` thì bắt phím tổng hợp
    /// quay lại xếp hàng ở chính tap này: gõ nhanh là dấu cách chen vào trước ("tiê ếng") và `delay` không có tác dụng.
    private func postKey(_ code: CGKeyCode, _ text: [UInt16]?, _ proxy: CGEventTapProxy) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            e.flags = []
            if let text { e.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
            e.setIntegerValueField(.eventSourceUserData, value: Self.marker)
            e.tapPostEvent(proxy)
        }
    }
}
