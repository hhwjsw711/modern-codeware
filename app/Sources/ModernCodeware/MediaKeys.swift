import AppKit

/// System media keys — play/pause, track, volume, mute.
///
/// Posted as HID system-defined events, the exact ones the keyboard's own media row emits, so they
/// reach whatever the system routes media to: Music, Spotify, a browser tab that registered for
/// remote command, and the system volume. Scripting a named player was the alternative and is
/// worse in two ways — it only talks to the one app it names, and it cannot touch system volume —
/// so this is deliberately the app-agnostic path. Volume and mute also raise the system HUD, which
/// is the on-screen feedback that the press landed.
///
/// The magic numbers are IOKit's, from `ev_keymap.h`: subtype 8 is `NX_SUBTYPE_AUX_CONTROL_BUTTONS`
/// and the `0xA`/`0xB` in the flags and data word are the framework's own down/up encoding for an
/// aux button. This recipe is stable across macOS releases because the keyboard media row depends
/// on it too.
enum MediaKey {
    static let soundUp: Int32 = 0
    static let soundDown: Int32 = 1
    static let mute: Int32 = 7
    static let playPause: Int32 = 16
    static let next: Int32 = 17
    static let previous: Int32 = 18

    /// One media key: a press immediately followed by its release, which is what a media key IS —
    /// there is no held state to model, unlike a character key.
    static func post(_ key: Int32) {
        send(key, down: true)
        send(key, down: false)
    }

    private static func send(_ key: Int32, down: Bool) {
        let flags = NSEvent.ModifierFlags(rawValue: UInt(down ? 0xA00 : 0xB00))
        let data1 = Int((key << 16) | ((down ? 0xA : 0xB) << 8))
        guard let event = NSEvent.otherEvent(with: .systemDefined,
                                             location: .zero,
                                             modifierFlags: flags,
                                             timestamp: 0,
                                             windowNumber: 0,
                                             context: nil,
                                             subtype: 8,
                                             data1: data1,
                                             data2: -1) else { return }
        event.cgEvent?.post(tap: .cghidEventTap)
    }
}
