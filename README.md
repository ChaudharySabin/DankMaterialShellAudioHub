# Audio Hub — DMS plugin

Bar widget, popout, settings page and keybinds for Bluetooth audio on DankMaterialShell (DMS 2.1+).

## What works with what

### Any Bluetooth headset or speaker
- switch outputs (any PipeWire sink: Bluetooth, HDMI, speakers) and the input, with mute
- connect / disconnect paired Bluetooth audio devices; volume slider per device
- **favourite device**: star it in the popout, middle-click the bar icon to connect it
- **Hi-Fi** (A2DP, prefers LDAC) and **Headset** (HFP, prefers mSBC) modes
- battery and codec (LDAC, AAC, SBC, LC3…) where the device reports them
- remembers each device's last mode and switches back to it when it reconnects
- low battery toast at a level you choose, and again at 5%
- keybinds for all of the above

### LE Audio headsets (extra modes)
- **Low latency** (LE Audio `bap-sink`) and **Game + mic** (`bap-duplex`)
- Needs: an LE Audio headset, an adapter that supports it, BlueZ with LE Audio enabled
  (`Experimental = true` and `KernelExperimental = true` in `/etc/bluetooth/main.conf`),
  and the device paired over LE (see below). Without that these modes just don't appear.
- Switching between Classic and LE asks the device for the other link first, so it usually takes
  2–5 s; the card shows progress while it runs.
- LE Audio can be turned off per device in Settings (for devices whose LE pairing is broken).

### Sony headsets (WH-/WF-1000XM…, LinkBuds, ULT Wear, WH-CH…)
Needs [`sony-device-center`](https://github.com/marconvcm/sony-device-center) (`sonyctl` + the `sonyd` daemon).
- **ANC / Ambient (with level) / Off**, **EQ presets**, **DSEE**
- **Turn off** from the popout or a keybind (`bin/sony-power-off`, protocol from Gadgetbridge).
  Tested on the WH-1000XM6; other models using Sony's newer protocol should work but are untested.
- `sonyctl` can't pick a device, so with two Sony devices connected at once the controls act on
  whichever one `sonyd` is talking to.
- The EQ preset list is the WH-1000XM6's; other models may not have all of them.

### Samsung Galaxy Buds — limited
Noise control and left / right / case battery use the `earbuds` CLI, which was written for the
**older models** (Buds, Buds+, Buds Live).
- **Galaxy Buds2 Pro: does not work.** Tested with `earbuds` 0.1.9: it misreads them as Buds Live
  and crashes. Newer models are probably the same.
- Without it, Galaxy Buds still get everything in "Any Bluetooth headset" above; the noise
  buttons just stay empty.

Device type is detected from the name, so a renamed device loses its brand-specific controls
(everything else keeps working).

## Bar icon

| Input | Action |
|---|---|
| Left click | open the popout, or connect / disconnect the favourite (Settings → Left click) |
| Middle click | connect the favourite, or make it the output if it's already connected |
| Right click | cycle ANC → Ambient → Off on the active device |
| Scroll | next / previous output |

With left click set to the favourite, open the popout from the Control Center tile or with
`dms ipc call widget toggle audioHub`.

## Keybinds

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

niri example:

```kdl
Mod+F1 { spawn "dms" "ipc" "call" "audioHub" "toggleFavorite"; }
Mod+F2 { spawn "dms" "ipc" "call" "audioHub" "output" "next"; }
Mod+F3 { spawn "dms" "ipc" "call" "audioHub" "noise" "cycle"; }
```

## Install

Requirements (any distro): DMS 2.1+, PipeWire with its PulseAudio server (`pactl`), WirePlumber,
BlueZ (`bluetoothctl`), systemd (`busctl`), `jq`. Optional: `python3` (Sony power off),
`sony-device-center`, `earbuds`.

```bash
# Arch
sudo pacman -S --needed jq bluez-utils pipewire-pulse python
paru -S sony-device-center          # Sony controls (optional)
paru -S earbuds                     # older Galaxy Buds (optional)
systemctl --user enable --now sonyd # if you installed sony-device-center

# Other distros: install jq, bluez and PipeWire's PulseAudio server
# (pipewire-pulseaudio / pipewire-pulse); sony-device-center and earbuds
# have to be built from source.

# link the plugin into DMS
git clone <this repo> ~/src/audio-hub
ln -s ~/src/audio-hub ~/.config/dms/plugins/audioHub
dms restart
```

Then enable **Audio Hub** in Settings → Plugins, add it to the bar (and Control Center if you
like), and look at its settings page.

### Pairing over LE (for Low latency / Game + mic)

The DMS Bluetooth menu only pairs Classic Bluetooth. For LE Audio, put the headset in pairing
mode and in `bluetoothctl`:

```
scan le
bearer <MAC> le
pair <MAC>
```

### Wear detection / play-pause from the headset

Headsets like the WH-1000XM6 only pause when you take them off if they know something is
playing. Phones tell them; on Linux that's `mpris-proxy` (part of BlueZ), which isn't running
by default:

```bash
systemctl --user enable --now mpris-proxy
```

Without it, take-off-to-pause only works after you've pressed play/pause on the headset once.

## Known issues

- **Disconnect doesn't stick for LE-paired devices.** After a disconnect, BlueZ reconnects a
  device it has an LE pairing with within a second (seen with `btmon` and on D-Bus: no program
  asks for it, `bluetoothd` does it on its own). That's why middle-click only connects. Turning a
  Sony headset off works; removing the LE pairing also makes disconnect work again, but loses the
  LE Audio modes.
- **Headset mode isn't restored on reconnect**: WirePlumber's Bluetooth autoswitch puts the device
  back on A2DP whenever nothing is using the mic, so restoring it would be undone right away.
- **`earbuds` breaks Sony controls.** Every `earbuds` call starts its background daemon, and while
  it runs, `sonyd`'s control channel to a Sony headset dies within seconds (commands then fail
  with "Timeout waiting for ACK"). The plugin only calls `earbuds` for a connected Galaxy device;
  if you use both brands, stop it with `earbuds -k` when you switch back to the Sony.
- **`sonyd` is slow to notice a Sony headset coming back.** After the headset has been off for a
  while (e.g. auto power-off), `sonyd` only retries every 30 s, and after some reconnects its
  control channel comes up dead (every command times out). The daemon spots both and restarts
  `sonyd` (at most every 45 s), so the controls work within about 15 s of the headset connecting.
- If a Sony headset's buttons or wear detection stop reaching the PC, turn the headset off and on.

## How it works

- `bin/audio-hub` — bash backend that does all the system work (`bluetoothctl`, `busctl`, `pactl`,
  `sonyctl`, `earbuds`) and prints JSON. `bin/audio-hub --help` lists every command.
- `AudioHubDaemon.qml` — runs once and is the only thing that polls: status every 6 s (every 2 s
  while a popout is open or an action runs), noise state every 3 s (1.5 s with a popout open; served from `sonyd`'s cache, so it doesn't touch the headset). Also IPC, mode restore and
  battery toasts.
- `AudioHubWidget.qml` — bar icon, popout and Control Center tile (one per bar). Shows what the
  daemon shares and runs actions.
- `AudioHubSettings.qml` — settings page.

```bash
bin/audio-hub status | jq      # what the widget sees
```

Logs: `journalctl --user -f | grep -i audiohub`, or run DMS from a terminal.

Background, evidence and open questions: [docs/FINDINGS.md](docs/FINDINGS.md).

## Development

```bash
# IDE support: link into a DMS checkout and open its quickshell/ folder
ln -s "$PWD" ~/path/to/dms/quickshell/dms-plugins/audioHub

# reload after editing (new files need `dms restart`)
dms ipc call plugins reload audioHub
dms ipc call plugins status audioHub
```
