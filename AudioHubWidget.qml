import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets
import qs.Modules.Plugins
import qs.Modules.ControlCenter.Widgets
import "AudioHub.js" as Hub

PluginComponent {
    id: root

    layerNamespacePlugin: "audio-hub"

    // ------------------------------------------------------------ state

    readonly property string backend: decodeURIComponent(Qt.resolvedUrl("bin/audio-hub").toString().replace("file://", ""))

    property var hub: ({ "defaultSink": "", "defaultSource": "", "devices": [], "sinks": [], "sources": [] })
    property string lastStatus: ""
    property var noise: ({})     // mac -> { mode, level, eq?, batteries? }
    property var dsee: ({})      // mac -> on|off|auto (sonyctl can't read it back, so it's the last value set here)
    property bool popoutOpen: false
    property real now: Date.now()

    // mac -> { label, slowLabel, since } — shared through PluginService so every bar
    // instance (and the daemon) shows the same progress
    readonly property var busy: PluginService.getGlobalVar("audioHub", "busy", {})

    // settings
    readonly property string favoriteMac: pluginData.favoriteMac || ""
    readonly property bool clickFavorite: (pluginData.clickAction || "popout") === "favorite" && favoriteMac !== ""
    readonly property var leDisabled: pluginData.leDisabled || []
    readonly property bool showCodec: pluginData.showCodec !== false

    readonly property var connectedDevices: Hub.connectedDevices(hub)
    readonly property var activeDevice: Hub.activeDevice(hub)
    readonly property var favoriteDevice: (hub.devices || []).find(d => d.mac === favoriteMac) || null

    readonly property var defaultSinkInfo: (hub.sinks || []).find(s => s.isDefault) || null
    readonly property var defaultSourceInfo: (hub.sources || []).find(s => s.isDefault) || null
    readonly property bool btActive: !!activeDevice && !!activeDevice.sink && activeDevice.sink === hub.defaultSink
    readonly property var activeNoise: activeDevice ? (noise[activeDevice.mac] || null) : null

    readonly property var modeLabels: ({
            "hifi": I18n.trFor("audioHub", "Hi-Fi"),
            "lowlat": I18n.trFor("audioHub", "Low latency"),
            "lowlat_mic": I18n.trFor("audioHub", "Game + mic"),
            "call": I18n.trFor("audioHub", "Headset")
        })
    readonly property var noiseModes: [
        { "id": "anc", "text": I18n.trFor("audioHub", "ANC"), "icon": "hearing_disabled" },
        { "id": "ambient", "text": I18n.trFor("audioHub", "Ambient"), "icon": "hearing" },
        { "id": "off", "text": I18n.trFor("audioHub", "Off"), "icon": "do_not_disturb_on" }
    ]
    readonly property var sonyEqPresets: [
        { "id": "off", "text": I18n.trFor("audioHub", "Off") },
        { "id": "bright", "text": I18n.trFor("audioHub", "Bright") },
        { "id": "excited", "text": I18n.trFor("audioHub", "Excited") },
        { "id": "mellow", "text": I18n.trFor("audioHub", "Mellow") },
        { "id": "relaxed", "text": I18n.trFor("audioHub", "Relaxed") },
        { "id": "vocal", "text": I18n.trFor("audioHub", "Vocal") },
        { "id": "treble-boost", "text": I18n.trFor("audioHub", "Treble boost") },
        { "id": "bass-boost", "text": I18n.trFor("audioHub", "Bass boost") },
        { "id": "speech", "text": I18n.trFor("audioHub", "Speech") }
    ]
    readonly property var dseeModes: [
        { "id": "off", "text": I18n.trFor("audioHub", "Off") },
        { "id": "on", "text": I18n.trFor("audioHub", "On") },
        { "id": "auto", "text": I18n.trFor("audioHub", "Auto") }
    ]

    // ------------------------------------------------------------ helpers

    function deviceIcon(dev) {
        if (!dev)
            return "headphones";
        const n = (dev.name || "").toLowerCase();
        if (n.includes("buds") || n.includes("wf-") || n.includes("airpods") || n.includes("earbud"))
            return "earbuds";
        if (n.includes("speaker") || (dev.icon || "").includes("speaker"))
            return "speaker";
        return "headphones";
    }

    function sinkIcon(sink) {
        if (!sink)
            return "volume_off";
        if (sink.bluetooth) {
            const dev = (hub.devices || []).find(d => d.sink === sink.name);
            return deviceIcon(dev || null);
        }
        const d = (sink.description || "").toLowerCase();
        if (d.includes("hdmi") || d.includes("displayport"))
            return "tv";
        if (d.includes("headphone") || d.includes("headset"))
            return "headphones";
        return "speaker";
    }

    function sinkOf(dev) {
        return dev && dev.sink ? ((hub.sinks || []).find(s => s.name === dev.sink) || null) : null;
    }

    function noiseIcon(mode) {
        const m = noiseModes.find(x => x.id === mode);
        return m ? m.icon : "";
    }

    function noiseLabel(mode) {
        const m = noiseModes.find(x => x.id === mode);
        return m ? m.text : "";
    }

    function maxAmbient(dev) {
        return dev && dev.control === "galaxy" ? 4 : 20;
    }

    function modesOf(dev) {
        return Hub.visibleModes(dev, leDisabled);
    }

    function busyText(mac) {
        const b = busy[mac];
        if (!b)
            return "";
        const secs = Math.floor((now - b.since) / 1000);
        if (secs < 2)
            return b.label;
        return (b.slowLabel || b.label) + " " + I18n.trFor("audioHub", "%1s").arg(secs);
    }

    function setBusy(mac, label, slowLabel) {
        const b = Object.assign({}, PluginService.getGlobalVar("audioHub", "busy", {}));
        if (label)
            b[mac] = { "label": label, "slowLabel": slowLabel || "", "since": Date.now() };
        else
            delete b[mac];
        PluginService.setGlobalVar("audioHub", "busy", b);
    }

    function kick() {
        PluginService.setGlobalVar("audioHub", "kick", Date.now());
    }

    // ------------------------------------------------------------ backend calls

    function run(id, args, callback, timeoutMs) {
        Proc.runCommand("audioHub." + id, [backend].concat(args), (stdout, exitCode) => {
            if (callback)
                callback((stdout || "").trim(), exitCode);
        }, 0, timeoutMs || 30000, root);
    }

    function refresh() {
        run("status", ["status"], (out, code) => {
            if (code !== 0) {
                console.warn("audioHub: status failed:", out);
                return;
            }
            if (out === lastStatus)
                return;     // unchanged: don't rebuild the popout lists
            try {
                hub = JSON.parse(out);
                lastStatus = out;
            } catch (e) {
                console.warn("audioHub: bad status JSON", e);
            }
        }, 15000);
    }

    function refreshNoise(mac) {
        run("noise." + mac, ["noise-get", mac], (out, code) => {
            try {
                const n = Object.assign({}, noise);
                n[mac] = JSON.parse(out);
                noise = n;
            } catch (e) {}
        }, 25000);
    }

    function refreshAllNoise() {
        connectedDevices.forEach(d => {
            if (d.control !== "none")
                refreshNoise(d.mac);
        });
    }

    // Runs an action for a device, shows progress on its card and refreshes afterwards
    function act(mac, label, args, after, slowLabel) {
        setBusy(mac, label, slowLabel);
        run("act." + args[0] + "." + mac, args, (out, code) => {
            setBusy(mac, "");
            if (code !== 0)
                ToastService.showError(I18n.trFor("audioHub", "Audio Hub"), out || label);
            refresh();
            kick();
            if (after)
                after(code === 0);
        }, 60000);
    }

    function connectDevice(dev) {
        const args = ["connect", dev.mac];
        if (leDisabled.indexOf(dev.mac) !== -1)
            args.push("bredr");
        act(dev.mac, I18n.trFor("audioHub", "Connecting…"), args, ok => {
            if (ok && dev.control !== "none")
                refreshNoise(dev.mac);
        });
    }

    function disconnectDevice(dev) {
        act(dev.mac, I18n.trFor("audioHub", "Disconnecting…"), ["disconnect", dev.mac]);
    }

    function powerOff(dev) {
        act(dev.mac, I18n.trFor("audioHub", "Turning off…"), ["power-off", dev.mac]);
    }

    function toggleDevice(dev) {
        if (!dev || busy[dev.mac])
            return;
        if (dev.connected)
            disconnectDevice(dev);
        else
            connectDevice(dev);
    }

    function setMode(dev, mode) {
        if (dev.activeMode === mode)
            return;
        act(dev.mac, I18n.trFor("audioHub", "Switching to %1…").arg(modeLabels[mode]), ["set-mode", dev.mac, mode], null, I18n.trFor("audioHub", "Reconnecting for %1…").arg(modeLabels[mode]));
    }

    function setNoise(dev, mode, level) {
        // Optimistic update so the buttons react immediately
        const n = Object.assign({}, noise);
        n[dev.mac] = Object.assign({}, noise[dev.mac] || {}, {
            "mode": mode,
            "level": level !== undefined ? level : ((noise[dev.mac] || {}).level || 0)
        });
        noise = n;
        const args = ["noise-set", dev.mac, mode];
        if (level !== undefined)
            args.push(String(level));
        act(dev.mac, noiseLabel(mode) + "…", args, () => refreshNoise(dev.mac));
    }

    function cycleNoise() {
        const dev = activeDevice;
        if (!dev || dev.control === "none")
            return;
        setNoise(dev, Hub.nextNoise((noise[dev.mac] || {}).mode));
    }

    function setSonyEq(dev, preset) {
        const n = Object.assign({}, noise);
        n[dev.mac] = Object.assign({}, noise[dev.mac] || {}, { "eq": preset });
        noise = n;
        act(dev.mac, I18n.trFor("audioHub", "Equalizer…"), ["sony-eq", dev.mac, preset], () => refreshNoise(dev.mac));
    }

    function setDsee(dev, value) {
        const d = Object.assign({}, dsee);
        d[dev.mac] = value;
        dsee = d;
        PluginService.savePluginState("audioHub", "dsee", d);
        act(dev.mac, I18n.trFor("audioHub", "DSEE…"), ["sony-dsee", dev.mac, value]);
    }

    function setSink(name) {
        run("sink", ["set-sink", name], () => {
            refresh();
            kick();
        }, 10000);
    }

    function setSource(name) {
        run("source", ["set-source", name], () => refresh(), 10000);
    }

    function setVolume(sink, value) {
        run("vol." + sink, ["set-volume", sink, String(value)], null, 10000);
    }

    function toggleMute(kind, name) {
        run("mute." + kind, ["set-mute", kind, name, "toggle"], () => refresh(), 10000);
    }

    function setFavorite(dev) {
        PluginService.savePluginData("audioHub", "favoriteMac", favoriteMac === dev.mac ? "" : dev.mac);
    }

    // Tap a device: use it if connected, connect it otherwise
    function useDevice(dev) {
        if (!dev.connected)
            connectDevice(dev);
        else if (dev.sink && dev.sink !== hub.defaultSink)
            setSink(dev.sink);
    }

    // ------------------------------------------------------------ polling

    Component.onCompleted: dsee = PluginService.loadPluginState("audioHub", "dsee", {}) || {}

    Timer {
        interval: root.popoutOpen ? 3000 : 8000
        running: root.surfaceLive || root.popoutOpen
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refresh()
    }

    // Noise state is read over the headphones' control channel, so poll it gently
    Timer {
        interval: 30000
        running: (root.surfaceLive || root.popoutOpen) && root.connectedDevices.length > 0
        repeat: true
        triggeredOnStart: true
        onTriggered: root.refreshAllNoise()
    }

    // Ticks the "Switching… 5s" counters while something is busy
    Timer {
        interval: 500
        running: Object.keys(root.busy).length > 0
        repeat: true
        onTriggered: root.now = Date.now()
        onRunningChanged: root.now = Date.now()
    }

    // The daemon (IPC, mode restore) and other bar instances poke us after they change something
    Connections {
        target: PluginService
        function onGlobalVarChanged(pluginId, varName) {
            if (pluginId !== "audioHub")
                return;
            if (varName === "kick")
                root.refresh();
            else if (varName === "noiseKick")
                root.refreshAllNoise();
        }
    }

    // ------------------------------------------------------------ bar pill
    //   click:        open the popout, or toggle the favourite device (settings)
    //   middle-click: the other one of those two
    //   right-click:  cycle ANC / Ambient / Off on the active device
    //   scroll:       switch output

    property bool forcePopout: false

    function openHubPopout() {
        forcePopout = true;
        triggerPopout();
        forcePopout = false;
    }

    pillClickAction: root.clickFavorite && !root.forcePopout ? (() => root.toggleDevice(root.favoriteDevice)) : null
    pillRightClickAction: () => root.cycleNoise()

    function middleClick() {
        if (root.clickFavorite)
            root.openHubPopout();
        else
            root.toggleDevice(root.favoriteDevice);
    }

    property real wheelAccum: 0
    property real lastWheel: 0
    function wheel(deltaY) {
        // Touchpads send many small deltas: act once per notch, at most every 350ms
        wheelAccum += deltaY;
        if (Math.abs(wheelAccum) < 120 || Date.now() - lastWheel < 350)
            return;
        const sink = Hub.nextSink(hub, wheelAccum > 0 ? -1 : 1);
        wheelAccum = 0;
        lastWheel = Date.now();
        if (sink && !sink.isDefault)
            setSink(sink.name);
    }

    // DMS 2.1 pills only expose left/right click, so middle-click and scroll are
    // caught here. Left/right presses aren't accepted and fall through to the pill.
    component PillInput: MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.MiddleButton
        onClicked: root.middleClick()
        onWheel: wheel => {
            if (wheel.angleDelta.y === 0) {
                wheel.accepted = false;
                return;
            }
            root.wheel(wheel.angleDelta.y);
        }
    }

    // Icon shown in the pill: the favourite (dimmed while disconnected) in favourite
    // mode when nothing Bluetooth is playing, otherwise what is playing
    readonly property string hubPillIcon: {
        if (btActive)
            return deviceIcon(activeDevice);
        if (clickFavorite && favoriteDevice && !favoriteDevice.connected)
            return deviceIcon(favoriteDevice);
        return sinkIcon(defaultSinkInfo);
    }
    readonly property color hubPillColor: {
        if (favoriteDevice && busy[favoriteMac])
            return Theme.surfaceVariantText;
        return btActive ? Theme.primary : Theme.widgetIconColor;
    }

    horizontalBarPill: Component {
        Item {
            implicitWidth: hRow.implicitWidth
            implicitHeight: hRow.implicitHeight
            width: implicitWidth
            height: implicitHeight

            Row {
                id: hRow
                spacing: Theme.spacingXS

                DIcon {
                    name: root.hubPillIcon
                    size: root.iconSize
                    color: root.hubPillColor
                    anchors.verticalCenter: parent.verticalCenter
                }

                StyledText {
                    visible: root.btActive && root.activeDevice.battery >= 0
                    text: root.btActive ? root.activeDevice.battery + "%" : ""
                    font.pixelSize: root.textSize
                    color: Theme.widgetTextColor
                    anchors.verticalCenter: parent.verticalCenter
                }

                DIcon {
                    visible: root.btActive && !!root.activeNoise && root.noiseIcon(root.activeNoise.mode) !== ""
                    name: root.activeNoise ? (root.noiseIcon(root.activeNoise.mode) || "hearing") : "hearing"
                    size: Math.round(root.iconSize * 0.8)
                    color: Theme.widgetIconColor
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            PillInput {}
        }
    }

    verticalBarPill: Component {
        Item {
            implicitWidth: vCol.implicitWidth
            implicitHeight: vCol.implicitHeight
            width: implicitWidth
            height: implicitHeight

            Column {
                id: vCol
                spacing: Theme.spacingXXS

                DIcon {
                    name: root.hubPillIcon
                    size: root.iconSize
                    color: root.hubPillColor
                    anchors.horizontalCenter: parent.horizontalCenter
                }

                StyledText {
                    visible: root.btActive && root.activeDevice.battery >= 0
                    text: root.btActive ? String(root.activeDevice.battery) : ""
                    font.pixelSize: root.textSize
                    color: Theme.widgetTextColor
                    anchors.horizontalCenter: parent.horizontalCenter
                }

                DIcon {
                    visible: root.btActive && !!root.activeNoise && root.noiseIcon(root.activeNoise.mode) !== ""
                    name: root.activeNoise ? (root.noiseIcon(root.activeNoise.mode) || "hearing") : "hearing"
                    size: Math.round(root.iconSize * 0.8)
                    color: Theme.widgetIconColor
                    anchors.horizontalCenter: parent.horizontalCenter
                }
            }

            PillInput {}
        }
    }

    // ------------------------------------------------------------ control center

    ccWidgetIcon: root.activeDevice ? root.deviceIcon(root.activeDevice) : "headphones"
    ccWidgetPrimaryText: root.activeDevice ? root.activeDevice.name : I18n.trFor("audioHub", "Audio")
    ccWidgetSecondaryText: {
        if (!root.activeDevice)
            return root.defaultSinkInfo ? root.defaultSinkInfo.description : I18n.trFor("audioHub", "No device");
        const parts = [];
        if (root.activeDevice.activeMode)
            parts.push(root.modeLabels[root.activeDevice.activeMode]);
        if (root.showCodec && root.activeDevice.codec)
            parts.push(Hub.codecLabel(root.activeDevice.codec));
        if (root.activeNoise && root.noiseLabel(root.activeNoise.mode))
            parts.push(root.noiseLabel(root.activeNoise.mode));
        if (root.activeDevice.battery >= 0)
            parts.push(root.activeDevice.battery + "%");
        return parts.join(" · ");
    }
    ccWidgetIsActive: root.btActive && !!root.activeNoise && root.activeNoise.mode === "anc"
    onCcWidgetToggled: root.cycleNoise()

    readonly property var deviceActions: (hub.devices || []).map(dev => ({
                "text": dev.name + (dev.connected && dev.battery >= 0 ? "  ·  " + dev.battery + "%" : ""),
                "icon": root.deviceIcon(dev),
                "active": dev.connected && dev.sink !== "" && dev.sink === root.hub.defaultSink,
                "enabled": !root.busy[dev.mac],
                "trigger": () => root.useDevice(dev)
            }))

    ccDetailHeight: Math.max(1, (hub.devices || []).length) * (Theme.listItemHeight + Theme.groupedListGap) - Theme.groupedListGap
    ccDetailContent: Component {
        CcTileActions {
            actions: root.deviceActions
        }
    }

    // ------------------------------------------------------------ popout pieces

    component SectionLabel: StyledText {
        font.pixelSize: Theme.fontSizeSmall
        font.weight: Font.Medium
        color: Theme.surfaceVariantText
    }

    // One row of a radio-style list (outputs, inputs)
    component ChoiceRow: StyledRect {
        id: choice
        property string icon: ""
        property string label: ""
        property bool selected: false
        property bool muted: false
        signal picked

        width: parent ? parent.width : 0
        height: Theme.buttonHeightS + Theme.spacingS
        radius: Theme.cornerRadius
        color: choiceMouse.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh

        MouseArea {
            id: choiceMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: choice.picked()
        }

        Row {
            anchors.fill: parent
            anchors.leftMargin: Theme.spacingM
            anchors.rightMargin: Theme.spacingM
            spacing: Theme.spacingS

            DIcon {
                name: choice.selected ? "radio_button_checked" : "radio_button_unchecked"
                size: Theme.iconSizeSmall
                color: choice.selected ? Theme.primary : Theme.surfaceVariantText
                anchors.verticalCenter: parent.verticalCenter
            }

            DIcon {
                name: choice.icon
                size: Theme.iconSizeSmall
                color: choice.muted ? Theme.error : Theme.surfaceText
                anchors.verticalCenter: parent.verticalCenter
            }

            StyledText {
                width: parent.width - Theme.iconSizeSmall * 2 - Theme.spacingS * 2
                text: choice.label
                elide: Text.ElideRight
                font.pixelSize: Theme.fontSizeMedium
                color: choice.selected ? Theme.primary : Theme.surfaceText
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    popoutWidth: 440
    popoutHeight: 680

    popoutContent: Component {
        PopoutComponent {
            id: pop
            headerText: I18n.trFor("audioHub", "Audio")
            detailsText: root.activeDevice ? root.activeDevice.name + (root.activeDevice.activeMode ? " · " + root.modeLabels[root.activeDevice.activeMode] : "") : (root.defaultSinkInfo ? root.defaultSinkInfo.description : "")
            showCloseButton: true

            Component.onCompleted: {
                root.popoutOpen = true;
                root.refresh();
                root.refreshAllNoise();
            }
            Component.onDestruction: root.popoutOpen = false

            DFlickable {
                width: parent.width
                height: root.popoutHeight - pop.headerHeight - pop.detailsHeight - Theme.spacingXL
                contentHeight: body.implicitHeight
                clip: true

                Column {
                    id: body
                    width: parent.width
                    spacing: Theme.spacingM

                    // ---------- Bluetooth devices
                    SectionLabel {
                        text: I18n.trFor("audioHub", "Bluetooth devices")
                        visible: (root.hub.devices || []).length > 0
                    }

                    Repeater {
                        model: root.hub.devices || []

                        delegate: StyledRect {
                            id: card
                            required property var modelData
                            readonly property var dev: modelData
                            readonly property var nz: root.noise[dev.mac] || null
                            readonly property string busyText: root.busyText(dev.mac)
                            readonly property bool idle: !root.busy[dev.mac]
                            readonly property bool playing: dev.connected && dev.sink !== "" && dev.sink === root.hub.defaultSink
                            readonly property bool hasNoise: dev.connected && dev.control !== "none" && !(nz && nz.mode === "unsupported")
                            readonly property var modes: root.modesOf(dev)
                            readonly property var sink: root.sinkOf(dev)
                            readonly property bool isFavorite: root.favoriteMac === dev.mac

                            width: body.width
                            height: cardCol.implicitHeight + Theme.spacingM * 2
                            radius: Theme.cornerRadius
                            color: Theme.surfaceContainerHigh
                            border.width: playing ? 2 : 0
                            border.color: Theme.primary

                            Column {
                                id: cardCol
                                anchors.fill: parent
                                anchors.margins: Theme.spacingM
                                spacing: Theme.spacingS

                                // Header: icon, name, status, favourite + connect buttons
                                Item {
                                    width: parent.width
                                    height: Theme.buttonHeightS

                                    DIcon {
                                        id: devIcon
                                        name: root.deviceIcon(card.dev)
                                        size: Theme.iconSize
                                        color: card.dev.connected ? Theme.primary : Theme.surfaceVariantText
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    Column {
                                        anchors.left: devIcon.right
                                        anchors.leftMargin: Theme.spacingS
                                        anchors.right: favBtn.left
                                        anchors.rightMargin: Theme.spacingS
                                        anchors.verticalCenter: parent.verticalCenter

                                        StyledText {
                                            width: parent.width
                                            text: card.dev.name
                                            elide: Text.ElideRight
                                            font.pixelSize: Theme.fontSizeMedium
                                            font.weight: Font.Medium
                                            color: Theme.surfaceText
                                        }

                                        StyledText {
                                            width: parent.width
                                            elide: Text.ElideRight
                                            font.pixelSize: Theme.fontSizeSmall
                                            color: card.busyText ? Theme.primary : Theme.surfaceVariantText
                                            text: {
                                                if (card.busyText)
                                                    return card.busyText;
                                                if (!card.dev.connected)
                                                    return I18n.trFor("audioHub", "Not connected");
                                                const p = [];
                                                const bt = card.nz && card.nz.batteries;
                                                if (bt && (bt.left >= 0 || bt.right >= 0)) {
                                                    p.push(I18n.trFor("audioHub", "L %1% · R %2%").arg(bt.left).arg(bt.right) + (bt.case >= 0 ? " · " + I18n.trFor("audioHub", "Case %1%").arg(bt.case) : ""));
                                                } else if (card.dev.battery >= 0) {
                                                    p.push(card.dev.battery + "%");
                                                }
                                                p.push(card.playing ? I18n.trFor("audioHub", "Playing") : I18n.trFor("audioHub", "Connected"));
                                                if (root.showCodec && card.dev.codec)
                                                    p.push(Hub.codecLabel(card.dev.codec));
                                                return p.join(" · ");
                                            }
                                        }
                                    }

                                    DIconButton {
                                        id: favBtn
                                        anchors.right: powerBtn.visible ? powerBtn.left : connectBtn.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        iconName: "star"
                                        iconFilled: card.isFavorite
                                        iconColor: card.isFavorite ? Theme.primary : Theme.surfaceVariantText
                                        tooltipText: card.isFavorite ? I18n.trFor("audioHub", "Favourite (one-click / keybind toggle)") : I18n.trFor("audioHub", "Make favourite")
                                        onClicked: root.setFavorite(card.dev)
                                    }

                                    DIconButton {
                                        id: powerBtn
                                        visible: card.dev.connected && card.dev.canPowerOff === true
                                        anchors.right: connectBtn.left
                                        anchors.verticalCenter: parent.verticalCenter
                                        iconName: "power_settings_new"
                                        tooltipText: I18n.trFor("audioHub", "Turn off")
                                        enabled: card.idle
                                        onClicked: root.powerOff(card.dev)
                                    }

                                    DIconButton {
                                        id: connectBtn
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        iconName: card.dev.connected ? "link_off" : "link"
                                        tooltipText: card.dev.connected ? I18n.trFor("audioHub", "Disconnect") : I18n.trFor("audioHub", "Connect")
                                        enabled: card.idle
                                        onClicked: root.toggleDevice(card.dev)
                                    }
                                }

                                // Audio mode (icons; label shows on the selected one)
                                DButtonGroup {
                                    visible: card.dev.connected && card.modes.length > 0
                                    enabled: card.idle
                                    size: "small"
                                    checkEnabled: false
                                    labelOnlySelected: true
                                    model: card.modes.map(m => ({
                                                "text": root.modeLabels[m.id],
                                                "icon": m.icon,
                                                "tooltip": root.modeLabels[m.id]
                                            }))
                                    currentIndex: card.modes.findIndex(m => m.id === card.dev.activeMode)
                                    onSelectionChanged: (index, selected) => {
                                        if (selected)
                                            root.setMode(card.dev, card.modes[index].id);
                                    }
                                }

                                DButton {
                                    visible: card.dev.connected && !card.playing && card.dev.sink !== ""
                                    variant: "tonal"
                                    iconName: "volume_up"
                                    text: I18n.trFor("audioHub", "Use as output")
                                    onClicked: root.setSink(card.dev.sink)
                                }

                                // Volume of this device's output
                                DSlider {
                                    id: volSlider
                                    visible: !!card.sink
                                    width: parent.width
                                    minimum: 0
                                    maximum: 100
                                    unit: "%"
                                    startIcon: card.sink && card.sink.mute ? "volume_off" : "volume_up"
                                    Accessible.name: I18n.trFor("audioHub", "Volume")

                                    Binding on value {
                                        value: card.sink ? Math.min(100, card.sink.volume) : 0
                                        when: !volSlider.isDragging
                                    }

                                    onSliderValueChanged: newValue => {
                                        volDebounce.level = newValue;
                                        volDebounce.restart();
                                    }

                                    Timer {
                                        id: volDebounce
                                        property int level: 0
                                        interval: 120
                                        onTriggered: if (card.sink) root.setVolume(card.sink.name, level)
                                    }
                                }

                                // Noise control
                                DButtonGroup {
                                    visible: card.hasNoise
                                    enabled: card.idle
                                    size: "small"
                                    checkEnabled: false
                                    model: root.noiseModes.map(m => ({
                                                "text": m.text,
                                                "icon": m.icon
                                            }))
                                    currentIndex: card.nz ? root.noiseModes.findIndex(m => m.id === card.nz.mode) : -1
                                    onSelectionChanged: (index, selected) => {
                                        if (selected)
                                            root.setNoise(card.dev, root.noiseModes[index].id);
                                    }
                                }

                                // Ambient level
                                DSlider {
                                    id: ambientSlider
                                    visible: card.hasNoise && !!card.nz && card.nz.mode === "ambient"
                                    width: parent.width
                                    minimum: 1
                                    maximum: root.maxAmbient(card.dev)
                                    startIcon: "hearing"
                                    Accessible.name: I18n.trFor("audioHub", "Ambient level")

                                    Binding on value {
                                        value: card.nz && card.nz.level ? card.nz.level : 1
                                        when: !ambientSlider.isDragging
                                    }

                                    onSliderValueChanged: newValue => {
                                        ambientDebounce.level = newValue;
                                        ambientDebounce.restart();
                                    }

                                    Timer {
                                        id: ambientDebounce
                                        property int level: 1
                                        interval: 400
                                        onTriggered: root.setNoise(card.dev, "ambient", level)
                                    }
                                }

                                // Sony: equalizer + DSEE
                                Item {
                                    visible: card.hasNoise && card.dev.control === "sony"
                                    width: parent.width
                                    height: eqDropdown.height

                                    StyledText {
                                        text: I18n.trFor("audioHub", "Equalizer")
                                        font.pixelSize: Theme.fontSizeMedium
                                        color: Theme.surfaceText
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    DDropdown {
                                        id: eqDropdown
                                        readonly property string syncedValue: card.nz && card.nz.eq ? card.nz.eq : ""
                                        onSyncedValueChanged: currentValue = syncedValue
                                        Component.onCompleted: currentValue = syncedValue   // no change signal for the initial value
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        dropdownWidth: 180   // no text/description: compact, shows the selected preset
                                        enabled: card.idle
                                        options: root.sonyEqPresets.map(p => p.text)
                                        optionValues: root.sonyEqPresets.map(p => p.id)
                                        onValueChanged: value => {
                                            if (value !== syncedValue)
                                                root.setSonyEq(card.dev, value);
                                        }
                                    }
                                }

                                Item {
                                    visible: card.hasNoise && card.dev.control === "sony"
                                    width: parent.width
                                    height: dseeGroup.height

                                    StyledText {
                                        text: I18n.trFor("audioHub", "DSEE upscaling")
                                        font.pixelSize: Theme.fontSizeMedium
                                        color: Theme.surfaceText
                                        anchors.left: parent.left
                                        anchors.verticalCenter: parent.verticalCenter
                                    }

                                    DButtonGroup {
                                        id: dseeGroup
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        enabled: card.idle
                                        size: "small"
                                        checkEnabled: false
                                        model: root.dseeModes.map(m => ({
                                                    "text": m.text
                                                }))
                                        currentIndex: root.dseeModes.findIndex(m => m.id === root.dsee[card.dev.mac])
                                        onSelectionChanged: (index, selected) => {
                                            if (selected)
                                                root.setDsee(card.dev, root.dseeModes[index].id);
                                        }
                                    }
                                }

                                StyledText {
                                    visible: card.dev.connected && card.dev.control !== "none" && !!card.nz && card.nz.mode === "unsupported"
                                    width: parent.width
                                    wrapMode: Text.WordWrap
                                    font.pixelSize: Theme.fontSizeSmall
                                    color: Theme.surfaceVariantText
                                    text: card.dev.control === "sony" ? I18n.trFor("audioHub", "Install sony-device-center for noise control") : I18n.trFor("audioHub", "Install earbuds (AUR) for noise control")
                                }
                            }
                        }
                    }

                    // ---------- All outputs
                    SectionLabel {
                        text: I18n.trFor("audioHub", "Output")
                    }

                    Repeater {
                        model: root.hub.sinks || []

                        delegate: ChoiceRow {
                            required property var modelData
                            width: body.width
                            icon: root.sinkIcon(modelData)
                            label: modelData.description
                            selected: modelData.isDefault
                            muted: modelData.mute
                            onPicked: root.setSink(modelData.name)
                        }
                    }

                    // ---------- Inputs
                    Item {
                        width: body.width
                        height: Math.max(inputLabel.implicitHeight, micMute.height)
                        visible: (root.hub.sources || []).length > 0

                        SectionLabel {
                            id: inputLabel
                            text: I18n.trFor("audioHub", "Microphone")
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        DIconButton {
                            id: micMute
                            visible: !!root.defaultSourceInfo
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            iconName: root.defaultSourceInfo && root.defaultSourceInfo.mute ? "mic_off" : "mic"
                            iconColor: root.defaultSourceInfo && root.defaultSourceInfo.mute ? Theme.error : Theme.surfaceText
                            tooltipText: root.defaultSourceInfo && root.defaultSourceInfo.mute ? I18n.trFor("audioHub", "Unmute microphone") : I18n.trFor("audioHub", "Mute microphone")
                            onClicked: root.toggleMute("source", root.defaultSourceInfo.name)
                        }
                    }

                    Repeater {
                        model: root.hub.sources || []

                        delegate: ChoiceRow {
                            required property var modelData
                            width: body.width
                            icon: modelData.mute ? "mic_off" : (modelData.bluetooth ? "headset_mic" : "mic")
                            label: modelData.description
                            selected: modelData.isDefault
                            muted: modelData.mute
                            onPicked: root.setSource(modelData.name)
                        }
                    }
                }
            }
        }
    }
}
