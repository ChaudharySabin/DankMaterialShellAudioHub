# Audio Hub — DMS plugin

A DankMaterialShell / Dux Modular Shell (DMS 2.1) bar widget for Bluetooth audio on Arch + niri:
switch outputs, connect devices, switch Hi-Fi / LE Audio modes, and control ANC / ambient sound.

## Layout

- `plugin.json` — manifest (composite: `components.daemon` + `components.widget`, plus `settings`). Plugin id is `audioHub` (must match every `I18n.trFor("audioHub", …)` call).
- `AudioHubWidget.qml` — bar pills, popout, Control Center tile. Created once per bar (3 instances here), so nothing here may run "once": no IPC, toasts or restores.
- `AudioHubDaemon.qml` — created once. **The only poller**: runs `status` (6 s, 2 s while a popout is open or an action runs) and `noise-get` (3 s, 1.5 s with a popout open: `sonyd` answers from its cache, so it's cheap) and publishes the results as `PluginService` global vars `hub` / `noise`. Also the IPC handler (`dms ipc call audioHub …`), remember/restore last mode, low-battery toasts. Widgets talk back through globals `kick` (refresh now), `noiseKick` (`{mac}` or all), `openPopouts` (count), `busy`.
- `AudioHubSettings.qml` — settings page (`PluginSettings`).
- `AudioHub.js` — shared pure helpers (`.pragma library`).
- `bin/audio-hub` — bash backend. **All system work happens here** (bluetoothctl, pactl, sonyctl, earbuds). It prints JSON or a one-line message; non-zero exit = error, and its stdout is shown to the user in a toast.
- `bin/sony-power-off` — Python helper: powers a Sony headset off over its RFCOMM control channel (SDP lookup via libbluetooth, Gadgetbridge framing; V2 payload `24 03 01`, V1 `22 00 01`). `sonyctl` can't do this. The channel takes one client, so `audio-hub power-off` stops `sonyd` around it. Must stay executable.
- `README.md` — user-facing install docs.
- `docs/FINDINGS.md` — what we learned about sonyd, earbuds, BlueZ, wear detection etc., with evidence. Read it before debugging Sony/Bluetooth behaviour, and add to it when you learn something new.

Keep this split: UI in QML, system calls in the script. Don't run shell commands directly from QML.

## Backend (`bin/audio-hub`)

```
audio-hub status                      # JSON {defaultSink, defaultSource, devices[], sinks[], sources[]}; one busctl GetManagedObjects + pactl, no bluetoothctl (it's polled)
audio-hub connect|toggle <MAC> [bredr]
audio-hub disconnect <MAC>
audio-hub set-sink <sink-name>        # also moves playing streams
audio-hub set-source <source-name>
audio-hub set-volume <sink> <0-150>
audio-hub set-mute sink|source <name> [toggle|1|0]
audio-hub set-mode <MAC> hifi|lowlat|lowlat_mic|call
audio-hub noise-get <MAC>             # {"mode": anc|ambient|off|unknown|unsupported, "level": N, "eq"?, "batteries"?, "channel"?: ok|down|dead (Sony)}
audio-hub noise-set <MAC> anc|ambient|off [level]
audio-hub sony-eq <MAC> <preset>
audio-hub sony-dsee <MAC> on|off|auto
audio-hub power-off <MAC>             # Sony only; status shows canPowerOff
audio-hub sony-reset <MAC>            # restart sonyd and wait for the headset; the daemon runs it when noise-get says channel down (>8 s after reconnect) or dead (for >15 s: right after sonyd connects, the snapshot still shows the old session's stale errors)
```

- Modes map to PipeWire card profiles: `hifi` → `a2dp-sink*` (prefers LDAC), `lowlat` → `bap-sink`, `lowlat_mic` → `bap-duplex`, `call` → `headset-head-unit*`.
- If the wanted profile isn't on the card, the script first connects just that service's UUID (fast), then falls back to `bluetoothctl bearer <MAC> le|bredr` + reconnect.
- Each device has `cardId` (PipeWire card index, new on every reconnect); the daemon uses it to spot reconnects that happen between polls.
- Sony `noise-get` reads `sonyd`'s snapshot over its socket (never `sonyctl info`: that makes sonyd query the headset). Galaxy `noise-get` only calls `earbuds` for a connected device: every `earbuds` call starts its daemon, and that daemon kills `sonyd`'s control channel.
- Device type comes from the name (`control_of`): `sony` → `sonyctl` (AUR `sony-device-center`, daemon `sonyd`), `galaxy` → `earbuds` (AUR), else `none`.
- Uses `pactl -f json` + `jq` for parsing. Keep it `bash -n` clean; run `shellcheck -S warning bin/audio-hub` if available.
- The file must stay executable in git (`git update-index --chmod=+x bin/audio-hub`).

Testing without hardware: put fake `bluetoothctl` / `pactl` / `sonyctl` / `earbuds` scripts in a temp dir, prepend it to `PATH`, and run the commands above. Use real output captured from the machine as the fake output.

## QML conventions (DMS 2.1)

- Root is `PluginComponent` (`qs.Modules.Plugins`). Always define both `horizontalBarPill` and `verticalBarPill`.
- Shared widgets come from `qs.DCommon.Widgets` with the new names: `DIcon`, `DButton`, `DIconButton`, `DButtonGroup`, `DSlider`, `DFlickable`. Don't use the deprecated `Dank*` wrappers.
- Pill sizing: `root.iconSize`, `root.textSize`, colors `Theme.widgetIconColor` / `Theme.widgetTextColor`. Popout uses `Theme.*` spacing/colors only, never hardcoded values.
- Run commands with `Proc.runCommand(id, argv, (stdout, exitCode) => …, debounceMs, timeoutMs, root)` — always pass `root` as owner. Use distinct ids per action (`"audioHub.act.<cmd>.<mac>"`), because same-id calls coalesce.
- Widgets never poll the backend: they read `hub` / `noise` from the daemon's globals and call `kick()` after an action. `popoutOpen` is `interactionActive`.
- `DButtonGroup` is controlled: bind `currentIndex` to state and act in `onSelectionChanged: (index, selected) => { if (selected) … }`. It does not set `currentIndex` itself.
- `hub` / `noise` are only reassigned when the daemon publishes a change (it compares with `lastStatus`), so Repeaters don't rebuild every poll. Keep that. Don't bind to `PluginService.getGlobalVar(...)` for big values: `globalVars` is one object, so such bindings re-run on every global change. Assign in `onGlobalVarChanged` instead.
- All user-facing strings: `I18n.trFor("audioHub", "…")` with the literal id.
- Errors: `ToastService.showError(title, message)`.
- The *installed* DMS (2.1.2, source under `/run/user/1000/dms-shell/<hash>/`) is older than the dux-shell checkout: no `pillWheelAction` / `pillMiddleClickAction` (we use our own `PillInput` MouseArea). Check APIs there.
- `DDropdown`: `showLabel: false` also hides the selected value. Leave `text` empty instead for a compact dropdown. Set `currentValue` in `Component.onCompleted` too, not only on change.
- DMS doesn't reload `~/.config/dms/plugin_settings.json` when it's edited outside DMS (only on restart), so test settings via the settings page.

API reference lives in the local DMS checkout: `~/extras/dux-shell/quickshell` (`Modules/Plugins/PluginComponent.qml`, `Common/Theme.qml`, `PLUGINS/` examples, and the shared widgets in the `dux-qml-common` submodule under `DCommon/Widgets`). There is also a plugin-dev guide at `~/extras/dux-shell/.agents/skills/dms-plugin-dev/`. Check the real source before using a property or widget you're unsure of.

## Dev loop

```bash
# the plugin is symlinked into DMS and into the dux-shell checkout (for qmlls)
#   ~/.config/dms/plugins/audioHub -> this repo
#   ~/extras/dux-shell/quickshell/dms-plugins/audioHub -> this repo
dms ipc call plugins reload audioHub     # after editing existing files
dms restart                              # after ADDING a new QML/JS file (Qt caches dir listings)
dms ipc call plugins status audioHub
bin/audio-hub status | jq                # backend on its own
```

## Hardware context (the author's machine)

- Sony WH-1000XM6 `58:18:62:FD:82:B3` — dual mode. Classic (A2DP LDAC, HFP) + LE Audio (LC3: `bap-sink`, `bap-duplex`). When both links are up, all profiles show on one card and switching is instant.
- Galaxy Buds2 Pro `F4:2B:8C:4A:BB:70` — Classic works; its LE pairing has failed authentication before, and that LE retry loop blocked the XM6's LE link. Either re-pair over LE or keep it `bearer … bredr`.
- Adapter: MediaTek, BT 5.3, LE Audio capable. BlueZ has `Experimental`/`KernelExperimental = true`.
- New LE pairings must be done in `bluetoothctl` (`scan le`, `bearer <MAC> le`, `pair`) with the device in pairing mode; pairing from the DMS Bluetooth menu only pairs Classic.
- Media keys are handled by niri binds + `playerctld` (systemd user service); not this plugin's job.
- `mpris-proxy` (BlueZ user service, enabled) tells the headset what's playing over AVRCP. Without it the XM6's take-off-to-pause only works after a touch play/pause.
