import AppKit
import Carbon
import CoreGraphics
import SawtKit

/// Puts text into the focused app through the clipboard, then restores whatever
/// was on the clipboard before.
@MainActor
enum Paster {
    /// Long enough for the target app to read the clipboard after ⌘V.
    private static let restoreDelay: TimeInterval = 0.6
    private static let clipboard = ClipboardSwap(pasteboard: .general)

    static func paste(_ text: String, pid: pid_t) -> Bool {
        let ticket = clipboard.put(text)
        guard NSPasteboard.general.changeCount == ticket, NSPasteboard.general.string(forType: .string) == text,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              pressCommandV()
        else {
            clipboard.restore(ticket)
            return false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
            MainActor.assumeIsolated {
                clipboard.restore(ticket)
            }
        }
        return true
    }

    /// Posts ⌘V using whichever key types "v" in the current layout.
    private static func pressCommandV() -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        // Keep keys the user is still holding from leaking into the synthetic chord.
        source?.setLocalEventsFilterDuringSuppressionState(
            [.permitLocalMouseEvents, .permitSystemDefinedEvents],
            state: .eventSuppressionStateSuppressionInterval
        )
        let key = KeyboardLayout.keyCode(for: "v") ?? CGKeyCode(kVK_ANSI_V)
        // 0x08 marks the left ⌘ key; some apps only accept device-dependent flags.
        let flags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x08)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        else { return false }
        for event in [down, up] {
            event.flags = flags
            event.post(tap: .cgAnnotatedSessionEventTap)
        }
        return true
    }
}

@MainActor
enum KeyboardLayout {
    /// Virtual key that produces `character` with ⌘ held, or nil if no key does.
    static func keyCode(for character: Character) -> CGKeyCode? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        let target = Array(String(character).utf16)
        let commandState = UInt32((cmdKey >> 8) & 0xFF)

        return layoutData.withUnsafeBytes { raw -> CGKeyCode? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var chars = [UniChar](repeating: 0, count: 4)
            for code in 0..<128 {
                var deadKeys: UInt32 = 0
                var length = 0
                let status = UCKeyTranslate(
                    layout,
                    UInt16(code),
                    UInt16(kUCKeyActionDown),
                    commandState,
                    UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysBit),
                    &deadKeys,
                    chars.count,
                    &length,
                    &chars
                )
                if status == noErr, length == target.count, Array(chars.prefix(length)) == target {
                    return CGKeyCode(code)
                }
            }
            return nil
        }
    }
}
