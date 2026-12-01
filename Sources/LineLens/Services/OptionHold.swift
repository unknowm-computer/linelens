import CoreGraphics

/// Samples the current session on the overlay's existing update tick.
struct OptionHold {
    private var startedAt: ContinuousClock.Instant?
    private var suppressedUntilRelease = false
    private var lastKeyDownCount: UInt32?

    mutating func update(
        flags: CGEventFlags = CGEventSource.flagsState(.combinedSessionState),
        keyDownCount: UInt32 = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
        at now: ContinuousClock.Instant = .now
    ) -> Bool {
        // The aggregate counter detects Option + another key without reading the key itself.
        let keyPressed = lastKeyDownCount.map { $0 != keyDownCount } ?? false
        lastKeyDownCount = keyDownCount
        guard flags.contains(.maskAlternate) else {
            startedAt = nil
            suppressedUntilRelease = false
            return false
        }

        let otherModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskShift, .maskSecondaryFn]
        if keyPressed || !flags.intersection(otherModifiers).isEmpty {
            suppressedUntilRelease = true
        }
        guard !suppressedUntilRelease else { return false }
        guard let startedAt else {
            self.startedAt = now
            return false
        }
        return now - startedAt >= .milliseconds(300)
    }

    mutating func reset() {
        self = OptionHold()
    }
}
