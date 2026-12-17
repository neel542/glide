import Carbon.HIToolbox
import CoreGraphics

public enum Keys {
    // US ANSI key positions: right everywhere for the named keys, and the fallback for letters that `layout` does not have
    static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
        "n": 45, "m": 46, ".": 47, "`": 50,
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    /// Where this Mac's keyboard layout has each letter and digit, as they come out with Command held.
    /// A key code is a position, not a letter: position 0 is A on a US keyboard and Q on a French one, where Cmd+A sent blind would quit the app.
    nonisolated(unsafe) static var layout: [String: CGKeyCode] = [:]

    /// What Option and the 7 key type on this keyboard: "|" on German-style layouts, where the default shortcut would take it away.
    public private(set) static var optionSeven = ""

    /// Call once at launch, on the main thread: the system's keyboard calls refuse any other.
    // shortcut: read once, so a keyboard layout switched while Glide runs is missed until it is reopened; listen for the layout-changed notice if that bites
    public static func readLayout() {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        data.withUnsafeBytes { bytes in
            guard let keyboard = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            var dead7: UInt32 = 0, count7 = 0
            var chars7 = [UniChar](repeating: 0, count: 4)
            if UCKeyTranslate(keyboard, 26, UInt16(kUCKeyActionDown), UInt32(optionKey >> 8) & 0xFF, UInt32(LMGetKbdType()),
                              OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead7, 4, &count7, &chars7) == noErr, count7 == 1 {
                optionSeven = String(utf16CodeUnits: chars7, count: 1)
            }
            for code in CGKeyCode(0)..<50 {
                var dead: UInt32 = 0, count = 0
                var chars = [UniChar](repeating: 0, count: 4)
                guard UCKeyTranslate(keyboard, code, UInt16(kUCKeyActionDown), UInt32(cmdKey >> 8) & 0xFF, UInt32(LMGetKbdType()),
                                     OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &count, &chars) == noErr, count == 1 else { continue }
                let key = String(utf16CodeUnits: chars, count: 1).lowercased()
                if layout[key] == nil { layout[key] = code }
            }
        }
    }

    /// "cmd+shift+t" or "Return" to a key code and modifier flags.
    /// `layout` is a parameter so a test can try another keyboard without changing the one every other caller reads.
    public static func parse(_ chord: String, layout given: [String: CGKeyCode]? = nil) -> (code: CGKeyCode, flags: CGEventFlags)? {
        let layout = given ?? Keys.layout
        var flags: CGEventFlags = []
        var code: CGKeyCode?
        for part in chord.lowercased().split(separator: "+").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch part {
            case "cmd", "command", "meta": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "alt", "option", "opt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default:
                guard code == nil, let c = (part.count == 1 ? layout[part] : nil) ?? codes[part] else { return nil }
                code = c
            }
        }
        return code.map { ($0, flags) }
    }

    /// A shortcut for the system's hot-key service: the key code and Carbon's modifier bits.
    /// nil without Command, Option or Control: a bare key, or Shift and a key, would be taken away from every app's typing.
    public static func hotkey(_ chord: String, layout: [String: CGKeyCode]? = nil) -> (code: UInt32, modifiers: UInt32)? {
        guard let key = parse(chord, layout: layout) else { return nil }
        let bits: [(CGEventFlags, Int)] = [(.maskCommand, cmdKey), (.maskShift, shiftKey), (.maskAlternate, optionKey), (.maskControl, controlKey)]
        let modifiers = bits.reduce(0) { key.flags.contains($1.0) ? $0 | $1.1 : $0 }
        guard modifiers & ~shiftKey != 0 else { return nil }
        return (UInt32(key.code), UInt32(modifiers))
    }
}
