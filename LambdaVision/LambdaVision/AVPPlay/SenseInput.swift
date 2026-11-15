//
//  SenseInput.swift
//  LambdaVision
//
//  The PS VR2 Sense controllers' buttons and sticks as game commands, polled
//  once per frame on the render thread (Renderer.pollFlatInput), the same way
//  GamepadInput drives the engine. The pose half is Renderer.senseHandSample:
//  the gun hand aims along its controller.
//
//  Layout (gun hand = the dominant hand of Settings › Input; with the default
//  right-handed setting, "gun" is the right controller and "other" the left):
//
//    gun trigger          fire (+attack); in the game's menu: click where the
//                         controller points
//    other trigger        alternate fire (+attack2)
//    gun grip             use (+use)
//    other grip           walk slowly (+speed)
//    gun Cross            jump
//    gun Circle           crouch (held)
//    other Square         reload
//    other Triangle       flashlight
//    other stick          move
//    other stick click    crouch toggle
//    gun stick left/right turn (smooth or snap, Settings › Input)
//    gun stick up/down    previous / next weapon
//    gun stick click      last weapon
//    Options (right)      the game's menu
//    Create (left)        tap: quick save, hold one second: quick load
//
//  The controllers keep the input mode on hands (they are the hands' stand-in),
//  so the weapon stays in the hand and shots go along the controller.
//

import Foundation
import QuartzCore
import RAVEInput
import simd

nonisolated final class SenseInput {
    nonisolated(unsafe) static let shared = SenseInput()

    private var holds = HeldCommands()
    private var edges = RAVEEdgeTracker<String>()
    private var axesActive = false
    private var prevTurnX: Float = 0
    private var prevWeaponY: Float = 0
    private var duckLatched = false
    private var gunTriggerDown = false
    private var otherTriggerDown = false
    private var createDownAt: TimeInterval?
    private var createLoadFired = false
    private var hadController = false

    private static let deadzone: Float = 0.18
    private static let triggerOn: Float = 0.55
    private static let triggerOff: Float = 0.35

    /// The gun hand's controller this frame, for the aim (set by `poll`).
    private(set) var gunState: SenseControllers.State?

    /// `time` is the frame's presentation time. `menuUp` = the game's menu is
    /// up (the gun trigger clicks it), `typing` = menu or console (no
    /// commands). `menuCursor` maps a world direction to the menu's cursor.
    func poll(dt: Float, time: Double, menuUp: Bool, typing: Bool,
              menuCursor: (SIMD3<Float>) -> (Int, Int)?) {
        let sense = SenseControllers.shared
        let gunSide: SenseControllers.Side = Renderer.dominantHandIsLeft ? .left : .right
        let otherSide: SenseControllers.Side = gunSide == .left ? .right : .left
        let gun = sense.state(gunSide, at: time)
        let other = sense.state(otherSide, at: time)
        gunState = gun
        guard gun != nil || other != nil else {
            if hadController { releaseAll() }
            hadController = false
            return
        }
        hadController = true
        let g = gun ?? SenseControllers.State()
        let o = other ?? SenseControllers.State()
        let now = CACurrentMediaTime()

        // Using a controller is using the hands (InputModeState): a gamepad or
        // keyboard used before gives the hands back the moment one is touched.
        let active = g.trigger > 0.3 || o.trigger > 0.3 || g.primary || g.secondary || o.primary || o.secondary
            || g.gripPressed || o.gripPressed || simd_length(g.stick) > 0.3 || simd_length(o.stick) > 0.3
        if active { InputModeState.deviceUsed(.hands, now: now) }

        // Triggers, with hysteresis (an analog pull).
        gunTriggerDown = gunTriggerDown ? g.trigger > Self.triggerOff : g.trigger > Self.triggerOn
        otherTriggerDown = otherTriggerDown ? o.trigger > Self.triggerOff : o.trigger > Self.triggerOn

        if menuUp {
            // The menu: the gun controller points, its trigger clicks once per pull.
            releaseAll()
            if gun != nil, g.tracked, let (x, y) = menuCursor(g.forward) {
                lambda_menu_set_cursor(Int32(x), Int32(y))
                if edges.pressed("menuClick", gunTriggerDown) { lambda_menu_click() }
            } else {
                _ = edges.pressed("menuClick", gunTriggerDown)
            }
            if edges.pressed("escape", g.menu) { cmd("escape") }
            return
        }
        _ = edges.pressed("menuClick", gunTriggerDown)
        if typing { releaseAll(); return }

        // --- movement: the other controller's stick → the engine's joystick axes
        let ax = Self.axis(o.stick.x), ay = Self.axis(-o.stick.y)
        if ax != 0 || ay != 0 || axesActive {
            lambda_joy_set_axis(0, ax)
            lambda_joy_set_axis(1, ay)
            axesActive = ax != 0 || ay != 0
        }

        // --- turning: the gun stick's X, as the gamepad turns
        let tx = Self.shaped(g.stick.x)
        if GamepadInput.smoothTurn {
            if tx != 0 { Renderer.requestTurn(degrees: tx * GamepadInput.turnSpeed * dt) }
        } else if abs(g.stick.x) >= GamepadInput.snapThreshold, abs(prevTurnX) < GamepadInput.snapThreshold {
            Renderer.requestSnapTurn(g.stick.x > 0 ? 1 : -1)
        }
        prevTurnX = g.stick.x
        // Weapons: the gun stick pushed up or down, once per push, and only
        // when it is pushed more up/down than sideways.
        let wy = abs(g.stick.y) > abs(g.stick.x) ? g.stick.y : 0
        if wy >= 0.6, prevWeaponY < 0.6 { cmd("invprev") }
        if wy <= -0.6, prevWeaponY > -0.6 { cmd("invnext") }
        prevWeaponY = wy

        // --- buttons
        if edges.pressed("fire", gunTriggerDown) { sense.pulse(gunSide, intensity: 0.7) }
        hold(gunTriggerDown, "attack")
        hold(otherTriggerDown, "attack2")
        hold(g.gripPressed, "use")
        hold(o.gripPressed, "speed")
        hold(g.primary, "jump")
        if edges.pressed("duckToggle", o.stickClick) { duckLatched.toggle() }
        if edges.pressed("duckHold", g.secondary) { duckLatched = false }
        hold(g.secondary || duckLatched, "duck")
        hold(o.primary, "reload")
        if edges.pressed("flashlight", o.secondary) { cmd("impulse 100") }
        if edges.pressed("lastinv", g.stickClick) { cmd("lastinv") }
        if edges.pressed("escape", g.menu) { cmd("escape") }
        quickSaveLoad(o.menu)
    }

    /// Let go of every held command and zero the movement axes.
    func releaseAll() {
        for c in holds.releaseAll() { cmd(c) }
        duckLatched = false
        createDownAt = nil
        if axesActive {
            lambda_joy_set_axis(0, 0)
            lambda_joy_set_axis(1, 0)
            axesActive = false
        }
    }

    /// Create: a tap quick-saves on release; held a second it quick-loads (and
    /// the release then does nothing), as the gamepad's View button does.
    private func quickSaveLoad(_ pressed: Bool) {
        let now = CACurrentMediaTime()
        if pressed {
            if createDownAt == nil { createDownAt = now; createLoadFired = false }
            if !createLoadFired, let t = createDownAt, now - t >= GamepadInput.quickLoadHoldSeconds {
                createLoadFired = true
                cmd("loadquick")
            }
        } else if createDownAt != nil {
            if !createLoadFired { cmd("savequick") }
            createDownAt = nil
        }
    }

    private func hold(_ pressed: Bool, _ name: String) {
        if let full = holds.update(name, pressed: pressed) { cmd(full) }
    }

    private func cmd(_ line: String) {
        _ = line.withCString { lambda_gl_worker_cmd($0) }
    }

    private static func shaped(_ v: Float) -> Float {
        let a = abs(v)
        guard a >= deadzone else { return 0 }
        return (v < 0 ? -1 : 1) * min((a - deadzone) / (1 - deadzone), 1)
    }

    private static func axis(_ v: Float) -> Int32 {
        Int32((shaped(v) * 32767).rounded())
    }
}
