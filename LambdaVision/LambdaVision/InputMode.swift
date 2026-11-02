//
//  InputMode.swift
//  LambdaVision
//
//  The one switch between hand tracking and a flat-game controller. With a
//  keyboard and mouse, or a gamepad, the game plays like desktop Half-Life
//  in stereo: the weapon is the stock viewmodel at the usual view offset,
//  shots go along the view (zero aim offset), the body's arms stop following
//  the tracked hands and the hand gestures stand down. In hands mode all of
//  that comes from the tracked hands, as before.
//
//  The selection rule, the handoff and the held-command tracking are RAVEInput's
//  (RAVEInputModeSelector, RAVEInputHandoff, RAVEHeldCommands; aliased in
//  RAVEInputAliases.swift). This file is the app's one shared instance of them:
//  written from the input threads, read by the render thread.
//

import Foundation
import RAVEInput

nonisolated enum InputModeState {
    private static let arbiter = RAVEInputModeArbiter()

    /// The Settings override (Settings > Input > Input mode).
    static var setting: InputModeSetting {
        get { arbiter.override }
        set { arbiter.override = newValue }
    }

    /// The mode in force: the Settings override, else the auto pick.
    static var current: InputMode { arbiter.current }

    static func deviceUsed(_ device: InputMode, now: TimeInterval) {
        arbiter.deviceUsed(device, now: now)
    }

    static func deviceGone(_ device: InputMode) {
        arbiter.deviceGone(device)
    }

    /// Diagnostics line: the mode, why, and when each device last spoke.
    static func diagLine(now: TimeInterval) -> String {
        arbiter.diagnosticLine(now: now)
    }
}
