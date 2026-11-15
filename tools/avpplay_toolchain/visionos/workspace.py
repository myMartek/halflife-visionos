#!/usr/bin/env python3
"""The build workspace run.sh builds in (lambda_paths.sh says where):

    workspace.py sync           the sources at this toolchain's state, the three packages at their pinned commits
    workspace.py invalidate     remove engine pieces that belong to other sources than the workspace's now
    workspace.py stamp-setup    note that VisionPort/setup.sh ran through for these sources
    workspace.py stamp-pieces   note which sources the engine pieces in LambdaVision/Vendor are built from

Why a workspace: the Xcode project links RAVESDK, RAVEEngine and DebugTrace by relative path (../../<name> from
LambdaVision/), so they must sit beside the sources, and the engine pieces (ANGLE alone is ~12 GiB of sources and an
hour of building) must outlive one state of the toolchain. The single commit AVP Play fetches has neither.

`sync` takes the sources from the toolchain's own git repository: its HEAD, plus, for a working copy with changes
(someone working on the project), those changes on top. Ignored files in the workspace (the engine's sources and
the built pieces) stay. The packages are fetched from GitHub by exact commit (packages.json) and checked.

`invalidate` compares what the pieces were built from with the sources now, by the project's own content keys
(scripts/prebuilt-keys.sh): libxash and the ports go when the engine's key changed; libANGLE when ANGLE's key
changed, and ANGLE's checkout too when its pinned revision or its build patch changed (VisionPort/setup.sh and
build_angle_visionos.sh only fetch what is missing, so they would otherwise keep building the old state).

Runs with the Python that comes with Xcode (3.9).
"""
import hashlib
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
REPO = HERE.parent.parent.parent
STATE = pathlib.Path(os.environ.get("AVPPLAY_LAMBDA_STATE") or pathlib.Path.home() / ".avpplay" / "lambdavision")
WS = STATE / "ws"
SRC = WS / "halflife-visionos"
GIT = "/usr/bin/git"


def say(*a):
    print("[workspace]", *a, flush=True)


def git(cwd, *args, capture=True, check=True, input=None):
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_ASKPASS="/usr/bin/false")
    r = subprocess.run([GIT, "-C", str(cwd), "-c", "advice.detachedHead=false"] + list(args), env=env, input=input,
                       capture_output=capture, text=input is None or isinstance(input, str))
    if check and r.returncode != 0:
        raise RuntimeError("git %s failed: %s" % (" ".join(args[:3]), (r.stderr or "").strip()[-400:] if capture else r.returncode))
    return r.stdout if capture else ""


def ensure_repo(path):
    if not (path / ".git").exists():
        if path.exists():
            shutil.rmtree(path)
        path.mkdir(parents=True)
        git(path, "init", "-q")


def sync_package(p):
    path = WS / p["name"]
    commit = p["commit"]
    ensure_repo(path)
    head = git(path, "rev-parse", "-q", "--verify", "HEAD", check=False).strip()
    if head == commit and not git(path, "status", "--porcelain").strip():
        return
    say("%s at %s ..." % (p["name"], commit[:10]))
    git(path, "fetch", "-q", "--depth", "1", p["repository"], commit, capture=True)
    git(path, "checkout", "-q", "-f", "--detach", "FETCH_HEAD")
    git(path, "clean", "-q", "-fdx")
    got = git(path, "rev-parse", "HEAD").strip()
    if got != commit:
        raise RuntimeError("%s: fetched %s, not the pinned %s" % (p["name"], got, commit))


def sync_sources():
    ensure_repo(SRC)
    commit = git(REPO, "rev-parse", "HEAD").strip()
    patch = git(REPO, "diff", "--binary", "HEAD")
    untracked = [l for l in git(REPO, "ls-files", "-z", "-o", "--exclude-standard").split("\0") if l]
    head = git(SRC, "rev-parse", "-q", "--verify", "HEAD", check=False).strip()
    if head != commit:
        say("sources at %s ..." % commit[:10])
        git(SRC, "fetch", "-q", "--depth", "1", str(REPO), "HEAD")
        git(SRC, "checkout", "-q", "-f", "--detach", "FETCH_HEAD")
    else:
        git(SRC, "reset", "-q", "--hard", "HEAD")
    # Untracked files of an earlier overlay go; ignored ones (engine sources, built pieces) stay.
    git(SRC, "clean", "-q", "-fd")
    if patch.strip():
        say("with the working copy's uncommitted changes")
        git(SRC, "apply", "--whitespace=nowarn", "--binary", "-", input=patch)
    for rel in untracked:
        dst = SRC / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(REPO / rel, dst)
    (WS / "source.json").write_text(json.dumps({"commit": commit, "modified": bool(patch.strip() or untracked)}) + "\n")


def file_hash(paths):
    h = hashlib.sha256()
    for p in sorted(paths):
        h.update(str(p.relative_to(SRC)).encode() + b"\0")
        h.update(p.read_bytes() if p.is_file() else b"-")
    return h.hexdigest()[:16]


def setup_key():
    vp = SRC / "VisionPort"
    files = [vp / "setup.sh"] + list(vp.glob("*.patch")) + [p for p in (vp / "hlsdk-vr").rglob("*") if p.is_file()]
    return file_hash(files)


def angle_source_key():
    script = (SRC / "VisionPort" / "build_angle_visionos.sh").read_text()
    m = re.search(r"^ANGLE_COMMIT=([0-9a-f]{40})$", script, re.M)
    return (m.group(1) if m else "?") + "-" + file_hash([SRC / "VisionPort" / "angle-visionos.patch"])


def piece_keys():
    out = subprocess.run(["./scripts/prebuilt-keys.sh"], cwd=str(SRC), capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError("scripts/prebuilt-keys.sh: " + out.stderr.strip())
    keys = dict(l.split("=", 1) for l in out.stdout.split() if "=" in l)
    keys["angle_source"] = angle_source_key()
    return keys


# Beside the sources, not in them: `sync` cleans untracked files out of the source tree.
PIECES = STATE / "stamps" / "pieces.json"
SETUP_DONE = STATE / "stamps" / "setup-done"


def invalidate():
    if SETUP_DONE.is_file() and SETUP_DONE.read_text().strip() != setup_key():
        say("the engine's pinned sources or patches changed: fetching them again")
        SETUP_DONE.unlink()
    keys = piece_keys()
    try:
        had = json.loads(PIECES.read_text())
    except (OSError, ValueError):
        had = {}
    vendor = SRC / "LambdaVision" / "Vendor"
    if had.get("xash") != keys["xash"] and (vendor / "libxash").exists():
        say("libxash and the game ports were built from other sources: building them again")
        shutil.rmtree(vendor / "libxash")
    if had.get("angle") != keys["angle"] and (vendor / "angle").exists():
        say("ANGLE was built from other sources: building it again")
        shutil.rmtree(vendor / "angle")
    checkout = SRC / "Vendor" / "angle-build" / "angle"
    if had.get("angle_source") not in (None, keys["angle_source"]) and checkout.exists():
        say("ANGLE's pinned revision or build patch changed: its sources are fetched again")
        shutil.rmtree(checkout)


def main(argv):
    cmd = argv[1] if len(argv) > 1 else ""
    try:
        if cmd == "sync":
            pins = json.loads((HERE.parent / "packages.json").read_text())["packages"]
            sync_sources()
            for p in pins:
                sync_package(p)
        elif cmd == "invalidate":
            invalidate()
        elif cmd == "stamp-setup":
            SETUP_DONE.parent.mkdir(parents=True, exist_ok=True)
            SETUP_DONE.write_text(setup_key() + "\n")
        elif cmd == "stamp-pieces":
            PIECES.parent.mkdir(parents=True, exist_ok=True)
            PIECES.write_text(json.dumps(piece_keys(), indent=1) + "\n")
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except (RuntimeError, OSError, ValueError) as e:
        print("!! %s" % e, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
