
import Foundation

// MARK: - The delivery frames

/// PointerFrameAccumulator of the reference.
///
/// Three functions, all read from the binary: append,
/// drainDelta and drain.
///
/// The accumulator is a queue of delivery frames.  A movement that arrives
/// while the queue is not empty is added to the **last** frame, so every touch
/// frame that arrives between two ticks of the delivery timer ends up in one
/// movement; a tick takes the **oldest** frame.
public struct PointerFrameAccumulator: Sendable, Equatable {

    /// One slot per delivery frame.
    private var slots: [CGPoint] = []

    /// of the struct: whether a frame is waiting.
    public private(set) var hasPending: Bool = false

    public init() {}

    /// How many delivery frames are waiting.
    public var count: Int { slots.count }

    /// Adds a movement to the current delivery frame.
    ///
    /// Returns whether the queue was empty, the way the reference does
    /// (cmp x22, #0 / cset w0, eq): the caller learns that this movement
    /// started a new frame.
    @discardableResult
    public mutating func append(_ point: CGPoint) -> Bool {
        let wasEmpty = slots.isEmpty
        if wasEmpty {
            slots.append(point)
        } else {
            let last = slots[slots.count - 1]
            slots[slots.count - 1] = CGPoint(x: last.x + point.x, y: last.y + point.y)
        }
        hasPending = true
        return wasEmpty
    }

    /// Spreads a movement over several delivery frames, the way
    /// enqueuePointerMove does for a deliveryFrames count of two or more: the
    /// movement is divided by min(count, 3) and that share is appended
    /// count times - as new frames, not merged into the last one.
    public mutating func append(_ point: CGPoint, spreadOver count: Int) {
        guard count >= 2 else {
            append(point)
            return
        }
        let parts = min(count, 3)
        let share = CGPoint(x: point.x / Double(parts), y: point.y / Double(parts))
        for _ in 0..<parts { slots.append(share) }
        hasPending = true
    }

    /// Takes the oldest delivery frame.
    public mutating func drainDelta() -> CGPoint {
        guard !slots.isEmpty else {
            hasPending = false
            return .zero
        }
        let first = slots.removeFirst()
        hasPending = !slots.isEmpty
        return first
    }

    /// Sums every delivery frame and empties the queue.
    public mutating func drain() -> CGPoint {
        var total = CGPoint.zero
        for slot in slots {
            total.x += slot.x
            total.y += slot.y
        }
        slots.removeAll(keepingCapacity: true)
        hasPending = false
        return total
    }
}

// MARK: - Tap or movement

/// The gesture arbiter of the reference.
///
/// It decides whether a contact is a movement or a tap.  The pointer only
/// moves once the travel from the anchor of the gesture is larger than the
/// limit; before that every frame is dropped.
public struct PointerGestureArbiter: Sendable, Equatable {

    /// The distance of the last call,.
    ///
    /// The reference never writes this field: the initialiser sets it to
    /// 0.025 and nothing else touches it, so the limit is always
    /// 0.025 * 0.16 = 0.004 - four tenths of a percent of the surface.
    public private(set) var previousDistance: Double = 0.025

    /// the contact counts as a movement.
    public private(set) var isDecided: Bool = false

    /// the travel has grown since the previous frame.
    /// handleTouchEnd reads it to veto a tap.
    public private(set) var hasGrown: Bool = false

    public init() {}

    /// The travel that has to be exceeded: the previous distance times 0.16,
    /// clamped into 0.0015 ... 0.006.
    public static func limit(previousDistance: Double) -> Double {
        let scaled = previousDistance * 0.16
        if scaled <= 0.0015 { return 0.0015 }
        if scaled > 0.006 { return 0.006 }
        return scaled
    }

    /// - Returns: whether the contact counts as a movement - after
    ///   the call.  The second parameter of the reference is overwritten by
    ///   the body before it is read (ldrb w0, [x20, #0x8]), so it is ignored.
    @discardableResult
    public mutating func update(travelDistance distance: Double, _ ignored: Bool = false) -> Bool {
        if !isDecided, distance > Self.limit(previousDistance: previousDistance) {
            isDecided = true
        }
        if !hasGrown, previousDistance < distance {
            hasGrown = true
        }
        return isDecided
    }

    /// strh wzr, [x8, #0x8] - clears both flags and leaves the distance alone.
    public mutating func reset() {
        isDecided = false
        hasGrown = false
    }
}

// MARK: - The click freeze

/// The click freeze of the reference: CursorController,
/// 0xd8, 0xd9 and 0xe0, and the two places that read them.
public struct OriginalPointerSuppression: Sendable, Equatable {

    /// how long the pointer stays still after the touch surface
    /// is released.  The reference clamps the setting into 0.08 ... 0.25 when
    /// it wires it and defaults to 0.12.
    public var postClickFreezeDuration: Double = 0.12

    public static let postClickFreezeRange: ClosedRange<Double> = 0.08...0.25

    /// The freeze moveCursor applies after a click the system reported
    ///: the immediate is 0.09 seconds. It is
    /// not a setting.
    public static let systemClickFreeze: TimeInterval = 0.09

    /// the touch surface is physically pressed.
    public private(set) var isTouchSurfacePressed: Bool = false

    /// pressed, and the press suppresses the pointer.
    public private(set) var suppressesWhilePressed: Bool = false

    /// the pointer stays still until this moment.
    public private(set) var freezeUntil: TimeInterval = 0

    /// when a mouse click was last reported.
    public private(set) var lastClickTimestamp: TimeInterval = 0

    /// an interaction that suppresses the pointer unless a drag
    /// lock is running.  Which code writes it was not decoded, so it stays
    /// false and that branch never suppresses.
    public var isSuppressingUnlessDragging: Bool = false

    public init() {}

    public var clampedPostClickFreeze: Double {
        min(max(postClickFreezeDuration, Self.postClickFreezeRange.lowerBound),
            Self.postClickFreezeRange.upperBound)
    }

    /// CursorController.setTouchSurfacePressed(_:suppressesPointerMovement:)
    public mutating func setTouchSurfacePressed(_ pressed: Bool,
                                                suppressesPointerMovement suppresses: Bool,
                                                at now: TimeInterval) {
        if pressed == isTouchSurfacePressed, suppresses == suppressesWhilePressed { return }
        isTouchSurfacePressed = pressed
        suppressesWhilePressed = pressed && suppresses
        if pressed {
            if suppresses {
                freezeUntil = Double.greatestFiniteMagnitude
            } else if !isSuppressingUnlessDragging,
                      freezeUntil == Double.greatestFiniteMagnitude {
                freezeUntil = 0
            }
            return
        }
        if isSuppressingUnlessDragging { return }
        freezeUntil = suppresses ? now + clampedPostClickFreeze : 0
    }

    /// CursorController.shouldSuppressPointerMovement.
    public func shouldSuppress(at now: TimeInterval, isDragLockActive: Bool) -> Bool {
        if isTouchSurfacePressed, suppressesWhilePressed { return true }
        if isSuppressingUnlessDragging, !isDragLockActive { return true }
        return now < freezeUntil
    }

    /// The guard moveCursor applies to every source but 1: the
    /// pointer does not move for 0.09 seconds after a click.
    public func shouldSuppressAfterClick(at now: TimeInterval, source: Int = 0) -> Bool {
        guard source != 1 else { return false }
        return now - lastClickTimestamp < Self.systemClickFreeze
    }

    /// Records a click the system reported.
    public mutating func noteClick(at now: TimeInterval) {
        lastClickTimestamp = now
    }
}

// MARK: - One delivery

/// Everything deliverPendingPointerMove needs to turn one delivery frame into
/// a pointer movement.
public struct OriginalPointerGain: Sendable, Equatable {

    /// The response curve of the reference; the default is not the identity.
    public var curve: PointerResponseCurve

    /// How far the pointer travels for one unit of the surface: the speed tier
    /// of the reference or the continuous speed of this app.
    public var speed: Double

    /// the pointer sensitivity; the reference writes 1.0 and no setting
    /// ever changes it, so max(sensitivity, 0.1) is 1.0 in the reference build.
    public var sensitivity: Double

    /// CursorController a drag lock multiplies the movement by
    /// 1.08.
    public var isDragLockActive: Bool

    /// the X inversion.
    public var invertX: Bool

    /// The button a drag holds down, so the event is a drag and not a
    /// movement; the reference picks the event type from the same state.
    public var draggingButton: MouseButton?

    /// How many deliveries one movement is spread over; the minimum step
    /// of a share is the step of the reference divided by this.
    public var interpolationSteps: Int

    /// the Y inversion.
    public var invertY: Bool

    public static let dragLockGain: Double = 1.08
    public static let minimumSensitivity: Double = 0.1

    public init(curve: PointerResponseCurve,
                speed: Double,
                sensitivity: Double = 1,
                isDragLockActive: Bool = false,
                invertX: Bool = false,
                invertY: Bool = false,
                draggingButton: MouseButton? = nil,
                interpolationSteps: Int = 1) {
        self.curve = curve
        self.speed = speed
        self.sensitivity = sensitivity
        self.isDragLockActive = isDragLockActive
        self.invertX = invertX
        self.invertY = invertY
        self.draggingButton = draggingButton
        self.interpolationSteps = max(interpolationSteps, 1)
    }
}

// MARK: - The delivery queue and its timer

/// The delivery of the reference: the accumulator, the 60 Hz timer on its own
/// queue and the gain chain of deliverPendingPointerMove.
///
/// The timer is created on demand and kept until the delivery is finished or
/// stopped, exactly like schedulePointerDelivery:
///
///     schedule(deadline: .now(), repeating: 1.0 / 60.0, leeway: .microseconds(100))
///
/// and its event handler is deliverPendingPointerMove(flushAll: false).
public final class OriginalPointerDelivery {

    /// The handler receives the gain as well, so it can post without going
    /// back to the main actor: the dragging button is part of it.
    public typealias MoveHandler = (_ dx: Double,
                                   _ dy: Double,
                                   _ at: TimeInterval,
                                   _ gain: OriginalPointerGain) -> Void

    /// The repeating interval of the timer of the reference: 1/60 s
    public static let frameInterval: TimeInterval = 1.0 / 60.0

    /// The interval the timer of this app runs at.
    ///
    /// The reference uses 1/60.  The touch surface of the remote reports at
    /// about 64 Hz, so a 120 Hz timer cannot deliver more often than the
    /// frames arrive; what it buys is that every frame is delivered as soon
    /// as it arrives instead of waiting for the next 60 Hz tick, which
    /// halves the waiting and the merging on a ProMotion display.
    public var deliveryInterval: TimeInterval = 1.0 / 120.0

    /// How many delivery ticks one movement is spread over.
    ///
    /// The reference delivers a movement in one piece.  Spreading it over two
    /// ticks halves the step on a 120 Hz display without changing the
    /// distance the pointer covers: the interval the gain is computed from
    /// halves together with the distance, so the speed stays the same.
    /// The number of delivery ticks one movement is spread over.  Reading
    /// and writing take the lock of the delivery, so the setting can be
    /// changed while a gesture is running.
    public var interpolationSteps: Int {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedInterpolationSteps
        }
        set {
            lock.lock()
            storedInterpolationSteps = max(newValue, 1)
            lock.unlock()
        }
    }

    private var storedInterpolationSteps = 4

    /// The part of a movement that is still to be delivered, in points.
    ///
    /// The gain is applied once, when the movement arrives; what is left of
    /// it is divided over the ticks that follow.
    private var pendingOutput: CGPoint = .zero

    /// What one tick delivers while a movement is being spread.  It is the
    /// movement that is left divided by the steps, so every tick moves the
    /// pointer by the same distance instead of by a share that shrinks from
    /// tick to tick.
    private var sharePerTick: CGPoint = .zero

    /// When a movement was last turned into points.  The interval the gain is
    /// computed from is the time since then - the time the movement took.
    private var lastGainTimestamp: TimeInterval?

    /// The finger left the surface: what is still pending is delivered over
    /// the ticks that follow, and the timer stops when nothing is left.
    private var isFinishing = false

    /// The leeway of the timer, in microseconds (mov w8, #0x64).
    public static let leewayMicroseconds: Int = 100

    /// The interval a delivery uses when it has no predecessor
    public static let defaultInterval: TimeInterval = 1.0 / 60.0

    /// The interval is clamped into this range before the speed is computed:
    /// 1/240 s to 1/30 s.
    public static let intervalRange: ClosedRange<Double> = (1.0 / 240.0)...(1.0 / 30.0)

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var accumulator = PointerFrameAccumulator()
    private var timer: DispatchSourceTimer?
    private var storedGain = OriginalPointerGain(curve: .identity, speed: 720)
    private var storedSuppression = OriginalPointerSuppression()

    /// Called on the delivery queue for every movement that is delivered.
    public var onMove: MoveHandler?

    public init(queue: DispatchQueue = DispatchQueue(label: "com.mac-sir.app.pointer-delivery",
                                                     qos: .userInteractive)) {
        self.queue = queue
    }

    /// The gain of the next delivery; the caller may change it at any time.
    public func setGain(_ gain: OriginalPointerGain) {
        lock.lock()
        storedGain = gain
        lock.unlock()
    }

    /// The click freeze of the next delivery.
    public func setSuppression(_ suppression: OriginalPointerSuppression) {
        lock.lock()
        storedSuppression = suppression
        lock.unlock()
    }

    /// The capture timestamp of the last frame that went into the accumulator.
    private var lastCapture: TimeInterval?

    /// When the last frame reached this method.
    private var lastArrival: TimeInterval?

    /// A frame whose capture is this much later than the previous one is a
    /// stall of the transport.
    public static let stallThreshold: TimeInterval = 2 * frameInterval

    /// Whether a frame belongs to a backlog of the transport: either the
    /// transport stalled, or it handed frames over faster than they were
    /// captured.
    public static func isBacklog(captureDelta: TimeInterval, arrivalDelta: TimeInterval) -> Bool {
        captureDelta > stallThreshold || arrivalDelta < 0.5 * captureDelta
    }

    /// the delivery queue.
    ///
    /// The reference merges every frame that arrives between two ticks of its
    /// 60 Hz timer, because its frames arrive in real time.  This app reads
    /// the touch surface from a packet capture, which hands frames over in
    /// bursts after a stall; merged, a burst of ten frames becomes one
    /// movement of ten times the size.  A frame that belongs to such a
    /// backlog is therefore delivered on its own, with the interval the
    /// frames themselves have - which is the sequence the reference's timer
    /// would have produced on real time input.
    public func enqueue(_ delta: CGPoint,
                        deliveryFrames: Int = 1,
                        at capture: TimeInterval? = nil) {
        guard delta.x != 0 || delta.y != 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let capture, let lastCapture, let lastArrival {
            let captureDelta = capture - lastCapture
            let arrivalDelta = now - lastArrival
            if Self.isBacklog(captureDelta: captureDelta, arrivalDelta: arrivalDelta) {
                self.lastCapture = capture
                self.lastArrival = now
                queue.async { [weak self] in
                    self?.deliverLate(delta, at: capture)
                }
                return
            }
        }
        if let capture { lastCapture = capture }
        lastArrival = now
        lock.lock()
        accumulator.append(delta, spreadOver: deliveryFrames)
        isFinishing = false
        lock.unlock()
        schedule()
    }

    /// One frame that arrived late, delivered on its own.
    private func deliverLate(_ point: CGPoint, at capture: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let interval = lastGainTimestamp.map { capture - $0 } ?? Self.defaultInterval
        lastGainTimestamp = capture
        let gain = storedGain
        let suppression = storedSuppression
        lock.unlock()
        post(Self.scaled(point, interval: interval, gain: gain),
             at: now, gain: gain, suppression: suppression)
    }

    /// the delivery: deliver what is left
    /// and stop the timer.
    ///
    /// What is left is delivered over the ticks that follow instead of in one
    /// piece: the finger has left the surface, and the part of a movement that
    /// is still being spread would otherwise reach the pointer as one jump.
    public func finish() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.isFinishing = true
            self.lock.unlock()
            self.deliver(flushAll: false)
        }
    }

    /// pending delivery.
    public func stop(discardPending: Bool) {
        lock.lock()
        if discardPending {
            _ = accumulator.drain()
            pendingOutput = .zero
            sharePerTick = .zero
        }
        isFinishing = true
        lock.unlock()
        queue.async { [weak self] in
            guard let self else { return }
            if discardPending { self.stopTimerOnQueue() } else { self.deliver(flushAll: false) }
        }
    }

    /// Delivers one frame right now, on the caller's thread.
    ///
    /// The self check uses this: a command line tool has no run loop to fire
    /// the timer with.
    public func deliverNow(flushAll: Bool = false) {
        deliver(flushAll: flushAll)
    }

    /// Whether a movement is waiting: in the accumulator, or as the part of
    /// a movement that is still being spread over the ticks that follow.
    public var hasPending: Bool {
        lock.lock()
        defer { lock.unlock() }
        return accumulator.hasPending || pendingOutput != .zero
    }

    private func schedule() {
        queue.async { [weak self] in
            guard let self else { return }
            // The timer is created and cancelled under the lock, so a
            // movement that arrives while a finished gesture is being drained
            // keeps a timer of its own.
            self.lock.lock()
            if self.timer == nil {
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(),
                               repeating: self.deliveryInterval,
                               leeway: .microseconds(Self.leewayMicroseconds))
                timer.setEventHandler { [weak self] in
                    self?.deliver(flushAll: false)
                }
                self.timer = timer
                timer.resume()
            }
            self.lock.unlock()
        }
    }

    /// the frame timer: cancel the
    /// timer and forget the moment of the last delivery.
    private func stopTimerOnQueue() {
        lock.lock()
        timer?.cancel()
        timer = nil
        lastGainTimestamp = nil
        pendingOutput = .zero
        sharePerTick = .zero
        isFinishing = false
        lock.unlock()
    }

    /// Stops the timer once everything a finished gesture left has been
    /// delivered.  The test and the cancel happen under the lock, so a
    /// movement that arrives at the same moment keeps its timer.
    private func stopTimerIfDrainedOnQueue() {
        lock.lock()
        if isFinishing, pendingOutput == .zero, !accumulator.hasPending {
            timer?.cancel()
            timer = nil
            lastGainTimestamp = nil
            isFinishing = false
        }
        lock.unlock()
    }

    /// the pending delivery.
    private func deliver(flushAll: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let gain = storedGain
        let suppression = storedSuppression
        let arrived = flushAll ? accumulator.drain() : accumulator.drainDelta()
        var total = pendingOutput
        if arrived.x != 0 || arrived.y != 0 {
            // The gain of the reference is computed once per movement, from the
            // distance of that movement and the time it took; what is left of
            // it is then divided over the ticks that follow.
            let interval = lastGainTimestamp.map { now - $0 } ?? Self.defaultInterval
            lastGainTimestamp = now
            let points = Self.scaled(arrived, interval: interval, gain: gain)
            total = CGPoint(x: total.x + points.x, y: total.y + points.y)
            // A movement that arrives is spread over the ticks that follow,
            // so every tick delivers the same distance: the pointer keeps one
            // speed instead of moving in the lumps the touch surface reports.
            let steps = Double(max(storedInterpolationSteps, 1))
            sharePerTick = CGPoint(x: total.x / steps, y: total.y / steps)
        }

        var point = total
        if flushAll || max(abs(sharePerTick.x), abs(sharePerTick.y)) < OriginalCursorMovement.minimumStep {
            // The minimum step of the reference is applied to the axis the
            // finger moves along, so a movement is spread only while that axis
            // of a share still reaches it: a smaller share would be raised to
            // 0.75 points on every tick, and the pointer would travel further
            // than the finger did.  Such a movement is delivered in one piece,
            // the way the reference delivers it.
            //
            // The test is made in points.  The accumulator holds surface
            // units, and asking a share of those for 0.75 meant a movement of
            // three times the width of the touch surface - which no movement
            // ever reached, so nothing was ever spread and the pointer moved
            // once per touch frame however the slider was set.
            pendingOutput = .zero
            sharePerTick = .zero
        } else {
            point = sharePerTick
            pendingOutput = CGPoint(x: total.x - point.x, y: total.y - point.y)
            if abs(pendingOutput.x) < 1e-9, abs(pendingOutput.y) < 1e-9 {
                pendingOutput = .zero
                sharePerTick = .zero
            }
        }
        lock.unlock()
        post(point, at: now, gain: gain, suppression: suppression)
        stopTimerIfDrainedOnQueue()
    }

    /// The factor the gain chain of deliverPendingPointerMove multiplies a
    /// movement by.
    public static func scale(for distance: Double,
                             interval: TimeInterval,
                             gain: OriginalPointerGain) -> Double {
        guard distance > 0 else { return 0 }
        let progress = PointerResponseCurve.progress(distance: distance, interval: interval)
        var scale = gain.curve.gain(at: progress) * gain.speed
        if gain.isDragLockActive { scale *= OriginalPointerGain.dragLockGain }
        scale *= max(gain.sensitivity, OriginalPointerGain.minimumSensitivity)
        return scale
    }

    /// A movement in surface units, turned into the points it moves the
    /// pointer by.
    public static func scaled(_ point: CGPoint,
                              interval: TimeInterval,
                              gain: OriginalPointerGain) -> CGPoint {
        let distance = (point.x * point.x + point.y * point.y).squareRoot()
        let scale = scale(for: distance, interval: interval, gain: gain)
        return CGPoint(x: (gain.invertX ? -1.0 : 1.0) * point.x * scale,
                       y: (gain.invertY ? -1.0 : 1.0) * point.y * scale)
    }

    /// Delivers one movement, already in points, with the two guards of the
    /// original.
    private func post(_ points: CGPoint,
                      at now: TimeInterval,
                      gain: OriginalPointerGain,
                      suppression: OriginalPointerSuppression) {
        guard points.x != 0 || points.y != 0 else { return }
        guard !suppression.shouldSuppress(at: now, isDragLockActive: gain.isDragLockActive) else { return }
        guard !suppression.shouldSuppressAfterClick(at: now) else { return }
        onMove?(points.x, points.y, now, gain)
    }
}
