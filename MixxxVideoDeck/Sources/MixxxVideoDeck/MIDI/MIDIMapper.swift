import Foundation
import os

/// Persistent MIDI Learn & Channel-5 Passthrough mapper for MixxxVision overlay controls.
/// Safe to query directly from the real-time CoreMIDI thread via `OSAllocatedUnfairLock`.
public final class MIDIMapper: @unchecked Sendable {
    private static let bindingsKey = "MixxxVision.MIDIBindings.v1"

    private struct Storage {
        var bindings: [MIDIControlAction: MIDIBinding] = [:]
        var learningAction: MIDIControlAction? = nil
        var enableCh5Passthrough: Bool = true
        var lastEventDescription: String = "Move any MIDI knob/button…"
        // Track previous button states so rising-edge triggers don't double-fire on release
        var lastTriggerHigh: [MIDIBinding: Bool] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    public var onActionTriggered: ((_ action: MIDIControlAction, _ normalizedValue: Float) -> Void)?
    public var onBindingsChanged: (() -> Void)?

    public init() {
        loadSavedBindings()
    }

    public var allBindings: [MIDIControlAction: MIDIBinding] {
        lock.withLockUnchecked { $0.bindings }
    }

    public var learningAction: MIDIControlAction? {
        lock.withLockUnchecked { $0.learningAction }
    }

    public var lastEventDescription: String {
        lock.withLockUnchecked { $0.lastEventDescription }
    }

    public var enableCh5Passthrough: Bool {
        get { lock.withLockUnchecked { $0.enableCh5Passthrough } }
        set {
            lock.withLockUnchecked { $0.enableCh5Passthrough = newValue }
            notifyChanged()
        }
    }

    public func armLearn(for action: MIDIControlAction) {
        lock.withLockUnchecked { state in
            state.learningAction = (state.learningAction == action) ? nil : action
        }
        notifyChanged()
    }

    public func cancelLearn() {
        lock.withLockUnchecked { $0.learningAction = nil }
        notifyChanged()
    }

    public func clearBinding(for action: MIDIControlAction) {
        lock.withLockUnchecked { state in
            _ = state.bindings.removeValue(forKey: action)
        }
        saveBindings()
        notifyChanged()
    }

    public func clearAllBindings() {
        lock.withLockUnchecked { state in
            state.bindings.removeAll()
            state.learningAction = nil
        }
        saveBindings()
        notifyChanged()
    }

    public func replaceBindings(_ newBindings: [MIDIControlAction: MIDIBinding]) {
        lock.withLockUnchecked { state in
            state.bindings = newBindings
            state.learningAction = nil
        }
        saveBindings()
        notifyChanged()
    }

    /// Processes an incoming CC or Note message (called from CoreMIDI thread).
    /// Returns true if consumed by MIDI Learn or matched to an action.
    @discardableResult
    public func handleIncoming(kind: MIDIBinding.Kind, channel: UInt8, number: UInt8, value: UInt8, isMixxxSyncSource: Bool) -> Bool {
        // Ignore MixxxVideoBridge internal sync telemetry on Channel 4 (0-indexed 3) CC 1..18
        if isMixxxSyncSource && kind == .cc && channel == 3 && number >= 1 && number <= 18 {
            return false
        }

        let binding = MIDIBinding(kind: kind, channel: channel, number: number)
        let norm = Float(value) / 127.0
        let eventText = "\(binding.displayText) = \(value)"

        // 1. If MIDI Learn is armed, capture Note On (vel > 0) or CC immediately
        let learnedAction: MIDIControlAction? = lock.withLockUnchecked { state in
            state.lastEventDescription = eventText
            guard let target = state.learningAction else { return nil }
            if kind == .note && value == 0 { return nil } // Ignore Note Off when learning
            // Remove any prior action using the same binding so controls don't collide
            for (existingAction, existingBinding) in state.bindings where existingBinding == binding {
                state.bindings.removeValue(forKey: existingAction)
            }
            state.bindings[target] = binding
            state.learningAction = nil
            return target
        }

        if let learnedAction {
            DiagLog.log("MIDI Learn bound \(learnedAction.rawValue) -> \(binding.displayText)")
            saveBindings()
            notifyChanged()
            return true
        }

        // 2. Match explicit user MIDI-Learned bindings first
        var matchedActions: [MIDIControlAction] = []
        let ch5Enabled: Bool = lock.withLockUnchecked { state in
            for (action, b) in state.bindings where b == binding {
                matchedActions.append(action)
            }
            return state.enableCh5Passthrough
        }

        // 3. Also support built-in Channel 5 (0-indexed 4, 0xB4) CC 20..31 Passthrough from Mixxx / controllers
        if matchedActions.isEmpty && ch5Enabled && kind == .cc && channel == 4 {
            if let passthroughAction = MIDIControlAction.allCases.first(where: { $0.defaultPassthroughCC == number }) {
                matchedActions.append(passthroughAction)
            }
        }

        guard !matchedActions.isEmpty else {
            notifyChanged()
            return false
        }

        for action in matchedActions {
            if action.isContinuous {
                DispatchQueue.main.async { [weak self] in
                    self?.onActionTriggered?(action, norm)
                }
            } else {
                // Rising-edge trigger for buttons/pads (ignore release / 0)
                let isHigh = value >= 64 || (kind == .note && value > 0)
                let shouldFire: Bool = lock.withLockUnchecked { state in
                    let wasHigh = state.lastTriggerHigh[binding] ?? false
                    state.lastTriggerHigh[binding] = isHigh
                    return isHigh && !wasHigh
                }
                if shouldFire {
                    DispatchQueue.main.async { [weak self] in
                        self?.onActionTriggered?(action, norm)
                    }
                }
            }
        }

        return true
    }

    private func loadSavedBindings() {
        guard let data = UserDefaults.standard.data(forKey: Self.bindingsKey),
              let decoded = try? JSONDecoder().decode([MIDIControlAction: MIDIBinding].self, from: data) else {
            return
        }
        lock.withLockUnchecked { $0.bindings = decoded }
    }

    private func saveBindings() {
        let copy = lock.withLockUnchecked { $0.bindings }
        if let data = try? JSONEncoder().encode(copy) {
            UserDefaults.standard.set(data, forKey: Self.bindingsKey)
        }
    }

    private func notifyChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.onBindingsChanged?()
        }
    }
}
