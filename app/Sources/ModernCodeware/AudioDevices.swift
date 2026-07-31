import AVFoundation
import CoreAudio

/// Choosing which microphone to capture from, so that dictating does not wreck playback.
///
/// THE PROBLEM, measured: with Bluetooth headphones as both output and input, opening the mic forces
/// macOS to switch the headset from A2DP to the hands-free profile — bidirectional, 16 kHz. Verified
/// on a Px7 S3: the default output device sat at 16000 Hz instead of 48000, everything sounded like a
/// phone call, and it STAYED there after the engine stopped. Dictating once degraded system audio
/// until the device was re-selected by hand.
///
/// The rule is narrow on purpose: only override when the default input is a Bluetooth device that is
/// ALSO the default output, because that is the only case where capturing costs you playback. A
/// Bluetooth mic that is not your speakers is left alone — someone who chose it meant it.
enum AudioDevices {
    private static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: selector,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                   &size, &id)
        return id
    }

    private static func allDevices() -> [AudioDeviceID] {
        var size = UInt32(0)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr,
                                            0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0,
                                  count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                                         &size, &ids) == noErr else { return [] }
        return ids
    }

    static func name(_ id: AudioDeviceID) -> String {
        var s: CFString = "" as CFString
        var size = UInt32(MemoryLayout<CFString>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceNameCFString,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &s) == noErr else { return "?" }
        return s as String
    }

    private static func transport(_ id: AudioDeviceID) -> UInt32 {
        var t = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &t)
        return t
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var size = UInt32(0)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                              mScope: kAudioObjectPropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0
        else { return 0 }
        let buf = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 8)
        defer { buf.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, buf) == noErr else { return 0 }
        let list = buf.assumingMemoryBound(to: AudioBufferList.self)
        return Int(UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + $1.mNumberChannels })
    }

    /// The device to capture from, or nil to leave the engine on the system default.
    ///
    /// nil rather than "always pick one" so the normal case stays the user's own choice — this
    /// intervenes in exactly one situation and is otherwise invisible.
    static func captureDevice() -> AudioDeviceID? {
        let input = defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        let output = defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        guard transport(input) == kAudioDeviceTransportTypeBluetooth, input == output else {
            return nil
        }
        // Built-in first, then wired. Both keep the headset in A2DP, which is the whole point;
        // built-in is preferred only because it is always present.
        let candidates = allDevices().filter { inputChannels($0) > 0 && $0 != input }
        let builtIn = candidates.first { transport($0) == kAudioDeviceTransportTypeBuiltIn }
        let wired = candidates.first {
            transport($0) == kAudioDeviceTransportTypeUSB
                || transport($0) == kAudioDeviceTransportTypeBuiltIn
        }
        guard let pick = builtIn ?? wired else {
            Diag.log("audio: \(name(input)) is both mic and speakers and there is no other input — "
                     + "capturing anyway, so expect playback to drop to call quality")
            return nil
        }
        Diag.log("audio: \(name(input)) is your speakers too, so capturing from \(name(pick)) "
                 + "instead — using its mic would force the headset to 16 kHz call mode")
        return pick
    }

    /// Point an engine's input at a specific device. Must happen BEFORE the format is read: the
    /// format belongs to the device, so reading it first describes the wrong hardware.
    static func pin(_ engine: AVAudioEngine, to device: AudioDeviceID) {
        guard let unit = engine.inputNode.audioUnit else { return }
        var id = device
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                          kAudioUnitScope_Global, 0, &id,
                                          UInt32(MemoryLayout<AudioDeviceID>.size))
        if status != noErr {
            Diag.log("audio: could not pin input to \(name(device)) — OSStatus \(status)")
        }
    }
}
