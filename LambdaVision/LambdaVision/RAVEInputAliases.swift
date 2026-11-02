//
//  RAVEInputAliases.swift
//  LambdaVision
//
//  The input logic this app wrote and RAVEEngine's RAVEInput now carries, under
//  the names the rest of the app already uses. The implementations moved to
//  ~/Projects/RAVEEngine (MIT): the input-mode selector and handoff, mouse
//  smoothing, the thumb gestures. What stays here is the Half-Life half.
//
//  A typealias does not re-export an enum's cases, so a file that spells one of
//  these still imports RAVEInput.
//

import RAVEInput

typealias MotionSmoother = RAVEMotionSmoother
typealias EventIntervalStats = RAVEEventIntervalStats

typealias InputMode = RAVEInputMode
typealias InputModeSetting = RAVEInputModeSetting
typealias InputModeSelector = RAVEInputModeSelector
typealias InputHandoff = RAVEInputHandoff
typealias HeldCommands = RAVEHeldCommands

typealias ThumbGestures = RAVEThumbGestures
typealias ThumbContact = RAVEThumbContact

extension InputHandoff {
    /// The bare commands that stop movement, sent when the keyboard is no longer
    /// the input owner: hlsdk's "unstick" clears every key holding them. Only
    /// these: hands and the gamepad move through the axes, never these buttons,
    /// so the new owner loses nothing, while a keyboard key whose release went
    /// missing (it went to another window) can't keep walking.
    nonisolated static let unstickCommands = ["-forward", "-back", "-moveleft", "-moveright", "-left", "-right"]
}
