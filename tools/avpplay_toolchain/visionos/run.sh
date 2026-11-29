#!/bin/bash
# run.sh device: build LambdaVision (Half-Life on the Xash3D-FWGS engine) and install it on the player's Vision Pro,
# the way AVP Play (github.com/myMartek/avp-play) asks a toolchain to.
#
# AVP Play's side of the contract (core/Sources/AVPPlayCore/Toolchain.swift, buildAndInstall):
#   it runs `visionos/run.sh device` in this toolchain folder with PATH=/usr/bin:/bin:/usr/sbin:/sbin and
#     KLEPTON_TARGET     halflife
#     KLEPTON_TEAM       the Apple Developer Team ID (10 characters; a free team works too)
#     KLEPTON_DEVICE     the Vision Pro's CoreDevice identifier
#     KLEPTON_BUNDLE_ID  the app's bundle id (optional: targets.py's `bundle`)
#     KLEPTON_APP_VERSION / KLEPTON_APP_BUILD   CFBundleShortVersionString / CFBundleVersion (optional)
#     KLEPTON_DISPLAY_OVERRIDE / KLEPTON_DISPLAY_SUFFIX   the app's name (optional)
#     KLEPTON_ROOM_GUARD 1 or 0: the play area on from the start, or off until switched on in the app (optional)
#     KL_LX_GAME         the game folder from Steam, with valve/ (and valve_hd/) in it (the recipe's tree `game`;
#                        read only). Only checked here: the build itself needs nothing of the game.
#     KL_SKIP_STAGE=1    AVP Play copies the game data itself afterwards (stage_sync.py); without it this script does
#   and it takes exit status 0 together with the line BUILD SUCCEEDED as success. A line starting with
#   `!! install FAILED:` means built but not installed; `!! signing:` a signing problem; anything else a build failure.
#   It then reads the built app's Info.plist and embedded.mobileprovision from
#   visionos/build/dd-device-<target>/Build/Products/Debug-xros/*.app.
#
# What this script does with that, in a build workspace outside this folder (lambda_paths.sh says where):
#   1. the project's sources at this toolchain's commit, and the three Swift packages it links by relative path
#      (RAVESDK, RAVEEngine, DebugTrace) beside them, at the commits packages.json pins;
#   2. the engine pieces the Xcode project links (VisionPort/setup.sh, then scripts/prebuilts.sh fetch, which takes
#      ANGLE, libxash and the Opposing Force / Blue Shift ports from a release built from exactly these sources;
#      whatever no release carries is built here: libxash in minutes, ANGLE once in an hour or more, ~12 GiB);
#   3. the app, with xcodebuild, signed for the player's team, with AVP Play's start picture in its start window;
#   4. the install with devicectl.
# Each step skips itself when its result is already there, so a second run only rebuilds and installs the app.
# Nothing of the game is part of the app; it is copied to the headset separately (stage_sync.py).
set -u

say() { printf '%s\n' "$*"; }
die() { say "!! build FAILED: $*"; exit 1; }
step() { say "== halflife: $*"; }

[ "${1:-}" = device ] || { say "usage: run.sh device   (see the comment at the top of this file)"; exit 2; }

HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PY=/usr/bin/python3
[ -x "$PY" ] || die "no Python at $PY (it comes with Xcode's command line tools)"
. "$HERE/lambda_paths.sh" || die "lambda_paths.sh did not run"

TARGET=${KLEPTON_TARGET:-halflife}
[ "$TARGET" = halflife ] || die "this toolchain builds Half-Life only (target halflife), not '$TARGET'"
TEAM=${KLEPTON_TEAM:-}
[ ${#TEAM} -eq 10 ] || die "KLEPTON_TEAM is not set to a 10-character Apple Developer Team ID"
DEVICE=${KLEPTON_DEVICE:-}
[ -n "$DEVICE" ] || [ "${KL_NO_INSTALL:-0}" = 1 ] || { say "!! no physical Vision Pro: KLEPTON_DEVICE is not set"; exit 1; }
if [ -n "${KL_LX_GAME:-}" ]; then
  [ -d "$KL_LX_GAME/valve" ] || die "KL_LX_GAME does not point at a Half-Life folder (no valve/ in '$KL_LX_GAME')"
fi
BUNDLE=${KLEPTON_BUNDLE_ID:-$("$PY" "$HERE/targets.py" "$TARGET" bundle)}
[ -n "$BUNDLE" ] || die "no bundle id"
case "$BUNDLE" in *[!A-Za-z0-9.-]*) die "the bundle id '$BUNDLE' has characters a bundle id cannot carry";; esac
NAME=${KLEPTON_DISPLAY_OVERRIDE:-Half-Life}${KLEPTON_DISPLAY_SUFFIX:-}

# Only what macOS and Xcode bring, plus llvm-objcopy (the engine's build needs it; Homebrew's is used when it is
# there, otherwise LLVM's release is downloaded once and checked by SHA-256: lambda_tools.sh).
PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
. "$HERE/lambda_tools.sh" || exit 1
T0=$(date +%s)

# --- 1. sources and packages -------------------------------------------------------------------------------------
step "build workspace $LAMBDA_WS"
"$PY" "$HERE/workspace.py" sync || die "the build workspace could not be prepared (see above)"
SRC="$LAMBDA_WS/halflife-visionos"
cd "$SRC" || die "no sources at $SRC"

# --- 2. engine pieces --------------------------------------------------------------------------------------------
"$PY" "$HERE/workspace.py" invalidate || die "cannot tidy the engine pieces of an earlier state"
if [ ! -f "$LAMBDA_STATE/stamps/setup-done" ]; then
  step "fetching the engine's sources (xash3d-fwgs, hlsdk-portable, MoltenVK) ..."
  rm -rf VisionPort/xash3d-fwgs VisionPort/hlsdk-portable
  ./VisionPort/setup.sh || die "VisionPort/setup.sh failed"
  "$PY" "$HERE/workspace.py" stamp-setup || die "cannot write the setup stamp"
fi

step "taking the compiled engine pieces from a release, where one carries them ..."
LAMBDA_PREBUILT_REPO=${AVPPLAY_LAMBDA_PREBUILT_REPO:-myMartek/halflife-visionos} ./scripts/prebuilts.sh fetch
VENDOR=LambdaVision/Vendor
need_objcopy() {
  [ -n "${LLVM_OBJCOPY:-}" ] || die "no release carries the compiled engine for these sources, and building it needs LLVM's llvm-objcopy, which is not on this Mac: install it with Homebrew ('brew install llvm'), then start again"
}
if [ ! -f "$VENDOR/libxash/libxash.a" ]; then
  need_objcopy
  step "building the engine (libxash: Xash3D-FWGS and Half-Life's game code; a few minutes) ..."
  S0=$(date +%s)
  ./VisionPort/build_xash_libxash.sh || die "building libxash failed"
  step "engine built ($(( $(date +%s) - S0 )) s)"
  NEED_PACK=1
fi
# The built-in ports of Opposing Force and Blue Shift (VisionPort/games.list), each a library of game code.
while read -r gamedir url branch commit; do
  case "$gamedir" in ''|\#*) continue;; esac
  if [ ! -f "$VENDOR/libxash/games/libgame-$gamedir.a" ]; then
    need_objcopy
    step "building the game code of $gamedir ($branch) ..."
    ./VisionPort/build_game.sh "$url" "$branch" || die "building the $gamedir port failed"
    NEED_PACK=1
  fi
done < VisionPort/games.list
if [ "${NEED_PACK:-0}" = 1 ]; then
  ./VisionPort/pack_libxash.sh || die "folding the game ports into libxash failed"
fi
if [ ! -f "$VENDOR/angle/libANGLE.a" ]; then
  step "building ANGLE (OpenGL ES on Metal) for the first time: this downloads about 12 GiB of sources and takes an hour or more; later builds reuse it ..."
  S0=$(date +%s)
  ./VisionPort/build_angle_visionos.sh || die "building ANGLE failed"
  step "ANGLE built ($(( $(date +%s) - S0 )) s)"
fi
"$PY" "$HERE/workspace.py" stamp-pieces || die "cannot write the engine stamps"

# --- 3. the app --------------------------------------------------------------------------------------------------
# The start picture AVP Play chose for the game goes into the app's resources under one name (the start window shows
# it behind the title, AVPPlayStartFront.swift). Written anew each build, removed when AVP Play has none.
HERO="$HERE/Assets.xcassets/StartHero-$TARGET.imageset/hero.png"
RES="$SRC/LambdaVision/LambdaVision/AVPPlay"
mkdir -p "$RES" && rm -f "$RES/StartHero.png" || die "cannot prepare $RES"
if [ -f "$HERO" ]; then cp "$HERO" "$RES/StartHero.png" || die "cannot copy the start picture"; step "start picture from AVP Play"; fi

SETTINGS="DEVELOPMENT_TEAM=$TEAM CODE_SIGN_STYLE=Automatic LAMBDA_BUNDLE_ID=$BUNDLE"
# The play area (KLEPTON_ROOM_GUARD, AVP Play's "Measure room" setting for new games): 1 on from the start, 0 off until
# switched on in the app (Info.plist KLRoomGuardDefault). Anything else leaves the app's default (on).
case "${KLEPTON_ROOM_GUARD:-}" in 0|1) SETTINGS="$SETTINGS LAMBDA_ROOM_GUARD=$KLEPTON_ROOM_GUARD";; esac
[ -z "${KLEPTON_APP_VERSION:-}" ] || SETTINGS="$SETTINGS MARKETING_VERSION=$KLEPTON_APP_VERSION"
[ -z "${KLEPTON_APP_BUILD:-}" ] || SETTINGS="$SETTINGS CURRENT_PROJECT_VERSION=$KLEPTON_APP_BUILD"
case "$SETTINGS" in *[!A-Za-z0-9._=\ -]*) die "the app version or build stamp has characters a build setting cannot carry";; esac
DD="$LAMBDA_STATE/derived"
step "building the app for team $TEAM as $BUNDLE ..."
S0=$(date +%s)
LOG="$LAMBDA_STATE/xcodebuild.log"
# shellcheck disable=SC2086
xcodebuild -project LambdaVision/LambdaVision.xcodeproj -scheme LambdaVision -configuration Release \
  -destination 'generic/platform=visionOS' -derivedDataPath "$DD" \
  -allowProvisioningUpdates -skipPackagePluginValidation -skipMacroValidation \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=LAMBDA_NO_DEBUG_SERVER \
  "LAMBDA_DISPLAY_NAME=$NAME" $SETTINGS build > "$LOG" 2>&1
RC=$?
grep -E '(error|warning: .*[Pp]rovision)' "$LOG" | grep -v '^ld: warning' | tail -20
if [ $RC -ne 0 ]; then
  if grep -qiE 'provisioning profile|No Accounts|signing certificate|requires a development team|No profiles for' "$LOG"; then
    say "!! signing: $(grep -iE 'provisioning profile|No Accounts|signing certificate|development team|No profiles for' "$LOG" | head -1 | cut -c1-220)"
    exit 1
  fi
  tail -40 "$LOG"
  die "xcodebuild failed (exit $RC; the whole log is $LOG)"
fi
step "app built ($(( $(date +%s) - S0 )) s)"
APP="$DD/Build/Products/Release-xros/LambdaVision.app"
[ -f "$APP/Info.plist" ] || die "no usable app at $APP"
[ -f "$APP/embedded.mobileprovision" ] || { say "!! signing: the app was built without a provisioning profile"; exit 1; }

# Where AVP Play looks for the built app (signing expiry, defaults).
PRODUCTS="$HERE/build/dd-device-$TARGET/Build/Products/Debug-xros"
mkdir -p "$PRODUCTS" && rm -rf "$PRODUCTS/LambdaVision.app" && ln -s "$APP" "$PRODUCTS/LambdaVision.app" || die "cannot link the app into $PRODUCTS"

if [ "${KL_NO_INSTALL:-0}" = 1 ]; then
  step "built in $(( $(date +%s) - T0 )) s, not installed (KL_NO_INSTALL=1)"
  say "** BUILD SUCCEEDED **"
  exit 0
fi

# --- 4. install --------------------------------------------------------------------------------------------------
step "installing on the Vision Pro ..."
INSTALL_LOG="$HERE/build/install-$TARGET.log"
if ! xcrun devicectl device install app --device "$DEVICE" "$APP" > "$INSTALL_LOG" 2>&1; then
  cat "$INSTALL_LOG"
  say "!! install FAILED: $(grep -iE 'error|failed' "$INSTALL_LOG" | tail -1 | cut -c1-200)"
  exit 1
fi
grep -E 'bundleID|installationURL|App installed' "$INSTALL_LOG" || true

if [ "${KL_SKIP_STAGE:-0}" != 1 ] && [ -n "${KL_LX_GAME:-}" ]; then
  step "copying the game data to the Vision Pro ..."
  KLEPTON_TARGET="$TARGET" KLEPTON_BUNDLE_ID="$BUNDLE" "$PY" "$HERE/stage_sync.py" --phase all --device "$DEVICE" || exit 1
fi

step "built and installed in $(( $(date +%s) - T0 )) s"
say "** BUILD SUCCEEDED **"
