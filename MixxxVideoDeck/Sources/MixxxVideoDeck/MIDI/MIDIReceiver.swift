import CoreMIDI
import Foundation
import QuartzCore

public struct MIDISourceInfo: Identifiable, Hashable, Sendable {
    public let id: MIDIUniqueID
    public let endpoint: MIDIEndpointRef
    public let name: String
    public let isIAC: Bool
}

public protocol MIDIReceiverDelegate: AnyObject {
    func midiReceiver(_ receiver: MIDIReceiver, didUpdatePlayPosition deck: Int, normalizedPosition: Double)
    func midiReceiver(_ receiver: MIDIReceiver, didUpdatePlayState deck: Int, isPlaying: Bool)
    func midiReceiver(_ receiver: MIDIReceiver, didUpdateTrackLoaded deck: Int, isLoaded: Bool)
    func midiReceiver(_ receiver: MIDIReceiver, didReceiveTrackFingerprint fingerprint: TrackFingerprint)
    func midiReceiver(_ receiver: MIDIReceiver, didUpdateSources sources: [MIDISourceInfo], connectedNames: [String])
}

/// Ultra-low-latency CoreMIDI receiver for macOS IAC Driver virtual MIDI bus.
/// Decodes 14-bit Pitch Bend (Deck 1/2 playhead + Master crossfader), Channel 4 CCs,
/// and MixxxVideoBridge SysEx Track Fingerprints directly into `LiveSyncStore`.
public final class MIDIReceiver {
    private let syncStore: LiveSyncStore
    public let midiMapper: MIDIMapper
    public weak var delegate: MIDIReceiverDelegate?

    private var clientRef = MIDIClientRef()
    private var inputPortRef = MIDIPortRef()
    private var connectedEndpoints: Set<MIDIEndpointRef> = []

    /// When nil, connects automatically to all IAC Driver buses for Mixxx deck sync.
    public var selectedSourceID: MIDIUniqueID? = nil {
        didSet { reconnectSources() }
    }

    /// When true, also listens to all hardware MIDI controllers (e.g. Traktor Z1/Z2/F1, pad controllers)
    /// for MIDI Learn & overlay passthrough without interfering with Mixxx deck playhead sync.
    public var listenToHardwareMIDI: Bool = true {
        didSet { reconnectSources() }
    }

    // SysEx reassembly buffer (accessed only on CoreMIDI's serial input callback queue)
    private var inSysEx = false
    private var sysExBuffer: [UInt8] = []

    public private(set) var availableSources: [MIDISourceInfo] = []
    public private(set) var connectedSourceNames: [String] = []
    public private(set) var hardwareSourceNames: [String] = []

    public init(syncStore: LiveSyncStore, midiMapper: MIDIMapper) {
        self.syncStore = syncStore
        self.midiMapper = midiMapper
    }

    deinit {
        stop()
    }

    public func start() {
        let clientStatus = MIDIClientCreateWithBlock("MixxxVideoDeck.MIDI" as CFString, &clientRef) { [weak self] notificationPtr in
            let messageID = notificationPtr.pointee.messageID
            if messageID == .msgSetupChanged || messageID == .msgObjectAdded || messageID == .msgObjectRemoved {
                DispatchQueue.main.async {
                    self?.reconnectSources()
                }
            }
        }
        guard clientStatus == noErr else {
            NSLog("MixxxVideoDeck: MIDIClientCreateWithBlock failed with status %d", clientStatus)
            return
        }

        let portStatus = MIDIInputPortCreateWithBlock(
            clientRef,
            "MixxxVideoDeck.In" as CFString,
            &inputPortRef
        ) { [weak self] packetListPtr, srcConnRefCon in
            let isMixxxSync = (srcConnRefCon == UnsafeMutableRawPointer(bitPattern: 1))
            self?.handlePacketList(packetListPtr, isMixxxSync: isMixxxSync)
        }
        guard portStatus == noErr else {
            NSLog("MixxxVideoDeck: MIDIInputPortCreateWithBlock failed with status %d", portStatus)
            return
        }

        reconnectSources()
    }

    public func stop() {
        for ep in connectedEndpoints {
            MIDIPortDisconnectSource(inputPortRef, ep)
        }
        connectedEndpoints.removeAll()
        if inputPortRef != 0 {
            MIDIPortDispose(inputPortRef)
            inputPortRef = 0
        }
        if clientRef != 0 {
            MIDIClientDispose(clientRef)
            clientRef = 0
        }
    }

    public func reconnectSources() {
        for ep in connectedEndpoints {
            MIDIPortDisconnectSource(inputPortRef, ep)
        }
        connectedEndpoints.removeAll()

        var discovered: [MIDISourceInfo] = []
        let count = MIDIGetNumberOfSources()
        for i in 0..<count {
            let endpoint = MIDIGetSource(i)
            guard endpoint != 0 else { continue }
            let name = Self.endpointName(endpoint)
            let driver = Self.stringProperty(endpoint, kMIDIPropertyDriverOwner) ?? ""
            var uniqueID: MIDIUniqueID = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)
            let isIAC = name.localizedCaseInsensitiveContains("IAC")
                || driver.localizedCaseInsensitiveContains("IAC")
                || driver.localizedCaseInsensitiveContains("AppleMIDIIACDriver")
            discovered.append(MIDISourceInfo(id: uniqueID, endpoint: endpoint, name: name, isIAC: isIAC))
        }

        availableSources = discovered
        var connectedNames: [String] = []
        var hwNames: [String] = []

        for source in discovered {
            let isMixxxSyncSource: Bool
            if let targetID = selectedSourceID {
                isMixxxSyncSource = (source.id == targetID)
            } else {
                isMixxxSyncSource = source.isIAC
            }

            if isMixxxSyncSource {
                let refCon = UnsafeMutableRawPointer(bitPattern: 1)
                let status = MIDIPortConnectSource(inputPortRef, source.endpoint, refCon)
                if status == noErr {
                    connectedEndpoints.insert(source.endpoint)
                    connectedNames.append(source.name)
                }
            } else if listenToHardwareMIDI {
                let refCon = UnsafeMutableRawPointer(bitPattern: 2)
                let status = MIDIPortConnectSource(inputPortRef, source.endpoint, refCon)
                if status == noErr {
                    connectedEndpoints.insert(source.endpoint)
                    hwNames.append(source.name)
                }
            }
        }

        connectedSourceNames = connectedNames
        hardwareSourceNames = hwNames
        DiagLog.log("MIDI sources discovered=\(discovered.map { $0.name }) sync=\(connectedNames) hwPassthrough=\(hwNames)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.delegate?.midiReceiver(self, didUpdateSources: self.availableSources, connectedNames: self.connectedSourceNames)
        }
    }

    // MARK: - Packet Parsing (Real-time CoreMIDI thread)

    private func handlePacketList(_ packetListPtr: UnsafePointer<MIDIPacketList>, isMixxxSync: Bool) {
        let numPackets = Int(packetListPtr.pointee.numPackets)
        guard numPackets > 0 else { return }

        let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \.data) ?? 10
        var packetPtr = UnsafeRawPointer(packetListPtr)
            .advanced(by: MemoryLayout<MIDIPacketList>.offset(of: \.packet) ?? 4)
            .assumingMemoryBound(to: MIDIPacket.self)

        for _ in 0..<numPackets {
            let length = Int(packetPtr.pointee.length)
            if length > 0 {
                let bytesPtr = UnsafeRawPointer(packetPtr)
                    .advanced(by: dataOffset)
                    .assumingMemoryBound(to: UInt8.self)
                let buffer = UnsafeBufferPointer(start: bytesPtr, count: length)
                parseMIDIStream(buffer, isMixxxSync: isMixxxSync)
            }
            packetPtr = UnsafePointer(MIDIPacketNext(packetPtr))
        }
    }

    private func parseMIDIStream(_ bytes: UnsafeBufferPointer<UInt8>, isMixxxSync: Bool) {
        var i = 0
        let count = bytes.count

        while i < count {
            let b = bytes[i]

            if inSysEx {
                if b == 0xF7 {
                    sysExBuffer.append(b)
                    if isMixxxSync {
                        processSysEx(sysExBuffer)
                    }
                    sysExBuffer.removeAll(keepingCapacity: true)
                    inSysEx = false
                    i += 1
                    continue
                } else if b >= 0x80 && b < 0xF8 {
                    sysExBuffer.removeAll(keepingCapacity: true)
                    inSysEx = false
                } else if b < 0x80 {
                    if sysExBuffer.count < 256 {
                        sysExBuffer.append(b)
                    }
                    i += 1
                    continue
                } else {
                    i += 1
                    continue
                }
            }

            if b == 0xF0 {
                inSysEx = true
                sysExBuffer.removeAll(keepingCapacity: true)
                sysExBuffer.append(b)
                i += 1
                continue
            }

            if b >= 0xF8 {
                i += 1
                continue
            }

            let statusType = b & 0xF0
            switch statusType {
            case 0xE0: // Pitch Bend (3 bytes: status, lsb, msb)
                guard i + 2 < count else { return }
                if isMixxxSync {
                    let channel = Int(b & 0x0F)
                    let lsb = Int(bytes[i + 1] & 0x7F)
                    let msb = Int(bytes[i + 2] & 0x7F)
                    let val14 = (msb << 7) | lsb
                    handlePitchBend(channel: channel, value14: val14)
                }
                i += 3

            case 0xB0: // Control Change (3 bytes: status, cc, val)
                guard i + 2 < count else { return }
                let channel = Int(b & 0x0F)
                let cc = bytes[i + 1] & 0x7F
                let val = bytes[i + 2] & 0x7F
                if isMixxxSync {
                    handleControlChange(channel: channel, cc: cc, value: val)
                }
                midiMapper.handleIncoming(kind: .cc, channel: UInt8(channel), number: cc, value: val, isMixxxSyncSource: isMixxxSync)
                i += 3

            case 0x90: // Note On (3 bytes: status, note, velocity)
                guard i + 2 < count else { return }
                let channel = UInt8(b & 0x0F)
                let note = bytes[i + 1] & 0x7F
                let vel = bytes[i + 2] & 0x7F
                midiMapper.handleIncoming(kind: .note, channel: channel, number: note, value: vel, isMixxxSyncSource: isMixxxSync)
                i += 3

            case 0x80: // Note Off (3 bytes)
                guard i + 2 < count else { return }
                let channel = UInt8(b & 0x0F)
                let note = bytes[i + 1] & 0x7F
                midiMapper.handleIncoming(kind: .note, channel: channel, number: note, value: 0, isMixxxSyncSource: isMixxxSync)
                i += 3

            case 0xA0: // Poly Aftertouch (3 bytes)
                i += 3

            case 0xC0, 0xD0: // 2-byte messages
                i += 2

            case 0xF0:
                if b == 0xF1 || b == 0xF3 { i += 2 }
                else if b == 0xF2 { i += 3 }
                else { i += 1 }

            default:
                i += 1
            }
        }
    }

    private func handlePitchBend(channel: Int, value14: Int) {
        let now = CACurrentMediaTime()
        let norm01 = Double(value14) / 16383.0

        switch channel {
        case 0: // 0xE0 -> Deck 1 playposition
            syncStore.update { state in
                state.deck1.normalizedPosition = norm01
                state.deck1.positionUpdatedAt = now
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
            delegate?.midiReceiver(self, didUpdatePlayPosition: 1, normalizedPosition: norm01)

        case 1: // 0xE1 -> Deck 2 playposition
            syncStore.update { state in
                state.deck2.normalizedPosition = norm01
                state.deck2.positionUpdatedAt = now
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
            delegate?.midiReceiver(self, didUpdatePlayPosition: 2, normalizedPosition: norm01)

        case 2: // 0xE2 -> Master crossfader (-1.0 .. +1.0)
            let xfader = Float(norm01 * 2.0 - 1.0)
            syncStore.update { state in
                state.crossfader = xfader
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }

        default:
            break
        }
    }

    private func handleControlChange(channel: Int, cc: UInt8, value: UInt8) {
        // MixxxVideoBridge uses Channel 4 (0-indexed channel 3, status 0xB3)
        guard channel == 3 else { return }
        let now = CACurrentMediaTime()
        let norm = Float(value) / 127.0

        switch cc {
        case 1: // Deck 1 volume
            syncStore.update { state in
                state.deck1.volume = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 2: // Deck 2 volume
            syncStore.update { state in
                state.deck2.volume = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 3: // Deck 1 play
            let playing = value >= 64
            syncStore.update { state in
                state.deck1.isPlaying = playing
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
            delegate?.midiReceiver(self, didUpdatePlayState: 1, isPlaying: playing)
        case 4: // Deck 2 play
            let playing = value >= 64
            syncStore.update { state in
                state.deck2.isPlaying = playing
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
            delegate?.midiReceiver(self, didUpdatePlayState: 2, isPlaying: playing)
        case 5: // Deck 1 track_loaded
            let loaded = value >= 64
            DiagLog.log("MIDI CC5 Deck1 track_loaded=\(loaded)")
            syncStore.update { state in
                state.deck1.isTrackLoaded = loaded
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
            delegate?.midiReceiver(self, didUpdateTrackLoaded: 1, isLoaded: loaded)
        case 6: // Deck 2 track_loaded
            let loaded = value >= 64
            DiagLog.log("MIDI CC6 Deck2 track_loaded=\(loaded)")
            syncStore.update { state in
                state.deck2.isTrackLoaded = loaded
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
            delegate?.midiReceiver(self, didUpdateTrackLoaded: 2, isLoaded: loaded)
        case 7: // Deck 1 rate_ratio
            let ratio = value == 64 ? 1.0 : (0.5 + Double(value) / 127.0)
            syncStore.update { state in
                state.deck1.rateRatio = ratio
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 8: // Deck 2 rate_ratio
            let ratio = value == 64 ? 1.0 : (0.5 + Double(value) / 127.0)
            syncStore.update { state in
                state.deck2.rateRatio = ratio
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 9: // Deck 1 filter super1
            syncStore.update { state in
                state.deck1.filterKnob = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 10: // Deck 2 filter super1
            syncStore.update { state in
                state.deck2.filterKnob = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 11: // Deck 1 beat_active
            let active = value >= 64
            syncStore.update { state in
                state.deck1.beatActive = active
                if active {
                    if state.deck1.lastBeatTime > 0 {
                        let dt = now - state.deck1.lastBeatTime
                        if dt >= 0.25 && dt <= 1.25 {
                            state.deck1.beatIntervalSec = state.deck1.beatIntervalSec * 0.65 + dt * 0.35
                        }
                    }
                    state.deck1.lastBeatTime = now
                    state.deck1.beatCount &+= 1
                }
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 12: // Deck 2 beat_active
            let active = value >= 64
            syncStore.update { state in
                state.deck2.beatActive = active
                if active {
                    if state.deck2.lastBeatTime > 0 {
                        let dt = now - state.deck2.lastBeatTime
                        if dt >= 0.25 && dt <= 1.25 {
                            state.deck2.beatIntervalSec = state.deck2.beatIntervalSec * 0.65 + dt * 0.35
                        }
                    }
                    state.deck2.lastBeatTime = now
                    state.deck2.beatCount &+= 1
                }
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 13: // Deck 1 EQ Low
            syncStore.update { state in
                state.deck1.eqLow = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 14: // Deck 1 EQ Mid
            syncStore.update { state in
                state.deck1.eqMid = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 15: // Deck 1 EQ High
            syncStore.update { state in
                state.deck1.eqHigh = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 16: // Deck 2 EQ Low
            syncStore.update { state in
                state.deck2.eqLow = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 17: // Deck 2 EQ Mid
            syncStore.update { state in
                state.deck2.eqMid = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        case 18: // Deck 2 EQ High
            syncStore.update { state in
                state.deck2.eqHigh = norm
                state.lastMIDIEventTime = now
                state.midiMessageCount &+= 1
            }
        default:
            break
        }
    }

    private func processSysEx(_ bytes: [UInt8]) {
        DiagLog.log("MIDI SysEx received len=\(bytes.count) head=\(bytes.prefix(6).map { String(format: "%02X", $0) }.joined(separator: " "))")
        // Expected Track Fingerprint:
        // [0xF0, 0x7D, 0x4D, 0x56, 0x01, deck, d0, d1, d2, d3, s0, s1, s2, t0, t1, t2, t3, t4, 0xF7]
        guard bytes.count == 19,
              bytes[0] == 0xF0,
              bytes[1] == 0x7D,
              bytes[2] == 0x4D,
              bytes[3] == 0x56,
              bytes[4] == 0x01,
              bytes[18] == 0xF7 else {
            return
        }

        let deck = Int(bytes[5])
        guard deck == 1 || deck == 2 else { return }

        let durationMs = UInt32(decode7Bit(bytes[6...9]))
        let sampleRate = UInt32(decode7Bit(bytes[10...12]))
        let trackSamples = decode7Bit(bytes[13...17])

        DiagLog.log("MIDI TrackFingerprint deck=\(deck) durMs=\(durationMs) sr=\(sampleRate) samples=\(trackSamples)")

        let now = CACurrentMediaTime()
        syncStore.update { state in
            state.lastMIDIEventTime = now
            state.midiMessageCount &+= 1
        }

        let fingerprint = TrackFingerprint(
            deck: deck,
            durationMs: durationMs,
            sampleRate: sampleRate,
            trackSamples: trackSamples
        )
        delegate?.midiReceiver(self, didReceiveTrackFingerprint: fingerprint)
    }

    private func decode7Bit(_ slice: ArraySlice<UInt8>) -> UInt64 {
        var result: UInt64 = 0
        for byte in slice {
            result = (result << 7) | UInt64(byte & 0x7F)
        }
        return result
    }

    // MARK: - CoreMIDI String Helpers

    private static func endpointName(_ endpoint: MIDIEndpointRef) -> String {
        if let displayName = stringProperty(endpoint, kMIDIPropertyDisplayName), !displayName.isEmpty {
            return displayName
        }
        if let name = stringProperty(endpoint, kMIDIPropertyName), !name.isEmpty {
            return name
        }
        return "MIDI Source \(endpoint)"
    }

    private static func stringProperty(_ obj: MIDIObjectRef, _ property: CFString) -> String? {
        var unmanaged: Unmanaged<CFString>?
        let status = MIDIObjectGetStringProperty(obj, property, &unmanaged)
        guard status == noErr, let cfStr = unmanaged?.takeRetainedValue() else { return nil }
        return cfStr as String
    }
}
