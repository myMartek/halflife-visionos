//
//  SenseControllers.swift
//  LambdaVision
//
//  PlayStation VR2 Sense controllers: where each one is (ARKit's accessory
//  tracking, predicted to the frame's presentation time) and what is pressed
//  on it (GameController's element API). A held controller stands in for its
//  hand: the gun hand aims along the controller (Renderer.senseHandSample),
//  and the buttons and sticks drive the game like a gamepad (SenseInput).
//  Hands keep working wherever no controller is held.
//
//  The element names, the chirality by vendor name, reading the stick as a
//  dpad first and the prediction are what AVP Play's Klepton runtime found
//  on device with the same controllers (KleptonControllers.swift): a name
//  this hardware does not publish reads as a button nobody pressed, with no
//  other symptom, so they are taken as found there, not as documented.
//
//  Threads: discovery, authorization and the anchor stream are the main
//  actor's; `state(_:at:)` is called from the render thread and only takes a
//  lock.
//

import ARKit
import CoreHaptics
import Foundation
import GameController
import QuartzCore
import simd
import Spatial
import DebugLog

nonisolated final class SenseControllers: @unchecked Sendable {
    static let shared = SenseControllers()

    enum Side: Int, CaseIterable { case left = 0, right = 1 }

    /// One controller as of this frame.
    struct State {
        /// The pose is fresh and fully tracked (position and orientation).
        var tracked = false
        /// Aim ray origin and frame, Apple world: forward is -Z of the aim
        /// space, up its +Y, right its +X.
        var aimOrigin = SIMD3<Float>(repeating: 0)
        var forward = SIMD3<Float>(0, 0, -1)
        var up = SIMD3<Float>(0, 1, 0)
        var right = SIMD3<Float>(1, 0, 0)
        /// Where the hand holds it, Apple world.
        var grip = SIMD3<Float>(repeating: 0)
        var trigger: Float = 0
        var gripPressed = false
        /// Cross / Square (A on the element API) and Circle / Triangle (B).
        var primary = false
        var secondary = false
        var stickClick = false
        /// Create (left) / Options (right).
        var menu = false
        var stick = SIMD2<Float>(repeating: 0)
    }

    /// A pose older than this is not used: a controller put down hands its
    /// side back to the hand within a quarter second.
    static let staleAfter: Double = 0.25
    /// Predicted no further ahead than this (Klepton's cap).
    static let predictMax: Double = 0.050
    /// The aim space's forward points along the controller's body, well above
    /// where a hand holding it like a pistol points: turned down by this much
    /// (degrees) about the controller's right axis. 45 from the first run on
    /// device ("the gun is tilted 45 degrees up"); Klepton needed about 40 for
    /// Beat Saber's hilts.
    nonisolated(unsafe) static var aimPitchDown: Float = 45

    private let lock = NSLock()
    private var anchors: [Side: AccessoryAnchor] = [:]
    private var anchorTimes: [Side: Double] = [:]
    private var provider: AccessoryTrackingProvider?
    private var controllers: [Side: GCController] = [:]
    private var inputs: [Side: State] = [:]
    private var lastUsed: [Side: Double] = [:]

    // Main-actor state.
    private var started = false
    private var session: ARKitSession?
    private var anchorTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var haptics: [Side: CHHapticEngine] = [:]

    /// Any controller connected (whether held or not).
    var connected: Bool {
        lock.lock(); defer { lock.unlock() }
        return !controllers.isEmpty
    }

    /// A controller in use on this side: connected and seen by the tracker a
    /// moment ago.
    func held(_ side: Side, now: Double = CACurrentMediaTime()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard controllers[side] != nil, let t = anchorTimes[side], now - t < Self.staleAfter else { return false }
        return true
    }

    var anyHeld: Bool { held(.left) || held(.right) }

    // MARK: Lifecycle (main actor)

    @MainActor
    func start() {
        guard !started else { return }
        started = true
        SenseLog.write("---- app start")
        guard AccessoryTrackingProvider.isSupported else {
            AppLog.input.log("[Sense] accessory tracking is not supported here")
            return
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            },
            center.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh() }
            },
        ]
        refresh()
    }

    private static func side(of c: GCController) -> Side? {
        let name = c.vendorName ?? ""
        if name.contains("(L)") || name.lowercased().contains("left") { return .left }
        if name.contains("(R)") || name.lowercased().contains("right") { return .right }
        return nil
    }

    private var refreshTask: Task<Void, Never>?

    /// A pair connects as several notifications in a row (the log showed three
    /// within a second): one refresh after they settle, not a tracking
    /// session per notification.
    @MainActor
    private func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// The spatial controllers now connected, and a tracking provider over
    /// exactly those (its set is fixed when it is made).
    @MainActor
    private func refresh() {
        let spatial = GCController.controllers().filter { $0.productCategory == GCProductCategorySpatialController }
        var bySide: [Side: GCController] = [:]
        for c in spatial {
            let s = Self.side(of: c) ?? (bySide[.right] == nil ? .right : .left)
            bySide[s] = c
            c.input.inputStateQueueDepth = 1
            let p = c.physicalInputProfile
            SenseLog.write("connected \(c.vendorName ?? "?") as \(s == .left ? "left" : "right"): buttons \(p.buttons.keys.sorted()) axes \(p.axes.keys.sorted()) dpads \(p.dpads.keys.sorted())")
        }
        lock.lock()
        controllers = bySide
        for s in Side.allCases where bySide[s] == nil { inputs[s] = nil; anchors[s] = nil; anchorTimes[s] = nil }
        provider = nil
        lock.unlock()
        haptics.values.forEach { $0.stop() }
        haptics.removeAll()
        AppLog.input.log("[Sense] controllers: \(spatial.map { $0.vendorName ?? "?" }.joined(separator: ", "), privacy: .public)")

        anchorTask?.cancel(); anchorTask = nil
        session?.stop(); session = nil
        guard !spatial.isEmpty else { return }
        Task { @MainActor in
            var accessories: [Accessory] = []
            for c in spatial {
                do { accessories.append(try await Accessory(device: c)) } catch {
                    AppLog.input.log("[Sense] accessory for \(c.vendorName ?? "?", privacy: .public) failed: \(String(describing: error), privacy: .public)")
                }
            }
            guard !accessories.isEmpty else { return }
            let session = ARKitSession()
            let auth = await session.requestAuthorization(for: [.accessoryTracking])
            guard auth[.accessoryTracking] == .allowed else {
                AppLog.input.log("[Sense] accessory tracking not allowed")
                return
            }
            let p = AccessoryTrackingProvider(accessories: accessories)
            do { try await session.run([p]) } catch {
                AppLog.input.log("[Sense] tracking did not start: \(String(describing: error), privacy: .public)")
                return
            }
            self.session = session
            self.lock.lock(); self.provider = p; self.lock.unlock()
            AppLog.input.log("[Sense] tracking \(accessories.count) controller(s)")
            self.anchorTask = Task { @MainActor [weak self] in
                for await update in p.anchorUpdates {
                    guard let self, !Task.isCancelled else { break }
                    let a = update.anchor
                    let side: Side
                    switch a.heldChirality ?? a.accessory.inherentChirality {
                    case .left: side = .left
                    default: side = .right
                    }
                    self.store(side, update.event == .removed ? nil : a)
                }
            }
        }
    }

    private func store(_ side: Side, _ anchor: AccessoryAnchor?) {
        lock.lock(); defer { lock.unlock() }
        anchors[side] = anchor
        anchorTimes[side] = anchor == nil ? nil : CACurrentMediaTime()
    }

    // MARK: Per frame (render thread)

    /// Where this side's controller is held (its grip, Apple world), when it
    /// was tracked a moment ago; nil otherwise. Reads no buttons, so it can be
    /// asked beside `state` (the play area's edge, LVRoomBoundary).
    func gripPosition(_ side: Side) -> SIMD3<Float>? {
        lock.lock()
        let held = controllers[side] != nil
        let anchor = anchors[side]
        let anchorTime = anchorTimes[side]
        lock.unlock()
        guard held, let anchor, let anchorTime, CACurrentMediaTime() - anchorTime < Self.staleAfter else { return nil }
        let m = anchor.accessory.locations.contains(.grip)
            ? anchor.coordinateSpace(for: .grip, correction: .rendered).ancestorFromSpaceTransformFloat().matrix
            : anchor.originFromAnchorTransform
        return SIMD3(m.columns.3.x, m.columns.3.y, m.columns.3.z)
    }

    /// This side's controller at `time` (CACurrentMediaTime domain, the frame's
    /// presentation time); nil with no controller on this side.
    func state(_ side: Side, at time: Double) -> State? {
        lock.lock()
        let controller = controllers[side]
        let anchor = anchors[side]
        let anchorTime = anchorTimes[side]
        let provider = provider
        var st = inputs[side] ?? State()
        lock.unlock()
        guard let controller else { return nil }

        if let s = controller.input.nextInputState() {
            let b = s.buttons, ax = s.axes, dp = s.dpads
            for el in b where el.pressedInput.isPressed {
                for n in el.aliases { SenseLog.notePress(n, side: side) }
            }
            Self.readButtons(pressed: { b[$0]?.pressedInput.isPressed ?? false },
                             value: { b[$0]?.pressedInput.value ?? 0 },
                             axis: { ax[$0]?.absoluteInput?.value ?? 0 },
                             dpad: { name in dp[name].map { SIMD2($0.xAxis.value, $0.yAxis.value) } },
                             into: &st)
        }
        let now = CACurrentMediaTime()
        if let anchor, let anchorTime, now - anchorTime < Self.staleAfter {
            let ahead = min(max(time - now, 0), Self.predictMax)
            let a = provider?.predictAnchor(for: anchor, at: now + ahead) ?? anchor
            switch a.trackingState {
            case .positionOrientationTracked, .positionOrientationTrackedLowAccuracy: st.tracked = true
            default: st.tracked = false
            }
            let base = a.originFromAnchorTransform
            let aim = a.accessory.locations.contains(.aim)
                ? a.coordinateSpace(for: .aim, correction: .rendered).ancestorFromSpaceTransformFloat().matrix
                : base
            let grip = a.accessory.locations.contains(.grip)
                ? a.coordinateSpace(for: .grip, correction: .rendered).ancestorFromSpaceTransformFloat().matrix
                : base
            st.aimOrigin = SIMD3(aim.columns.3.x, aim.columns.3.y, aim.columns.3.z)
            let f = simd_normalize(-SIMD3(aim.columns.2.x, aim.columns.2.y, aim.columns.2.z))
            let u = simd_normalize(SIMD3(aim.columns.1.x, aim.columns.1.y, aim.columns.1.z))
            let r = Self.aimPitchDown * .pi / 180
            st.forward = simd_normalize(f * cosf(r) - u * sinf(r))
            st.up = simd_normalize(u * cosf(r) + f * sinf(r))
            st.right = simd_normalize(SIMD3(aim.columns.0.x, aim.columns.0.y, aim.columns.0.z))
            st.grip = SIMD3(grip.columns.3.x, grip.columns.3.y, grip.columns.3.z)
        } else {
            st.tracked = false
        }
        lock.lock(); inputs[side] = st; lock.unlock()
        return st
    }

    private static func readButtons(pressed: (String) -> Bool, value: (String) -> Float, axis: (String) -> Float,
                                    dpad: (String) -> SIMD2<Float>?, into st: inout State) {
        st.trigger = value("Trigger")
        st.gripPressed = pressed("Grip")
        st.primary = pressed("Button A")
        st.secondary = pressed("Button B")
        st.stickClick = pressed("Thumbstick Button")
        st.menu = pressed("Button Menu") || pressed("Button Options") || pressed("Button Share")
        // The stick, from the first source that is actually deflected: the
        // Sense pair publishes it three ways and not all carry the analog.
        func live(_ v: SIMD2<Float>) -> Bool { v.x * v.x + v.y * v.y > 0.02 * 0.02 }
        var stick = SIMD2<Float>(0, 0)
        for name in ["Thumbstick", "Left Thumbstick", "Right Thumbstick"] {
            if let v = dpad(name), live(v) { stick = v; break }
        }
        if !live(stick) {
            let v = SIMD2(axis("Thumbstick X Axis"), axis("Thumbstick Y Axis"))
            stick = live(v) ? v : SIMD2(value("Thumbstick Right") - value("Thumbstick Left"),
                                        value("Thumbstick Up") - value("Thumbstick Down"))
        }
        st.stick = stick
    }

    // MARK: Haptics

    /// A short pulse on this side's controller (a shot).
    func pulse(_ side: Side, intensity: Float, sharpness: Float = 0.6) {
        lock.lock()
        let controller = controllers[side]
        lock.unlock()
        guard let controller else { return }
        let box = UncheckedController(controller)
        Task { @MainActor [weak self] in self?.play(side, box.value, intensity: intensity, sharpness: sharpness) }
    }

    @MainActor
    private func play(_ side: Side, _ controller: GCController, intensity: Float, sharpness: Float) {
        if haptics[side] == nil {
            guard let engine = controller.haptics?.createEngine(withLocality: .default) else { return }
            engine.resetHandler = { [weak self] in Task { @MainActor in self?.haptics[side] = nil } }
            engine.stoppedHandler = { [weak self] _ in Task { @MainActor in self?.haptics[side] = nil } }
            do { try engine.start() } catch { return }
            haptics[side] = engine
        }
        guard let engine = haptics[side] else { return }
        let event = CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: min(max(intensity, 0), 1)),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: min(max(sharpness, 0), 1)),
        ], relativeTime: 0)
        if let pattern = try? CHHapticPattern(events: [event], parameters: []),
           let player = try? engine.makePlayer(with: pattern) {
            try? player.start(atTime: CHHapticTimeImmediate)
        }
    }
}

private struct UncheckedController: @unchecked Sendable {
    let value: GCController
    init(_ value: GCController) { self.value = value }
}

/// What the controllers report, in Documents/sense-log.txt (readable from the
/// Mac with devicectl): the element names each one has when it connects, and
/// each element the first time it is pressed. A name this hardware does not
/// publish reads as a button nobody pressed, with no other symptom; this is
/// what tells the two apart. Bounded: one line per controller and per name.
nonisolated enum SenseLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen = Set<String>()
    private static let url: URL? = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
        .appendingPathComponent("sense-log.txt")

    static func notePress(_ name: String, side: SenseControllers.Side) {
        let key = (side == .left ? "L " : "R ") + name
        lock.lock()
        let new = seen.insert(key).inserted
        lock.unlock()
        if new { write("first press: \(key)") }
    }

    static func write(_ line: String) {
        guard let url else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let data = Data("\(stamp) \(line)\n".utf8)
        lock.lock(); defer { lock.unlock() }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        } else {
            try? data.write(to: url)
        }
    }
}
