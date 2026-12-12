import QtQuick
import Quickshell
import Quickshell.Io
import qs.Common
import qs.Services
import qs.Modules.Plugins
import "AudioHub.js" as Hub

// Runs once (bar widgets are created per bar/screen). Owns everything that must
// not happen several times: polling, IPC, low-battery toasts, remembering/restoring modes.
//
// It is the only thing that polls the backend. Results are shared with the widgets
// through PluginService global vars:
//   "hub"         parsed status JSON           (daemon -> widgets)
//   "noise"       mac -> noise-get result      (daemon -> widgets; widgets write optimistic values)
//   "kick"        "refresh status now"         (widgets -> daemon)
//   "noiseKick"   "refresh noise now" ({mac} or all)  (widgets -> daemon)
//   "openPopouts" number of open popouts: poll faster while > 0
//   "busy"        mac -> running action label  (everyone)
PluginComponent {
    id: root

    readonly property string backend: decodeURIComponent(Qt.resolvedUrl("bin/audio-hub").toString().replace("file://", ""))

    property var hub: ({ "defaultSink": "", "devices": [], "sinks": [], "sources": [] })
    property string lastStatus: ""
    property bool firstPoll: true
    property var prev: ({})        // mac -> { connected, mode, cardId }
    property var warnedAt: ({})    // mac -> battery threshold already warned about
    property var restoring: ({})   // mac -> true while a restore is pending/running
    property var lastBusyAt: ({})  // mac -> last time an action (mode switch, connect…) was running

    // Mode switches make dual-mode headsets drop and reconnect for a moment. That must
    // not look like a fresh connection, or we'd "restore" the mode the user just left.
    function recentlyBusy(mac) {
        const busy = PluginService.getGlobalVar("audioHub", "busy", {});
        return !!busy[mac] || (Date.now() - (lastBusyAt[mac] || 0)) < 20000;
    }

    Connections {
        target: PluginService
        function onGlobalVarChanged(pluginId, varName) {
            if (pluginId !== "audioHub")
                return;
            if (varName === "kick") {
                root.refresh();
            } else if (varName === "noiseKick") {
                const k = PluginService.getGlobalVar("audioHub", "noiseKick", {});
                if (k && k.mac)
                    root.refreshNoise(k.mac);
                else
                    root.refreshAllNoise();
            } else if (varName === "openPopouts") {
                root.fast = PluginService.getGlobalVar("audioHub", "openPopouts", 0) > 0;
            } else if (varName === "busy") {
                // Stamp devices that are busy now and those that just stopped being busy
                const busy = PluginService.getGlobalVar("audioHub", "busy", {});
                const t = Object.assign({}, root.lastBusyAt);
                const now = Date.now();
                Object.keys(busy).concat(root.prevBusy).forEach(mac => t[mac] = now);
                root.prevBusy = Object.keys(busy);
                root.lastBusyAt = t;
                root.anyBusy = Object.keys(busy).length > 0;
            }
        }
    }
    property var prevBusy: []
    property bool fast: false      // a popout is open
    property bool anyBusy: false   // an action is running

    readonly property string favoriteMac: pluginData.favoriteMac || ""
    readonly property var leDisabled: pluginData.leDisabled || []
    readonly property bool restoreMode: pluginData.restoreMode !== false
    readonly property bool batteryWarn: pluginData.batteryWarn !== false
    readonly property int batteryLevel: pluginData.batteryLevel || 20

    // ------------------------------------------------------------ shared state

    function kick() {
        refresh();
    }

    function setBusy(mac, label) {
        const b = Object.assign({}, PluginService.getGlobalVar("audioHub", "busy", {}));
        if (label)
            b[mac] = { "label": label, "since": Date.now() };
        else
            delete b[mac];
        PluginService.setGlobalVar("audioHub", "busy", b);
    }

    function lastModes() {
        return PluginService.loadPluginState("audioHub", "lastModes", {}) || {};
    }

    function saveLastMode(mac, mode) {
        // Headset mode isn't worth restoring: WirePlumber's Bluetooth autoswitch puts the
        // device back on A2DP as soon as nothing is using the mic.
        if (mode === "call")
            return;
        const m = Object.assign({}, lastModes());
        if (m[mac] === mode)
            return;
        m[mac] = mode;
        PluginService.savePluginState("audioHub", "lastModes", m);
    }

    // ------------------------------------------------------------ backend

    function run(id, args, callback, timeoutMs) {
        Proc.runCommand("audioHub.daemon." + id, [backend].concat(args), (stdout, exitCode) => {
            if (callback)
                callback((stdout || "").trim(), exitCode);
        }, 0, timeoutMs || 30000, root);
    }

    // Runs a device action, shows it as busy on every widget, toasts on failure
    function act(mac, label, args, after) {
        setBusy(mac, label);
        run("act." + args[0] + "." + mac, args, (out, code) => {
            setBusy(mac, "");
            if (code !== 0)
                ToastService.showError(I18n.trFor("audioHub", "Audio Hub"), out || label);
            refresh();
            if (after)
                after(code === 0, out);
        }, 60000);
    }

    function refresh() {
        run("status", ["status"], (out, code) => {
            if (code !== 0)
                return;
            if (out !== lastStatus) {
                try {
                    hub = JSON.parse(out);
                    lastStatus = out;
                } catch (e) {
                    console.warn("audioHub daemon: bad status JSON", e);
                    return;
                }
                PluginService.setGlobalVar("audioHub", "hub", hub);   // widgets only update on change
            }
            processStatus();    // every poll: "same mode twice" needs unchanged polls too
        }, 15000);
    }

    // Status is cheap (one D-Bus call + pactl), but there's no need to rush when nobody looks
    Timer {
        interval: root.fast || root.anyBusy ? 2000 : 6000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refresh()
    }

    // Noise state: sonyd (and the earbuds daemon) answer from their own cached state,
    // which the headset keeps up to date when its buttons or another app change it, so
    // this is cheap (~30ms) and doesn't touch the headset. Poll often so the bar follows
    // those changes; also right away when a popout opens or a device connects.
    Timer {
        interval: root.fast ? 1500 : 3000
        running: Hub.connectedDevices(root.hub).some(d => d.control !== "none")
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refreshAllNoise()
    }
    onFastChanged: if (fast) {
        refresh();
        refreshAllNoise();
    }

    function refreshNoise(mac) {
        run("noise." + mac, ["noise-get", mac], (out, code) => {
            let n;
            try {
                n = JSON.parse(out);
            } catch (e) {
                return;
            }
            // Right after sonyd connects, its snapshot still shows the previous session's
            // "stale" errors until its first refresh, so only believe "dead" once it has
            // lasted 15 s. Give sonyd's own reconnect 8 s before calling it "down".
            const now = Date.now();
            const since = (prev[mac] || {}).since || 0;
            if (n.channel === "dead") {
                if (!deadSince[mac])
                    deadSince[mac] = now;
            } else {
                delete deadSince[mac];
            }
            if ((deadSince[mac] && now - deadSince[mac] > 15000) || (n.channel === "down" && since && now - since > 8000))
                resetSony(mac, n.channel);
            const all = Object.assign({}, PluginService.getGlobalVar("audioHub", "noise", {}));
            if (JSON.stringify(all[mac]) === JSON.stringify(n))
                return;
            all[mac] = n;
            PluginService.setGlobalVar("audioHub", "noise", all);
        }, 25000);
    }

    // Restart sonyd in the background (at most every 45 s) when it can't talk to a connected
    // Sony headset, so the user's next click works right away:
    //  - "down": after the headset was off for a while, sonyd only retries every 30 s
    //  - "dead": its control channel sometimes comes up dead after a reconnect, and every
    //    command then times out
    property real lastSonyReset: 0
    property var deadSince: ({})   // mac -> when noise-get first said "dead"
    function resetSony(mac, why) {
        const busy = PluginService.getGlobalVar("audioHub", "busy", {});
        if (busy[mac] || Date.now() - lastSonyReset < 45000)
            return;
        lastSonyReset = Date.now();
        console.info("audioHub: sonyd channel " + why + ", restarting sonyd");
        delete deadSince[mac];
        run("sonyReset", ["sony-reset", mac], () => refreshNoise(mac), 30000);
    }

    function refreshAllNoise() {
        Hub.connectedDevices(hub).forEach(d => {
            if (d.control !== "none")
                refreshNoise(d.mac);
        });
    }

    Component {
        id: delayComp
        Timer {
            property var fn
            repeat: false
            onTriggered: {
                fn();
                destroy();
            }
        }
    }

    function later(ms, fn) {
        delayComp.createObject(root, { "interval": ms, "fn": fn }).start();
    }

    // ------------------------------------------------------------ watching devices

    function processStatus() {
        const next = {};
        (hub.devices || []).forEach(dev => {
            const p = prev[dev.mac] || {};
            // Right after connecting, BlueZ says connected but PipeWire has no card yet.
            // Count that as not connected, so the card showing up is seen as the reconnect.
            const ready = dev.connected && dev.cardId >= 0;
            next[dev.mac] = { "connected": ready, "mode": dev.activeMode, "cardId": dev.cardId, "since": ready ? (p.since || 0) : 0 };
            if (!ready)
                return;

            // Just connected: put it back into the mode it was last used in. Headsets often
            // reconnect within a few seconds, between two polls, so a new PipeWire card
            // (new id) counts as a reconnect too.
            const reconnected = !p.connected || p.cardId !== dev.cardId;
            if (reconnected)
                next[dev.mac].since = Date.now();
            if (reconnected && !firstPoll && restoreMode && !recentlyBusy(dev.mac))
                scheduleRestore(dev.mac);
            if (reconnected && !firstPoll && dev.control !== "none")
                later(3000, () => refreshNoise(dev.mac));

            // Remember the mode once it has been the same for two polls (skips the
            // short-lived profiles a device passes through while switching)
            if (!reconnected && dev.activeMode && dev.activeMode === p.mode && !restoring[dev.mac] && !recentlyBusy(dev.mac))
                saveLastMode(dev.mac, dev.activeMode);

            checkBattery(dev);
        });
        prev = next;
        firstPoll = false;
    }

    function setRestoring(mac, on) {
        const r = Object.assign({}, restoring);
        if (on)
            r[mac] = true;
        else
            delete r[mac];
        restoring = r;
    }

    function scheduleRestore(mac) {
        if (restoring[mac])
            return;
        setRestoring(mac, true);
        // Give the device a moment to settle on its default profile first
        later(4000, () => {
            const dev = (hub.devices || []).find(d => d.mac === mac);
            const saved = lastModes()[mac];
            if (!dev || !dev.connected || !saved || dev.activeMode === saved || !Hub.modeAllowed(dev, saved, leDisabled) || PluginService.getGlobalVar("audioHub", "busy", {})[mac]) {
                setRestoring(mac, false);
                return;
            }
            act(mac, I18n.trFor("audioHub", "Restoring %1…").arg(saved), ["set-mode", mac, saved], () => {
                // keep "restoring" until the next poll has seen the final mode
                later(12000, () => setRestoring(mac, false));
            });
        });
    }

    function checkBattery(dev) {
        if (!batteryWarn || dev.battery < 0)
            return;
        const warned = warnedAt[dev.mac];
        let level = 0;
        if (dev.battery <= 5 && !(warned <= 5))
            level = 5;
        else if (dev.battery <= batteryLevel && warned === undefined)
            level = batteryLevel;

        const w = Object.assign({}, warnedAt);
        if (level > 0) {
            w[dev.mac] = level;
            warnedAt = w;
            const msg = I18n.trFor("audioHub", "%1 battery at %2%").arg(dev.name).arg(dev.battery);
            if (level === 5)
                ToastService.showError(msg);
            else
                ToastService.showWarning(msg);
        } else if (warned !== undefined && dev.battery > batteryLevel + 5) {
            delete w[dev.mac];   // charged again: warn next time it runs low
            warnedAt = w;
        }
    }

    // ------------------------------------------------------------ IPC
    //   dms ipc call audioHub toggle <device>      connect / disconnect (name, part of name or MAC)
    //   dms ipc call audioHub toggleFavorite
    //   dms ipc call audioHub connect <device>
    //   dms ipc call audioHub disconnect <device>
    //   dms ipc call audioHub powerOff <device>     turn the headset off (Sony)
    //   dms ipc call audioHub output <device|next|prev>
    //   dms ipc call audioHub mode <hifi|lowlat|lowlat_mic|call>    (active device)
    //   dms ipc call audioHub noise <anc|ambient|off|cycle>         (active device)
    //   dms ipc call audioHub status

    function connectArgs(dev) {
        const args = ["connect", dev.mac];
        if (leDisabled.indexOf(dev.mac) !== -1)
            args.push("bredr");
        return args;
    }

    function toggleDevice(dev) {
        if (dev.connected)
            act(dev.mac, I18n.trFor("audioHub", "Disconnecting…"), ["disconnect", dev.mac]);
        else
            act(dev.mac, I18n.trFor("audioHub", "Connecting…"), connectArgs(dev));
    }

    IpcHandler {
        target: "audioHub"

        function status(): string {
            const dev = Hub.activeDevice(root.hub);
            return JSON.stringify({
                "active": dev ? dev.name : null,
                "mode": dev ? dev.activeMode : null,
                "codec": dev ? dev.codec : null,
                "battery": dev ? dev.battery : null,
                "output": root.hub.defaultSink,
                "devices": (root.hub.devices || []).map(d => d.name + (d.connected ? " (connected)" : ""))
            });
        }

        function toggle(device: string): string {
            const dev = Hub.findDevice(root.hub, device, root.favoriteMac);
            if (!dev)
                return "no such device: " + device;
            root.toggleDevice(dev);
            return (dev.connected ? "disconnecting " : "connecting ") + dev.name;
        }

        function toggleFavorite(): string {
            if (!root.favoriteMac)
                return "no favourite device set (star one in the Audio Hub popout)";
            return toggle(root.favoriteMac);
        }

        function connect(device: string): string {
            const dev = Hub.findDevice(root.hub, device, root.favoriteMac);
            if (!dev)
                return "no such device: " + device;
            if (dev.connected && dev.sink) {
                root.run("sink", ["set-sink", dev.sink], () => root.refresh(), 10000);
                return "switched to " + dev.name;
            }
            root.act(dev.mac, I18n.trFor("audioHub", "Connecting…"), root.connectArgs(dev));
            return "connecting " + dev.name;
        }

        function disconnect(device: string): string {
            const dev = Hub.findDevice(root.hub, device, root.favoriteMac);
            if (!dev)
                return "no such device: " + device;
            root.act(dev.mac, I18n.trFor("audioHub", "Disconnecting…"), ["disconnect", dev.mac]);
            return "disconnecting " + dev.name;
        }

        function powerOff(device: string): string {
            const dev = Hub.findDevice(root.hub, device, root.favoriteMac);
            if (!dev)
                return "no such device: " + device;
            if (!dev.canPowerOff)
                return dev.name + " can't be turned off from here";
            if (!dev.connected)
                return dev.name + " is not connected";
            root.act(dev.mac, I18n.trFor("audioHub", "Turning off…"), ["power-off", dev.mac]);
            return "turning off " + dev.name;
        }

        function output(device: string): string {
            const d = (device || "").toLowerCase();
            let sink = null;
            if (d === "next" || d === "prev") {
                sink = Hub.nextSink(root.hub, d === "next" ? 1 : -1);
            } else {
                const dev = Hub.findDevice(root.hub, device, root.favoriteMac);
                if (dev && !dev.connected)
                    return connect(device);
                sink = dev && dev.sink ? (root.hub.sinks || []).find(s => s.name === dev.sink) : (root.hub.sinks || []).find(s => s.name.toLowerCase() === d || s.description.toLowerCase().indexOf(d) !== -1);
            }
            if (!sink)
                return "no such output: " + device;
            root.run("sink", ["set-sink", sink.name], () => root.refresh(), 10000);
            return "output: " + sink.description;
        }

        function mode(mode: string): string {
            const dev = Hub.activeDevice(root.hub);
            if (!dev)
                return "no connected device";
            if (!Hub.modeAllowed(dev, mode, root.leDisabled))
                return mode + " is not available on " + dev.name;
            root.act(dev.mac, I18n.trFor("audioHub", "Switching to %1…").arg(mode), ["set-mode", dev.mac, mode]);
            return "switching " + dev.name + " to " + mode;
        }

        function noise(mode: string): string {
            const dev = Hub.activeDevice(root.hub);
            if (!dev || dev.control === "none")
                return "no device with noise control";
            const apply = m => root.act(dev.mac, m + "…", ["noise-set", dev.mac, m], () => root.refreshNoise(dev.mac));
            if (mode === "cycle") {
                root.run("noise." + dev.mac, ["noise-get", dev.mac], out => {
                    let cur = "";
                    try {
                        cur = JSON.parse(out).mode;
                    } catch (e) {}
                    apply(Hub.nextNoise(cur));
                }, 15000);
                return "cycling noise control on " + dev.name;
            }
            if (["anc", "ambient", "off"].indexOf(mode) === -1)
                return "use anc, ambient, off or cycle";
            apply(mode);
            return "noise control " + mode + " on " + dev.name;
        }
    }
}
