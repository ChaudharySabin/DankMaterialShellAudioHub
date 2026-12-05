# Audio Hub — DMS plugin

Bar widget, popout, settings page and keybinds for Bluetooth audio on DankMaterialShell (DMS 2.x).

## Features

**Devices and outputs**
- switch outputs (any PipeWire sink: Bluetooth, HDMI, speakers) and the input (microphone), with mute
- connect / disconnect paired Bluetooth audio devices; a volume slider per connected device
- **favourite device**: star it in the popout, then toggle it with one click, middle-click or a keybind
- shows battery and codec (LDAC, AAC, LC3…)
- **turn off** Sony headsets from the popout or a keybind

**Modes**
- **Hi-Fi** (A2DP, prefers LDAC), **Low latency** (LE Audio `bap-sink`), **Game + mic**
  (LE Audio `bap-duplex`), **Headset** (HFP, prefers mSBC)
- switching between Classic and LE asks the device for the other link first, so it usually
  takes 2–5 s instead of a full reconnect; the card shows progress while it runs
- **remembers the last mode** per device and switches back to it when the device reconnects
  (not Headset: WirePlumber switches that back to A2DP whenever nothing uses the mic)
- LE Audio can be turned off per device (Settings), for devices whose LE pairing is broken

**Noise control and sound**
- **ANC / Ambient (with level) / Off**
  - Sony (WH-/WF-1000XM…) via `sonyctl` from `sony-device-center`, plus **EQ presets** and **DSEE**
  - Galaxy Buds via `earbuds` (also left / right / case battery). Note: `earbuds` 0.1.9 does not
    support the Buds2 Pro (it crashes), so for those only connect, modes and battery work.
- low battery toast at a chosen level and again at 5%

## Bar pill

| Input | Action |
|---|---|
| Left click | open the popout, or toggle the favourite (Settings → Left click) |
| Middle click | the other of the two |
| Right click | cycle ANC → Ambient → Off on the active device |
| Scroll | next / previous output |

## Keybinds

Everything goes through DMS IPC, so it works from niri binds:

```bash
dms ipc call audioHub toggleFavorite
dms ipc call audioHub toggle <device>        # name, part of the name, MAC, "favorite" or "active"
dms ipc call audioHub connect <device>       # switches output to it if already connected
dms ipc call audioHub disconnect <device>
dms ipc call audioHub powerOff <device>      # Sony only
dms ipc call audioHub output next|prev|<device>
dms ipc call audioHub mode hifi|lowlat|lowlat_mic|call    # active device
dms ipc call audioHub noise anc|ambient|off|cycle         # active device
dms ipc call audioHub status
```

```kdl
Mod+F1 { spawn "dms" "ipc" "call" "audioHub" "toggleFavorite"; }
Mod+F2 { spawn "dms" "ipc" "call" "audioHub" "output" "next"; }
Mod+F3 { spawn "dms" "ipc" "call" "audioHub" "noise" "cycle"; }
```

## Install

```bash
# dependencies
sudo pacman -S --needed jq bluez-utils python
paru -S sony-device-center      # Sony noise control, EQ, DSEE
paru -S earbuds                 # Galaxy Buds noise control (optional)
systemctl --user enable --now sonyd   # keeps sonyctl fast

# link the plugin into DMS (DMS 2.x plugin folder)
ln -s "$PWD" ~/.config/dms/plugins/audioHub
dms restart
```

Then enable **Audio Hub** in Settings → Plugins, add it to the bar (and Control Center if you
like), and look at its settings page.

## Test the backend first

```bash
bin/audio-hub status | jq
bin/audio-hub noise-get <MAC>
bin/audio-hub set-mode <MAC> lowlat
```

`bin/audio-hub --help` lists every command.

## Notes

- Device type is detected by name (Sony / Galaxy Buds). Other devices still get connect, output,
  volume and mode switching, just no noise control.
- Mode chips only appear for links the device has paired: LE modes need the device paired over LE
  (`LE.Paired: yes` in `bluetoothctl info`). New LE pairings have to be done in `bluetoothctl`.
- Turning a Sony headset off talks to it directly (`bin/sony-power-off`, protocol from
  Gadgetbridge), because `sonyctl` can't. `sonyd` is stopped for that moment and started again.
- If Sony commands time out after many reconnects, the backend restarts `sonyd` and retries once.
- Logs: `journalctl --user -f | grep -i audiohub` or run DMS from a terminal.

## Development

```bash
# IDE support: link into the dux-shell checkout and open VSCode in its quickshell/ folder
ln -s /mnt/data/PersonalProjects/DankMaterialShellAudioHub ~/extras/dux-shell/quickshell/dms-plugins/audioHub

# reload after editing (new files need `dms restart`)
dms ipc call plugins reload audioHub
dms ipc call plugins status audioHub
```
