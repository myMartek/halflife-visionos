#!/usr/bin/env python3
"""Not a project generator: the app is LambdaVision/LambdaVision.xcodeproj, built by run.sh with xcodebuild.

AVP Play decides which of its build options a toolchain supports by looking for the option's variable name in this
file (Toolchain.swift, supports...). So this file names exactly the variables run.sh honours, and nothing else:

    KLEPTON_BUNDLE_ID          the app's bundle id
    KLEPTON_APP_VERSION        CFBundleShortVersionString
    KLEPTON_APP_BUILD          CFBundleVersion (AVP Play's stamp: <game build>.<toolchain number>)
    KLEPTON_DISPLAY_OVERRIDE   the app's name on the Home View
    KLEPTON_DISPLAY_SUFFIX     added to the name
    KLEPTON_EVA                "0" for a free Apple team. The app asks for no entitlement a free team lacks, so it is
                               built the same either way; the name is here so that AVP Play offers free teams.
    KLEPTON_ROOM_GUARD         whether the play area (Measure room, the room check before a start, the wall at the
                               edge) is on from the start: 1 or 0 (the app's Info.plist KLRoomGuardDefault; what is
                               chosen in the app wins afterwards). Its rooms are the ones every AVP Play game shares
                               (keychain group <team>.avpplay.shared).

Deliberately absent, because this app cannot do them (AVP Play then leaves the option out instead of building
something that does not work): Surreal Touch controllers, test switches, the render-scale preset (the app has its
own picture settings), mods. Add a name here only together with the code in run.sh
that honours it.
"""
import sys

if __name__ == "__main__":
    print(__doc__, file=sys.stderr)
    sys.exit(2)
