import AppKit

/// The end-of-run cue, as sound.
///
/// Haptics were the first choice and are dead on this hardware: an Xbox pad on Bluetooth LE
/// reports every haptic locality as supported, creates engines, accepts patterns and returns no
/// error — and moves no motor. Twelve locality/waveform combinations were tried standalone,
/// outside this app, and none were felt. So the rumble is not disabled here, it is REPLACED;
/// carrying both and hoping one lands would be a fallback, and a cue you cannot confirm is worse
/// than no cue at all.
///
/// The cost, stated plainly: this competes with TTS for the audio channel, which is exactly why
/// haptics were preferred. Both sounds are short for that reason.
enum Earcon {
    /// Held for the duration of playback. An NSSound that goes out of scope stops, so a local
    /// would produce a clipped sound or silence depending on timing.
    nonisolated(unsafe) private static var playing: NSSound?

    static func play(_ notice: AgentNotice) {
        // Distinct sounds rather than one sound at two volumes: across a room, timbre survives
        // where loudness does not, and these two mean different things — "finished, nothing
        // needed" versus "come back to me".
        let (name, volume): (String, Float) = switch notice {
        case .done:      ("Tink", 0.6)        // short and unobtrusive
        case .attention: ("Submarine", 1.0)   // low, carries, unmistakably not a UI click
        }
        guard let sound = NSSound(named: name) else {
            Diag.log("earcon: system sound '\(name)' missing")
            return
        }
        sound.volume = volume
        playing = sound
        let started = sound.play()
        // isPlaying as well as the return value. "It returned true" is the same weak evidence that
        // made the haptic cue look healthy while no motor moved, so this asks the object whether
        // audio is actually running rather than only whether the call was accepted.
        Diag.log("earcon: \(notice) — \(name) at \(volume), play "
                 + "\(started ? "started" : "FAILED"), isPlaying \(sound.isPlaying), "
                 + "duration \(String(format: "%.2f", sound.duration))s")
    }
}
