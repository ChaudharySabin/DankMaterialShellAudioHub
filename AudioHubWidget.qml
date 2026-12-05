import QtQuick
import Quickshell
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets
import qs.Modules.Plugins
import qs.Modules.ControlCenter.Widgets

PluginComponent {
    id: root

    layerNamespacePlugin: "audio-hub"

    // ------------------------------------------------------------ state

    readonly property string backend: decodeURIComponent(Qt.resolvedUrl("bin/audio-hub").toString().replace("file://", ""))

    property var hub: ({ "defaultSink": "", "devices": [], "sinks": [] })
    property string lastStatus: ""
    property var noise: ({})     // mac -> { mode, level }
    property var busy: ({})      // mac -> label while an action runs
    property bool popoutOpen: false

    readonly property var connectedDevices: (hub.devices || []).filter(d => d.connected)

    // The Bluetooth device that currently plays audio, or the first connected one
    readonly property var activeDevice: {
        const devs = connectedDevices;
        for (let i = 0; i < devs.length; i++)
            if (devs[i].sink && devs[i].sink === hub.defaultSink)
                return devs[i];
        return devs.length > 0 ? devs[0] : null;
    }

    readonly property var defaultSinkInfo: (hub.sinks || []).find(s => s.isDefault) || null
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

    function setBusy(mac, label) {
        const b = Object.assign({}, busy);
        if (label)
            b[mac] = label;
        else
            delete b[mac];
        busy = b;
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
        }, 15000);
    }

    function refreshAllNoise() {
        connectedDevices.forEach(d => {
            if (d.control !== "none")
                refreshNoise(d.mac);
        });
    }

    // Runs an action for a device, shows progress on its card and refreshes afterwards
    function act(mac, label, args, after) {
        setBusy(mac, label);
        run("act." + args[0] + "." + mac, args, (out, code) => {
            setBusy(mac, "");
            if (code !== 0)
                ToastService.showError(I18n.trFor("audioHub", "Audio Hub"), out || label);
            refresh();
            if (after)
                after(code === 0);
        }, 45000);
    }

    function connectDevice(dev) {
        act(dev.mac, I18n.trFor("audioHub", "Connecting…"), ["connect", dev.mac], ok => {
            if (ok && dev.control !== "none")
                refreshNoise(dev.mac);
        });
    }

    function disconnectDevice(dev) {
        act(dev.mac, I18n.trFor("audioHub", "Disconnecting…"), ["disconnect", dev.mac]);
    }

    function setMode(dev, mode) {
        if (dev.activeMode === mode)
            return;
        act(dev.mac, I18n.trFor("audioHub", "Switching to %1…").arg(modeLabels[mode]), ["set-mode", dev.mac, mode]);
    }

    function setNoise(dev, mode, level) {
        // Optimistic update so the buttons react immediately
        const n = Object.assign({}, noise);
        n[dev.mac] = { "mode": mode, "level": level !== undefined ? level : ((noise[dev.mac] || {}).level || 0) };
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
        const cur = (noise[dev.mac] || {}).mode;
        const next = cur === "anc" ? "ambient" : (cur === "ambient" ? "off" : "anc");
        setNoise(dev, next);
    }

    function setSink(name) {
        run("sink", ["set-sink", name], () => refresh(), 10000);
    }

    // Tap a device: use it if connected, connect it otherwise
    function useDevice(dev) {
        if (!dev.connected)
            connectDevice(dev);
        else if (dev.sink && dev.sink !== hub.defaultSink)
            setSink(dev.sink);
    }

    // ------------------------------------------------------------ polling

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

    // ------------------------------------------------------------ bar pill

    pillRightClickAction: () => root.cycleNoise()

    horizontalBarPill: Component {
        Row {
            spacing: Theme.spacingXS

            DIcon {
                name: root.btActive ? root.deviceIcon(root.activeDevice) : root.sinkIcon(root.defaultSinkInfo)
                size: root.iconSize
                color: root.btActive ? Theme.primary : Theme.widgetIconColor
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
    }

    verticalBarPill: Component {
        Column {
            spacing: Theme.spacingXXS

            DIcon {
                name: root.btActive ? root.deviceIcon(root.activeDevice) : root.sinkIcon(root.defaultSinkInfo)
                size: root.iconSize
                color: root.btActive ? Theme.primary : Theme.widgetIconColor
                anchors.horizontalCenter: parent.horizontalCenter
            }

            StyledText {
                visible: root.btActive && root.activeDevice.battery >= 0
                text: root.btActive ? String(root.activeDevice.battery) : ""
                font.pixelSize: root.textSize
                color: Theme.widgetTextColor
                anchors.horizontalCenter: parent.horizontalCenter
            }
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

    popoutWidth: 440
    popoutHeight: 620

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
                            readonly property string busyText: root.busy[dev.mac] || ""
                            readonly property bool playing: dev.connected && dev.sink !== "" && dev.sink === root.hub.defaultSink
                            readonly property bool hasNoise: dev.connected && dev.control !== "none" && !(nz && nz.mode === "unsupported")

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

                                // Header: icon, name, status, connect button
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
                                        anchors.right: connectBtn.left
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
                                                if (card.dev.battery >= 0)
                                                    p.push(card.dev.battery + "%");
                                                p.push(card.playing ? I18n.trFor("audioHub", "Playing") : I18n.trFor("audioHub", "Connected"));
                                                return p.join(" · ");
                                            }
                                        }
                                    }

                                    DIconButton {
                                        id: connectBtn
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        iconName: card.dev.connected ? "link_off" : "link"
                                        tooltipText: card.dev.connected ? I18n.trFor("audioHub", "Disconnect") : I18n.trFor("audioHub", "Connect")
                                        enabled: card.busyText === ""
                                        onClicked: card.dev.connected ? root.disconnectDevice(card.dev) : root.connectDevice(card.dev)
                                    }
                                }

                                // Audio mode (icons; label shows on the selected one)
                                DButtonGroup {
                                    visible: card.dev.connected && card.dev.modes.length > 0
                                    enabled: card.busyText === ""
                                    size: "small"
                                    checkEnabled: false
                                    labelOnlySelected: true
                                    model: card.dev.modes.map(m => ({
                                                "text": root.modeLabels[m.id],
                                                "icon": m.icon,
                                                "tooltip": root.modeLabels[m.id]
                                            }))
                                    currentIndex: card.dev.modes.findIndex(m => m.id === card.dev.activeMode)
                                    onSelectionChanged: (index, selected) => {
                                        if (selected)
                                            root.setMode(card.dev, card.dev.modes[index].id);
                                    }
                                }

                                DButton {
                                    visible: card.dev.connected && !card.playing && card.dev.sink !== ""
                                    variant: "tonal"
                                    iconName: "volume_up"
                                    text: I18n.trFor("audioHub", "Use as output")
                                    onClicked: root.setSink(card.dev.sink)
                                }

                                // Noise control
                                DButtonGroup {
                                    visible: card.hasNoise
                                    enabled: card.busyText === ""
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

                        delegate: StyledRect {
                            id: sinkRow
                            required property var modelData
                            width: body.width
                            height: Theme.buttonHeightS + Theme.spacingS
                            radius: Theme.cornerRadius
                            color: sinkMouse.containsMouse ? Theme.surfaceContainerHighest : Theme.surfaceContainerHigh

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: Theme.spacingM
                                anchors.rightMargin: Theme.spacingM
                                spacing: Theme.spacingS

                                DIcon {
                                    name: sinkRow.modelData.isDefault ? "radio_button_checked" : "radio_button_unchecked"
                                    size: Theme.iconSizeSmall
                                    color: sinkRow.modelData.isDefault ? Theme.primary : Theme.surfaceVariantText
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                DIcon {
                                    name: root.sinkIcon(sinkRow.modelData)
                                    size: Theme.iconSizeSmall
                                    color: Theme.surfaceText
                                    anchors.verticalCenter: parent.verticalCenter
                                }

                                StyledText {
                                    width: parent.width - Theme.iconSizeSmall * 2 - Theme.spacingS * 2
                                    text: sinkRow.modelData.description
                                    elide: Text.ElideRight
                                    font.pixelSize: Theme.fontSizeMedium
                                    color: sinkRow.modelData.isDefault ? Theme.primary : Theme.surfaceText
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }

                            MouseArea {
                                id: sinkMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.setSink(sinkRow.modelData.name)
                            }
                        }
                    }
                }
            }
        }
    }
}
