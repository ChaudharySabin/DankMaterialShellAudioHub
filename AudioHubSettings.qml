import QtQuick
import qs.Common
import qs.Services
import qs.Widgets
import qs.DCommon.Widgets
import qs.Modules.Plugins

PluginSettings {
    id: root
    pluginId: "audioHub"

    readonly property string backend: decodeURIComponent(Qt.resolvedUrl("bin/audio-hub").toString().replace("file://", ""))

    property var devices: []
    property var leDisabled: []

    Component.onCompleted: {
        leDisabled = loadValue("leDisabled", []) || [];
        Proc.runCommand("audioHub.settings.status", [backend, "status"], (out, code) => {
            if (code !== 0)
                return;
            try {
                root.devices = JSON.parse(out).devices || [];
            } catch (e) {}
        }, 0, 15000, root);
    }

    function setLeDisabled(mac, disabled) {
        const list = (leDisabled || []).filter(m => m !== mac);
        if (disabled)
            list.push(mac);
        leDisabled = list;
        saveValue("leDisabled", list);
    }

    component Heading: StyledText {
        width: parent ? parent.width : 0
        font.pixelSize: Theme.fontSizeLarge
        font.weight: Font.Medium
        color: Theme.surfaceText
        topPadding: Theme.spacingM
    }

    component Note: StyledText {
        width: parent ? parent.width : 0
        wrapMode: Text.WordWrap
        font.pixelSize: Theme.fontSizeSmall
        color: Theme.surfaceVariantText
    }

    // ------------------------------------------------------------ bar

    Heading {
        text: I18n.trFor("audioHub", "Bar")
    }

    SelectionSetting {
        settingKey: "favoriteMac"
        label: I18n.trFor("audioHub", "Favourite device")
        description: I18n.trFor("audioHub", "Middle-click connects it (or makes it the output). One click toggles it if chosen below; the toggleFavorite keybind too. You can also star it in the popout.")
        options: [{ "label": I18n.trFor("audioHub", "None"), "value": "" }].concat(root.devices.map(d => ({ "label": d.name, "value": d.mac })))
        defaultValue: ""
    }

    SelectionSetting {
        settingKey: "clickAction"
        label: I18n.trFor("audioHub", "Left click")
        description: I18n.trFor("audioHub", "Right-click cycles noise control, scrolling switches output. With the favourite option, open the popout from the Control Center tile or with: dms ipc call widget toggle audioHub")
        options: [
            { "label": I18n.trFor("audioHub", "Open popout"), "value": "popout" },
            { "label": I18n.trFor("audioHub", "Connect / disconnect favourite"), "value": "favorite" }
        ]
        defaultValue: "popout"
    }

    ToggleSetting {
        settingKey: "showCodec"
        label: I18n.trFor("audioHub", "Show codec")
        description: I18n.trFor("audioHub", "LDAC, AAC, LC3… next to the device status")
        defaultValue: true
    }

    // ------------------------------------------------------------ behaviour

    Heading {
        text: I18n.trFor("audioHub", "Behaviour")
    }

    ToggleSetting {
        settingKey: "restoreMode"
        label: I18n.trFor("audioHub", "Restore last mode")
        description: I18n.trFor("audioHub", "When a device connects, switch it back to the mode (Hi-Fi, Low latency…) it was last used in")
        defaultValue: true
    }

    ToggleSetting {
        settingKey: "batteryWarn"
        label: I18n.trFor("audioHub", "Low battery warning")
        description: I18n.trFor("audioHub", "Shows a toast at the level below, and again at 5%")
        defaultValue: true
    }

    SliderSetting {
        settingKey: "batteryLevel"
        label: I18n.trFor("audioHub", "Warn at")
        defaultValue: 20
        minimum: 5
        maximum: 50
        unit: "%"
    }

    // ------------------------------------------------------------ devices

    Heading {
        text: I18n.trFor("audioHub", "LE Audio")
    }

    Note {
        text: I18n.trFor("audioHub", "Low latency and Game + mic use LE Audio. Turn it off for a device whose LE pairing is broken: those modes are hidden and it always connects over Classic Bluetooth.")
    }

    Repeater {
        model: root.devices.filter(d => d.modes.some(m => m.le))

        delegate: DToggle {
            required property var modelData
            width: parent ? parent.width : 0
            text: modelData.name
            description: modelData.mac
            checked: (root.leDisabled || []).indexOf(modelData.mac) === -1
            onToggled: on => root.setLeDisabled(modelData.mac, !on)
        }
    }

    Note {
        visible: root.devices.length === 0
        text: I18n.trFor("audioHub", "Loading devices…")
    }

    // ------------------------------------------------------------ keybinds

    Heading {
        text: I18n.trFor("audioHub", "Keybinds")
    }

    Note {
        text: "dms ipc call audioHub toggleFavorite\n" + "dms ipc call audioHub toggle <device>\n" + "dms ipc call audioHub powerOff <device>\n" + "dms ipc call audioHub output next|prev|<device>\n" + "dms ipc call audioHub mode hifi|lowlat|lowlat_mic|call\n" + "dms ipc call audioHub noise anc|ambient|off|cycle\n" + "dms ipc call audioHub status"
        font.family: "monospace"
    }
}
