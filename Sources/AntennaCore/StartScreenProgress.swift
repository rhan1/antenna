/// How far the first channel after the app's start has come. The start screen shows these steps and leaves for good with
/// the first picture (but stays long enough to be seen), when the channel gives up, when the owner skips it, or when something else is on.
public struct StartScreenProgress: Equatable, Sendable {
    /// Real steps only: the bar never moves by itself.
    public enum Step: Int, Comparable, Sendable {
        case opening, channelKnown, addressFound, dataArrived, picture
        public static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
    }
    /// Seconds it stays at least: nobody sees a start screen that flashes by.
    public static let shortest = 3.0
    public private(set) var step = Step.opening
    public private(set) var ended = false
    public private(set) var channel: String?
    public var fraction: Double { Double(step.rawValue) / Double(Step.picture.rawValue) }

    public init() {}

    /// `reached` is what the player reports for `channel`; `over` is true once the start is no longer what is going on.
    public mutating func observe(channel now: String?, reached: Step, seenLongEnough: Bool = true, over: Bool) {
        guard !ended else { return }
        if over { ended = true; return }
        guard let now else { return }
        if let channel, channel != now { ended = true; return }
        channel = now
        step = max(step, reached, .channelKnown)
        if step == .picture, seenLongEnough { ended = true }
    }

    public mutating func skip() { ended = true }
}
