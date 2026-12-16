import Carbon.HIToolbox
import GlideCore

/// The shortcut that calls Glide, held by the system's hot-key service: either Alt key works, no permission is needed,
/// and the two keys never reach the app in front.
final class Hotkey {
    /// The shortcuts offered in Settings, as Keys.parse reads them.
    static let choices = ["option+7", "option+space", "ctrl+space"]

    /// As keyboards print it: a Windows-style keyboard says Alt where a Mac one says Option.
    static func label(_ chord: String) -> String {
        ["option+7": "Alt+7 (Option+7)", "option+space": "Alt+Space (Option+Space)", "ctrl+space": "Control+Space"][chord] ?? chord
    }

    /// Short enough for the pill: "Alt+7".
    static func short(_ chord: String) -> String { String(label(chord).split(separator: " (").first ?? "") }

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let onPress: () -> Void

    /// nil when the keys cannot be read, have no modifier, or the system refuses them.
    init?(_ chord: String, onPress: @escaping () -> Void) {
        self.onPress = onPress
        guard let key = Keys.hotkey(chord) else { return nil }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
            Unmanaged<Hotkey>.fromOpaque(me!).takeUnretainedValue().onPress()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let id = EventHotKeyID(signature: 0x474C_4944, id: 1)  // "GLID"
        guard RegisterEventHotKey(key.code, key.modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr else { return nil }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
