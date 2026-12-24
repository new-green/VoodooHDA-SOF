// sofctl mute get|0|1  |  sofctl nr get|<0..100>   — SOF mic mute (CoreAudio) and NR strength (IORegistry)
//                                                    exit 1 when there is no such device or the value was not set
// sofctl devices                                   — "raw|nr <TAB> UID <TAB> name" per SOF microphone
// sofctl status                                    — the driver's SofHealth counters
// sofctl test stall|ipc                            — inject a fault (only with -voodoosofdbg): the watchdog must recover
import CoreAudio
import IOKit
import Foundation
let args = CommandLine.arguments
func sofDevices() -> [AudioDeviceID] {
  var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
  var size: UInt32 = 0; AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
  var ids = [AudioDeviceID](repeating: 0, count: Int(size) / 4); AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
  return ids.filter { id in
    var ua = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var uid: Unmanaged<CFString>?; var us = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &ua, 0, nil, &us, &uid) == noErr, let u = uid?.takeRetainedValue() else { return false }
    return (u as String).hasPrefix("VoodooHDASofEngine") }
}
func deviceString(_ id: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> String? {
  var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
  var v: Unmanaged<CFString>?; var s = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
  guard AudioObjectGetPropertyData(id, &a, 0, nil, &s, &v) == noErr, let u = v?.takeRetainedValue() else { return nil }
  return u as String
}
func fail(_ m: String) -> Never { FileHandle.standardError.write((m + "\n").data(using: .utf8)!); exit(1) }
if args.count > 2 && args[1] == "mute" {
  var m = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
  let devs = sofDevices()
  guard let first = devs.first else { fail("no SOF microphone device") }
  let want: UInt32? = args[2] == "get" ? nil : args[2] == "1" ? 1 : 0
  if var v = want {
    let r = AudioObjectSetPropertyData(first, &m, 0, nil, 4, &v)
    if r != noErr { fail("mute not set: error \(r)") }
    usleep(300000)
  }
  var ok = true		// the driver keeps both microphones in sync, so every one must show the new value
  for d in devs {
    var v: UInt32 = 9; var s: UInt32 = 4; AudioObjectGetPropertyData(d, &m, 0, nil, &s, &v); print("dev \(d) mute \(v)")
    if v > 1 || (want != nil && v != want!) { ok = false }
  }
  if !ok { fail("mute could not be read, or is not what was set") }
} else if args.count > 2 && args[1] == "nr" {
  var it: io_iterator_t = 0; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("VoodooHDASofEngine"), &it)
  let want = UInt32(args[2])
  if args[2] != "get" && want == nil { fail("nr: '\(args[2])' is not a number") }
  var found = false, ok = true
  while case let s = IOIteratorNext(it), s != 0 {
    guard let v = IORegistryEntryCreateCFProperty(s, "SofNrStrength" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { continue }
    found = true
    if let w = want {
      let r = IORegistryEntrySetCFProperties(s, ["SofNrStrength": NSNumber(value: w)] as CFDictionary); print("set -> 0x" + String(UInt32(bitPattern: r), radix: 16))
      if r != KERN_SUCCESS { ok = false }
    }
    print("SofNrStrength was \(v)")
  }
  if !found { fail("no noise-reduced microphone (voodoosofnr=0?)") }
  if !ok { fail("the driver refused the value") }
} else if args.count > 1 && args[1] == "devices" {
  // Only the noise-reduced engine has SofNrStrength. The number in the UID counts every audio engine
  // of the driver, so it differs between laptops and says nothing about the kind of device.
  let devs = sofDevices()
  var it: io_iterator_t = 0; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("VoodooHDASofEngine"), &it)
  var n = 0
  while case let s = IOIteratorNext(it), s != 0 {
    func prop(_ k: String) -> AnyObject? { IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() }
    guard let uid = prop("IOAudioEngineGlobalUniqueID") as? String else { fail("a SOF engine has no UID") }
    guard let d = devs.first(where: { deviceString($0, kAudioDevicePropertyDeviceUID) == uid }) else { fail("CoreAudio does not list \(uid)") }
    print("\(prop("SofNrStrength") == nil ? "raw" : "nr")\t\(uid)\t\(deviceString(d, kAudioObjectPropertyName) ?? "?")")
    n += 1
  }
  if n == 0 { fail("no SOF microphone device") }
} else if args.count > 1 && args[1] == "status" {
  var it: io_iterator_t = 0; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("VoodooHDADevice"), &it)
  var found = false
  while case let s = IOIteratorNext(it), s != 0 {
    guard let h = IORegistryEntryCreateCFProperty(s, "SofHealth" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any] else { continue }
    found = true
    for k in h.keys.sorted() { print(k.padding(toLength: 18, withPad: " ", startingAt: 0) + "\(h[k]!)") }
  }
  if !found { print("no SofHealth (SOF not running, or a driver older than this tool)"); exit(1) }
} else if args.count > 2 && args[1] == "test" && (args[2] == "stall" || args[2] == "ipc") {
  var it: io_iterator_t = 0; IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("VoodooHDASofEngine"), &it)
  if case let s = IOIteratorNext(it), s != 0 {
    let r = IORegistryEntrySetCFProperties(s, ["SofTestFault": args[2]] as CFDictionary)
    print(r == KERN_SUCCESS ? "fault '\(args[2])' injected; record now and watch the log" : "refused (0x" + String(UInt32(bitPattern: r), radix: 16) + "): boot with -voodoosofdbg, and record while you test")
  }
} else { print("usage: sofctl mute get|0|1 | sofctl nr get|<0..100> | sofctl devices | sofctl status | sofctl test stall|ipc"); exit(2) }
