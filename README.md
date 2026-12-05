# Audio Hub — DMS widget

Bar widget + popout for Bluetooth audio on DankMaterialShell:

- switch outputs (any PipeWire sink: Bluetooth, HDMI, speakers)
- connect / disconnect paired Bluetooth audio devices
- per-device modes: **Hi-Fi** (A2DP/LDAC), **Low latency** (LE Audio `bap-sink`),
  **Game + mic** (LE Audio `bap-duplex`), **Headset** (HFP). Switching between
  Classic and LE reconnects the device automatically (~5 s gap).
- noise control: **ANC / Ambient (with level) / Off**
  - Sony (WH-/WF-1000XM…) via `sonyctl` from `sony-device-center`
  - Galaxy Buds via `earbuds`
- bar pill shows the active device, battery and noise mode
- right-click the pill (or the Control Center tile) to cycle ANC → Ambient → Off

## Install

```bash
# dependencies
sudo pacman -S --needed jq bluez-utils
paru -S sony-device-center      # Sony noise control
paru -S earbuds                 # Galaxy Buds noise control (optional)
systemctl --user enable --now sonyd   # keeps sonyctl fast

# link the plugin into DMS (DMS 2.x plugin folder)
ln -s "$PWD" ~/.config/dms/plugins/audioHub
dms restart
```

Then enable **Audio Hub** in Settings → Plugins and add it to the bar
(and Control Center if you like).

## Test the backend first

```bash
~/.config/dms/plugins/audioHub/bin/audio-hub status | jq
~/.config/dms/plugins/audioHub/bin/audio-hub noise-get 58:18:62:FD:82:B3
~/.config/dms/plugins/audioHub/bin/audio-hub set-mode 58:18:62:FD:82:B3 lowlat
```

`audio-hub --help` lists every command. You can also bind them in niri, e.g.

```kdl
Mod+F1 { spawn "/home/sabin/.config/dms/plugins/audioHub/bin/audio-hub" "set-mode" "58:18:62:FD:82:B3" "hifi"; }
```

## Notes

- Device type is detected by name (Sony / Galaxy Buds). Other devices still get
  connect, output and mode switching, just no noise control.
- Mode chips only appear for links the device has paired: LE modes need the
  device paired over LE (`LE.Paired: yes` in `bluetoothctl info`).
- Logs: `journalctl --user -f | grep -i audiohub` or run DMS from a terminal.

## Development

```bash
# IDE support: link into the dux-shell checkout and open VSCode in its quickshell/ folder
ln -s /mnt/data/PersonalProjects/DankMaterialShellAudioHub/audioHub ~/extras/dux-shell/quickshell/dms-plugins/audioHub

# reload after editing (new files need `dms restart`)
dms ipc call plugins reload audioHub
dms ipc call plugins status audioHub
```
