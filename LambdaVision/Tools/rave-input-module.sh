#!/usr/bin/env bash
# Builds the slice of RAVEEngine's RAVEInput that the host probes use, as a
# static library plus module, so the app's own sources (which `import RAVEInput`)
# compile on the Mac without Xcode. The files are the ones the app's aliases name
# (RAVEInputAliases.swift) and what they pull in.
#
#   rave-input-module.sh <output dir>
#
# Then compile a probe with:  swiftc -I <dir> -L <dir> -lRAVEInput ...
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
rave="$repo/../RAVEEngine/Sources/RAVEInput"
out="$1"
mkdir -p "$out"

swiftc -O -emit-library -static -emit-module -module-name RAVEInput -o "$out/libRAVEInput.a" \
    "$rave/RAVEInputMode.swift" "$rave/RAVEThumbGestures.swift" "$rave/RAVERadialMenu.swift" \
    "$rave/RAVEMotionSmoothing.swift" "$rave/RAVEFingerGunTrigger.swift" "$rave/RAVEEdgeTracker.swift" \
    "$rave/RAVEHandSample.swift" "$rave/RAVEHandVocabulary.swift" "$rave/RAVEHandJoystick.swift" \
    "$rave/RAVEStickShaping.swift"
