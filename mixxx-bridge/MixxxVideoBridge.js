// MixxxVideoBridge.js
// Mixxx 2.4 / 2.5 Controller Script -> macOS IAC Driver -> MixxxVideoDeck
//
// MIDI Protocol Specification:
//   Channel 1 Pitch Bend (0xE0, LSB, MSB): Deck 1 playposition (0..16383 -> 0.0..1.0)
//   Channel 2 Pitch Bend (0xE1, LSB, MSB): Deck 2 playposition (0..16383 -> 0.0..1.0)
//   Channel 3 Pitch Bend (0xE2, LSB, MSB): Master crossfader   (0..16383 -> -1.0..+1.0)
//   Channel 4 Control Change (0xB3, cc, val):
//     CC  1: Deck 1 volume        (0..127 -> 0.0..1.0)
//     CC  2: Deck 2 volume        (0..127 -> 0.0..1.0)
//     CC  3: Deck 1 play          (0 = paused, 127 = playing)
//     CC  4: Deck 2 play          (0 = paused, 127 = playing)
//     CC  5: Deck 1 track_loaded  (0 = empty,  127 = loaded)
//     CC  6: Deck 2 track_loaded  (0 = empty,  127 = loaded)
//     CC  7: Deck 1 rate_ratio    (64 = 1.0x, 0 = 0.5x, 127 = 1.5x)
//     CC  8: Deck 2 rate_ratio    (64 = 1.0x, 0 = 0.5x, 127 = 1.5x)
//     CC  9: Deck 1 filter super1 (0..127 -> 0.0..1.0, 64 = neutral)
//     CC 10: Deck 2 filter super1 (0..127 -> 0.0..1.0, 64 = neutral)
//     CC 11: Deck 1 beat_active   (0 or 127)
//     CC 12: Deck 2 beat_active   (0 or 127)
//     CC 13..15: Deck 1 EQ Low / Mid / High (0..127, 64 = 1.0 neutral)
//     CC 16..18: Deck 2 EQ Low / Mid / High (0..127, 64 = 1.0 neutral)
//   Channel 5 Control Change (0xB4, cc, val) — Overlay MIDI Passthrough:
//     CC 20: Next Transition      CC 21: Prev Transition     CC 22: Random Transition
//     CC 23: Transition Param     CC 24: Next Video FX       CC 25: Prev Video FX
//     CC 26: Video FX On/Off      CC 27: FX Amount (Wet)     CC 28: FX Parameter
//     CC 29: Channel Faders Link  CC 30: Floating Overlay    CC 31: Output Fullscreen
//   SysEx (0xF0 0x7D 0x4D 0x56 0x01 ... 0xF7):
//     Track Fingerprint sent on track_loaded so MixxxVideoDeck can resolve the exact
//     file in mixxxdb.sqlite immediately:
//       byte 0: 0xF0 (SysEx start)
//       byte 1: 0x7D (Non-commercial / educational ID)
//       byte 2: 0x4D ('M')
//       byte 3: 0x56 ('V')
//       byte 4: 0x01 (MsgType: TrackLoadedFingerprint)
//       byte 5: deck (1 or 2)
//       bytes 6..9:   durationMs    (28-bit unsigned, 4 x 7-bit MSB-first)
//       bytes 10..12: sampleRate    (21-bit unsigned, 3 x 7-bit MSB-first)
//       bytes 13..17: trackSamples  (35-bit unsigned, 5 x 7-bit MSB-first)
//       byte 18: 0xF7 (SysEx end)

var MixxxVideoBridge = {};

// Poll interval in milliseconds for playposition (20ms = 50Hz, Mixxx timer floor).
// Using a timer instead of makeConnection on playposition prevents audio-rate event queue flooding
// while still capturing smooth playback, jog scratching, backspins, and paused cue scrubbing.
MixxxVideoBridge.POSITION_POLL_MS = 20;

MixxxVideoBridge.connections = [];
MixxxVideoBridge.positionTimerId = 0;

// Deduplication cache so we only transmit MIDI when values change.
MixxxVideoBridge.lastPos14 = {
    1: -1,
    2: -1
};
MixxxVideoBridge.lastCrossfader14 = -1;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

MixxxVideoBridge.clamp = function(val, min, max) {
    if (val < min) return min;
    if (val > max) return max;
    return val;
};

MixxxVideoBridge.sendPitchBend14 = function(channelIndex0, normalized01) {
    var clamped = MixxxVideoBridge.clamp(normalized01, 0.0, 1.0);
    var val14 = Math.round(clamped * 16383);
    var status = 0xE0 | (channelIndex0 & 0x0F);
    var lsb = val14 & 0x7F;
    var msb = (val14 >> 7) & 0x7F;
    midi.sendShortMsg(status, lsb, msb);
    return val14;
};

MixxxVideoBridge.sendControlCC = function(ccNumber, normalized01) {
    var clamped = MixxxVideoBridge.clamp(normalized01, 0.0, 1.0);
    var val7 = Math.round(clamped * 127);
    midi.sendShortMsg(0xB3, ccNumber & 0x7F, val7 & 0x7F);
};

MixxxVideoBridge.sendBinaryCC = function(ccNumber, active) {
    midi.sendShortMsg(0xB3, ccNumber & 0x7F, active ? 127 : 0);
};

MixxxVideoBridge.sendOverlayPassthrough = function(ccNumber, normalized01) {
    var val7 = Math.round(MixxxVideoBridge.clamp(normalized01, 0.0, 1.0) * 127);
    midi.sendShortMsg(0xB4, ccNumber & 0x7F, val7 & 0x7F);
};

MixxxVideoBridge.sendEQCC = function(ccNumber, eqValue) {
    // Mixxx EQ parameter1/2/3 range is 0.0 (kill) .. 1.0 (neutral) .. 4.0 (boost)
    // Map [0.0..1.0] -> [0..64] and [1.0..4.0] -> [64..127] for symmetric knob feel
    var val7;
    if (eqValue <= 1.0) {
        val7 = Math.round(MixxxVideoBridge.clamp(eqValue, 0.0, 1.0) * 64.0);
    } else {
        val7 = 64 + Math.round(MixxxVideoBridge.clamp((eqValue - 1.0) / 3.0, 0.0, 1.0) * 63.0);
    }
    midi.sendShortMsg(0xB3, ccNumber & 0x7F, val7 & 0x7F);
};

MixxxVideoBridge.sendRateCC = function(deckNum, rateRatio) {
    // Map [0.5 .. 1.5] -> [0 .. 127] with 1.0 -> 64
    var normalized = (rateRatio - 0.5); // 0.0 .. 1.0
    if (rateRatio < 0.0) {
        // Reverse playback indicator clamped to 0
        normalized = 0.0;
    }
    var val7 = Math.round(MixxxVideoBridge.clamp(normalized, 0.0, 1.0) * 127);
    if (Math.abs(rateRatio - 1.0) < 0.0005) {
        val7 = 64;
    }
    midi.sendShortMsg(0xB3, deckNum === 1 ? 7 : 8, val7 & 0x7F);
};

MixxxVideoBridge.encode7Bit = function(value, byteCount) {
    var v = Math.max(0, Math.floor(value));
    var out = [];
    for (var i = byteCount - 1; i >= 0; i--) {
        out[i] = v % 128;
        v = Math.floor(v / 128);
    }
    return out;
};

MixxxVideoBridge.sendTrackFingerprint = function(deckNum) {
    var group = "[Channel" + deckNum + "]";
    var durationSec = engine.getValue(group, "duration") || 0;
    var sampleRate = engine.getValue(group, "track_samplerate") || 0;
    var trackSamples = engine.getValue(group, "track_samples") || 0;

    var durationMs = Math.round(durationSec * 1000.0);
    var durBytes = MixxxVideoBridge.encode7Bit(durationMs, 4);
    var srBytes = MixxxVideoBridge.encode7Bit(sampleRate, 3);
    var smpBytes = MixxxVideoBridge.encode7Bit(trackSamples, 5);

    var sysex = [
        0xF0, 0x7D, 0x4D, 0x56, 0x01, deckNum & 0x7F,
        durBytes[0], durBytes[1], durBytes[2], durBytes[3],
        srBytes[0], srBytes[1], srBytes[2],
        smpBytes[0], smpBytes[1], smpBytes[2], smpBytes[3], smpBytes[4],
        0xF7
    ];

    midi.sendSysexMsg(sysex, sysex.length);
};

// ---------------------------------------------------------------------------
// Event Handlers
// ---------------------------------------------------------------------------

MixxxVideoBridge.sendDeckPlayposition = function(deckNum, force) {
    var group = "[Channel" + deckNum + "]";
    var pos = engine.getValue(group, "playposition");
    var clamped = MixxxVideoBridge.clamp(pos, 0.0, 1.0);
    var val14 = Math.round(clamped * 16383);

    if (force || val14 !== MixxxVideoBridge.lastPos14[deckNum]) {
        MixxxVideoBridge.lastPos14[deckNum] = val14;
        var status = 0xE0 | ((deckNum - 1) & 0x0F);
        midi.sendShortMsg(status, val14 & 0x7F, (val14 >> 7) & 0x7F);
    }
};

MixxxVideoBridge.onCrossfaderChanged = function(value) {
    // Mixxx crossfader is -1.0 (full left / Deck 1) to +1.0 (full right / Deck 2)
    var norm = (MixxxVideoBridge.clamp(value, -1.0, 1.0) + 1.0) * 0.5;
    var val14 = Math.round(norm * 16383);
    if (val14 !== MixxxVideoBridge.lastCrossfader14) {
        MixxxVideoBridge.lastCrossfader14 = val14;
        midi.sendShortMsg(0xE2, val14 & 0x7F, (val14 >> 7) & 0x7F);
    }
};

MixxxVideoBridge.connectSafe = function(group, key, callback) {
    var conn = engine.makeConnection(group, key, callback);
    if (conn) {
        MixxxVideoBridge.connections.push(conn);
        conn.trigger();
    }
    return conn;
};

MixxxVideoBridge.setupDeck = function(deckNum) {
    var group = "[Channel" + deckNum + "]";
    var filterGroup = "[QuickEffectRack1_" + group + "]";

    MixxxVideoBridge.connectSafe(group, "volume", function(value) {
        MixxxVideoBridge.sendControlCC(deckNum === 1 ? 1 : 2, value);
    });

    MixxxVideoBridge.connectSafe(group, "play", function(value) {
        MixxxVideoBridge.sendBinaryCC(deckNum === 1 ? 3 : 4, value > 0);
        // Immediately flush current position on play/pause edge
        MixxxVideoBridge.sendDeckPlayposition(deckNum, true);
    });

    MixxxVideoBridge.connectSafe(group, "track_loaded", function(value) {
        var loaded = value > 0;
        MixxxVideoBridge.sendBinaryCC(deckNum === 1 ? 5 : 6, loaded);
        if (loaded) {
            // Send track fingerprint + initial position slightly after metadata settles
            MixxxVideoBridge.sendTrackFingerprint(deckNum);
            MixxxVideoBridge.sendDeckPlayposition(deckNum, true);
            engine.beginTimer(150, function() {
                if (engine.getValue(group, "track_loaded") > 0) {
                    MixxxVideoBridge.sendTrackFingerprint(deckNum);
                }
            }, true);
        }
    });

    MixxxVideoBridge.connectSafe(group, "rate_ratio", function(value) {
        MixxxVideoBridge.sendRateCC(deckNum, value);
    });

    MixxxVideoBridge.connectSafe(filterGroup, "super1", function(value) {
        MixxxVideoBridge.sendControlCC(deckNum === 1 ? 9 : 10, value);
    });

    MixxxVideoBridge.connectSafe(group, "beat_active", function(value) {
        MixxxVideoBridge.sendBinaryCC(deckNum === 1 ? 11 : 12, value > 0);
    });

    // EQ Low / Mid / High for EQ-reactive GPU video FX
    var eqGroup = "[EqualizerRack1_" + group + "_Effect1]";
    var baseEQCC = deckNum === 1 ? 13 : 16;
    MixxxVideoBridge.connectSafe(eqGroup, "parameter1", function(value) {
        MixxxVideoBridge.sendEQCC(baseEQCC, value);
    });
    MixxxVideoBridge.connectSafe(eqGroup, "parameter2", function(value) {
        MixxxVideoBridge.sendEQCC(baseEQCC + 1, value);
    });
    MixxxVideoBridge.connectSafe(eqGroup, "parameter3", function(value) {
        MixxxVideoBridge.sendEQCC(baseEQCC + 2, value);
    });
};

// ---------------------------------------------------------------------------
// Lifecycle
// ---------------------------------------------------------------------------

MixxxVideoBridge.init = function(id, debugging) {
    print("MixxxVideoBridge: Initializing IAC video sync bridge (id=" + id + ")");

    MixxxVideoBridge.connections = [];
    MixxxVideoBridge.lastPos14[1] = -1;
    MixxxVideoBridge.lastPos14[2] = -1;
    MixxxVideoBridge.lastCrossfader14 = -1;

    MixxxVideoBridge.setupDeck(1);
    MixxxVideoBridge.setupDeck(2);

    MixxxVideoBridge.connectSafe("[Master]", "crossfader", MixxxVideoBridge.onCrossfaderChanged);

    // Force initial playhead sync
    MixxxVideoBridge.sendDeckPlayposition(1, true);
    MixxxVideoBridge.sendDeckPlayposition(2, true);

    // Start 50Hz deduplicated playposition poller
    MixxxVideoBridge.positionTimerId = engine.beginTimer(
        MixxxVideoBridge.POSITION_POLL_MS,
        function() {
            MixxxVideoBridge.sendDeckPlayposition(1, false);
            MixxxVideoBridge.sendDeckPlayposition(2, false);
        }
    );

    print("MixxxVideoBridge: Ready (50Hz 14-bit playhead sync active).");
};

MixxxVideoBridge.shutdown = function() {
    print("MixxxVideoBridge: Shutting down.");

    if (MixxxVideoBridge.positionTimerId !== 0) {
        engine.stopTimer(MixxxVideoBridge.positionTimerId);
        MixxxVideoBridge.positionTimerId = 0;
    }

    for (var i = 0; i < MixxxVideoBridge.connections.length; i++) {
        if (MixxxVideoBridge.connections[i]) {
            MixxxVideoBridge.connections[i].disconnect();
        }
    }
    MixxxVideoBridge.connections = [];
};
