import CoreAudio
import Foundation

/// Mutes the speakers while the talk key is held, so a video playing on the
/// Mac never gets into the request; the sound comes back when it is let go.
enum SystemSound {
    static let onKey = "hushWhileTalking", markKey = "hushedByDive"
    static var on: Bool { UserDefaults.standard.object(forKey: onKey) as? Bool ?? true }

    private static func output() -> AudioDeviceID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var d = AudioDeviceID(0), n = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &n, &d) == noErr && d != 0 ? d : nil
    }
    static func outputName() -> String { output().map { "\($0)" } ?? "none" }
    private static var address: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    }
    private static func muted(_ d: AudioDeviceID) -> Bool? {
        var a = address, v = UInt32(0), n = UInt32(4)
        return AudioObjectGetPropertyData(d, &a, 0, nil, &n, &v) == noErr ? v != 0 : nil
    }
    private static func set(_ d: AudioDeviceID, _ on: Bool) {
        var a = address, v = UInt32(on ? 1 : 0)
        AudioObjectSetPropertyData(d, &a, 0, nil, 4, &v)
    }

    private static var device: AudioDeviceID?

    static func hush(_ quiet: Bool) {
        if quiet {
            guard on, device == nil, let d = output(), muted(d) == false else { return }
            device = d
            UserDefaults.standard.set(true, forKey: markKey)
            set(d, true)
        } else if let d = device {
            set(d, false)
            device = nil
            UserDefaults.standard.set(false, forKey: markKey)
        }
    }

    /// Dive was quit while holding the sound: give it back at launch.
    static func restoreAfterCrash() {
        guard UserDefaults.standard.bool(forKey: markKey) else { return }
        if let d = output() { set(d, false) }
        UserDefaults.standard.set(false, forKey: markKey)
    }
}
