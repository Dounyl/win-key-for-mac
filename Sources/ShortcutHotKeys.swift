import AppKit
import Carbon

/// System hot keys keep shortcut delivery independent of the keyboard event tap.
/// Secure Event Input can hide keyboard events from that tap even while it is enabled.
final class ShortcutHotKeys {
    private static let signature: OSType = 0x574B464D
    private static let eventTag: Int64 = 0x574B464D484F544B
    private var handler: EventHandlerRef?
    private var registrations: [EventHotKeyRef] = []
    private var rules: [ShortcutEngine.Rule] = []
    private var registrationStatus = noErr
    private(set) var registeredRules: [ShortcutEngine.Rule] = []
    private var capsLockCase = true
    private var source: CGEventSource?
    private struct HeldKey {
        let rule: ShortcutEngine.Rule
        let pid: pid_t
        let flags: CGEventFlags
    }
    private var held: [UInt32: HeldKey] = [:]
    private var repeatTimer: Timer?
    var targetPID: (() -> pid_t?)?

    var failedCount: Int { rules.count - registeredRules.count }
    var failedRules: [ShortcutEngine.Rule] { rules.filter { !registeredRules.contains($0) } }

    var registrationWarning: String? {
        guard registrationStatus != noErr else { return nil }
        let shortcuts = failedRules.map(\.sourceLabel).joined(separator: "、")
        if registrationStatus == OSStatus(eventHotKeyExistsErr) {
            return "\(shortcuts) 已被系统或其他应用占用，在密码框内可能无法转换。其他快捷键保持启用。"
        }
        return "\(shortcuts) 的系统热键注册失败（\(registrationStatus)），在密码框内可能无法转换。"
    }

    @discardableResult
    func update(options: ShortcutOptions, active: Bool) -> OSStatus {
        capsLockCase = options.capsLockCase
        let requested = active ? ShortcutEngine.rules(for: options) : []
        guard requested != rules else { return registrationStatus }
        stop()
        guard !requested.isEmpty else { return noErr }
        rules = requested
        source = CGEventSource(stateID: .privateState)
        guard source != nil else { registrationStatus = OSStatus(eventInternalErr); return registrationStatus }
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let installed = InstallEventHandler(GetEventDispatcherTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            return Unmanaged<ShortcutHotKeys>.fromOpaque(context).takeUnretainedValue().handle(event)
        }, events.count, &events, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { registrationStatus = installed; return installed }
        for (index, rule) in requested.enumerated() {
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(rule.sourceCode), Self.carbonModifiers(rule.sourceModifiers),
                EventHotKeyID(signature: Self.signature, id: UInt32(index + 1)),
                GetEventDispatcherTarget(), OptionBits(kEventHotKeyExclusive), &reference)
            if status == noErr, let reference {
                registrations.append(reference)
                registeredRules.append(rule)
            } else if registrationStatus == noErr {
                registrationStatus = status
            }
        }
        return registrationStatus
    }

    func stop() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        for key in held.values { post(key, down: false) }
        held.removeAll()
        source = nil
        for reference in registrations { UnregisterEventHotKey(reference) }
        registrations.removeAll()
        rules.removeAll()
        registeredRules.removeAll()
        registrationStatus = noErr
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    private func handle(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
        guard status == noErr, id.signature == Self.signature,
              id.id > 0, Int(id.id) <= rules.count else { return OSStatus(eventNotHandledErr) }
        if GetEventKind(event) == UInt32(kEventHotKeyReleased) {
            if let key = held.removeValue(forKey: id.id) { post(key, down: false) }
            if held.isEmpty { repeatTimer?.invalidate(); repeatTimer = nil }
            return noErr
        }
        guard held[id.id] == nil, let pid = targetPID?() else { return noErr }
        let preserved: CGEventFlags = [.maskAlphaShift, .maskNumericPad, .maskSecondaryFn]
        var flags = CGEventSource.flagsState(.combinedSessionState).intersection(preserved)
        if !capsLockCase { flags.remove(.maskAlphaShift) }
        let key = HeldKey(rule: rules[Int(id.id) - 1], pid: pid, flags: flags)
        held[id.id] = key
        post(key, down: true)
        repeatTimer?.invalidate()
        let keyID = id.id
        let timer = Timer(fire: Date(timeIntervalSinceNow: NSEvent.keyRepeatDelay),
                          interval: NSEvent.keyRepeatInterval, repeats: true) { [weak self] timer in
            guard let self, let key = self.held[keyID], self.targetPID?() == key.pid else {
                timer.invalidate()
                return
            }
            self.post(key, down: true, repeatKey: true)
        }
        repeatTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return noErr
    }

    private func post(_ key: HeldKey, down: Bool, repeatKey: Bool = false) {
        Self.keyEvent(rule: key.rule, down: down, repeatKey: repeatKey, preservedFlags: key.flags, source: source)?
            .postToPid(key.pid)
    }

    static func keyEvent(rule: ShortcutEngine.Rule, down: Bool, repeatKey: Bool = false,
                         preservedFlags: CGEventFlags = [], source: CGEventSource? = nil) -> CGEvent? {
        // Private source state prevents a physically held Ctrl from leaking into Command events.
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: rule.targetCode, keyDown: down) else {
            return nil
        }
        event.flags = CGEventFlags(rawValue: rule.targetModifiers.rawValue).union(preservedFlags)
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
        event.setIntegerValueField(.eventSourceUserData, value: eventTag)
        return event
    }

    static func isGenerated(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == eventTag
    }

    private static func carbonModifiers(_ flags: Modifiers) -> UInt32 {
        var value: UInt32 = 0
        if flags.contains(.control) { value |= UInt32(controlKey) }
        if flags.contains(.command) { value |= UInt32(cmdKey) }
        if flags.contains(.shift) { value |= UInt32(shiftKey) }
        if flags.contains(.option) { value |= UInt32(optionKey) }
        return value
    }

    deinit { stop() }
}
