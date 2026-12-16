import CoreAudio
import Foundation

/// What else is on this Mac's sound right now. It only asks the system: no microphone is opened and nothing is kept.
enum Others {
    /// Words the microphone picks up may not be the person talking to Glide: another app is recording too (a call, a dictation tool),
    /// or sound is playing through something the microphone can hear (speakers, not a headset). When neither is so, what is heard in a
    /// session the person opened is taken as said to Glide, with no model asked whether it was.
    static func mayBeHeard() -> Bool {
        guard #available(macOS 14.2, *) else { return true }  // cannot tell here: the planner decides, as before
        let me = ProcessInfo.processInfo.processIdentifier
        var recording = false, playing = false
        for p in list(kAudioHardwarePropertyProcessObjectList) where get(p, kAudioProcessPropertyPID, pid_t(0)) != me {
            if get(p, kAudioProcessPropertyIsRunningInput, UInt32(0)) ?? 0 != 0 { recording = true }
            if get(p, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0 != 0 { playing = true }
        }
        return recording || (playing && !headset)
    }

    /// The microphone and the sound are both on Bluetooth: a headset, whose microphone does not hear what it plays.
    private static var headset: Bool {
        [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice].allSatisfy {
            let device = get(AudioObjectID(kAudioObjectSystemObject), $0, AudioObjectID(0)) ?? 0
            let kind = get(device, kAudioDevicePropertyTransportType, UInt32(0))
            return kind == kAudioDeviceTransportTypeBluetooth || kind == kAudioDeviceTransportTypeBluetoothLE
        }
    }

    private static func get<T>(_ id: AudioObjectID, _ what: AudioObjectPropertySelector, _ zero: T) -> T? {
        var a = AudioObjectPropertyAddress(mSelector: what, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var v = zero, n = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(id, &a, 0, nil, &n, $0) } == noErr ? v : nil
    }

    private static func list(_ what: AudioObjectPropertySelector) -> [AudioObjectID] {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var a = AudioObjectPropertyAddress(mSelector: what, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var n: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &n) == noErr else { return [] }
        var out = [AudioObjectID](repeating: 0, count: Int(n) / MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(sys, &a, 0, nil, &n, &out) == noErr ? out : []
    }
}
