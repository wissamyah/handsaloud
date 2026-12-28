import AVFoundation
import CoreAudio

/// Chooses which microphone to use while waiting for the name.
enum Microphone {
    /// Keeping a Bluetooth microphone open makes headphones sound like a phone call, so the built-in one is used instead.
    static func avoidBluetooth(on engine: AVAudioEngine) {
        guard isBluetooth,
              var builtIn = devices().first(where: { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasInput($0) }),
              let unit = engine.inputNode.audioUnit else { return }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &builtIn, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    /// Whether the chosen microphone is in Bluetooth headphones.
    static var isBluetooth: Bool {
        guard let current: AudioDeviceID = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice) else { return false }
        return [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport(current))
    }

    /// Whether the microphone can hear the speakers, so that echo has to be removed.
    static var hearsSpeakers: Bool {
        guard let output: AudioDeviceID = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) else { return false }
        switch transport(output) {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return false
        case kAudioDeviceTransportTypeBuiltIn:
            // The headphone socket is part of the built-in output. 'hdpn' says something is plugged in.
            return read(output, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) != 0x6864_706E
        default: return true
        }
    }

    private static func transport(_ device: AudioDeviceID) -> UInt32 { read(device, kAudioDevicePropertyTransportType) ?? 0 }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    private static func devices() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var found = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        return AudioObjectGetPropertyData(system, &address, 0, nil, &size, &found) == noErr ? found : []
    }

    private static func read(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}
