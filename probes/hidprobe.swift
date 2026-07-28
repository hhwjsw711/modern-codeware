// hidprobe — read the controller at the IOKit HID layer, below GameController.
//
// Answers three things GameController can't distinguish between:
//   1. Does the OS see the device at all, and what is it really?
//   2. Is Input Monitoring permission blocking us? (IOHIDManagerOpen says so)
//   3. Is the device actually SENDING input reports?
//
// IOKit HID is also focus-independent, which is what a system-wide controller
// layer needs. No NSApplication, no window, no activation.

import Foundation
import IOKit
import IOKit.hid

func line(_ s: String = "") { print(s); fflush(stdout) }

func prop(_ d: IOHIDDevice, _ key: String) -> String {
    guard let v = IOHIDDeviceGetProperty(d, key as CFString) else { return "nil" }
    return "\(v)"
}

func describe(_ d: IOHIDDevice) -> String {
    let name = prop(d, kIOHIDProductKey)
    let mfr = prop(d, kIOHIDManufacturerKey)
    let vid = prop(d, kIOHIDVendorIDKey)
    let pid = prop(d, kIOHIDProductIDKey)
    let transport = prop(d, kIOHIDTransportKey)
    let usagePage = prop(d, kIOHIDPrimaryUsagePageKey)
    let usage = prop(d, kIOHIDPrimaryUsageKey)
    return "\(name) [mfr=\(mfr) vid=\(vid) pid=\(pid) transport=\(transport) usagePage=\(usagePage) usage=\(usage)]"
}

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))

// Match anything gamepad-shaped. Keyboards/mice deliberately excluded — matching
// those is what makes macOS demand Input Monitoring most aggressively.
let matching: [[String: Any]] = [
    [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_GamePad],
    [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Joystick],
    [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_MultiAxisController],
]
IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)

var reportCount = 0

let inputCallback: IOHIDValueCallback = { _, _, _, value in
    let element = IOHIDValueGetElement(value)
    let usagePage = IOHIDElementGetUsagePage(element)
    let usage = IOHIDElementGetUsage(element)
    let v = IOHIDValueGetIntegerValue(value)
    reportCount += 1
    // Filter the constant-stream axes so button presses are visible.
    if v != 0 || usagePage == UInt32(kHIDPage_Button) {
        line(String(format: "[hid] page=0x%02X usage=0x%02X value=%d", usagePage, usage, v))
    }
}

IOHIDManagerRegisterInputValueCallback(manager, inputCallback, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

line("hidprobe — IOKit HID layer (no app activation needed)")
line()

let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
switch openResult {
case kIOReturnSuccess:
    line("IOHIDManagerOpen  : SUCCESS")
case kIOReturnNotPermitted:
    line("IOHIDManagerOpen  : NOT PERMITTED  <-- Input Monitoring is blocking this")
    line("                    System Settings > Privacy & Security > Input Monitoring")
default:
    line(String(format: "IOHIDManagerOpen  : failed 0x%08X", openResult))
}

if let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> {
    line("matched devices   : \(devices.count)")
    for d in devices { line("  - \(describe(d))") }
    if devices.isEmpty {
        line("  (nothing gamepad-shaped is enumerated — the dongle may be in a mode")
        line("   that doesn't present a HID gamepad, or no pad is paired to it)")
    }
} else {
    line("matched devices   : none")
}

line()
line("Press buttons. Any [hid] line means the device IS sending input.")
line("Total silence with a SUCCESS open above means the pad isn't transmitting.")
line("Ctrl-C to quit.")

// Periodic heartbeat so silence is distinguishable from a hung process.
Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { _ in
    line("[hb] hid input events so far: \(reportCount)")
}

RunLoop.main.run()
