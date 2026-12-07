#!/usr/bin/env swift
// input-state.swift - why won't my mouse clicks register? (macOS)
// Runbook and incident log: input-state.md (same directory).
//
// Usage:  (exit status: 0 ok, 1 RED found by -k or right-click problem by -m, 2 bad usage, 3 probe blocked)
//   scripts/input-state.swift            # snapshot: held buttons, event taps, top windows
//   scripts/input-state.swift -p [SECS]  # probe: log mouse events reaching the session
//                                        # for SECS seconds (default 15); click while it runs
//   scripts/input-state.swift -k         # keyboard listeners: GREEN = signed by Apple,
//                                        # RED = anything else; exits 1 if any RED
//   scripts/input-state.swift -m         # mouse/trackpad settings, saved and live in the driver,
//                                        # plus a right-click check; exits 1 if right-click is
//                                        # off or saved and live disagree. Diff against a baseline:
//                                        #   diff -I '^#' BASELINE <(scripts/input-state.swift -m)
//
// Snapshot reads:
//   button held: true  -> a pointing device is stuck "pressed"; with two trackpads,
//                         a stuck one blocks clicks on the other too.
//   ACTIVE ... mouse=yes -> a process can swallow clicks; kill it to test.
//   top windows        -> an invisible overlay (alpha 0, high layer) can eat clicks.
//
// Probe reads:
//   no events at all        -> nothing reaches the session: driver / HID level
//   moves but no down/up    -> clicks lost below the session: trackpad click hardware or driver
//   down/up events arrive   -> clicks reach WindowServer; delivery to apps is the problem
//
// Keyboard report reads:
//   live listeners -> processes with an event tap on key events right now. GREEN only
//                     if the running code passes the "anchor apple" signature check
//                     (signed by Apple itself; a name like "Siri" proves nothing).
//   granted apps   -> apps allowed Input Monitoring or Accessibility in the privacy
//                     (TCC) database; they can read keys without showing as a tap.
//
// Permissions: the snapshot and -k need none. The probe (-p) needs Input Monitoring for
// the terminal app running it (System Settings > Privacy & Security > Input Monitoring);
// without it macOS leaves the tap disabled, and the probe exits 3 instead of reporting.
// Grant it BEFORE clicks break: toggling it with the keyboard alone is painful.
import AppKit
import CoreGraphics
import Darwin
import IOKit
import Security

func procName(_ pid: pid_t) -> String {
    if let n = NSRunningApplication(processIdentifier: pid)?.localizedName { return n }
    return (procPath(pid) as NSString).lastPathComponent
}

func procPath(_ pid: pid_t) -> String {
    var buf = [CChar](repeating: 0, count: 4096)
    return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : "?"
}

func pad(_ s: String, _ n: Int) -> String {  // left-justify; %-20@ doesn't pad in Swift
    s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
}

func eventTaps() -> [CGEventTapInformation] {
    var count: UInt32 = 0
    CGGetEventTapList(0, nil, &count)
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
    CGGetEventTapList(count, &taps, &count)
    return Array(taps.prefix(Int(count)))
}

let clickTypes: [UInt64] = [1, 2, 3, 4, 6, 7, 25, 26, 27]  // downs, ups, drags
let typeNames: [UInt32: String] = [
    1: "leftDown", 2: "leftUp", 3: "rightDown", 4: "rightUp", 5: "moved",
    6: "leftDragged", 7: "rightDragged", 22: "scroll",
    25: "otherDown", 26: "otherUp", 27: "otherDragged",
]

func snapshot() {
    print("== buttons held (system-wide)")
    for (name, b) in [("left", CGMouseButton.left), ("right", .right), ("center", .center)] {
        print("  \(name): \(CGEventSource.buttonState(.combinedSessionState, button: b))")
    }
    // 0x100 is the always-set non-coalesced bit, not a key
    let flags = CGEventSource.flagsState(.combinedSessionState).rawValue & ~UInt64(0x100)
    print("  modifier keys held: \(flags == 0 ? "none" : String(format: "0x%llx", flags))")
    let p = NSEvent.mouseLocation
    print("  pointer at: (\(Int(p.x)), \(Int(p.y)))   front app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")

    let taps = eventTaps()
    let clickMask = clickTypes.reduce(UInt64(0)) { $0 | (1 << $1) }
    print("== event taps: \(taps.count)")
    for t in taps {
        let mode = t.options.rawValue == 0 ? "ACTIVE(can block)" : "listen-only"
        let mouse = (t.eventsOfInterest & clickMask) != 0
        print(String(format: "  pid %6d  ", t.tappingProcess) + pad(procName(t.tappingProcess), 22) + pad(mode, 18)
              + String(format: "mouse=%@ enabled=%@ latency avg/max=%.0f/%.0fus",
                       mouse ? "yes" : "no", t.enabled ? "yes" : "NO", t.avgUsecLatency, t.maxUsecLatency))
    }

    print("== top on-screen windows (layer, owner, alpha, x,y w x h)")
    let wins = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in wins.prefix(15) {
        let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
        print("  \(w[kCGWindowLayer as String] ?? "")  \(w[kCGWindowOwnerName as String] ?? "?")"
              + "  alpha=\(w[kCGWindowAlpha as String] ?? "?")"
              + "  \(b["X"] ?? 0),\(b["Y"] ?? 0) \(b["Width"] ?? 0)x\(b["Height"] ?? 0)")
    }
}

var counts: [String: Int] = [:]
// Our own clock: CGEvent.timestamp isn't nanoseconds on Apple Silicon (it's mach ticks).
func nowNs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
var probeStart: UInt64 = 0
var lastUp: UInt64 = 0  // time of the previous button release, any button

func probe(_ seconds: Double) {
    let types: [UInt64] = clickTypes + [5, 22]
    let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1) }
    let cb: CGEventTapCallBack = { _, type, event, _ in
        let name = typeNames[type.rawValue] ?? "type\(type.rawValue)"
        counts[name, default: 0] += 1
        let now = nowNs()
        let isDown = [1, 3, 25].contains(type.rawValue), isUp = [2, 4, 26].contains(type.rawValue)
        // gap = ms since the previous button release: how soon this press followed the last click
        let gap = isDown && lastUp != 0 ? " gap=\((now - lastUp) / 1_000_000)ms" : ""
        if isUp { lastUp = now }
        if type != .mouseMoved {  // moves are only counted, they'd flood the output
            let l = event.location
            let t = String(format: "%6.3fs", Double(now - probeStart) / 1e9)
            let pid = event.getIntegerValueField(.eventSourceUnixProcessID)
            let button = event.getIntegerValueField(.mouseEventButtonNumber)  // 0 left, 1 right, 2+ other
            let f = event.flags
            let mods = [(CGEventFlags.maskControl, "ctrl"), (.maskAlternate, "opt"),
                        (.maskCommand, "cmd"), (.maskShift, "shift")]
                .filter { f.contains($0.0) }.map { $0.1 }.joined(separator: "+")
            print("  \(t) \(name) at (\(Int(l.x)), \(Int(l.y))) button=\(button) clickState=\(event.getIntegerValueField(.mouseEventClickState))"
                  + " sourcePID=\(pid)" + (mods.isEmpty ? "" : " mods=\(mods)") + gap)
        }
        return Unmanaged.passUnretained(event)
    }
    guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                      options: .listenOnly, eventsOfInterest: mask,
                                      callback: cb, userInfo: nil) else {
        print("could not create event tap"); exit(1)
    }
    let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    // Without Input Monitoring, macOS creates the tap but leaves it disabled and
    // delivers nothing, which would look exactly like "no mouse events".
    guard CGPreflightListenEventAccess(), CGEvent.tapIsEnabled(tap: tap) else {
        CGRequestListenEventAccess()  // lists the app in Settings if it isn't already
        print("""
            error: macOS is blocking the probe (the result would be meaningless).
              The app running this script lacks Input Monitoring permission.
              Turn on your terminal app (e.g. Terminal) in System Settings > Privacy & Security >
              Input Monitoring, quit and reopen it, then run the probe again. To open that pane:
                open 'x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent'
            """)
        exit(3)
    }
    probeStart = nowNs()
    print("== probing for \(Int(seconds))s: move the pointer, then click (left and right) a few times")
    CFRunLoopRunInMode(.defaultMode, seconds, false)
    print("== totals: \(counts.isEmpty ? "NO mouse events received" : counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))")
}

// ---- keyboard listener report (-k) ----

// "anchor apple" = signed by Apple itself. Third-party Developer ID apps fail it.
var appleReq: SecRequirement? = {
    var r: SecRequirement?
    SecRequirementCreateWithString("anchor apple" as CFString, [], &r)
    return r
}()

struct Signer { let apple: Bool; let id: String; let team: String }

func signingInfo(_ code: SecStaticCode) -> (id: String, team: String) {
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let d = info as? [String: Any] else { return ("?", "-") }
    return (d[kSecCodeInfoIdentifier as String] as? String ?? "unsigned",
            d[kSecCodeInfoTeamIdentifier as String] as? String ?? "-")
}

func signer(pid: pid_t) -> Signer {  // checks the running code, not just the file on disk
    var code: SecCode?
    let attrs = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
    guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code else {
        return Signer(apple: false, id: "?", team: "cannot read signature")
    }
    let apple = SecCodeCheckValidity(code, [], appleReq) == errSecSuccess
    var stat: SecStaticCode?
    SecCodeCopyStaticCode(code, [], &stat)
    let (id, team) = stat.map(signingInfo) ?? ("?", "-")
    return Signer(apple: apple, id: id, team: apple && team == "-" ? "Apple" : team)
}

func signer(path: String) -> Signer {
    var stat: SecStaticCode?
    guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &stat) == errSecSuccess,
          let stat else { return Signer(apple: false, id: "?", team: "cannot read signature") }
    let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources)  // signer only; skip hashing every file
    let apple = SecStaticCodeCheckValidity(stat, flags, appleReq) == errSecSuccess
    let (id, team) = signingInfo(stat)
    return Signer(apple: apple, id: id, team: apple && team == "-" ? "Apple" : team)
}

let useColor = isatty(STDOUT_FILENO) != 0
func label(_ apple: Bool) -> String {
    let text = apple ? "GREEN" : "RED  "
    return useColor ? "\u{1b}[\(apple ? "32" : "31")m\(text)\u{1b}[0m" : text
}

// Rows from the privacy (TCC) databases for permissions that allow reading keys.
// The per-user database usually needs Full Disk Access for the terminal app.
func tccGrants() -> (rows: [(db: String, service: String, client: String, isPath: Bool)], unreadable: [String]) {
    let dbs = [("user", NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"),
               ("system", "/Library/Application Support/com.apple.TCC/TCC.db")]
    let sql = "select service, client, client_type from access where auth_value = 2"
            + " and service in ('kTCCServiceListenEvent','kTCCServiceAccessibility')"
    var rows: [(String, String, String, Bool)] = [], unreadable: [String] = []
    for (name, path) in dbs {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = ["-readonly", path, sql]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { unreadable.append(name); continue }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { unreadable.append(name); continue }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3 else { continue }
            let service = f[0] == "kTCCServiceListenEvent" ? "Input Monitoring" : "Accessibility"
            rows.append((name, service, f[1], f[2] == "1"))
        }
    }
    return (rows, unreadable)
}

func keyboardReport() -> Int32 {
    let keyMask: UInt64 = (1 << 10) | (1 << 11)  // keyDown, keyUp: can see what's typed
    let modMask: UInt64 = 1 << 12                // flagsChanged: modifier keys only
    let taps = eventTaps().filter { $0.eventsOfInterest & (keyMask | modMask) != 0 }
    var red = 0

    print("== live keyboard listeners (event taps): \(taps.count)")
    for t in taps {
        let s = signer(pid: t.tappingProcess)
        if !s.apple { red += 1 }
        let sees = t.eventsOfInterest & keyMask != 0 ? "keystrokes" : "modifiers only"
        let mode = t.options.rawValue == 0 ? "active" : "listen-only"
        let target = t.processBeingTapped == 0 ? "all apps" : "pid \(t.processBeingTapped)"
        print("  \(label(s.apple)) " + String(format: "pid %6d  ", t.tappingProcess)
              + pad(procName(t.tappingProcess), 22) + pad(sees, 16) + pad(mode, 13)
              + pad(target + (t.enabled ? "" : ", disabled"), 20) + "\(s.id) (team \(s.team))")
        if !s.apple { print("         \(procPath(t.tappingProcess))") }
    }

    let (grants, unreadable) = tccGrants()
    print("== apps granted keyboard access (Privacy & Security): \(grants.count)")
    for g in grants {
        let path = g.isPath ? g.client
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: g.client)?.path
        let s = path.map { signer(path: $0) } ?? Signer(apple: false, id: g.client, team: "app not found")
        if !s.apple { red += 1 }
        print("  \(label(s.apple)) \(pad(g.service, 17))"
              + " \(g.client)  (team \(s.team), \(g.db) db)")
        if !s.apple, let path { print("         \(path)") }
    }
    for db in unreadable {
        print("  note: \(db) privacy database not readable (give your terminal Full Disk Access to include it)")
    }
    print("== \(red == 0 ? "all GREEN" : "\(red) RED: not signed by Apple; confirm you installed and approved it")")
    return red == 0 ? 0 : 1
}

// ---- mouse/trackpad settings (-m) ----
// Three layers hold each setting: the saved preferences (what System Settings wrote), and
// the driver's live copy (MultitouchPreferences on each device, what the hardware uses).
// They can disagree, e.g. after a reconnect; that's what this mode is for.

func registryEntries(_ cls: String) -> [[String: Any]] {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { return [] }
    defer { IOObjectRelease(it) }
    var out: [[String: Any]] = []
    while case let e = IOIteratorNext(it), e != 0 {
        var props: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(e, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
           let d = props?.takeRetainedValue() as? [String: Any] { out.append(d) }
        IOObjectRelease(e)
    }
    return out
}

func savedPrefs(_ domain: CFString, host: CFString = kCFPreferencesAnyHost) -> [String: Any] {
    guard let keys = CFPreferencesCopyKeyList(domain, kCFPreferencesCurrentUser, host) as? [String] else { return [:] }
    return CFPreferencesCopyMultiple(keys as CFArray, domain, kCFPreferencesCurrentUser, host) as? [String: Any] ?? [:]
}

func fmt(_ v: Any?) -> String {
    guard let v else { return "(unset)" }
    if let n = v as? NSNumber { return n.stringValue }  // CF booleans print as 1/0, same as defaults
    return "\(v)"
}

func mouseReport() -> Int32 {
    let mouseDomains = ["com.apple.AppleMultitouchMouse", "com.apple.driver.AppleBluetoothMultitouch.mouse"]
    let padDomains = ["com.apple.AppleMultitouchTrackpad", "com.apple.driver.AppleBluetoothMultitouch.trackpad"]
    let saved = Dictionary(uniqueKeysWithValues: (mouseDomains + padDomains).map { ($0, savedPrefs($0 as CFString)) })
    let devices = registryEntries("AppleMultitouchDevice")
        .sorted { fmt($0["Product"]) < fmt($1["Product"]) }
    var problems = 0

    let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime])
    print("# mouse/trackpad state, captured \(stamp); '#' lines are volatile (diff -I '^#' skips them)")
    for b in registryEntries("AppleDeviceManagementHIDEventService") where b["BatteryPercent"] != nil {
        print("# battery: \(fmt(b["Product"])) \(fmt(b["BatteryPercent"]))%")
    }
    for d in devices {
        print("# [\(fmt(d["Product"]))] ResetCount=\(fmt(d["ResetCount"])) CriticalErrors=\(fmt(d["Critical Errors"]))")
    }

    print("== saved preferences")
    for domain in mouseDomains + padDomains {
        for (k, v) in saved[domain]!.sorted(by: { $0.key < $1.key }) { print("\(domain): \(k) = \(fmt(v))") }
    }
    let host = savedPrefs(kCFPreferencesAnyApplication, host: kCFPreferencesCurrentHost)
    for (k, v) in host.sorted(by: { $0.key < $1.key }) where k.lowercased().contains("mouse") || k.lowercased().contains("trackpad") {
        print("currentHost global: \(k) = \(fmt(v))")
    }

    print("== live driver settings (per connected device)")
    for d in devices {
        let name = "[\(fmt(d["Product"]))] (\(fmt(d["Transport"])), firmware \(fmt(d["VersionNumber"])))"
        let mp = d["MultitouchPreferences"] as? [String: Any] ?? [:]
        for (k, v) in mp.sorted(by: { $0.key < $1.key }) { print("\(name): \(k) = \(fmt(v))") }
    }

    print("== right-click check")
    for d in devices {
        let mp = d["MultitouchPreferences"] as? [String: Any] ?? [:]
        let name = fmt(d["Product"])
        // mice: MouseButtonMode TwoButton = right side clicks; trackpads: TrackpadRightClick 1 = two-finger click
        let (key, want, domains) = mp["MouseButtonMode"] != nil
            ? ("MouseButtonMode", "TwoButton", mouseDomains) : ("TrackpadRightClick", "1", padDomains)
        let live = fmt(mp[key])
        let savedVals = Set(domains.map { fmt(saved[$0]?[key]) }).subtracting(["(unset)"])
        let agree = savedVals.isEmpty || savedVals == [live]
        let ok = live == want && agree
        if !ok { problems += 1 }
        let why = live != want ? "right-click OFF in the driver" : agree ? "right-click on" : "saved and live DISAGREE"
        print("\(label(ok)) \(name): \(why) (\(key): live=\(live), saved=\(savedVals.sorted().joined(separator: ",")))")
    }
    if devices.isEmpty { print("  no multitouch devices found") }
    return problems == 0 ? 0 : 1
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case nil:
    snapshot()
case "-p":
    probe(Double(args.dropFirst().first ?? "15") ?? 15)
case "-k":
    exit(keyboardReport())
case "-m":
    exit(mouseReport())
default:
    print("usage: input-state.swift [-p [SECONDS] | -k | -m]"); exit(2)
}
