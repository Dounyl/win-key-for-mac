import Foundation
import CoreGraphics
import AppKit

@main
enum ShortcutEngineTests {
    static var count = 0
    static func check(_ condition: @autoclosure () -> Bool, _ name: String) {
        count += 1
        guard condition() else { fatalError("FAILED: \(name)") }
    }

    static func main() {
        if CommandLine.arguments.contains("--system-hotkeys") {
            checkSystemHotKeyRegistration()
            return
        }
        let options = ShortcutOptions()
        func input(_ code: UInt16, _ modifiers: Modifiers, _ phase: KeyPhase = .down,
                   repeatKey: Bool = false, timestamp: UInt64 = 0) -> KeyInput {
            KeyInput(code: code, phase: phase, modifiers: modifiers, repeatKey: repeatKey, timestamp: timestamp)
        }

        // System hot keys and the event tap share one table, across every feature combination.
        for mask in 0..<8 {
            var groups = options
            groups.common = mask & 1 != 0
            groups.browser = mask & 2 != 0
            groups.navigation = mask & 4 != 0
            let rules = ShortcutEngine.rules(for: groups)
            check(rules.count == (groups.common ? 17 : 0) + (groups.browser ? 18 : 0) +
                  (groups.navigation ? 12 : 0), "Hot-key registration follows enabled groups")
            for rule in rules {
                let key = input(rule.sourceCode, rule.sourceModifiers)
                let mapped = ShortcutEngine().process(key, options: groups, active: true)
                check(mapped.code == rule.targetCode && mapped.modifiers == rule.targetModifiers && !mapped.consume,
                      "Hot-key table matches the original event-tap conversion")
                let engine = ShortcutEngine()
                for phase: KeyPhase in [.down, .up] {
                    let forwarded = engine.process(input(rule.sourceCode, rule.sourceModifiers, phase),
                        options: groups, active: true, systemHotKeys: [rule])
                    check(forwarded.code == rule.sourceCode && forwarded.modifiers == rule.sourceModifiers &&
                          !forwarded.consume, "Registered source reaches the system dispatcher without double conversion")
                    let event = ShortcutHotKeys.keyEvent(rule: rule, down: phase == .down)!
                    check(event.type == (phase == .down ? .keyDown : .keyUp) &&
                          event.getIntegerValueField(.keyboardEventKeycode) == Int64(rule.targetCode) &&
                          event.flags.rawValue == rule.targetModifiers.rawValue && ShortcutHotKeys.isGenerated(event),
                          "System hot key produces a tagged target event with matching down/up flags")
                }
                if rule.targetModifiers.contains(.command) {
                    let native = ShortcutEngine().process(input(rule.targetCode, rule.targetModifiers),
                        options: groups, active: true, systemHotKeys: rules)
                    check(native.consume, "System hot keys preserve replacement-mode Command blocking")
                }
                let repeated = ShortcutHotKeys.keyEvent(rule: rule, down: true, repeatKey: true,
                    preservedFlags: [.maskAlphaShift, .maskSecondaryFn])!
                check(repeated.getIntegerValueField(.keyboardEventAutorepeat) == 1 &&
                      repeated.flags == CGEventFlags(rawValue: rule.targetModifiers.rawValue)
                        .union([.maskAlphaShift, .maskSecondaryFn]), "Hot-key repeats preserve Caps Lock and Fn")
            }
        }
        let ordinaryEvent = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true)!
        check(!ShortcutHotKeys.isGenerated(ordinaryEvent), "Physical/native events do not bypass Command blocking")
        let partialRules = ShortcutEngine.rules(for: options).filter { $0.sourceCode == 9 }
        let partial = ShortcutEngine().process(input(8, .control), options: options, active: true,
                                              systemHotKeys: partialRules)
        check(partial.modifiers == .command, "A registration conflict keeps event-tap mapping for that chord")
        var hotKeyInputOptions = options
        hotKeyInputOptions.inputSwitch = true
        check(ShortcutEngine().process(input(49, .control), options: hotKeyInputOptions, active: true,
              systemHotKeys: ShortcutEngine.rules(for: options)).switchInput,
              "System hot-key routing preserves the separate Ctrl+Space feature")

        // Every advertised letter is verified against an explicit expected macOS shortcut.
        for code: UInt16 in [0, 1, 3, 6, 7, 8, 9, 13, 31, 35, 45, 15, 17, 37] {
            let engine = ShortcutEngine()
            let result = engine.process(input(code, .control), options: options, active: true)
            check(result.code == code && result.modifiers == .command && !result.consume,
                  "Ctrl key \(code) maps to Command")
        }

        let redo = ShortcutEngine().process(input(16, .control), options: options, active: true)
        check(redo.code == 6 && redo.modifiers == [.command, .shift], "Ctrl+Y redo")

        for code: UInt16 in [1, 3, 6, 13, 45, 15, 17, 24] {
            let result = ShortcutEngine().process(input(code, [.control, .shift]), options: options, active: true)
            check(result.modifiers == [.command, .shift], "Explicit Ctrl+Shift shortcut \(code)")
        }

        for modifiers: Modifiers in [[.control, .option], [.control, .command], [.command, .option], [.option], []] {
            let result = ShortcutEngine().process(input(8, modifiers), options: options, active: true)
            check(result.modifiers == modifiers && !result.consume, "Extra modifiers pass through")
        }
        for code: UInt16 in [0, 1, 3, 6, 7, 8, 9, 13, 31, 35, 45, 15, 17, 24, 27, 29, 37, 18, 19, 20, 21, 22, 23, 25, 26, 28] {
            let result = ShortcutEngine().process(input(code, .command), options: options, active: true)
            check(result.consume, "Corresponding Command shortcut \(code) disabled")
        }
        for code: UInt16 in [1, 3, 6, 13, 45, 15, 17, 24] {
            let result = ShortcutEngine().process(input(code, [.command, .shift]), options: options, active: true)
            check(result.consume, "Corresponding Command+Shift shortcut \(code) disabled")
        }
        for code: UInt16 in [12, 40] {
            let result = ShortcutEngine().process(input(code, .command), options: options, active: true)
            check(!result.consume && result.modifiers == .command, "Unrelated Command shortcut \(code) untouched")
        }
        let blocked = ShortcutEngine()
        check(blocked.process(input(8, .command), options: options, active: true).consume, "Native copy down blocked")
        check(blocked.process(input(8, [], repeatKey: true), options: options, active: false).consume,
              "Blocked repeat remains swallowed after pause/focus/modifier changes")
        check(blocked.process(input(8, [], .up), options: options, active: false).consume,
              "Blocked key-up remains swallowed after pause/focus/modifier changes")
        check(!blocked.hasHeldMappings, "Blocked key release clears tracking")
        check(!blocked.process(input(8, .command), options: options, active: false).consume,
              "New Command shortcut restored when paused/excluded")
        let unknown = ShortcutEngine().process(input(40, .control), options: options, active: true)
        check(unknown.modifiers == .control, "Ctrl+K left untouched")
        let shiftC = ShortcutEngine().process(input(8, [.control, .shift]), options: options, active: true)
        check(shiftC.modifiers == [.control, .shift], "Unlisted Ctrl+Shift+C untouched")

        let paused = ShortcutEngine().process(input(8, .control), options: options, active: false)
        check(paused.modifiers == .control, "Disabled/excluded app passes Ctrl+C through")
        let caps = Modifiers(rawValue: 1 << 16)
        let capsResult = ShortcutEngine().process(input(8, [.control, caps]), options: options, active: true)
        check(capsResult.modifiers == [.command, caps], "Caps Lock preserved")
        check(ShortcutEngine().process(input(8, [.command, caps]), options: options, active: true).consume,
              "Caps Lock does not bypass Command blocking")

        let pairing = ShortcutEngine()
        _ = pairing.process(input(16, .control), options: options, active: true)
        let repeatResult = pairing.process(input(16, .control, repeatKey: true), options: options, active: false)
        check(repeatResult.code == 6, "Repeat stays paired after focus changes")
        let release = pairing.process(input(16, [], .up), options: options, active: false)
        check(release.code == 6 && release.modifiers == [.command, .shift], "Key-up remains paired after Ctrl release/pause")
        check(!pairing.hasHeldMappings, "Key-up clears mapping")

        for modifier: Modifiers in [.command, .option, .control] {
            for shifted in [false, true] {
                let modifiers: Modifiers = shifted ? modifier.union(.shift) : modifier
                let modifierCode: UInt16 = modifier == .command ? 55 : (modifier == .option ? 58 : 59)
                let tab = ShortcutEngine()
                let events = [input(modifierCode, modifier, .flags),
                              input(48, modifiers), input(48, modifiers, repeatKey: true),
                              input(48, modifiers, .up), input(48, modifiers),
                              input(modifierCode, [], .flags), input(48, [], .up)]
                for (index, event) in events.enumerated() {
                    // A foreground change during switching must preserve native release events.
                    let result = tab.process(event, options: options, active: index < 5)
                    check(result.code == event.code && result.modifiers == event.modifiers &&
                          !result.consume && !result.switchInput,
                          "Tab chord and modifier releases pass through unchanged: \(modifiers), event \(index)")
                }
                check(!tab.hasHeldMappings, "Native Tab chords never create remapped keys")
            }
        }

        let tabDuringMapping = ShortcutEngine()
        _ = tabDuringMapping.process(input(16, .control), options: options, active: true)
        _ = tabDuringMapping.process(input(48, .command), options: options, active: true)
        let afterAppSwitch = tabDuringMapping.process(input(16, [], .up), options: options, active: false)
        check(afterAppSwitch.code == 6 && afterAppSwitch.modifiers == [.command, .shift],
              "Native app switching preserves other held key-up pairs")

        let interrupted = ShortcutEngine()
        _ = interrupted.process(input(8, .control), options: options, active: true)
        interrupted.reset()
        check(!interrupted.hasHeldMappings, "Stopping clears held mappings")

        var inputOptions = options
        inputOptions.inputSwitch = true
        let ime = ShortcutEngine()
        let space = ime.process(input(49, .control), options: inputOptions, active: true)
        check(space.consume && space.switchInput, "Ctrl+Space switches exactly once")
        let repeatedSpace = ime.process(input(49, .control, repeatKey: true), options: inputOptions, active: true)
        check(repeatedSpace.consume && !repeatedSpace.switchInput, "Held Ctrl+Space does not cycle repeatedly")
        let spaceUp = ime.process(input(49, [], .up), options: inputOptions, active: false)
        check(spaceUp.consume && !spaceUp.switchInput, "Consumed Space-up paired across pause")
        let defaultSpace = ShortcutEngine().process(input(49, .control), options: options, active: true)
        check(!defaultSpace.consume, "Input-switch feature off leaves Ctrl+Space untouched")

        for code: UInt16 in [56, 60] {
            let shift = ShortcutEngine()
            let down = shift.process(input(code, .shift, .flags, timestamp: 1_000), options: options, active: true)
            check(!down.switchInput && !down.consume && down.modifiers == .shift, "Shift-down remains native \(code)")
            let up = shift.process(input(code, [], .flags, timestamp: 100_001_000), options: options, active: true)
            check(up.switchInput && !up.consume && up.modifiers.isEmpty, "Single left/right Shift switches once on release \(code)")
            check(!shift.process(input(code, [], .flags), options: options, active: true).switchInput,
                  "Repeated release does not switch again")
        }

        let typing = ShortcutEngine()
        _ = typing.process(input(56, .shift, .flags), options: options, active: true)
        let capital = typing.process(input(0, .shift), options: options, active: true)
        check(!capital.consume && capital.modifiers == .shift, "Shift+A still types a capital letter")
        _ = typing.process(input(0, .shift, .up), options: options, active: true)
        check(!typing.process(input(56, [], .flags), options: options, active: true).switchInput,
              "Typing with Shift never switches input")

        let selecting = ShortcutEngine()
        _ = selecting.process(input(56, .shift, .flags), options: options, active: true)
        let selection = selecting.process(input(123, .shift), options: options, active: true)
        check(selection.code == 123 && selection.modifiers == .shift && !selection.consume, "Shift+arrow selection remains native")
        check(!selecting.process(input(56, [], .flags), options: options, active: true).switchInput,
              "Selection with Shift does not toggle language")

        let shortcutShift = ShortcutEngine()
        _ = shortcutShift.process(input(56, .shift, .flags), options: options, active: true)
        _ = shortcutShift.process(input(59, [.control, .shift], .flags), options: options, active: true)
        let saveAs = shortcutShift.process(input(1, [.control, .shift]), options: options, active: true)
        check(saveAs.modifiers == [.command, .shift] && !saveAs.consume, "Ctrl+Shift shortcuts still map normally")
        check(!shortcutShift.process(input(56, [], .flags), options: options, active: true).switchInput,
              "Modifier combinations cancel a Shift tap")

        let alreadyHeld = ShortcutEngine()
        _ = alreadyHeld.process(input(0, []), options: options, active: true)
        _ = alreadyHeld.process(input(56, .shift, .flags), options: options, active: true)
        check(!alreadyHeld.process(input(56, [], .flags), options: options, active: true).switchInput,
              "A key held before Shift prevents a language toggle")

        for other: Modifiers in [.control, .option, .command, .function] {
            let chord = ShortcutEngine()
            _ = chord.process(input(56, [.shift, other], .flags), options: options, active: true)
            check(!chord.process(input(56, other, .flags), options: options, active: true).switchInput,
                  "Shift pressed with another modifier is not a tap")
        }

        let twoShifts = ShortcutEngine()
        _ = twoShifts.process(input(56, .shift, .flags), options: options, active: true)
        _ = twoShifts.process(input(60, .shift, .flags), options: options, active: true)
        _ = twoShifts.process(input(56, .shift, .flags), options: options, active: true)
        check(!twoShifts.process(input(60, [], .flags), options: options, active: true).switchInput,
              "Both Shift keys together do not switch")

        for reason in ["mouse click/scroll", "foreground app change"] {
            let cancelled = ShortcutEngine()
            _ = cancelled.process(input(56, .shift, .flags), options: options, active: true)
            cancelled.cancelShiftTap()
            check(!cancelled.process(input(56, [], .flags), options: options, active: true).switchInput,
                  "\(reason) cancels the pending Shift tap")
            _ = cancelled.process(input(56, .shift, .flags), options: options, active: true)
            check(cancelled.process(input(56, [], .flags), options: options, active: true).switchInput,
                  "A fresh Shift tap works after cancellation")
        }

        for (start, end, expected) in [(UInt64(10), UInt64(500_000_010), true),
                                      (10, 500_000_011, false), (10, 9, false)] {
            let duration = ShortcutEngine()
            _ = duration.process(input(56, .shift, .flags, timestamp: start), options: options, active: true)
            check(duration.process(input(56, [], .flags, timestamp: end), options: options, active: true).switchInput == expected,
                  "Only a short Shift press with a valid timestamp switches input")
        }

        let pausedShift = ShortcutEngine()
        _ = pausedShift.process(input(56, .shift, .flags), options: options, active: true)
        check(!pausedShift.process(input(56, [], .flags), options: options, active: false).switchInput,
              "Pausing or entering an excluded app cancels Shift")
        let startedPaused = ShortcutEngine()
        _ = startedPaused.process(input(56, .shift, .flags), options: options, active: false)
        check(!startedPaused.process(input(56, [], .flags), options: options, active: true).switchInput,
              "Re-enabling during a held Shift cannot switch input")
        var shiftOff = options
        shiftOff.shiftInputSwitch = false
        let disabledShift = ShortcutEngine()
        _ = disabledShift.process(input(56, .shift, .flags), options: options, active: true)
        check(!disabledShift.process(input(56, [], .flags), options: shiftOff, active: true).switchInput,
              "Disabling the Shift option cancels its pending tap")
        let resetShift = ShortcutEngine()
        _ = resetShift.process(input(56, .shift, .flags), options: options, active: true)
        resetShift.reset()
        check(!resetShift.process(input(56, [], .flags), options: options, active: true).switchInput,
              "Stopping/sleep reset cancels the pending tap")

        for flags: Modifiers in [caps, []] {
            let capsEvent = ShortcutEngine().process(input(57, flags, .flags), options: inputOptions, active: true)
            check(!capsEvent.consume && !capsEvent.switchInput && capsEvent.modifiers == flags,
                  "Caps Lock is forwarded unchanged, without an input-source request")
        }
        // All eight configurations must keep case control separate from both input gestures.
        for caseEnabled in [false, true] {
            for shiftEnabled in [false, true] {
                for spaceEnabled in [false, true] {
                    var independent = options
                    independent.capsLockCase = caseEnabled
                    independent.shiftInputSwitch = shiftEnabled
                    independent.inputSwitch = spaceEnabled
                    let engine = ShortcutEngine()
                    let expectedCaps: Modifiers = caseEnabled ? caps : []
                    let capsOn = engine.process(input(57, caps, .flags), options: independent, active: true)
                    check(capsOn.modifiers == expectedCaps && !capsOn.switchInput && !capsOn.consume,
                          "Caps Lock case follows only its own switch")
                    for phase: KeyPhase in [.down, .up] {
                        let letter = engine.process(input(0, caps, phase), options: independent, active: true)
                        check(letter.modifiers == expectedCaps && !letter.consume && !letter.switchInput,
                              "Case setting applies to letter down and up")
                    }
                    _ = engine.process(input(56, [.shift, caps], .flags), options: independent, active: true)
                    let capital = engine.process(input(0, [.shift, caps]), options: independent, active: true)
                    check(capital.modifiers == expectedCaps.union(.shift) && !capital.switchInput,
                          "Shift can type capitals independently of Caps Lock")
                    _ = engine.process(input(0, [.shift, caps], .up), options: independent, active: true)
                    _ = engine.process(input(56, caps, .flags), options: independent, active: true)
                    _ = engine.process(input(56, [.shift, caps], .flags), options: independent, active: true)
                    let shiftUp = engine.process(input(56, caps, .flags), options: independent, active: true)
                    check(shiftUp.switchInput == shiftEnabled && shiftUp.modifiers == expectedCaps,
                          "Shift language switch is independent of Caps Lock and Ctrl+Space")
                    let spaceDown = engine.process(input(49, [.control, caps]), options: independent, active: true)
                    check(spaceDown.switchInput == spaceEnabled && spaceDown.consume == spaceEnabled,
                          "Ctrl+Space language switch is independent of Caps Lock and Shift")
                    _ = engine.process(input(49, [], .up), options: independent, active: true)
                    for event in [input(57, caps, .flags), input(0, caps), input(0, caps, .up)] {
                        let pausedCaps = engine.process(event, options: independent, active: false)
                        check(pausedCaps.modifiers == caps && !pausedCaps.switchInput && !pausedCaps.consume,
                              "Pause/exclusion restores native Caps Lock")
                    }
                    let copy = engine.process(input(8, [.control, caps]), options: independent, active: true)
                    check(copy.modifiers == expectedCaps.union(.command),
                          "Shortcut remapping respects the independent case switch")
                    _ = engine.process(input(8, [], .up), options: independent, active: true)
                    let capsOff = engine.process(input(57, [], .flags), options: independent, active: true)
                    check(capsOff.modifiers.isEmpty && !capsOff.switchInput,
                          "Caps Lock off never triggers a language switch")
                }
            }
        }
        var caseOff = options
        caseOff.capsLockCase = false
        let caseChangedWhileHeld = ShortcutEngine()
        _ = caseChangedWhileHeld.process(input(8, [.control, caps]), options: options, active: true)
        check(caseChangedWhileHeld.process(input(8, caps, .up), options: caseOff, active: true).modifiers == .command,
              "Disabling case while a mapped key is held suppresses Caps Lock on release")
        check(ShortcutEngine().process(input(8, [.command, caps]), options: caseOff, active: true).consume,
              "Disabling case preserves native Command shortcut blocking")
        // A Caps Lock indicator can be on while the event still carries cached lowercase text.
        // Check the delivered text as well as flags; preserving flags alone misses this failure.
        for (modifiers, active, caseEnabled, originalText, expectedText):
            (Modifiers, Bool, Bool, String, String) in [
                (caps, true, true, "a", "A"),
                (caps, true, true, "A", "A"),
                (caps, true, true, "é", "É"),
                (caps, true, true, "你1!", "你1!"),
                (caps, true, false, "A", "a"),
                (caps, false, true, "a", "a"),
                (caps, false, false, "A", "A"),
                ([], true, true, "a", "a"),
                ([caps, .shift], true, true, "a", "a"),
                ([caps, .shift], true, false, "A", "A"),
                ([caps, .control], true, true, "a", "a"),
                ([caps, .command], true, true, "a", "a"),
                ([caps, .option], true, true, "å", "å")
            ] {
            for phase: KeyPhase in [.down, .up] {
                var caseOptions = options
                caseOptions.capsLockCase = caseEnabled
                let key = input(40, modifiers, phase)
                let decision = ShortcutEngine().process(key, options: caseOptions, active: active)
                let event = CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: phase == .down)!
                event.flags = CGEventFlags(rawValue: modifiers.rawValue)
                let original = Array(originalText.utf16)
                original.withUnsafeBufferPointer {
                    event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
                }
                EventMonitor.apply(decision, to: event, input: key)
                var characters = [UniChar](repeating: 0, count: 16)
                var length = 0
                event.keyboardGetUnicodeString(maxStringLength: characters.count, actualStringLength: &length,
                                               unicodeString: &characters)
                check(String(utf16CodeUnits: characters, count: length) == expectedText,
                      "Caps Lock delivers the selected case despite stale text, respecting pause and chords")
                let expectedFlags = active && !caseEnabled ? modifiers.subtracting(.capsLock) : modifiers
                check(event.flags.rawValue == expectedFlags.rawValue,
                      "Correcting cached case preserves the selected event flags")
            }
        }
        for (modifiers, active, expectedText) in [
            (caps, true, "a"), (caps, false, "A"),
            (caps.union(.shift), true, "A"), (caps.union(.option), true, "A"),
            (caps.union(.command), true, "A")
        ] {
            for phase: KeyPhase in [.down, .up] {
                let key = input(0, modifiers, phase)
                let decision = ShortcutEngine().process(key, options: caseOff, active: active)
                let event = CGEvent(keyboardEventSource: nil, virtualKey: key.code, keyDown: phase == .down)!
                event.flags = CGEventFlags(rawValue: modifiers.rawValue)
                let originalText = Array("A".utf16)
                originalText.withUnsafeBufferPointer {
                    event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
                }
                EventMonitor.apply(decision, to: event, input: key)
                var characters = [UniChar](repeating: 0, count: 8)
                var length = 0
                event.keyboardGetUnicodeString(maxStringLength: characters.count, actualStringLength: &length,
                                               unicodeString: &characters)
                check(String(utf16CodeUnits: characters, count: length) == expectedText,
                      "Cached event text respects case suppression, Shift, shortcuts and pause")
                check(event.flags.contains(.maskAlphaShift) == !active,
                      "Event Caps Lock flag matches the case decision")
            }
        }
        let capsShift = ShortcutEngine()
        _ = capsShift.process(input(56, [.shift, caps], .flags), options: options, active: true)
        check(capsShift.process(input(56, caps, .flags), options: options, active: true).switchInput,
              "Shift language toggle also works with Caps Lock on")
        let bothInputGestures = ShortcutEngine()
        _ = bothInputGestures.process(input(56, .shift, .flags), options: inputOptions, active: true)
        check(bothInputGestures.process(input(56, [], .flags), options: inputOptions, active: true).switchInput,
              "Shift works with Ctrl+Space enabled")
        check(bothInputGestures.process(input(49, .control), options: inputOptions, active: true).switchInput,
              "Ctrl+Space still switches after a Shift tap")

        let abc = InputSourceDescriptor(id: "ABC", languages: ["en"], isKeyboardLayout: true, isASCIICapable: true)
        let us = InputSourceDescriptor(id: "US", languages: ["en-US"], isKeyboardLayout: true, isASCIICapable: true)
        let pinyin = InputSourceDescriptor(id: "Pinyin", languages: ["zh-Hans"], isASCIICapable: true)
        let zhuyin = InputSourceDescriptor(id: "Zhuyin", languages: ["zh-Hant"])
        let japanese = InputSourceDescriptor(id: "Japanese", languages: ["ja", "en"], isASCIICapable: true)
        let sources = [abc, us, pinyin, zhuyin, japanese]
        check(pinyin.isChinese && !pinyin.isEnglish, "A Chinese IME with ASCII mode is still Chinese")
        check(!japanese.isEnglish, "An unrelated IME with secondary English support is not an English target")
        check(InputSourceSelection.targetID(currentID: "Pinyin", available: sources, lastChineseID: nil, lastEnglishID: nil) == "ABC",
              "Chinese toggles directly to English/ABC")
        check(InputSourceSelection.targetID(currentID: "ABC", available: sources, lastChineseID: nil, lastEnglishID: nil) == "Pinyin",
              "English toggles directly to Chinese")
        check(InputSourceSelection.targetID(currentID: "Pinyin", available: sources, lastChineseID: nil, lastEnglishID: "US") == "US",
              "Remember the preferred English layout")
        check(InputSourceSelection.targetID(currentID: "ABC", available: sources, lastChineseID: "Zhuyin", lastEnglishID: nil) == "Zhuyin",
              "Remember the preferred Chinese IME")
        check(InputSourceSelection.targetID(currentID: "Japanese", available: sources, lastChineseID: "Zhuyin", lastEnglishID: nil) == "Zhuyin",
              "Another language returns to the preferred Chinese IME")
        check(InputSourceSelection.targetID(currentID: "ABC", available: sources, lastChineseID: "Removed", lastEnglishID: nil) == "Pinyin",
              "A removed remembered source falls back to an available source")
        check(InputSourceSelection.targetID(currentID: "Pinyin", available: [pinyin, japanese], lastChineseID: nil, lastEnglishID: nil) == nil,
              "Missing English reports unavailable instead of cycling to another language")
        check(InputSourceSelection.targetID(currentID: "ABC", available: [abc, japanese], lastChineseID: nil, lastEnglishID: nil) == nil,
              "Missing Chinese reports unavailable")

        var navigation = options
        navigation.navigation = true
        let arrow = ShortcutEngine().process(input(123, [.control, .shift]), options: navigation, active: true)
        check(arrow.modifiers == [.option, .shift], "Ctrl+Shift+Left word selection")
        let home = ShortcutEngine().process(input(115, .control), options: navigation, active: true)
        check(home.code == 126 && home.modifiers == .command, "Ctrl+Home document start")
        let plainHome = ShortcutEngine().process(input(115, []), options: navigation, active: true)
        check(plainHome.code == 115 && plainHome.modifiers.isEmpty, "Plain Home unchanged")
        for code: UInt16 in [125, 126] {
            for modifiers: Modifiers in [.command, [.command, .shift]] {
                check(ShortcutEngine().process(input(code, modifiers), options: navigation, active: true).consume,
                      "Native document navigation disabled with navigation on")
                check(!ShortcutEngine().process(input(code, modifiers), options: options, active: true).consume,
                      "Native document navigation restored with navigation off")
            }
        }
        check(!ShortcutEngine().process(input(123, .option), options: navigation, active: true).consume,
              "Option word navigation remains available")

        var off = options
        off.common = false; off.browser = false
        for code: UInt16 in [8, 13, 3, 16, 17, 37] {
            let result = ShortcutEngine().process(input(code, .control), options: off, active: true)
            check(result.modifiers == .control && result.code == code, "Feature switch disables mapping \(code)")
        }
        for code: UInt16 in [8, 13, 3, 6, 17, 37, 48] {
            check(!ShortcutEngine().process(input(code, .command), options: off, active: true).consume,
                  "Disabled group restores native Command shortcut \(code)")
        }
        var commonOff = options
        commonOff.common = false
        check(!ShortcutEngine().process(input(8, .command), options: commonOff, active: true).consume,
              "Common toggle restores Command+C independently")
        check(ShortcutEngine().process(input(17, .command), options: commonOff, active: true).consume,
              "Browser replacement stays enabled independently")
        var browserOff = options
        browserOff.browser = false
        check(!ShortcutEngine().process(input(17, .command), options: browserOff, active: true).consume,
              "Browser toggle restores Command+T independently")
        check(ShortcutEngine().process(input(8, .command), options: browserOff, active: true).consume,
              "Common replacement stays enabled independently")
        // Exercise real CGEvents without posting them to the user's session.
        func scrollEvent(continuous: Int64 = 0) -> CGEvent {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 3,
                                wheel1: 3, wheel2: -2, wheel3: 1)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: continuous)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 21)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 3.25)
            event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -14)
            event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -2.5)
            event.flags = [.maskShift, .maskControl]
            event.timestamp = 123_456_789
            event.location = CGPoint(x: 120, y: 240)
            return event
        }
        for (state, name) in [
            (MonitorSnapshot(), "default settings"),
            (MonitorSnapshot(enabled: true), "keyboard enabled, wheel disabled"),
            (MonitorSnapshot(reverseMouseWheel: true, suspended: true), "permission suspended")
        ] {
            let event = scrollEvent()
            let before = event.data! as Data
            EventMonitor.applyScroll(to: event, snapshot: state)
            check(event.data! as Data == before, "Wheel event unchanged with \(name)")
        }
        for state in [MonitorSnapshot(reverseMouseWheel: true),
                      MonitorSnapshot(enabled: true, reverseMouseWheel: true),
                      MonitorSnapshot(reverseMouseWheel: true, excluded: true),
                      MonitorSnapshot(enabled: true, reverseMouseWheel: true, excluded: true)] {
            let event = scrollEvent()
            EventMonitor.applyScroll(to: event, snapshot: state)
            check(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3 &&
                  event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -21 &&
                  event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == -3.25,
                  "Wheel reverses every vertical representation independently of keyboard state and exclusions")
            check(event.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -2 &&
                  event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == -14 &&
                  event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2) == -2.5 &&
                  event.getIntegerValueField(.scrollWheelEventDeltaAxis3) == 1,
                  "Wheel reversal preserves horizontal and third-axis scrolling")
            check(event.flags == [.maskShift, .maskControl] && event.timestamp == 123_456_789 &&
                  event.location == CGPoint(x: 120, y: 240),
                  "Wheel reversal preserves modifier chords, timestamp and pointer location")
            EventMonitor.applyScroll(to: event, snapshot: state)
            check(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 3 &&
                  event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == 21 &&
                  event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1) == 3.25,
                  "Negative wheel deltas reverse without changing magnitude or precision")
        }
        for phase: Int64 in [0, 1, 2, 4, 8, 16] {
            let event = scrollEvent(continuous: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: phase)
            let before = event.data! as Data
            EventMonitor.applyScroll(to: event, snapshot: MonitorSnapshot(reverseMouseWheel: true))
            check(event.data! as Data == before, "Continuous scrolling and momentum phase \(phase) pass through byte-for-byte")
        }
        let horizontalOnly = scrollEvent()
        horizontalOnly.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
        horizontalOnly.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
        horizontalOnly.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        let horizontalBefore = horizontalOnly.data! as Data
        EventMonitor.applyScroll(to: horizontalOnly, snapshot: MonitorSnapshot(reverseMouseWheel: true))
        check(horizontalOnly.data! as Data == horizontalBefore, "Pure horizontal wheel scrolling is unchanged")
        let keyEvent = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: true)!
        let keyBefore = keyEvent.data! as Data
        EventMonitor.applyScroll(to: keyEvent, snapshot: MonitorSnapshot(reverseMouseWheel: true))
        check(keyEvent.data! as Data == keyBefore, "Wheel rule leaves keyboard events untouched")

        print("PASS: \(count) shortcut/state/scroll checks")
    }

    // Optional desktop-session smoke check. It registers keys briefly without posting any input.
    static func checkSystemHotKeyRegistration() {
        _ = NSApplication.shared
        let hotKeys = ShortcutHotKeys()
        var options = ShortcutOptions()
        options.navigation = true
        let requested = ShortcutEngine.rules(for: options)
        let status = hotKeys.update(options: options, active: true)
        let registered = hotKeys.registeredRules
        check(!registered.isEmpty, "Desktop session registers available system hot keys")
        check(registered.allSatisfy { requested.contains($0) }, "Only enabled rules are registered")
        check(registered.count + hotKeys.failedCount == requested.count, "Every requested rule is accounted for")
        check((status == 0) == (hotKeys.failedCount == 0), "Registration conflicts are reported without removing successful rules")
        check(hotKeys.update(options: options, active: true) == status && hotKeys.registeredRules == registered,
              "Unchanged settings preserve registrations and conflict status")
        print("System hot keys: \(registered.count)/\(requested.count) registered, status=\(status)")
        if let warning = hotKeys.registrationWarning { print(warning) }

        let contender = ShortcutHotKeys()
        check(contender.update(options: options, active: true) != 0 && contender.registeredRules.isEmpty,
              "Exclusive registration prevents duplicate shortcut delivery")
        hotKeys.stop()
        check(hotKeys.registeredRules.isEmpty && hotKeys.failedCount == 0, "Stop releases all hot keys")
        contender.stop()
        _ = contender.update(options: options, active: true)
        check(contender.registeredRules == registered, "Released hot keys can be registered again")
        contender.stop()

        options.common = false
        _ = hotKeys.update(options: options, active: true)
        check(hotKeys.registeredRules.allSatisfy { ShortcutEngine.rules(for: options).contains($0) },
              "Disabling a group unregisters its chords")
        check(hotKeys.update(options: options, active: false) == 0 && hotKeys.registeredRules.isEmpty,
              "Pause, exclusion or permission loss releases global shortcuts")
        print("PASS: \(count) system hot-key registration/lifecycle checks")
    }
}
