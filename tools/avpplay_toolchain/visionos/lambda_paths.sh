# Sourced by run.sh: where this toolchain keeps its build workspace (one rule, also in workspace.py).
#
#   REPO          the project checkout this toolchain folder belongs to (two levels up)
#   LAMBDA_STATE  everything built here: $AVPPLAY_LAMBDA_STATE, else ~/.avpplay/lambdavision. Outside the toolchain's
#                 folder, so that a newer state of the toolchain reuses the engine pieces (ANGLE alone is ~12 GiB of
#                 sources) and no path has a blank in it (the engine's build tools do not survive one).
#   LAMBDA_WS     $LAMBDA_STATE/ws: halflife-visionos/ (the sources at this toolchain's commit) beside RAVESDK/,
#                 RAVEEngine/ and DebugTrace/, the layout the Xcode project's relative package paths ask for.
REPO=$(CDPATH= cd -- "$HERE/../../.." && pwd)
LAMBDA_STATE=${AVPPLAY_LAMBDA_STATE:-$HOME/.avpplay/lambdavision}
LAMBDA_WS="$LAMBDA_STATE/ws"
export REPO LAMBDA_STATE LAMBDA_WS
case "$LAMBDA_STATE" in *" "*) say "!! build FAILED: the build folder has a blank in its path ($LAMBDA_STATE); set AVPPLAY_LAMBDA_STATE to a path without blanks"; return 1;; esac
mkdir -p "$LAMBDA_WS" || { say "!! build FAILED: cannot create $LAMBDA_WS"; return 1; }
