#!/usr/bin/env python3
"""Put the Half-Life game folders into the app's data container on the Vision Pro, the way AVP Play asks a toolchain to.

    stage_sync.py --phase all --device <udid> --dry-run    build the mirror, say what it holds
    stage_sync.py --phase all --device <udid>              build the mirror and copy it

AVP Play (Installer.swift, the tree sync) runs the dry run first, lists the mirror to know how much belongs on the
headset, then runs the copy, up to six times when the connection drops. Environment:

    KLEPTON_TARGET      halflife
    KLEPTON_BUNDLE_ID   the app's bundle id (default: targets.py's `bundle`)
    KL_LX_GAME          the game folder from Steam (valve/, valve_hd/ and the launcher's files; read only)
    KL_LX_MIRROR        where the mirror goes: a directory of its own, emptied and filled here
                        (default visionos/build/lxstage/<target>/lx)

What goes over is what the project's own scripts/push-assets.sh sends: every game folder (one with liblist.gam or
gameinfo.txt) and the HD overlays (<game>_hd), into Documents/GameData, where the app looks first. With an HD
overlay and no vfs.cfg of its own, valve/vfs.cfg turns it on (`fs_mount_hd 1`), as push-assets.sh does. The files
Steam puts beside the folders (the Windows launcher) stay on the Mac.

The mirror is a tree of hard links (no space, no copying); what lies on another volume than the mirror is copied.
`devicectl device copy to` skips files that are already there unchanged, so an interrupted run is resumed by
running it again; nothing on the headset is deleted. The marker the app watches (.lambda-assets-upload) goes last,
so a running app scans the folders once they are complete.

Runs with the Python that comes with Xcode (3.9).
"""
import argparse
import os
import pathlib
import shutil
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import targets as targets_mod       # noqa: E402

JUNK = {".DS_Store", "__MACOSX"}


def game_folders(game):
    """The folders of `game` that go to the headset, as push-assets.sh picks them."""
    out = []
    for d in sorted(game.iterdir()):
        if not d.is_dir() or d.name.startswith("."):
            continue
        overlay = d.name.endswith("_hd") or d.name.endswith("_addon")
        names = {p.name.lower() for p in d.iterdir()}
        if overlay or "liblist.gam" in names or "gameinfo.txt" in names:
            out.append(d)
    return out


def link(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.link(src, dst)
    except OSError:
        shutil.copyfile(src, dst)


def build_mirror(game, mirror):
    """{relative path: size} of what was put into the mirror."""
    shutil.rmtree(mirror, ignore_errors=True)
    mirror.mkdir(parents=True)
    sizes = {}
    folders = game_folders(game)
    for d in folders:
        for p in sorted(d.rglob("*")):
            if not p.is_file() or JUNK & set(p.relative_to(game).parts) or p.name.startswith("._"):
                continue
            rel = p.relative_to(game).as_posix()
            link(p, mirror / rel)
            sizes[rel] = p.stat().st_size
    names = {d.name for d in folders}
    if "valve" in names and "valve_hd" in names and not any(r.lower() == "valve/vfs.cfg" for r in sizes):
        (mirror / "valve" / "vfs.cfg").write_text('fs_mount_hd "1"\n')
        sizes["valve/vfs.cfg"] = (mirror / "valve" / "vfs.cfg").stat().st_size
    (mirror / ".lambda-assets-upload").write_text("AVP Play\n")
    return sizes


def copy(device, bundle, sources, destination):
    """One devicectl call. With one source, `destination` is its path on the headset; with several, the folder they
    go into (devicectl's rule)."""
    cmd = ["xcrun", "devicectl", "device", "copy", "to", "--device", device,
           "--domain-type", "appDataContainer", "--domain-identifier", bundle, "--destination", destination]
    for src in sources:
        cmd += ["--source", str(src)]
    return subprocess.run(cmd).returncode


def parts_of(mirror):
    """What goes in one devicectl call each, as (sources, destination relative to the tree): a game folder's own files
    together, then each of its folders, so that an interrupted run has finished whole parts; the marker last."""
    parts = []
    for d in sorted(p for p in mirror.iterdir() if p.is_dir()):
        files = sorted(q for q in d.iterdir() if q.is_file())
        if len(files) == 1:
            parts.append((files, "%s/%s" % (d.name, files[0].name)))
        elif files:
            parts.append((files, d.name))
        parts += [([q], "%s/%s" % (d.name, q.name)) for q in sorted(q for q in d.iterdir() if q.is_dir())]
    return parts + [([mirror / ".lambda-assets-upload"], ".lambda-assets-upload")]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--phase", choices=("base", "start", "all"), default="all")
    ap.add_argument("--device")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    try:
        row = targets_mod.resolve(os.environ.get("KLEPTON_TARGET") or "halflife")
    except KeyError as e:
        print("!! this toolchain has no target %s" % e, file=sys.stderr)
        return 1
    bundle = os.environ.get("KLEPTON_BUNDLE_ID") or row["bundle"]
    dest = row["devicetree"]
    game = pathlib.Path(os.environ.get("KL_LX_GAME") or "")
    if not (game / "valve").is_dir():
        print("!! KL_LX_GAME does not point at a Half-Life folder (no valve/ in '%s')" % game, file=sys.stderr)
        return 1
    mirror = HERE / "build" / "lxstage" / row["name"] / "lx"
    if os.environ.get("KL_LX_MIRROR"):
        mirror = pathlib.Path(os.environ["KL_LX_MIRROR"])

    sizes = build_mirror(game, mirror)
    folders = sorted({r.split("/", 1)[0] for r in sizes})
    print("[stage] %d files, %.2f GB (%s) -> %s" % (len(sizes), sum(sizes.values()) / 2**30, ", ".join(folders), dest))
    if args.dry_run:
        print("[stage] dry run - the mirror is at %s" % mirror)
        return 0

    device = args.device or os.environ.get("KLEPTON_DEVICE")
    if not device:
        print("!! no physical Vision Pro - pass --device", file=sys.stderr)
        return 1
    t0 = time.time()
    for sources, part in parts_of(mirror):
        what = part if len(sources) == 1 else "%s (%d files)" % (part, len(sources))
        print("[stage] -> %s/%s" % (dest, what), flush=True)
        if copy(device, bundle, sources, "%s/%s" % (dest, part)) != 0:
            print("!! staging %s failed - run this again to resume" % part, file=sys.stderr)
            return 1
    print("[stage] done in %.0f s" % (time.time() - t0))
    return 0


if __name__ == "__main__":
    sys.exit(main())
