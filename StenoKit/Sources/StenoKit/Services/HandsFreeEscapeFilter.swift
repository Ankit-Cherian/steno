import Foundation

/// Decides what the event tap does with Escape. While a hands-free recording is on, a plain Escape
/// discards it and never reaches the app being dictated into: the key-down, its repeats and its
/// key-up are all swallowed. Every other Escape passes through.
public struct HandsFreeEscapeFilter: Sendable, Equatable {
    public struct Decision: Sendable, Equatable {
        public var swallow = false
        public var discard = false
        /// The swallowed press ended, so the tap may go if nothing else needs it.
        public var ended = false

        public static let pass = Decision()
    }

    public static let escapeKeyCode: UInt16 = 53

    /// True only while a hands-free recording is running.
    public var isArmed = false
    /// Escape is down and its key-down was swallowed, so its repeats and key-up must be too, even
    /// though the recording has already ended.
    public private(set) var isHoldingKey = false

    public init() {}

    public mutating func handle(_ event: HandsFreeKeyFilter.Event) -> Decision {
        switch event {
        case .keyDown(Self.escapeKeyCode, let isRepeat, let hasModifiers):
            if isRepeat { return Decision(swallow: isHoldingKey) }
            // A new press: the key-up of a swallowed one was lost.
            let lostKeyUp = isHoldingKey
            isHoldingKey = isArmed && !hasModifiers
            return Decision(swallow: isHoldingKey, discard: isHoldingKey, ended: lostKeyUp && !isHoldingKey)
        case .keyUp(Self.escapeKeyCode):
            guard isHoldingKey else { return .pass }
            isHoldingKey = false
            return Decision(swallow: true, ended: true)
        default:
            return .pass
        }
    }
}
