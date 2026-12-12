# Findings

What we learned while building and debugging Audio Hub, with the evidence, so nobody has to
work it out again. Tested on Arch with a Sony WH-1000XM6 and Galaxy Buds2 Pro, BlueZ 5.88,
PipeWire 1.6.12, DMS 2.1.2, `sony-device-center` 0.1.6 and `earbuds` 0.1.9 (December 2026).

## Sony headsets and `sonyd`

### The `earbuds` daemon kills `sonyd`'s control channel
- Every `earbuds` CLI call starts a background daemon (`earbuds -d --no-fork -q`) that keeps
  running afterwards.
- While it runs, `sonyd`'s control channel to the XM6 dies 25 to 30 s after every `sonyd`
  start. The headset stays connected, but every command fails with "Timeout waiting for ACK".
- Evidence: with `earbuds -k` run, `sonyd`'s features stayed `valid` (refreshed every ~6 s) for
  the whole 90+ s watch. With the daemon running they went `stale` within 30 s, even with the
  plugin not polling at all.
- **Fix:** the backend only calls `earbuds` for a *connected* Galaxy device. If you use both
  brands, run `earbuds -k` after using the Buds.

### Why switching ANC once took 12 seconds
A dead control channel gives this chain: `sonyctl anc on` waits 2 s and fails, then the backend
restarts `sonyd` (stopping it takes about 3 s), waits for the headset to answer, and retries.

### Read state from `sonyd`'s snapshot, don't query the headset
- `sonyd` answers a JSON request on its socket
  (`$XDG_RUNTIME_DIR/sony-device-center.sock`; send `{"version":1,"id":1,"method":"snapshot"}`
  followed by a newline). The reply has the noise mode, ambient level, EQ preset, DSEE, battery,
  and a freshness record per feature (`valid` / `stale` / `unknown`, last error, last success).
- `sonyd` refreshes these from the headset by itself about every 6 s, so reading the snapshot
  costs about 55 ms and sends nothing to the headset.
- `sonyctl info` and `sonyctl eq get` make `sonyd` query the headset. Polled every few seconds,
  they collide with `sonyd`'s own refresh.
- The snapshot tells us the channel's health: `connected: false` means "down", and a feature
  that is `stale` with a timeout error means "dead". `noise-get` reports this as `channel`.

### `sonyd` is slow to notice a headset coming back
- After the headset has been off for a while (auto power-off after ~15 minutes idle, or turned
  off), `sonyd` backs off to retrying every 30 s. In one case the headset reconnected at
  22:16:41 and `sonyd` only at 22:17:12.
- `sonyd` has no "reconnect now" request (`sonyctl --help` and the socket offer none), so a
  restart is the only way to skip the wait.
- **Fix:** the daemon restarts `sonyd` when a Sony headset has been connected for 8 s and
  `sonyd` still isn't, or when the channel has looked dead for 15 s. It does this at most
  every 45 s.
- **Right after `sonyd` connects, its snapshot still shows the previous session's `stale`
  errors** until its first refresh (a few seconds). The first version of the automatic restart
  took that for a dead channel and restarted a healthy `sonyd` 6 s after it connected
  (23:34:20). That caused a disconnect, and the user's next click timed out. That's why
  "dead" now has to last 15 s.

### Other `sonyd` / `sonyctl` behaviour
- When `sonyd` isn't running, `sonyctl` opens its own "direct session", which then blocks
  `sonyd` from connecting. The backend never runs `sonyctl` while `sonyd` is down.
- The control channel (RFCOMM, found by SDP; channel 9 on the XM6) takes one client at a time.
  That's why `power-off` stops `sonyd` around `bin/sony-power-off`.
- `sonyctl` can't choose a device: it acts on whichever headset `sonyd` is talking to.
- Once, right after a restart, `sonyd` stopped answering requests ("Timed out waiting for
  daemon") for about 30 s, then recovered by itself.

## Wear detection and play/pause from the headset
- **`mpris-proxy` is needed** (part of BlueZ; `systemctl --user enable --now mpris-proxy`). It
  tells the headset over AVRCP what's playing on the PC. Phones do this by themselves.
- Without it, the XM6 only paused when taken off after play/pause had been pressed on its touch
  panel once (so the headset knew music was playing). With it, taking them off pauses right away.
- Before `mpris-proxy`, BlueZ had no media player registered for the XM6, even though music
  was playing.
- The headset's buttons still arrive as media keys (`WH-1000XM6 (AVRCP)` input device, handled
  by niri + `playerctld`). A tap toggles once; with `mpris-proxy` running there is no double toggle.
- Resume rules, the same as on a phone:

  | Paused by | Then | Resumes? |
  |---|---|---|
  | Taking them off | Putting them back on | Yes |
  | Touch panel | Putting them back on | No |
  | Taking them off | Touch panel | No (same on the phone) |
- **Unexplained:** once, even touch play/pause sent nothing to the PC; next/prev still worked.
  Turning the headset off and on fixed it. It happened after a lot of `sonyd` restarts and the
  `earbuds` daemon breaking the channel, but we couldn't prove the cause. If it comes back,
  note what happened just before.

### Ruled out
- `sonyd` itself: play/pause worked with `sonyd` connected, and stayed broken with it stopped.
- The phone (multipoint): it was disconnected.
- WirePlumber's `bluez5.dummy-avrcp-player = false`: the dummy player (`/media_player0`)
  stayed registered, and nothing changed.
- The 5 December system update (PipeWire 1.6.11 → 1.6.12, kernel 7.3.5 → 7.3.6, new
  `linux-firmware`): everything works on it once `mpris-proxy` runs.

## BlueZ, PipeWire and WirePlumber
- **Disconnect doesn't stick for LE-bonded devices.** BlueZ reconnects them about 0.5 s after a
  local disconnect. `btmon` shows the PC sending Create Connection, and D-Bus shows no program
  asking for it. Turning the headset off, or removing the LE pairing, avoids it. Middle-click is
  connect-only because of this.
- **Headset (HFP) mode can't be restored on reconnect:** WirePlumber's Bluetooth autoswitch
  moves the device back to A2DP whenever nothing uses the mic.
- **The PipeWire card index changes on every reconnect.** The plugin uses it (`cardId`) to
  spot reconnects that happen between two polls. Right after connecting, BlueZ reports the
  device as connected before PipeWire has a card, so that state counts as not connected yet.
- **One `busctl` call for all devices.** `GetManagedObjects` on `org.bluez` returns every
  device with battery and per-bearer state. That made `status` 23 ms instead of 119 ms
  (which used `bluetoothctl info` per device).
- **LE Audio pairing** only works from `bluetoothctl` (`scan le`, `bearer <MAC> le`, `pair`). The
  DMS Bluetooth menu pairs Classic only.
- **The XM6's LE link sometimes won't stay up** (seen at 23:37 on 5 December). The headset
  advertises LE Audio, and `Bearer.LE1.Connect` gets a link, but it drops within seconds
  without the BAP profiles showing up. Classic keeps working. Switching to Low latency then
  failed, and the fallback chain took ~40 s and cut the Classic audio once. It also left
  `PreferredBearer` set to `le`. `set-mode` now never drops Classic for an LE mode, puts the
  old bearer preference back on failure, and tells you to power-cycle or re-pair over LE.
  Re-pairing over LE fixed the same thing earlier in testing. Cause unknown.
- A failing LE pairing (seen with the Buds2 Pro) makes BlueZ retry in a loop, and that loop
  blocked the XM6's LE link.

## Galaxy Buds
- `earbuds` 0.1.9 is written for the older Buds (Buds, Buds+, Buds Live). With the **Buds2 Pro**
  it misreads them as Buds Live and crashes, so noise control and per-bud battery don't work.
- Its background daemon breaks Sony controls (see above).

## Sony power-off
- `sonyctl` has no power-off. `bin/sony-power-off` speaks the protocol directly, as
  Gadgetbridge does.
- It finds the RFCOMM channel by SDP: UUID `956C7B26-…` (v2), else `96CC203E-…` (v1).
- Messages are framed `3e … checksum 3c`, with escaping.
- It sends init `00 00`, then the power-off command: `24 03 01` (v2) or `22 00 01` (v1).
  A 4-byte reply to init means v1.

## DMS 2.1.2
These are in CLAUDE.md too:
- `PluginService.globalVars` is one object, so a binding that reads `getGlobalVar` re-runs on
  *every* global change. Assign values in `onGlobalVarChanged` instead.
- `DDropdown` with `showLabel: false` hides the selected value.
- `plugin_settings.json` isn't re-read when edited outside DMS.
- A widget is created once per bar, so anything that must run once (polling, IPC, toasts,
  restore) lives in the daemon component.

## Still open
- The automatic `sonyd` restart hasn't been timed after the headset comes back from
  auto power-off.
- The "touch panel sends nothing" state: cause unknown, fixed by power-cycling the headset.
- Sony models other than the WH-1000XM6 are untested (EQ preset list, power-off).
