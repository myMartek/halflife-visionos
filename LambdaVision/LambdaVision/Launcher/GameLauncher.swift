//
//  GameLauncher.swift
//  LambdaVision
//
//  Starting, leaving and steering the game from the launcher window: open
//  the immersive space, and, for a chapter or a saved game, run the console
//  command that loads it as soon as the engine is up. The window hands over
//  the scene actions it owns (`bind`); the debug API and the launcher's
//  buttons share this.
//

import SwiftUI

@MainActor
@Observable
final class GameLauncher {
    private weak var appModel: AppModel?
    private var openImmersive: (@MainActor () async -> Bool)?
    private var dismissImmersive: (@MainActor () async -> Void)?

    /// Commands typed or sent from the launcher, newest first, for the
    /// console card's history.
    private(set) var history: [String] = []

    func bind(appModel: AppModel,
              openImmersive: @escaping @MainActor () async -> Bool,
              dismissImmersive: @escaping @MainActor () async -> Void) {
        self.appModel = appModel
        self.openImmersive = openImmersive
        self.dismissImmersive = dismissImmersive
    }

    /// The game is up: the immersive space is open and the engine answers.
    var isRunning: Bool {
        guard let appModel else { return false }
        return appModel.immersiveSpaceState == .open && appModel.gameSettings.isEngineReady
    }

    /// Opens the immersive space, then runs `command` (a console line) once
    /// the engine is ready. With the game already running the command goes
    /// straight in. The play area comes first where it is on (AVPPlayRoom):
    /// the room is recognised or measured, then the space opens.
    func start(then command: String? = nil) { start(then: command, roomSettled: false) }

    private func start(then command: String?, roomSettled: Bool) {
        Task { @MainActor in
            guard let appModel else { return }
            var command = command
            if appModel.immersiveSpaceState == .closed {
                guard !appModel.isPreparing, !appModel.library.isImporting,
                      let openImmersive else { return }
                if !roomSettled, AVPPlayRoom.shared.intercept({ [weak self] in self?.start(then: command, roomSettled: true) }) {
                    return
                }
                // The engine not running yet: a saved game or a map is where it
                // starts, rather than a new game first and the load after it
                // (which raced the first map's loading: a new game, or a crash).
                if !appModel.library.engineRunning, let c = command,
                   c.hasPrefix("load ") || c.hasPrefix("map ") {
                    Renderer.setStartCommand(c)
                    command = nil
                }
                appModel.immersiveSpaceState = .inTransition
                // The space reports .open itself (ImmersiveView.onAppear).
                // Right after the room space a first try can fail while that space is still going (Klepton: up to
                // five tries); otherwise one.
                var opened = await openImmersive()
                for _ in 0..<(roomSettled ? 4 : 0) where !opened {
                    try? await Task.sleep(for: .milliseconds(400))
                    opened = await openImmersive()
                }
                if !opened { Renderer.setStartCommand(nil); appModel.immersiveSpaceState = .closed; return }
            }
            guard let command else { return }
            // Up to 30 s for the engine's first start.
            for _ in 0..<120 where !(appModel.immersiveSpaceState == .open && appModel.gameSettings.isEngineReady) {
                try? await Task.sleep(for: .milliseconds(250))
            }
            run(command)
        }
    }

    /// Hides the game (the immersive space); the launcher comes back.
    func leave() {
        Task { @MainActor in
            guard let appModel, appModel.immersiveSpaceState == .open, let dismissImmersive else { return }
            appModel.immersiveSpaceState = .inTransition
            await dismissImmersive()
            // ImmersiveView.onDisappear sets .closed.
        }
    }

    /// A console line, once the engine is up; nothing before.
    func run(_ command: String) {
        guard let appModel else { return }
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard appModel.gameSettings.isEngineReady, !line.isEmpty else { return }
        appModel.gameSettings.command(line)
        history.removeAll { $0 == line }
        history.insert(line, at: 0)
        if history.count > 8 { history.removeLast() }
    }
}
