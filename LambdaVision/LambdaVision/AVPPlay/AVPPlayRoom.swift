//
//  AVPPlayRoom.swift
//  LambdaVision
//
//  The play area before a start, as in every game AVP Play installs (Klepton's KleptonApp.swift BootView,
//  startOrCheckRoom/openRoom; Skyrim VR's VXStartView): with the play area on and room scale chosen, the game opens
//  only once the room the player is in is recognised or measured — or they choose to play stationary. "Measure room"
//  opens the same room space to measure without starting. The room space (Room/KleptonRoomSpace.swift) is a mixed
//  space of its own and has to be gone before the game's opens.
//
//  GameLauncher.start asks `intercept` first; the main window binds the two space actions (ContentView).
//

import Combine
import SwiftUI

@MainActor
@Observable
final class AVPPlayRoom {
    static let shared = AVPPlayRoom()

    /// "There is no play area yet": a start waits for one (or for stationary).
    var missing = false
    /// Why the room space could not be opened, shown under Start.
    var failed = ""

    private var pending: (() -> Void)?
    private var openSpace: ((String) async -> Bool)?
    private var dismissSpace: (() async -> Void)?
    @ObservationIgnored private var watch: AnyCancellable?

    private init() {
        watch = KLRoomFlow.shared.$phase.sink { [weak self] phase in
            Task { @MainActor in self?.phaseChanged(phase) }
        }
    }

    func bind(open: @escaping (String) async -> Bool, dismiss: @escaping () async -> Void) {
        openSpace = open
        dismissSpace = dismiss
    }

    /// Whether "Measure room" can be used: the play area on, room scale.
    static var canMeasure: Bool { KLRoomGuard.enabled && KLRoomGuard.style == .roomscale }

    /// Called by a start while the game's space is closed. true: the room comes first, and `start` runs once it is
    /// settled (recognised, measured, or stationary chosen). false: start now.
    func intercept(_ start: @escaping () -> Void) -> Bool {
        guard KLRoomGuard.enabled else { return false }
        if KLRoomGuard.style == .stationary { roomLog("[room] Start: stationary play area — no room check"); return false }
        if KLRoomFlow.shared.active { return true }
        pending = start
        if KLRoomStore.load().isEmpty {
            missing = true
            roomLog("[room] Start: no play area measured yet — asked for one first")
            return true
        }
        open(.check)
        return true
    }

    /// "Measure room" (the start window, Settings › Play area): measure without starting.
    func measure() {
        pending = nil
        missing = false
        open(.setup)
    }

    /// The "no play area" notice's "Set up the play area": the check, which measures when nothing is recognised.
    func setUp() { open(.check) }

    /// The notice's "Play stationary / seated": this game plays with the circle, and the start goes on.
    func playStationary() {
        KLRoomGuard.setStyle(.stationary)
        missing = false
        let start = pending
        pending = nil
        start?()
    }

    private func open(_ purpose: KLRoomFlow.Purpose) {
        guard !KLRoomFlow.shared.active, let openSpace else { return }
        failed = ""
        KLRoomFlow.shared.begin(purpose)
        Task {
            let opened = await openSpace(KLRoomFlow.spaceID)
            roomLog("[room] openImmersiveSpace(room) -> \(opened ? "opened" : "not opened")")
            if opened { return }
            KLRoomFlow.shared.close()
            pending = nil
            failed = avT("The room space could not be opened. Close the app and open it again.",
                         "Der Raum konnte nicht geöffnet werden. App schließen und wieder öffnen.")
        }
    }

    private func phaseChanged(_ phase: KLRoomFlow.Phase) {
        switch phase {
        case .done(let outcome):
            let start = pending
            pending = nil
            guard KLRoomFlow.shared.purpose == .check, [.saved, .recognised, .stationary].contains(outcome), let start else { return }
            missing = false
            Task {
                // the room space goes first (Klepton, 2026-10-17: opening the game's while it was up failed)
                await dismissSpace?()
                try? await Task.sleep(for: .milliseconds(400))
                start()
            }
        case .failed(let message):
            pending = nil
            failed = message
        default:
            break
        }
    }
}

/// Under Start: the room being found or measured, "no play area yet", or why the room space did not open.
struct AVPPlayRoomStatus: View {
    @ObservedObject private var flow = KLRoomFlow.shared
    private var room: AVPPlayRoom { AVPPlayRoom.shared }

    var body: some View {
        if flow.active && flow.quiet {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(avT("Finding the room …", "Raum wird erkannt …")).font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 14) {
                    Button(avT("Play stationary / seated", "Stationär / sitzend spielen")) { flow.useStationary() }
                    Button(avT("Cancel", "Abbrechen"), role: .cancel) { flow.cancel() }
                }
                .controlSize(.small)
            }
        } else if flow.active {
            Label(avT("The room is being measured — follow the card in the room.", "Der Raum wird vermessen – folge der Karte im Raum."),
                  systemImage: "square.dashed")
                .font(.callout).foregroundStyle(.secondary)
        } else if room.missing {
            VStack(spacing: 10) {
                Label(avT("There is no play area yet. Set one up first — once, for all games — then the game starts.",
                          "Es gibt noch keinen Spielbereich. Leg zuerst einen an – einmal, für alle Spiele –, dann startet das Spiel."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.headline).foregroundStyle(.yellow).multilineTextAlignment(.center)
                HStack(spacing: 14) {
                    Button(avT("Set up the play area", "Spielbereich anlegen")) { room.setUp() }.buttonStyle(.borderedProminent)
                    Button(avT("Play stationary / seated", "Stationär / sitzend spielen")) { room.playStationary() }
                }
            }
        } else if !room.failed.isEmpty {
            Text(room.failed).font(.callout).foregroundStyle(.yellow).multilineTextAlignment(.center)
        }
    }
}
