//
//  WeaponWheel.swift
//  LambdaVision
//
//  The 🤌 weapon wheel's contents: what is on it, and what a pick sends to the
//  game. The wheel itself (sectors, arming, confirm holds, the opened arc of a
//  slot's weapons, the pinch gesture that opens it and the gamepad's button-and-
//  stick version) is RAVEInput's RAVERadialMenu; this file feeds it entries.
//
//  Sectors come from the game, not a fixed list: one per weapon slot the
//  player owns anything in, as the client publishes it (cl_dll/vr/vr_hud.cpp
//  g_vr_wheel; Opposing Force has seven slots, Half-Life five), followed
//  by the non-weapon entries — the flashlight (`impulse 100`, once the suit is
//  on), quick save and quick load. 12 o'clock is the first entry, clockwise.
//  A weapon sector names the weapon a pick selects, the same one
//  hud_fastswitch's slotN would (the next usable weapon in that slot after
//  the one in hand), and the pick sends that classname, so repeated picks of
//  one slot cycle through it and the icon always shows what you get.
//
//  Quick save and quick load only commit after they have been armed for
//  `Entry.confirmSeconds`: a stray pick there would overwrite the save or
//  throw progress away. Pushing past the rim over a slot holding more than one
//  weapon opens it into an arc of its own weapons.
//

import RAVEInput
import simd

nonisolated enum WeaponWheel {
    /// One weapon slot as the client publishes it (lambda_wheel_slot_t).
    struct Slot: Equatable, Sendable {
        var slot: Int          // 0-based
        var weaponID: Int
        var pickIndex: Int     // the pick's position among the slot's owned weapons
        var ownedCount: Int
        var holding: Bool      // the weapon in hand is in this slot
        var empty: Bool        // nothing in the slot has ammo
        var name: String       // the pick's classname, e.g. weapon_shotgun
        /// Every weapon owned in the slot, in slot order (lambda_wheel_members);
        /// empty when the client doesn't publish them.
        var members: [Member] = []
    }

    /// One weapon owned in a slot.
    struct Member: Equatable, Sendable {
        var weaponID: Int
        var name: String
        var empty: Bool        // no ammo
        var inHand: Bool
    }

    enum Action: Equatable, Sendable {
        case weapon(String)
        case flashlight
        case quickSave
        case quickLoad
        /// Developer mode: records the camera as this chapter's picture spot.
        case markShot
    }

    /// One wheel entry; the pick is one of `Action`.
    typealias Entry = RAVERadialEntry<Action>

    /// What an open wheel draws, whichever input drives it.
    typealias View = RAVERadialView<Action>

    /// How long quick load must be armed before it commits.
    nonisolated(unsafe) static var quickLoadConfirmSeconds: Double = 0.6
    /// The same for quick save: a stray pick overwrites the one slot.
    nonisolated(unsafe) static var quickSaveConfirmSeconds: Double = 0.6

    /// The wheel's entries, clockwise from 12 o'clock. `selectionAllowed`
    /// mirrors the client's own rule for weapon selection (suit on, alive,
    /// weapons HUD shown); `utilities` adds the flashlight and quick
    /// save/load.
    static func entries(slots: [Slot], selectionAllowed: Bool, hasSuit: Bool,
                        utilities: Bool, markShot: Bool = false) -> [Entry] {
        var out: [Entry] = []
        if selectionAllowed {
            for s in slots.sorted(by: { $0.slot < $1.slot }) where !s.name.isEmpty {
                let members = s.members.filter { !$0.name.isEmpty }
                out.append(Entry(action: .weapon(s.name), label: label(forWeapon: s.name),
                                 iconKey: s.name.lowercased(), dim: s.empty,
                                 pips: s.ownedCount > 1 ? s.ownedCount : 0,
                                 pip: min(max(0, s.pickIndex), max(0, s.ownedCount - 1)),
                                 members: members.count > 1 ? members.map { m in
                                     Entry(action: .weapon(m.name), label: label(forWeapon: m.name),
                                           iconKey: m.name.lowercased(), dim: m.empty, inHand: m.inHand)
                                 } : []))
            }
        }
        if utilities {
            if hasSuit {
                out.append(Entry(action: .flashlight, label: "LIGHT", iconKey: HUDIconStore.flashlightKey))
            }
            out.append(Entry(action: .quickSave, label: "SAVE", confirmSeconds: quickSaveConfirmSeconds))
            out.append(Entry(action: .quickLoad, label: "LOAD", confirmSeconds: quickLoadConfirmSeconds))
            if markShot { out.append(Entry(action: .markShot, label: "SHOT")) }
        }
        return out
    }

    /// The console command a pick sends. A weapon goes by its classname,
    /// which the engine forwards to the server's ClientCommand ("weapon_*"
    /// selects it).
    static func command(for action: Action) -> String {
        switch action {
        case .weapon(let name): name
        case .flashlight: "impulse 100"
        case .quickSave: "savequick"
        case .quickLoad: "loadquick"
        case .markShot: ""
        }
    }

    /// "weapon_9mmAR" → "9MMAR": the classname without its prefix, in the
    /// characters the hologram font carries.
    static func label(forWeapon name: String) -> String {
        var n = Substring(name)
        if n.lowercased().hasPrefix("weapon_") { n = n.dropFirst(7) }
        let kept = n.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return kept.isEmpty ? "?" : String(kept.prefix(10))
    }
}

typealias WeaponWheelGesture = RAVERadialHandMenu<WeaponWheel.Action>
typealias GamepadWheel = RAVERadialStickMenu<WeaponWheel.Action>
