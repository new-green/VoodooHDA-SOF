// SofMicBar — menu bar slider for the noise reduction strength of "Internal Microphone (Noise Reduction)".
// Part of the VoodooHDA SOF port. Talks to the VoodooHDASofEngine through its "SofNrStrength"
// registry property (0..100 %, 50 = -20 dB band gain floor, 100 = no floor).
// Near-voice gate: "SofNearGate" (0 = off, N = turn down speech under -N dBFS, N 20..70), with the
// live "SofSpeechLevel" (recent speech peak, -M dBFS) shown next to it so the user can set it.
// Mute: the CoreAudio input mute of the SOF devices (the kext sends it to the DSP and keeps both
// microphone devices in sync); macOS Sound settings has no input mute button.
import AppKit
import IOKit
import IOKit.kext
import CoreAudio
import Carbon.HIToolbox

let kKey = "SofNrStrength"
let kDefaultsKey = "nrStrength"
let kGateKey = "SofNearGate"
let kLevelKey = "SofSpeechLevel"
let kGateDefaultsKey = "nearGate"
let kGateMin = 20, kGateMax = 70
let kAgentLabel = "local.voodoohda.sofmicbar"

// UI language: `defaults write local.voodoohda.sofmicbar language tr|en`, otherwise Turkish when it
// is the user's first preferred language, English everywhere else
let isTurkish = (UserDefaults.standard.string(forKey: "language")
                 ?? Locale.preferredLanguages.first ?? "").hasPrefix("tr")
func L(_ tr: String, _ en: String) -> String { isTurkish ? tr : en }
func pct(_ p: Int) -> String { isTurkish ? "%\(p)" : "\(p)%" }

func findNrEngine() -> io_service_t? {
    var iter: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("VoodooHDASofEngine"), &iter) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iter) }
    while case let s = IOIteratorNext(iter), s != 0 {
        if let v = IORegistryEntryCreateCFProperty(s, kKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(), v is NSNumber {
            return s
        }
        IOObjectRelease(s)
    }
    return nil
}

func readNumber(_ key: String) -> Int? {
    guard let s = findNrEngine() else { return nil }
    defer { IOObjectRelease(s) }
    return (IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
}

func readStrength() -> Int? { readNumber(kKey) }

// ---- which driver build is running ----
// The kernel reports the UUID of the loaded kext; what it is called is only in Info.plist on disk:
// "VoodooSofRelease" (sof7, only in the zips of a GitHub release) and "VoodooSofBuild" (commit + language).
// Same UUID = the installed kext is the running one. After an update without a restart they differ: the
// name of the running one is then the one remembered from before.
let kKextID = "org.voodoo.driver.VoodooHDA"
let kKextPath = "/Library/Extensions/VoodooHDA.kext"
let kBuildDefaultsKey = "runningBuild"		// [uuid, version, label, release], "" = none

// releases from before VoodooSofRelease: commit, UUIDs of the English and the Turkish kext
let kOldReleases: [(name: String, commit: String, uuids: [String])] = [
    ("sof1", "a031d40", ["E396EB66569D3C628DAE7CBB27489741", "86C2013A382A34488F8BF87E572D8555"]),
    ("sof2", "81cb264", ["5F74A30A8B03361D9A587C7B5F6BB47C", "B58844DA8A08348C84BDDF24DE04E8DB"]),
    ("sof3", "13bbdf1", ["B09B6D96DE5236D1AC3B5207C3502F70", "DE42EDA389A33875A52467D4D4830083"]),
    ("sof4", "f1f9b49", ["8943DC561FB13E279D246D367126F227", "2C7384EDEC8D3E0680516F03B27D8978"]),
    ("sof5", "2a3a01a", ["0D5C81905E2636E9982CCFEF2FC2DF81", "2B7BC462A016362595DA797FFFC40082"]),
    ("sof6", "20c2945", ["4DB415E014693D9D82D8CE75E185967A", "D6C0D26794FB36B7BBDA606ED5BAFE67"]),
]

struct Build {
    let uuid: String, version: String
    var label = "", release = ""
    var name: String {
        if !release.isEmpty { return release }
        if let r = kOldReleases.first(where: { label.hasPrefix($0.commit + "-") && $0.uuids.contains(uuid) }) { return r.name }
        return label.isEmpty ? version : L("kendi derlemen", "own build") + " (\(label))"
    }
}

func hex(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined() }

func loadedBuild() -> (uuid: String, version: String)? {
    let keys = ["OSBundleUUID", "CFBundleVersion"] as CFArray
    guard let all = KextManagerCopyLoadedKextInfo([kKextID] as CFArray, keys)?.takeRetainedValue() as? [String: Any],
          let k = all[kKextID] as? [String: Any], let u = k["OSBundleUUID"] as? Data else { return nil }
    return (hex(u), k["CFBundleVersion"] as? String ?? "?")
}

// LC_UUID of a thin 64-bit Mach-O file
func machoUUID(_ d: Data) -> String? {
    func u32(_ o: Int) -> Int? {
        o >= 0 && o + 4 <= d.count ? (0..<4).reduce(0) { $0 | Int(d[d.startIndex + o + $1]) << (8 * $1) } : nil
    }
    guard u32(0) == 0xFEEDFACF, let n = u32(16) else { return nil }
    var o = 32
    for _ in 0..<n {
        guard let cmd = u32(o), let size = u32(o + 4), size >= 8 else { return nil }
        if cmd == 0x1B, size >= 24, o + 24 <= d.count { return hex(d.subdata(in: d.startIndex + o + 8 ..< d.startIndex + o + 24)) }
        o += size
    }
    return nil
}

func installedBuild(_ path: String = kKextPath) -> Build? {
    guard let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"),
          let exe = info["CFBundleExecutable"] as? String,
          let bin = try? Data(contentsOf: URL(fileURLWithPath: path + "/Contents/MacOS/" + exe), options: .mappedIfSafe),
          let uuid = machoUUID(bin) else { return nil }
    return Build(uuid: uuid, version: info["CFBundleVersion"] as? String ?? "?",
                 label: info["VoodooSofBuild"] as? String ?? "", release: info["VoodooSofRelease"] as? String ?? "")
}

// menu lines: the running build, and the installed one if that is another
func buildLines(loaded: (uuid: String, version: String)?, installed: Build?, remembered: Build?) -> (running: String, waiting: String?) {
    let wait = installed.map { L("Kurulu, yeniden başlatma bekliyor: ", "Installed, waiting for a restart: ") + $0.name }
    guard let l = loaded else {		// not approved yet, or no restart since the install: just say what is there
        return (L("Sürücü çalışmıyor", "Driver not running"), installed.map { L("Kurulu: ", "Installed: ") + $0.name })
    }
    let run = L("Çalışan sürücü: ", "Running driver: ")
    if let i = installed, i.uuid == l.uuid { return (run + i.name, nil) }
    if let r = remembered, r.uuid == l.uuid { return (run + r.name, wait) }
    return (run + l.version + " (" + L("derleme ", "build ") + l.uuid.prefix(8) + ")", wait)
}

func currentBuildLines() -> (running: String, waiting: String?) {
    let loaded = loadedBuild(), installed = installedBuild()
    if let l = loaded, let i = installed, i.uuid == l.uuid {
        UserDefaults.standard.set([i.uuid, i.version, i.label, i.release], forKey: kBuildDefaultsKey)
    }
    let r = UserDefaults.standard.stringArray(forKey: kBuildDefaultsKey) ?? []
    return buildLines(loaded: loaded, installed: installed,
                      remembered: r.count == 4 ? Build(uuid: r[0], version: r[1], label: r[2], release: r[3]) : nil)
}

// CoreAudio devices published by VoodooHDASofEngine (raw + noise-reduced)
func sofDevices() -> [AudioDeviceID] {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                       mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr else { return [] }
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
    return ids.filter { id in
        var ua = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        var us = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &ua, 0, nil, &us, &uid) == noErr, let u = uid?.takeRetainedValue() else { return false }
        return (u as String).hasPrefix("VoodooHDASofEngine")
    }
}

var muteAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                             mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)

func readMute() -> Bool? {
    for d in sofDevices() {
        var v: UInt32 = 0
        var sz = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(d, &muteAddress, 0, nil, &sz, &v) == noErr { return v != 0 }
    }
    return nil
}

@discardableResult
func writeMute(_ on: Bool) -> Bool {
    var ok = false
    for d in sofDevices() {
        var v: UInt32 = on ? 1 : 0
        if AudioObjectSetPropertyData(d, &muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr { ok = true }
    }
    return ok
}

// global mute shortcut ⌃⌥M (Carbon hot key: works in every app, needs no Accessibility permission)
let kHotKeyDefaultsKey = "muteHotKey"	// false = off
var hotKeyRef: EventHotKeyRef?
var hotKeyHandler: EventHandlerRef?

func setMuteHotKey(_ on: Bool) {
    if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    guard on else { return }
    if hotKeyHandler == nil {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { (NSApp.delegate as? App)?.toggleMute() }
            return noErr
        }, 1, &spec, nil, &hotKeyHandler)
    }
    let id = EventHotKeyID(signature: OSType(0x534F464D), id: 1)	/* 'SOFM' */
    RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
}

@discardableResult
func writeNumber(_ key: String, _ v: Int) -> Bool {
    guard let s = findNrEngine() else { return false }
    defer { IOObjectRelease(s) }
    let dict = [key: NSNumber(value: UInt32(v))] as CFDictionary
    return IORegistryEntrySetCFProperties(s, dict) == KERN_SUCCESS
}

@discardableResult
func writeStrength(_ pct: Int) -> Bool { writeNumber(kKey, max(0, min(100, pct))) }

// gate: 0 = off, else kGateMin..kGateMax (older kexts answer "unsupported": the slider is disabled)
@discardableResult
func writeGate(_ n: Int) -> Bool { writeNumber(kGateKey, n == 0 ? 0 : max(kGateMin, min(kGateMax, n))) }

// slider position 0 = off; 1...51 = threshold -70...-20 dBFS (right = turns down more)
func gateFromSlider(_ v: Int) -> Int { v <= 0 ? 0 : kGateMax + 1 - min(v, kGateMax - kGateMin + 1) }
func sliderFromGate(_ n: Int) -> Int { n == 0 ? 0 : kGateMax + 1 - max(kGateMin, min(kGateMax, n)) }

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    let slider = NSSlider(value: 50, minValue: 0, maxValue: 100, target: nil, action: nil)
    let valueLabel = NSTextField(labelWithString: "")
    let gateSlider = NSSlider(value: 0, minValue: 0, maxValue: Double(kGateMax - kGateMin + 1), target: nil, action: nil)
    let gateLabel = NSTextField(labelWithString: "")
    let levelLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let buildLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let waitingLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    var levelTimer: Timer?
    var lastGateSent = -1
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    let loginItem = NSMenuItem(title: L("Açılışta başlat", "Start at login"), action: #selector(toggleLogin), keyEquivalent: "")
    let muteItem = NSMenuItem(title: L("Mikrofonu sessize al", "Mute microphone"), action: #selector(toggleMute), keyEquivalent: "m")
    let hotKeyItem = NSMenuItem(title: L("Kısayol ⌃⌥M (her uygulamada)", "Shortcut ⌃⌥M (in every app)"), action: #selector(toggleHotKey), keyEquivalent: "")
    var hotKeyOn: Bool {
        get { UserDefaults.standard.object(forKey: kHotKeyDefaultsKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: kHotKeyDefaultsKey) }
    }
    var watched = Set<AudioDeviceID>()
    var lastSent = -1
    var retries = 0

    var saved: Int {
        get { UserDefaults.standard.object(forKey: kDefaultsKey) as? Int ?? 50 }
        set { UserDefaults.standard.set(newValue, forKey: kDefaultsKey) }
    }
    var savedGate: Int {
        get { UserDefaults.standard.object(forKey: kGateDefaultsKey) as? Int ?? 0 }
        set { UserDefaults.standard.set(newValue, forKey: kGateDefaultsKey) }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        updateIcon(muted: false)

        muteItem.target = self
        muteItem.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(muteItem)
        menu.addItem(.separator())

        let title = NSMenuItem(title: L("Gürültü azaltma", "Noise reduction"), action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)

        let view = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54))
        slider.frame = NSRect(x: 18, y: 22, width: 224, height: 24)
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderMoved)
        let lo = NSTextField(labelWithString: L("Kapalı", "Off"))
        let hi = NSTextField(labelWithString: L("Güçlü", "Strong"))
        for l in [lo, hi, valueLabel] { l.font = NSFont.systemFont(ofSize: 11); l.textColor = .secondaryLabelColor }
        lo.frame = NSRect(x: 18, y: 4, width: 60, height: 16)
        hi.frame = NSRect(x: 192, y: 4, width: 50, height: 16); hi.alignment = .right
        valueLabel.frame = NSRect(x: 80, y: 4, width: 100, height: 16); valueLabel.alignment = .center
        view.addSubview(slider); view.addSubview(lo); view.addSubview(hi); view.addSubview(valueLabel)
        let sliderItem = NSMenuItem(); sliderItem.view = view
        menu.addItem(sliderItem)

        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        let gateTitle = NSMenuItem(title: L("Uzaktaki sesleri kıs", "Turn down distant voices"), action: nil, keyEquivalent: "")
        gateTitle.isEnabled = false
        menu.addItem(gateTitle)
        let gview = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 54))
        gateSlider.frame = NSRect(x: 18, y: 22, width: 224, height: 24)
        gateSlider.isContinuous = true
        gateSlider.target = self
        gateSlider.action = #selector(gateMoved)
        let glo = NSTextField(labelWithString: L("Kapalı", "Off"))
        let ghi = NSTextField(labelWithString: L("Güçlü", "Strong"))
        for l in [glo, ghi, gateLabel] { l.font = NSFont.systemFont(ofSize: 11); l.textColor = .secondaryLabelColor }
        glo.frame = NSRect(x: 18, y: 4, width: 60, height: 16)
        ghi.frame = NSRect(x: 192, y: 4, width: 50, height: 16); ghi.alignment = .right
        gateLabel.frame = NSRect(x: 70, y: 4, width: 120, height: 16); gateLabel.alignment = .center
        gview.addSubview(gateSlider); gview.addSubview(glo); gview.addSubview(ghi); gview.addSubview(gateLabel)
        let gateItem = NSMenuItem(); gateItem.view = gview
        menu.addItem(gateItem)
        levelLine.isEnabled = false
        menu.addItem(levelLine)
        menu.addItem(.separator())
        hotKeyItem.target = self
        menu.addItem(hotKeyItem)
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        for i in [buildLine, waitingLine] { i.isEnabled = false; menu.addItem(i) }
        refreshBuild()
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("Çık", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.delegate = self
        item.menu = menu

        setMuteHotKey(hotKeyOn)
        hotKeyItem.state = hotKeyOn ? .on : .off
        slider.integerValue = saved
        updateLabel()
        gateSlider.integerValue = sliderFromGate(savedGate)
        updateGateLabel()
        pushSaved()
        watchMute()
        // the device list changes when the kext (re)loads: watch the new devices too
        var da = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &da, DispatchQueue.main) { [weak self] _, _ in
            self?.watchMute()
        }
    }

    // icon + check mark follow the mute state, also when another app changes it
    func watchMute() {
        for d in sofDevices() where !watched.contains(d) {
            if AudioObjectAddPropertyListenerBlock(d, &muteAddress, DispatchQueue.main, { [weak self] _, _ in
                self?.refreshMute()
            }) == noErr { watched.insert(d) }
        }
        refreshMute()
    }

    func refreshMute() {
        let m = readMute()
        muteItem.isEnabled = m != nil
        muteItem.state = m == true ? .on : .off
        updateIcon(muted: m == true)
    }

    func updateIcon(muted: Bool) {
        item.button?.image = NSImage(systemSymbolName: muted ? "mic.slash.fill" : "mic.fill",
                                     accessibilityDescription: muted ? L("Mikrofon sessiz", "Microphone muted") : L("Mikrofon açık", "Microphone on"))
        item.button?.toolTip = muted ? L("Dahili Mikrofon — sessiz", "Internal Microphone — muted")
                                     : L("Dahili Mikrofon — gürültü azaltma", "Internal Microphone — noise reduction")
    }

    @objc func toggleHotKey() {
        hotKeyOn.toggle()
        setMuteHotKey(hotKeyOn)
        hotKeyItem.state = hotKeyOn ? .on : .off
    }

    @objc func toggleMute() {
        if let m = readMute() { writeMute(!m) }
        refreshMute()
    }

    // the kext starts at its own default after every boot: push the saved value (retry while it loads)
    func pushSaved() {
        if writeStrength(saved) {
            lastSent = saved
            if writeGate(savedGate) { lastGateSent = savedGate }
            refreshStatus()
        } else {
            refreshStatus()
            if retries < 24 {
                retries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.pushSaved() }
            }
        }
    }

    func updateLabel() {
        let p = slider.integerValue
        valueLabel.stringValue = p == 0 || p == 100 ? pct(p) : "\(pct(p)) (−\(Int((Double(p) * 0.4).rounded())) dB)"
    }

    func updateGateLabel() {
        let n = gateFromSlider(gateSlider.integerValue)
        gateLabel.stringValue = n == 0 ? L("kapalı", "off") : L("eşik", "threshold") + " −\(n) dB"
    }

    // live speech level while the menu is open: speak normally, then set the threshold below it
    func refreshLevel() {
        guard readNumber(kGateKey) != nil, let m = readNumber(kLevelKey) else {
            levelLine.title = L("Yakın ses kapısı bu sürücüde yok", "No near-voice gate in this driver")
            gateSlider.isEnabled = false
            return
        }
        gateSlider.isEnabled = true
        levelLine.title = m == 0 ? L("Sesin: — (gürültü azaltmalı mikrofonla konuş)", "Your voice: — (speak into the noise-reduced mic)")
                                 : L("Sesin şu an: ", "Speech level now: ") + "−\(m) dB"
    }

    func refreshStatus() {
        if let cur = readStrength() {
            statusLine.title = L("Sürücüde: ", "Driver: ") + pct(cur)
            slider.isEnabled = true
        } else {
            statusLine.title = L("Cihaz bulunamadı (-voodoosof açık mı?)", "Device not found (is -voodoosof set?)")
            slider.isEnabled = false
        }
        refreshLevel()
        loginItem.state = FileManager.default.fileExists(atPath: agentPath) ? .on : .off
    }

    func refreshBuild() {
        let b = currentBuildLines()
        buildLine.title = b.running
        waitingLine.title = b.waiting ?? ""
        waitingLine.isHidden = b.waiting == nil
    }

    func menuWillOpen(_ m: NSMenu) {
        refreshStatus(); refreshMute(); refreshBuild()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.refreshLevel() }
        RunLoop.main.add(t, forMode: .common)		// menus track in their own run loop mode
        levelTimer = t
    }

    func menuDidClose(_ m: NSMenu) { levelTimer?.invalidate(); levelTimer = nil }

    @objc func gateMoved() {
        let n = gateFromSlider(gateSlider.integerValue)
        updateGateLabel()
        if n != lastGateSent, writeGate(n) { lastGateSent = n }
        savedGate = n
    }

    @objc func sliderMoved() {
        let p = slider.integerValue
        updateLabel()
        if p != lastSent, writeStrength(p) { lastSent = p }
        saved = p
        if NSApp.currentEvent?.type == .leftMouseUp { refreshStatus() }
    }

    // login start: a per-user LaunchAgent (works with an ad-hoc signed app, no admin rights)
    var agentPath: String { NSHomeDirectory() + "/Library/LaunchAgents/\(kAgentLabel).plist" }

    @objc func toggleLogin() {
        let fm = FileManager.default
        if fm.fileExists(atPath: agentPath) {
            try? fm.removeItem(atPath: agentPath)
        } else if let exe = Bundle.main.executablePath {
            let plist: [String: Any] = ["Label": kAgentLabel, "ProgramArguments": [exe], "RunAtLoad": true,
                                        "LimitLoadToSessionType": "Aqua", "ProcessType": "Interactive"]
            try? fm.createDirectory(atPath: NSHomeDirectory() + "/Library/LaunchAgents", withIntermediateDirectories: true)
            (plist as NSDictionary).write(toFile: agentPath, atomically: true)
        }
        refreshStatus()
    }
}

if CommandLine.arguments.contains("--build") {		// for bug reports: the same lines in the terminal
    let b = currentBuildLines()
    print(b.running)
    if let w = b.waiting { print(w) }
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
