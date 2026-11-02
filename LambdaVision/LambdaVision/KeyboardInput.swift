//
//  KeyboardInput.swift
//  LambdaVision
//
//  Forwards hardware-keyboard input (via GameController) into the engine as
//  real key + character events (Lambda_Bridge lambda_key_event/char_event),
//  so the stock Half-Life bind system, console, and menu text fields all work
//  and keys are reconfigurable in-game. Printable keys send a Key_Event with
//  the lowercase-ascii keynum plus, on press, the shifted character for
//  console/menu text (ignored in game). Default binds are set at engine init
//  (Lambda_Bridge). Z/X stay app-side as snap turn (not an HL concept).
//  Controllers are configured via visionOS System Settings.
//
//  The GCKeyboard attachment, the held keys, shift, the in-use test and the
//  US-layout ASCII table are RAVEInput's (RAVEKeyboardSource, RAVEKeyCharacters).
//  What is left here is Half-Life: the engine's key numbers for the keys that
//  are not printable, and what a key does in game.
//

import GameController
import QuartzCore
import RAVEInput

@MainActor
final class KeyboardInput {
    static let shared = KeyboardInput()

    /// The keyboard. Read by the render thread to stand the hand gestures down:
    /// hands resting on the keys read as pinches, fists and pokes (a phantom
    /// +use, a crouch that drops WASD to a walk).
    nonisolated static let source = RAVEKeyboardSource(clock: { CACurrentMediaTime() })

    /// A key is held, or one was pressed or released in the last few seconds.
    nonisolated static func inUse(now: TimeInterval) -> Bool {
        source.isInUse(now: now)
    }

    /// Release every key the engine was told is down, and the mouse buttons:
    /// the input mode left the keyboard and mouse (InputHandoff). The keys
    /// stay held in the source (they may still be physically held); the engine
    /// ignores the real release that follows, for a key it already let go.
    /// On the main queue, where GameController delivers key changes.
    nonisolated static func releaseHeld() {
        DispatchQueue.main.async {
            for code in source.heldKeys {
                if let keynum = RAVEKeyCharacters.base(for: code) ?? specialKeynum(for: code) {
                    lambda_key_event(Int32(keynum), 0)
                }
            }
            for keynum in Int32(241)...245 { lambda_key_event(keynum, 0) }   // K_MOUSE1…5
        }
    }

    func start() {
        let source = Self.source
        source.onKey = { code, pressed in
            InputModeState.deviceUsed(.keyboardMouse, now: CACurrentMediaTime())

            // Snap turn (Z/X): an exact yaw step, not an HL bind. Only in
            // game: in the console or the menu they are letters.
            let typing = lambda_console_active() != 0 || lambda_menu_active() != 0
            if !typing, code == .keyZ || code == .keyX {
                if pressed { Renderer.requestSnapTurn(code == .keyZ ? -1 : 1) }
                return
            }

            if let base = RAVEKeyCharacters.base(for: code) {
                lambda_key_event(Int32(base), pressed ? 1 : 0)
                if pressed {
                    let ch = RAVEKeyCharacters.character(for: code, shift: Self.source.shiftHeld) ?? base
                    lambda_char_event(Int32(ch))
                }
            } else if let keynum = Self.specialKeynum(for: code) {
                lambda_key_event(Int32(keynum), pressed ? 1 : 0)
            }
        }
        // The last keyboard going away (and no mouse) hands the input mode
        // back to the hands.
        source.onConnectionChange = { connected in
            MainActor.assumeIsolated {
                if !connected, !MouseInput.connected {
                    InputModeState.deviceGone(.keyboardMouse)
                }
            }
        }
        source.start()
        MouseInput.shared.start()
    }

    // Non-printable keys → xash keynums (engine keydefs.h).
    nonisolated private static func specialKeynum(for code: GCKeyCode) -> Int? {
        switch code {
        case .tab: return 9
        case .returnOrEnter, .keypadEnter: return 13
        case .escape: return 27
        case .deleteOrBackspace: return 127
        case .upArrow: return 128
        case .downArrow: return 129
        case .leftArrow: return 130
        case .rightArrow: return 131
        case .leftAlt, .rightAlt: return 132
        case .leftControl, .rightControl: return 133
        case .leftShift, .rightShift: return 134
        case .F1: return 135; case .F2: return 136; case .F3: return 137
        case .F4: return 138; case .F5: return 139; case .F6: return 140
        case .F7: return 141; case .F8: return 142; case .F9: return 143
        case .F10: return 144; case .F11: return 145; case .F12: return 146
        case .insert: return 147; case .deleteForward: return 148
        case .pageDown: return 149; case .pageUp: return 150
        case .home: return 151; case .end: return 152
        case .capsLock: return 175
        default: return nil
        }
    }
}
