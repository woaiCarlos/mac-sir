import Foundation

/// The three response levels of the reference's adaptive pointer filter.
///
/// The response level is a three case enum whose raw values are the strings
/// `smooth`, `balanced` and `responsive`; the initialiser starts on
/// `balanced`.  Each level selects one row of three static tables, which
/// hold the constants below.
public enum AdaptiveFilterResponse: String, CaseIterable, Codable, Sendable {

    case smooth
    case balanced
    case responsive

    /// The divisor the finger speed is scaled by: `speed / divisor` is the
    /// progress between `blendStart` and `blendEnd`.
    public var divisor: Double {
        switch self {
        case .smooth: return 1.35
        case .balanced: return 1.10
        case .responsive: return 0.78
        }
    }

    /// The share of a frame's movement the filter lets through while the
    /// finger rests.
    public var blendStart: Double {
        switch self {
        case .smooth: return 0.10
        case .balanced: return 0.16
        case .responsive: return 0.28
        }
    }

    /// The share of a frame's movement the filter lets through at full speed.
    public var blendEnd: Double {
        switch self {
        case .smooth: return 0.68
        case .balanced: return 0.88
        case .responsive: return 0.96
        }
    }

    /// The name shown in the settings window.
    public var title: String {
        switch self {
        case .smooth: return L("平滑")
        case .balanced: return L("均衡")
        case .responsive: return L("跟手")
        }
    }
}

/// `A2854PointerStability.jitterRadius(base:normalizedPressure:)` of the
/// original.
///
/// The name says A2854, but the call site is the common frame path of
/// `process`, so it runs for the A1962 as well.
public enum PointerStability {

    /// `the pointer dead zone`: written once in the initialiser of
    /// the reference and never changed, so it is a constant here.
    public static let deadzoneBase: Double = 0.001

    /// The smallest radius the reference lets through.
    public static let minimumRadius: Double = 0.00005

    /// The radius inside which a movement counts as jitter.
    ///
    /// A light contact gets a larger radius, a heavy one a smaller radius:
    /// the factor runs from 1.35 + 0.85 (a contact at or below 0.18) up to
    /// 1.35 + 2.05 (a contact at or above 0.70).
    public static func jitterRadius(base: Double = deadzoneBase,
                                    normalizedPressure: Double?) -> Double {
        let pressure = min(max(normalizedPressure ?? 0, 0), 1)
        let heavy = min(max((pressure - 0.28) / 0.42, 0), 1)
        let radiusBase = max(base, 0.0014)
        let light = max((0.18 - pressure) / 0.18, 0)
        let factor = 1.35 + 0.85 * light + 2.05 * heavy
        return max(radiusBase * factor, minimumRadius)
    }
}

/// The adaptive pointer filter of the reference (`AdaptivePointerFilter`,
/// 613 instructions).
///
/// The filter works on **absolute** touch positions and has to see every
/// frame of a gesture, including the ones that do not move: it keeps its own
/// interval, its own speed estimate and two freeze timers.  It returns the
/// position the pointer should be at; the movement of a frame is the
/// difference between two of its results.
///
/// The reference's touch handler re-anchors the filter (the inlined reset at
/// six places in `process`) whenever it starts a gesture, stops delivering
/// or suppresses the pointer.  `reset(at:timestamp:)` is that state.
public struct AdaptivePointerFilter {

    // MARK: Configuration
    //
    // The four values the reference's initialiser writes at the offsets
    // 0xb0, 0xb8, 0xc0 and 0xc8 of the struct.  The last three are the
    // fallback of a nil response, and they are the values of `balanced`.

    /// The radius used when the caller passes no jitter radius.
    public var defaultJitterRadius: Double = 0.001
    /// The blend start used when the caller passes no response.
    public var defaultBlendStart: Double = 0.16
    /// The blend end used when the caller passes no response.
    public var defaultBlendEnd: Double = 0.88
    /// The divisor used when the caller passes no response; the same field
    /// also scales the two speed comparisons of the reversal check.
    public var defaultDivisor: Double = 1.10

    // MARK: State

    /// The position the filter returned last.
    private var filteredX: Double = 0
    private var filteredY: Double = 0
    /// The reference clears this flag on every call and only its initialiser
    /// sets it, so the first call takes the reset path.
    private var needsReset = true
    /// The raw position of the last frame.
    private var rawX: Double = 0
    private var rawY: Double = 0
    /// Whether `rawX` / `rawY` belong to an earlier frame.
    private var hasRawPosition = false
    /// When the last frame arrived.
    private var lastTimestamp: Double = 0
    /// Whether `lastTimestamp` belongs to an earlier frame.
    private var hasTimestamp = false
    /// A decaying speed estimate that only grows on small movements, so it
    /// follows the jitter and not the travel.
    private var smoothedSpeed: Double = 0.0005
    private var previousPressure: Double?
    private var previousContactArea: Double?
    /// While the timestamp is below this, the pointer holds still.
    private var riseFreezeUntil: Double?
    /// The second hold timer, armed by the movement checks.
    private var movementFreezeUntil: Double?
    /// The movement of the last frame, when it was a movement.
    private var previousDelta: (x: Double, y: Double)?
    /// The finger speed of the last frame.
    private var lastSpeed: Double = 0
    /// The time of the steady small movements since the last frame that
    /// broke the pattern.
    private var accumulatedTime: Double = 0

    public init() {}

    /// Anchors the filter at a position and a timestamp.
    ///
    /// This is the state the reference's touch handler writes when it starts a
    /// gesture, stops delivering or suppresses the pointer: the next frame
    /// then carries no movement and no interval.
    public mutating func reset(at position: CGPoint, timestamp: Double) {
        filteredX = Double(position.x)
        filteredY = Double(position.y)
        needsReset = false
        rawX = filteredX
        rawY = filteredY
        hasRawPosition = true
        lastTimestamp = timestamp
        hasTimestamp = true
        smoothedSpeed = 0.5 * defaultJitterRadius
        previousPressure = nil
        previousContactArea = nil
        riseFreezeUntil = nil
        movementFreezeUntil = nil
        previousDelta = nil
        accumulatedTime = 0
        // `lastSpeed` keeps its value: the reference does not write offset
        // 0xa0 here.
    }

    /// The position the pointer should be at for this frame.
    ///
    /// - Parameters:
    ///   - position: the raw position of the contact, as a fraction of the
    ///     surface.
    ///   - timestamp: when the frame arrived, in seconds.
    ///   - jitterRadius: `PointerStability.jitterRadius(base:normalizedPressure:)`.
    ///   - response: the response level; nil uses the stored defaults.
    ///   - pressure: the normalised pressure of the contact.
    ///   - contactArea: the contact area; the A1962 does not report one and
    ///     the reference passes nil as well.
    ///   - pressureRiseFreezeThreshold: the pressure rise that freezes the
    ///     pointer; the reference passes 0.045.
    public mutating func update(position: CGPoint,
                                timestamp: Double,
                                jitterRadius: Double?,
                                response: AdaptiveFilterResponse?,
                                pressure: Double?,
                                contactArea: Double?,
                                pressureRiseFreezeThreshold: Double?) -> CGPoint {
        let x = Double(position.x)
        let y = Double(position.y)
        let previousFilteredX = filteredX
        let previousFilteredY = filteredY

        // The first call of a fresh filter: anchor and report the position.
        if needsReset {
            filteredX = x
            filteredY = y
            needsReset = false
            rawX = x
            rawY = y
            hasRawPosition = true
            lastTimestamp = timestamp
            hasTimestamp = true
            smoothedSpeed = 0.5 * defaultJitterRadius
            previousPressure = nil
            previousContactArea = nil
            riseFreezeUntil = nil
            movementFreezeUntil = nil
            previousDelta = nil
            accumulatedTime = 0
            return position
        }

        // The interval since the last frame, clamped the way the reference
        // clamps it: an early frame counts as 1/240 s, a late one as 1/30 s.
        let rawInterval = hasTimestamp ? timestamp - lastTimestamp : 0
        let interval = rawInterval <= 1.0 / 240.0 ? 1.0 / 240.0 : min(rawInterval, 1.0 / 30.0)
        lastTimestamp = timestamp
        hasTimestamp = true

        let deltaX = hasRawPosition ? x - rawX : 0
        let deltaY = hasRawPosition ? y - rawY : 0
        let distance = hypot(deltaX, deltaY)
        rawX = x
        rawY = y
        hasRawPosition = true

        // The speed estimate only grows on small movements: below 0.006
        // points it is blended with the distance, above it decays by 0.92.
        if distance < 0.006 {
            smoothedSpeed = 0.86 * smoothedSpeed + 0.14 * distance
        } else {
            smoothedSpeed = 0.92 * smoothedSpeed
        }

        // How much the contact changed since the last frame.
        var pressureChange = 0.0
        if let pressure, let previousPressure {
            pressureChange = abs(pressure - previousPressure) * 3.5
        }
        var contactAreaChange = 0.0
        if let contactArea, let previousContactArea {
            // The reference divides first and multiplies afterwards.
            contactAreaChange = abs(contactArea - previousContactArea)
                / max(abs(previousContactArea), 0.01) * 0.35
        }

        // A contact that lands hard freezes the pointer for 45 ms.
        if let threshold = pressureRiseFreezeThreshold,
           let pressure, let previousPressure,
           pressure - previousPressure >= threshold {
            riseFreezeUntil = timestamp + 0.045
        }
        previousPressure = pressure
        previousContactArea = contactArea

        if let until = riseFreezeUntil, timestamp < until {
            return CGPoint(x: previousFilteredX, y: previousFilteredY)
        }

        // MARK: The radius of this frame

        let radius = max(jitterRadius ?? defaultJitterRadius, PointerStability.minimumRadius)
        riseFreezeUntil = nil

        // A light contact widens the radius, a heavy one narrows it.
        var confidence = 1.0
        if let pressure {
            let ratio = (pressure - 0.02) / 0.2
            confidence = ratio <= 0 ? 1.65 : 1 + 0.65 * (1 - min(ratio, 1))
        }
        let instability = min(pressureChange + contactAreaChange, 1)
        let effectiveRadius = max(radius * (1.8 * instability + confidence),
                                  smoothedSpeed * (instability + 2.2))
        let jitter = min(effectiveRadius, max(4 * radius, 0.0048))
        let speed = distance / interval

        // MARK: The direction and the steady movement

        // The reference loads the speed of the last frame before it stores the
        // speed of this one, and both comparisons below read that old value.
        let speedBefore = lastSpeed
        var accumulated = 0.0
        if let previousDelta {
            let dot = deltaX * previousDelta.x + deltaY * previousDelta.y
            // A slow reversal right after a fast movement: hold still and
            // remember the new direction.
            if 0.8 * defaultDivisor <= speedBefore, dot < 0, speed < 0.35 * defaultDivisor {
                self.previousDelta = (deltaX, deltaY)
                lastSpeed = speed
                return CGPoint(x: previousFilteredX, y: previousFilteredY)
            }
            let previousMagnitude = hypot(previousDelta.x, previousDelta.y)
            if distance > 0, previousMagnitude > 0 {
                let cosine = dot / (distance * previousMagnitude)
                if isSteadyMovement(distance: distance, radius: radius, instability: instability),
                   cosine >= 0.65 {
                    accumulated = interval + accumulatedTime
                }
            }
        } else if isSteadyMovement(distance: distance, radius: radius, instability: instability) {
            accumulated = interval + accumulatedTime
        }
        previousDelta = (deltaX, deltaY)
        lastSpeed = speed
        accumulatedTime = accumulated

        // MARK: The hold timer

        var holdThreshold: Double
        if accumulated >= 0.0125 {
            movementFreezeUntil = timestamp + 0.14
            holdThreshold = max(0.08 * jitter, 0.00005)
            if distance <= holdThreshold { return CGPoint(x: previousFilteredX, y: previousFilteredY) }
            if let until = movementFreezeUntil, timestamp < until {
                movementFreezeUntil = timestamp + 0.12
            }
        } else {
            if 1.5 * jitter < distance {
                movementFreezeUntil = timestamp + 0.14
            } else if movementFreezeUntil == nil {
                return CGPoint(x: previousFilteredX, y: previousFilteredY)
            }
            if let until = movementFreezeUntil, timestamp >= until {
                return CGPoint(x: previousFilteredX, y: previousFilteredY)
            }
            holdThreshold = max(0.28 * jitter, 0.00012)
            if distance <= holdThreshold { return CGPoint(x: previousFilteredX, y: previousFilteredY) }
            movementFreezeUntil = timestamp + 0.12
        }

        // MARK: How much of the movement reaches the pointer

        let divisor = response?.divisor ?? defaultDivisor
        let progress = min(max(speed / divisor, 0), 1)
        let start = response?.blendStart ?? defaultBlendStart
        let end = response?.blendEnd ?? defaultBlendEnd
        var coefficient = start + progress * (end - start)
        coefficient = max((1 - 0.48 * instability) * coefficient, 0.65 * start)
        // A frame-rate independent smoothing: the exponent is 120 times the
        // interval, so the same movement reaches the same share at 60 Hz and
        // at 120 Hz.
        var share = 1 - pow(1 - coefficient, 120 * interval)
        if share <= 0.85 * end, accumulated >= 0.0125 {
            share = 0.85 * end
        }
        let raised = max(share, 0.84)
        var blend = speed >= 0.35 * divisor ? share : raised
        if 0.8 * defaultDivisor > speedBefore { blend = share }
        let ceiling = max(share, 0.96 * (1 - 0.42 * instability))
        blend = divisor > speed ? blend : ceiling

        var outputX = previousFilteredX + deltaX * blend
        var outputY = previousFilteredY + deltaY * blend

        // The output may never run against the movement that produced it.
        if holdThreshold < distance {
            let movedX = outputX - previousFilteredX
            let movedY = outputY - previousFilteredY
            if deltaX * movedX + deltaY * movedY < 0 {
                outputX = previousFilteredX
                outputY = previousFilteredY
            }
        }

        filteredX = outputX
        filteredY = outputY
        needsReset = false
        return CGPoint(x: outputX, y: outputY)
    }

    /// Whether the frame counts as a small, steady movement.
    ///
    /// The reference compares the travel against `0.16 * radius` (or against
    /// 0.00008 when that is smaller) and asks for a contact that is not
    /// changing much.
    private func isSteadyMovement(distance: Double,
                                  radius: Double,
                                  instability: Double) -> Bool {
        if 0.16 * radius >= 0.00008 {
            if 0.16 * radius > distance { return false }
        } else if distance < 0.00008 {
            return false
        }
        return instability < 0.8
    }
}
