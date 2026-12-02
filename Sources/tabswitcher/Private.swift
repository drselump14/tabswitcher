import ApplicationServices
import CoreGraphics

// Private APIs (same ones AltTab relies on). Declared here so the rest of the
// code stays plain Swift.

/// Maps an AX window element to its CGWindowID.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ wid: inout CGWindowID) -> AXError

/// Builds an AX element from a raw remote token. Used to reach windows that
/// live on other Spaces, which kAXWindowsAttribute does not return.
@_silgen_name("_AXUIElementCreateWithRemoteToken")
func _AXUIElementCreateWithRemoteToken(_ token: CFData) -> Unmanaged<AXUIElement>?

/// Brings a process to the front, focusing a specific window (also across Spaces).
@_silgen_name("_SLPSSetFrontProcessWithOptions")
func _SLPSSetFrontProcessWithOptions(_ psn: inout ProcessSerialNumber, _ wid: CGWindowID, _ mode: UInt32) -> CGError

@_silgen_name("SLPSPostEventRecordTo")
func SLPSPostEventRecordTo(_ psn: inout ProcessSerialNumber, _ bytes: UnsafeMutablePointer<UInt8>) -> CGError

let kCPSUserGenerated: UInt32 = 0x200

/// Makes `wid` the key window of the process `psn` (synthetic WindowServer event).
func makeKeyWindow(_ psn: inout ProcessSerialNumber, _ wid: CGWindowID) {
    var bytes = [UInt8](repeating: 0, count: 0xf8)
    bytes[0x04] = 0xf8
    bytes[0x3a] = 0x10
    var w = wid
    withUnsafeBytes(of: &w) { raw in
        for i in 0..<4 { bytes[0x3c + i] = raw[i] }
    }
    for i in 0x20..<0x30 { bytes[i] = 0xff }
    bytes.withUnsafeMutableBufferPointer { buf in
        let p = buf.baseAddress!
        p[0x08] = 0x01
        _ = SLPSPostEventRecordTo(&psn, p)
        p[0x08] = 0x02
        _ = SLPSPostEventRecordTo(&psn, p)
    }
}

/// Deprecated (and hidden from Swift) but still exported; SLPS needs a PSN.
@_silgen_name("GetProcessForPID") @discardableResult
func getProcessForPID(_ pid: pid_t, _ psn: inout ProcessSerialNumber) -> OSStatus
