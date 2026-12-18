# Clicks do nothing, keyboard still works (macOS)

A recurring problem on this Mac: the keyboard still moves around the UI (Cmd-Tab,
typing, Terminal), but mouse and trackpad clicks do nothing. This file is the
runbook and the incident log. The tool is [`input-state.swift`](input-state.swift).

- Every click dead: see [Runbook](#runbook-do-this-while-its-broken)
- Right-clicks dead: see [If right-clicks stop working again](#if-right-clicks-stop-working-again)
- Who's reading the keyboard: see [`-k`](#whos-listening-to-the-keyboard--k)

## Before it happens: one-time setup

The probe (`-p`) needs **Input Monitoring** for the terminal app you run it from.
Turn it on now, while the mouse works: System Settings > Privacy & Security >
Input Monitoring > Terminal (then quit and reopen Terminal).

```shell
open 'x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent'
```

Without it, macOS creates the probe's event tap but leaves it **disabled**, so it
would receive nothing at all. That looks exactly like "no events", which is why the
script now refuses and exits 3. Found 2026-12-07: Terminal was explicitly *denied*
Input Monitoring, and every probe reported "NO mouse events received" however much
the user moved and clicked.

Trade-off: with this on, any program run from Terminal can read the keyboard. If
you'd rather not leave it on, turn it on only while investigating. `-k` lists Terminal
as GREEN (Apple-signed) once it's granted.

### Healthy baseline (2026-12-07, clicks working)

What a working system looks like, for comparison during an incident:

```
  leftDown at (1696, 653) clickState=1 sourcePID=0
  leftUp at (1696, 653) clickState=1 sourcePID=0
  leftDown at (1696, 653) clickState=2 sourcePID=0     <- double-click
  leftUp at (1696, 653) clickState=2 sourcePID=0
  leftDown at (1679, 634) clickState=1 sourcePID=0
  leftDragged at (1679, 634) clickState=1 sourcePID=0  <- finger jitter mid-press, normal
  leftUp at (1679, 634) clickState=1 sourcePID=0
== totals: leftDown=19 leftDragged=40 leftUp=18 moved=323
```

- Every `leftDown` pairs with a `leftUp`. One unmatched down at the end is a click
  that was still held when the probe stopped.
- `sourcePID=0` means the event came from hardware. A non-zero pid is software
  posting synthetic clicks; look up that pid.
- A `leftDown` with no `leftUp` for a long stretch, followed by only `leftDragged`,
  is a stuck button. Compare with the snapshot's `button held`.

## Runbook: do this *while it's broken*

The most useful data only exists while the problem is happening. Use the keyboard
to get to Terminal (Cmd-Space, "Terminal") and work through these in order.

0. **Is the mouse even connected?** Note whether the pointer moves when you move
   the mouse, then run `hidutil list | grep -E 'Mouse|Trackpad'`. If the mouse
   you're using isn't listed, it's a connection problem, not a click problem:
   turn the other Bluetooth pointing devices off and turn the mouse off and on.
1. **Snapshot:** `scripts/input-state.swift`
   - `button held: true` means a pointing device is stuck "pressed". Go to step 2.
   - An `ACTIVE(can block) ... mouse=yes` tap you don't recognize means that
     process can swallow clicks. Note the pid and name, then `kill` it to test.
   - A high-layer window with `alpha=0`, or one covering the whole screen,
     can be an invisible overlay eating clicks. Quit the app that owns it.
2. **Stuck device:** press firmly and release on *every* pointing device. Then
   turn off the Bluetooth Magic Trackpad or mouse with the switch on its back.
   macOS has one shared button state, so a stuck device blocks clicks from all
   the others too. Clicking a different trackpad won't release it.
3. **Probe:** `scripts/input-state.swift -p 20` (needs the one-time setup above; exits 3 if it's missing). Move the pointer and click
   while it runs (a left click, a firm press, a right-click). Then read the totals line:
   - **No events at all:** nothing reaches the login session, so the problem is
     at the driver level. Go to step 4.
   - **Moves but no down/up:** the pointer works but clicks are lost before they
     reach the session. Suspect the click hardware (Force Touch: the click is a
     pressure sensor, not a button) or its settings. Go to step 4.
   - **Down/up events arrive:** clicks reach WindowServer but apps don't respond.
     Go to step 5.
4. **Driver / click hardware:**
   - Turn Force Click off and on (System Settings > Trackpad), and Tap to Click.
   - Check `defaults read com.apple.AppleMultitouchTrackpad` for odd values
     (`ForceSuppressed`, `FirstClickThreshold`, `ActuationStrength`).
   - A reboot clears it. Before rebooting, record what the probe showed.
5. **Delivery to apps (WindowServer):**
   - `killall Dock`. This restarts the Dock, Mission Control and Spaces, and is harmless.
   - Leave any Stage Manager, Mission Control or full-screen state with Esc,
     Ctrl-Up or Ctrl-Down.
   - Log out and back in. This restarts WindowServer for the session.
6. **Every time:** add an entry to the incident log below, with what the snapshot
   and probe showed and what fixed it. A pattern across incidents is how this
   gets solved.

## Who's listening to the keyboard (`-k`)

`scripts/input-state.swift -k` lists two things:

- **Live listeners:** processes with an event tap on key events right now. The
  `keystrokes` column means the process sees what you type; `modifiers only` means
  it only sees Shift, Cmd and the like.
- **Granted apps:** apps allowed **Input Monitoring** or **Accessibility** in
  System Settings > Privacy & Security. These can read keys through the low-level
  input interface without ever showing up as an event tap, so a tap list alone
  isn't enough.

GREEN means the code passes the `anchor apple` signature requirement, so it was signed by
Apple itself. A process *named* Siri that isn't Apple-signed shows RED. RED is
not proof of a keylogger: it means "not Apple, confirm you installed and want it".
To revoke access, turn the app off under Privacy & Security > Input Monitoring or
Accessibility.

The per-user privacy database usually needs **Full Disk Access** for your terminal
app. Without it the report says so and lists only the system database.

The result on 2026-12-07: four live listeners, all GREEN (Siri, SiriNCService,
ViewBridgeAuxiliary, universalaccessd); one RED grant: Parallels Desktop
(Accessibility). The per-user database couldn't be read.

## If right-clicks stop working again

Right-click on the Magic Mouse has been turned on before and later stopped working
after an unknown time. This section is the place to resume from: work through it in
order and log the result.

**Where the setting lives.** It's stored in three places, and they can drift apart:

| Layer | Where | Right-click on |
|---|---|---|
| Saved preferences | `com.apple.AppleMultitouchMouse`, `com.apple.driver.AppleBluetoothMultitouch.mouse` | `MouseButtonMode = TwoButton` |
| Live driver copy | `MultitouchPreferences` on each `AppleMultitouchDevice` in the I/O Registry | `MouseButtonMode = TwoButton` |
| Trackpads (same pattern) | `com.apple.AppleMultitouchTrackpad`, `...BluetoothMultitouch.trackpad`, driver | `TrackpadRightClick = 1` |

**Known-good baseline (2026-12-07):** `~/.config/admin/runs/2026-12-07/mouse-state.txt`
(private, outside this repo, because it contains device names). It showed Magic Mouse
firmware 785, `MouseButtonMode = TwoButton` and `MouseButtonDivision = 55` in both
saved domains and in the live driver, and `TrackpadRightClick = 1` everywhere for the built-in
trackpad. Both devices were GREEN.

### Steps

1. **Confirm it's really the setting, not your fingers.** Lift every finger off the
   mouse, then click once on the right side, while running:
   `scripts/input-state.swift -p 10`
   - `rightDown ... button=1`: right-click works; if a menu didn't appear, it's
     the app. Stop here.
   - `leftDown ... button=0`: macOS received a left click. Continue. (A finger
     resting on the left side also causes this, which is why step 1 says lift them all.)
2. **Check the setting in every layer:**
   `scripts/input-state.swift -m | tail -5`
   - `GREEN ... right-click on`: settings are fine. Suspect the hardware or the
     Bluetooth connection; turn the mouse off and on and repeat step 1.
   - `RED ... right-click OFF in the driver`: the driver is in one-button mode.
   - `RED ... saved and live DISAGREE`: System Settings says one thing and the
     driver another; usually the driver didn't pick up the setting after a reconnect.
3. **See what changed since it last worked:**
   `diff -I '^#' ~/.config/admin/runs/2026-12-07/mouse-state.txt <(scripts/input-state.swift -m)`
   Save the output to the log. Firmware version changes and devices added or
   removed are clues as well, along with the setting itself. Recent macOS updates
   are worth noting: `softwareupdate --history | head`.
4. **Fix:** System Settings > Mouse > Secondary click: choose another option, then
   **Click on Right Side** again. That writes the setting and pushes it to the driver.
   Alternatively, turn the mouse off and on.
5. **Verify:** `scripts/input-state.swift -m | tail -5` shows GREEN, and step 1
   shows `rightDown button=1`.
6. **Log it** in the incident log below: the date, roughly when right-clicks last worked,
   what steps 1-3 showed, and what fixed it. If the fix holds, save a new baseline:
   `scripts/input-state.swift -m > ~/.config/admin/runs/$(date +%F)/mouse-state.txt`
   (run `mkdir -p` on that directory first).

## What's been ruled out

The snapshot of 2026-12-07, taken while clicks were not working:

| Check | Result |
|---|---|
| Mouse button held (`CGEventSource.buttonState`) | false for left, right and center |
| Modifier keys held | none (`0x100` is a normal always-set bit) |
| Mouse Keys (`com.apple.universalaccess mouseDriver`) | off |
| Drag lock, three-finger drag, tap-to-drag | all off |
| Event taps that can block clicks | none. The 2 active taps (Siri, SiriNCService) are keyboard-only; universalaccessd's mouse tap is listen-only and disabled |
| Invisible overlay windows | none. Only menu bars at layer 24, then normal windows |
| WindowServer | up 6.5 days at 11-20% CPU; no hang, tap or timeout messages in the log over 24h |
| Bluetooth Magic Trackpad | no disconnects in 24h. Turning it off did not help, and the snapshot shows it wasn't stuck pressed |
| Logs around the recovery (40 min) | no errors or faults from WindowServer, universalaccessd, multitouch or IOHID |

## Incident log

### 2026-12-17: typed letters appear seconds late (Siri key taps; fixed by disabling Siri)

- Symptom: typing into some apps (Slack, Grok Build) showed letters only after a few
  seconds. New within a few hours; clicks were fine.
- Finding: the snapshot (no flag) showed the two **active** Siri keyboard taps at
  `latency avg/max=8523281us` (8.5 s), Siri and SiriNCService both. The 2026-12-07
  note below had flagged them as the suspect "if typing ever lags". Other checks
  were clean: memory pressure normal, no swap, all taps Apple-signed (`-k`).
- Red herring: load average ~550, but the CPU was ~48% idle. It came from
  another account logging in plus ~100 Chrome renderer processes, not the lag.
- Fix: Siri off in System Settings, then
  `launchctl disable gui/$UID/com.apple.Siri.agent` and
  `killall Siri SiriNCService`. After a restart: Siri not running and no active key
  taps left (`-k` shows only listen-only Apple taps). Undo: `launchctl enable
  gui/$UID/com.apple.Siri.agent`, then turn Siri on in Settings.
- Side note: macOS 27 has no Apple Intelligence master switch. The
  `CloudSubscriptionFeatures.optIn` flag did not stop its processes; they idle at 0%
  CPU, so they were left running.
- **Next time typing lags:** run `input-state.swift` with no flag and read the
  `latency` column of the ACTIVE taps first.

### 2026-12-07: recovered by itself, cause unknown

- MacBook Pro (MacBookPro18,2), macOS 27.2.1, uptime 6.5 days. The primary
  pointing device is a **Bluetooth Magic Mouse** (used nearly all the time). A
  Magic Trackpad is usually connected but rarely used.
- **The Magic Mouse was not connected** in the 09:45 snapshot; only the built-in
  trackpad and the Magic Trackpad were. In the afternoon the Magic Mouse was connected
  and the Magic Trackpad wasn't. A second, unused "Magic Mouse" is also paired.
- Leading hypothesis: the trackpad "blocked" the mouse at the Bluetooth level (the
  mouse didn't connect while the Magic Trackpad was connected), not with a stuck
  button. Not confirmed: the unified log kept no record of the connections, and
  whether the pointer moved with the mouse wasn't recorded.
- Pressing both trackpads did nothing, and neither did turning the Magic
  Trackpad off. The snapshot (above) ruled out a stuck button, a blocking tap
  and an overlay.
- Clicks on both trackpads came back on their own before the probe (`-p`) was
  run, so we never learned whether clicks were reaching the session.
- A previous incident was believed to be a stuck trackpad. That diagnosis wasn't
  verified, and the 2026-12-07 incident was *not* a stuck button.
- Side observation: the two Siri taps are *active* keyboard taps (they can delay
  or block keys). Their reported latency swung between 0.3 ms and 108 s across
  snapshots. They don't touch mouse events, so they're not a suspect for clicks,
  but they're worth watching if typing ever lags.
- **Next time:** run the probe (runbook step 3) first, before trying fixes,
  because recovery can come at any moment.

### 2026-12-07: right-clicks "flaky" on the Magic Mouse (solved)

- Right-clicks on the right side of the Magic Mouse never registered as right-clicks;
  the probe showed only `leftDown`/`leftUp`. Ctrl-click still opened context
  menus, which hid the problem.
- Cause: `defaults read com.apple.driver.AppleBluetoothMultitouch.mouse MouseButtonMode`
  was `OneButton`, so the whole surface is a left button. Fix: System Settings >
  Mouse > Secondary click > Click on Right Side (`TwoButton`).
  Verified the same day: the probe showed `rightDown`/`rightUp button=1`. A few
  `scroll` events around a right-click are normal (the touch surface sees the
  finger shift).
- Timing hypothesis tested and rejected: a right-click right after a left click
  registers fine. The failures that day were user error.
- Baseline saved with `-m` to `~/.config/admin/runs/2026-12-07/mouse-state.txt`;
  see "If right-clicks stop working again" above.
- Magic Mouse quirk: even in `TwoButton` mode, a right-click only counts when no
  finger is resting on the left side.
- Reading the probe: Ctrl-click arrives as `leftDown button=0 mods=ctrl` by design
  (apps turn it into a context menu). A real right-click is `rightDown button=1`.
- Devices change from day to day: the morning snapshot showed the built-in trackpad and
  a Magic Trackpad; by the afternoon the Magic Mouse was connected and the Magic
  Trackpad wasn't. Check `hidutil list | grep -E 'Mouse|Trackpad'` during each incident.

## Research

Web search (2026-12-07) turned up no confirmed root cause, only general fixes:
restart; turn Tap to Click off and on; turn Force Click off; remove
"cleaner", VPN or antivirus utilities; update macOS. One report says a
wired USB mouse failed the same way, which points at a system-level cause rather
than the trackpad.

- [Apple Community: clicking bug after Monterey 12.6.7](https://discussions.apple.com/thread/255014261)
- [Apple Community: cursor randomly stops clicking (Sonoma 14.3)](https://discussions-jp-prz.apple.com/thread/256050450)
- [Apple Community: intermittently unable to click with the MacBook Pro trackpad](https://discussions-cn-prz.apple.com/thread/256041467)
- [OSXDaily: Tap to Click not working](https://osxdaily.com/2022/04/20/tap-to-click-mac-not-working-fix/)
- [Setapp: MacBook trackpad not working](https://setapp.com/how-to/how-to-fix-macbook-trackpad-not-working)

The useful points don't come from those pages. They come from how macOS input works:
- macOS keeps **one mouse-button state shared by all devices**. A stuck
  device blocks clicks from every other one.
- **Event taps** (`CGEventTap`) let apps such as Karabiner, BetterTouchTool and
  window managers filter input. An active tap that stalls can delay or drop
  clicks. `input-state.swift` lists them.
- Keyboard focus doesn't depend on hit-testing under the pointer, so a WindowServer
  problem with routing clicks to windows can leave the keyboard working.
