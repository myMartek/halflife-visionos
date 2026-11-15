# AVP Play toolchain adapter

This folder lets [AVP Play](https://github.com/myMartek/avp-play), the Mac app that builds and installs VR games for
the Apple Vision Pro, install Half-Life with LambdaVision: it checks with Steam that the account owns the game,
fetches the pre-25th-anniversary game files (`steam_legacy` of app 70: depots 1 and 96, about 440 MB), builds the app
on the player's Mac, signs it with their team (a free one works), installs it and copies the game folders into
`Documents/GameData`, as `scripts/push-assets.sh` does.

AVP Play couples to a toolchain only through files and environment variables:

| File | What AVP Play does with it | What it does here |
| --- | --- | --- |
| `visionos/run.sh device` | builds and installs; success is exit 0 and the line `BUILD SUCCEEDED` | prepares the build workspace, fetches or builds the engine pieces, builds the app with xcodebuild, installs with devicectl |
| `visionos/stage_sync.py` | builds a hard-link mirror of what belongs on the headset (`--dry-run`), then copies it | the game folders (`valve/`, `valve_hd/`, ...) and `valve/vfs.cfg` for the HD pack, to `Documents/GameData` |
| `visionos/targets.py` | reads the target's row | `halflife`, kind `lambdavision` |
| `visionos/gen_xcodeproj.py` | looks for the names of the build options a toolchain supports | names only what `run.sh` honours |
| `toolchain.json` | version, commit, ancestors, kind | written by `make_manifest.py` (git-ignored) |
| `packages.json` | – | the commits of RAVESDK, RAVEEngine and DebugTrace this state builds with |

## The build workspace

The Xcode project links its three packages by relative path, so they must sit beside the sources, and the engine
pieces must outlive one state of the toolchain (ANGLE alone is about 12 GiB of sources). `run.sh` therefore builds
in `~/.avpplay/lambdavision/ws` (`AVPPLAY_LAMBDA_STATE` moves it): `workspace.py` puts the sources there at this
toolchain's commit (a working copy's uncommitted changes on top) and the packages at their pinned commits, and
removes engine pieces whose sources changed (by `scripts/prebuilt-keys.sh`).

Engine pieces come from a release built from exactly these sources when there is one (`scripts/prebuilts.sh fetch`,
first from `AVPPLAY_LAMBDA_PREBUILT_REPO`, default `myMartek/halflife-visionos`, then upstream). Without one they are
built here: libxash and the two ports in a few minutes (needs Homebrew's `llvm` for `llvm-objcopy`), ANGLE once in
an hour or more.

## The start window

AVP Play writes the game's start picture to `visionos/Assets.xcassets/StartHero-halflife.imageset/hero.png`
(git-ignored); `run.sh` copies it into the app as `StartHero.png`, and the launcher window opens on a front in the
style of AVP Play's other games (`LambdaVision/LambdaVision/AVPPlay/AVPPlayStartFront.swift`): the picture, the
game's name, Start and Settings; Settings shows the launcher as it was (chapters, saved games, console). The window
closes once the game's picture is up.

## Using a checkout as the toolchain

```sh
python3 tools/avpplay_toolchain/make_manifest.py
avpplay toolchain use halflife --toolchain "$PWD/tools/avpplay_toolchain"
avpplay install halflife
```
