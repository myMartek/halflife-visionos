# Sourced by run.sh after PATH is set to the system's own: the one tool beyond macOS and Xcode the engine's build
# needs, and only when no release carries the compiled engine for these sources.
#
#   llvm-objcopy  for the symbol renames VisionPort/build_xash_libxash.sh and build_game.sh make (Apple's toolchain
#                 has no objcopy). Homebrew's LLVM, or LLVM_OBJCOPY set to one. Looked up here once, so that a
#                 missing one is said before anything is fetched, not after the engine's sources are.
for cand in "${LLVM_OBJCOPY:-}" /opt/homebrew/opt/llvm/bin/llvm-objcopy /usr/local/opt/llvm/bin/llvm-objcopy; do
  if [ -n "$cand" ] && [ -x "$cand" ]; then LLVM_OBJCOPY=$cand; export LLVM_OBJCOPY; break; fi
done
