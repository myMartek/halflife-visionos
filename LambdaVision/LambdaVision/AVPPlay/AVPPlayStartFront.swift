//
//  AVPPlayStartFront.swift
//  LambdaVision
//
//  The front of the launcher window as AVP Play (github.com/myMartek/avp-play)
//  shows its games: the game's picture over the whole window, its name,
//  Start and Settings. Everything the launcher had is still there, one tap
//  away behind Settings (chapters, saved games, console, the settings
//  window, the game library).
//
//  The picture is the one AVP Play chose for the game when it built the app
//  (the player's own: a custom image or the art of their Steam library),
//  copied into the app as StartHero.png by tools/avpplay_toolchain. A build
//  without it shows the chapter art the launcher's banner uses.
//
//  The window closes itself once the game's picture is up, as in AVP Play's
//  other games, and comes back when the app is opened again.
//

import SwiftUI
import UIKit
import GameLibrary

/// English or German, after the device's language: AVP Play's games speak
/// both, LambdaVision's own pages stay English.
func avT(_ en: String, _ de: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("de") == true ? de : en
}

enum AVPPlayFront {
    private static let startPresetKey = "avpplay.startPresetApplied"

    /// Once per install: the settings start as the built-in "AVP Play"
    /// preset (BuiltInPresets.avpPlay). Later changes are the player's.
    static func applyStartPreset(_ appModel: AppModel) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: startPresetKey),
              let preset = appModel.presets.preset(id: BuiltInPresets.avpPlayID) else { return }
        appModel.gameSettings.apply(preset, categories: Set(preset.heldCategories))
        defaults.set(true, forKey: startPresetKey)
    }

    /// The start picture AVP Play put into the app, if any.
    static let hero: UIImage? = {
        guard let url = Bundle.main.url(forResource: "StartHero", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }()
}

struct AVPPlayStartFront: View {
    @Environment(AppModel.self) private var appModel
    let game: GameEntry
    let onSettings: () -> Void
    // The play area (AVPPlayRoom): the room space's state, and the two settings "Measure room" follows.
    @ObservedObject private var roomFlow = KLRoomFlow.shared
    @AppStorage(KLRoomGuard.enabledKey) private var roomOn = KLRoomGuard.installDefault
    @AppStorage(KLRoomGuard.styleKey) private var roomStyle = KLRoomGuard.Style.roomscale.rawValue
    private var canMeasureRoom: Bool { _ = roomOn; _ = roomStyle; return AVPPlayRoom.canMeasure }

    var body: some View {
        content
            .task(id: game.gamedir) { appModel.refreshSaves() }
    }

    private var content: some View {
        ZStack(alignment: .bottom) {
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.8)],
                                        startPoint: .center, endPoint: .bottom))
            VStack(spacing: 22) {
                Spacer()
                Text(game.title)
                    .font(.extraLargeTitle.bold())
                    .shadow(radius: 10)
                if let message = appModel.engineFailureMessage {
                    Label(avT("The game could not be started.", "Das Spiel konnte nicht gestartet werden."),
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.yellow)
                    Text(message)
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 640)
                }
                if let save = continueSave {
                    Text(saveLine(save))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if appModel.saves.loadedGamedir != game.gamedir {
                    // The saved games are still being read: no Start yet that
                    // would turn into Continue a moment later.
                    ProgressView().controlSize(.large).frame(height: 64)
                } else {
                HStack(spacing: 18) {
                    Button {
                        if let save = continueSave {
                            appModel.launcher.start(then: "load \(save.name)")
                        } else {
                            appModel.launcher.start()
                        }
                    } label: {
                        Label(continueSave != nil && !starting && !appModel.isPreparing
                                ? avT("Continue", "Weiterspielen") : startTitle,
                              systemImage: starting ? "hourglass" : "play.fill")
                            .frame(minWidth: 180)
                            .foregroundStyle(startDisabled ? Color.secondary : Color.black)
                    }
                    // White, whatever the picture behind it, as on AVP Play's
                    // other games: the one button that has to be found first.
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .controlSize(.extraLarge)
                    .disabled(startDisabled)
                    if continueSave != nil {
                        Button {
                            appModel.launcher.start()
                        } label: {
                            Label(avT("New Game", "Neues Spiel"), systemImage: "plus")
                        }
                        .controlSize(.extraLarge)
                        .disabled(startDisabled)
                    }
                    Button(action: onSettings) {
                        Label(avT("Settings", "Einstellungen"), systemImage: "gearshape")
                    }
                    .controlSize(.extraLarge)
                    .disabled(roomFlow.active)
                    // Beside Settings, as a Quest asks for its boundary before a game; greyed out rather than hidden.
                    Button { AVPPlayRoom.shared.measure() } label: {
                        Label(avT("Measure room", "Raum vermessen"), systemImage: "square.dashed")
                    }
                    .controlSize(.extraLarge)
                    .disabled(!canMeasureRoom || appModel.immersiveSpaceState != .closed || roomFlow.active)
                    if starting { ProgressView() }
                }
                }
                // Room scale / stationary / off, and wall / fade out, without going into Settings; greyed out while
                // the game is up.
                RoomQuickSettings()
                    .disabled(appModel.immersiveSpaceState != .closed || roomFlow.active)
                AVPPlayRoomStatus()
                if appModel.isPreparing {
                    let p = appModel.preparationProgress
                    VStack(spacing: 6) {
                        if p.total > 0 {
                            ProgressView(value: Double(min(p.done, p.total)), total: Double(p.total))
                                .frame(maxWidth: 420)
                        }
                        Text(avT("Preparing the weapons for your hands. The game can start in a moment.",
                                 "Die Waffen für deine Hände werden vorbereitet. Gleich kann das Spiel starten."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(40)
        }
    }

    @ViewBuilder
    private var picture: some View {
        if let hero = AVPPlayFront.hero {
            Image(uiImage: hero).resizable().scaledToFill()
        } else if let first = ChapterCatalog.chapters(for: game.gamedir).first {
            ChapterArt(gamedir: game.gamedir, chapter: first, showsNumber: false)
        } else {
            LinearGradient(colors: [ChapterArt.accent(for: game.gamedir).opacity(0.8), .black],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// The newest saved game, which the big button continues; nil when there
    /// is none or the engine already runs (then it resumes where it was).
    private var continueSave: SaveSlot? {
        guard !appModel.library.engineRunning, appModel.immersiveSpaceState == .closed else { return nil }
        return appModel.saves.slots.first
    }

    private func saveLine(_ save: SaveSlot) -> String {
        var parts: [String] = []
        if let map = save.map, let chapter = ChapterCatalog.chapter(containing: map, in: game.gamedir) {
            parts.append(chapter.title)
        }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        parts.append(f.localizedString(for: save.date, relativeTo: Date()))
        let what = save.title.hasPrefix("Quick save") ? avT("Quick save", "Schnellspeicherstand")
            : save.title.hasPrefix("Autosave") ? avT("Autosave", "Automatisch gespeichert") : save.title
        return avT("Continues: ", "Weiter mit: ") + what + " · " + parts.joined(separator: " · ")
    }

    private var starting: Bool {
        appModel.immersiveSpaceState == .inTransition
            || (appModel.immersiveSpaceState == .open && !appModel.gameSettings.isEngineReady)
    }

    private var startDisabled: Bool {
        appModel.isPreparing || appModel.library.isImporting || appModel.immersiveSpaceState != .closed || roomFlow.active
    }

    private var startTitle: String {
        if appModel.isPreparing { return avT("Preparing …", "Wird vorbereitet …") }
        if starting { return avT("Starting …", "Startet …") }
        if appModel.immersiveSpaceState == .open { return avT("Running", "Läuft") }
        return appModel.library.engineRunning ? avT("Resume", "Weiterspielen") : avT("Start", "Start")
    }
}
