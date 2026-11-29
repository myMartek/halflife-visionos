//
//  PlayAreaSettingsPage.swift
//  LambdaVision
//
//  Settings › Play area: Klepton's page for it (AVPPlay/Room/KleptonRoomSpace.swift RoomSettingsView), as in every
//  game AVP Play installs — on or off, room scale or stationary, the wall at the edge, the measured rooms. "Measure
//  room" closes this window and opens the room space (AVPPlayRoom). Greyed out while the game is up.
//

import SwiftUI

struct PlayAreaSettingsPage: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        ScrollView {
            RoomSettingsView(measure: {
                dismissWindow(id: SettingsView.windowID)
                AVPPlayRoom.shared.measure()
            })
            .disabled(appModel.immersiveSpaceState != .closed)
            .frame(maxWidth: 760)
            .padding(30)
        }
        .navigationTitle(avT("Play area", "Spielbereich"))
    }
}
