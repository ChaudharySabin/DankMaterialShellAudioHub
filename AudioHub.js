.pragma library

// Shared, pure helpers for the Audio Hub widget and daemon.

// Low-latency modes run over LE Audio; they're hidden for devices listed in leDisabled.
function visibleModes(dev, leDisabled) {
    if (!dev || !dev.modes)
        return [];
    const blocked = (leDisabled || []).indexOf(dev.mac) !== -1;
    return dev.modes.filter(m => !(blocked && m.le));
}

function modeAllowed(dev, mode, leDisabled) {
    return visibleModes(dev, leDisabled).some(m => m.id === mode);
}

function connectedDevices(hub) {
    return ((hub && hub.devices) || []).filter(d => d.connected);
}

// The Bluetooth device that currently plays audio, or the first connected one
function activeDevice(hub) {
    const devs = connectedDevices(hub);
    for (let i = 0; i < devs.length; i++)
        if (devs[i].sink && devs[i].sink === hub.defaultSink)
            return devs[i];
    return devs.length > 0 ? devs[0] : null;
}

// Find a device by MAC, exact name or case-insensitive name fragment.
// "favorite" / "fav" resolve to the configured favourite, "" / "active" to the active one.
function findDevice(hub, query, favoriteMac) {
    const devs = (hub && hub.devices) || [];
    const q = (query || "").trim().toLowerCase();
    if (q === "" || q === "active")
        return activeDevice(hub);
    if (q === "favorite" || q === "favourite" || q === "fav")
        return devs.find(d => d.mac === favoriteMac) || null;
    return devs.find(d => d.mac.toLowerCase() === q) || devs.find(d => d.name.toLowerCase() === q) || devs.find(d => d.name.toLowerCase().indexOf(q) !== -1) || null;
}

function nextNoise(mode) {
    return mode === "anc" ? "ambient" : (mode === "ambient" ? "off" : "anc");
}

// Next output in the list after the current default (wraps around).
function nextSink(hub, step) {
    const sinks = (hub && hub.sinks) || [];
    if (sinks.length === 0)
        return null;
    const i = sinks.findIndex(s => s.isDefault);
    const n = sinks.length;
    return sinks[((i < 0 ? 0 : i) + (step || 1) + n) % n];
}

function codecLabel(codec) {
    const map = {
        "ldac": "LDAC",
        "aac": "AAC",
        "sbc": "SBC",
        "sbc_xq": "SBC-XQ",
        "aptx": "aptX",
        "aptx_hd": "aptX HD",
        "aptx_ll": "aptX LL",
        "lc3": "LC3",
        "lc3plus_h3": "LC3plus",
        "msbc": "mSBC",
        "cvsd": "CVSD",
        "opus_05": "Opus",
        "opus_g": "Opus"
    };
    if (!codec)
        return "";
    return map[codec] || codec.toUpperCase();
}
