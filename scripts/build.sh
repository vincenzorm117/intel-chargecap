#!/bin/zsh
# Build chargecap, chargecapd and ChargeCap.app into build/.
#   scripts/build.sh            build
#   scripts/build.sh --dry-run  print the commands instead
set -euo pipefail

# [Step] Parse the one option
dry=0
# [Case] --dry-run: print commands instead of running them
if [[ ${1:-} == --dry-run ]]; then dry=1
# [Case] Anything else is a mistake
elif [[ -n ${1:-} ]]; then print -u2 "usage: $0 [--dry-run]"; exit 2
fi

run() {
  # [Case] Dry run: show the command
  if (( dry )); then print -r -- "+ ${(j: :)${(q-)@}}"
  # [Case] Real run
  else "$@"
  fi
}

# [Step] Work from the repo root, wherever the script is called from
cd "${0:A:h}/.."

# [Step] Compile everything in release mode
run swift build -c release
bin=$(swift build -c release --show-bin-path)

# [Step] Lay out build/: the two command-line binaries and the app bundle
app=build/ChargeCap.app
run rm -rf build
run mkdir -p $app/Contents/MacOS
run cp $bin/chargecap $bin/chargecapd build/
run cp $bin/ChargeCapBar $app/Contents/MacOS/ChargeCap
run cp packaging/Info.plist $app/Contents/Info.plist

# [Step] Sign ad hoc; macOS requires a signature to run on Intel too, and launchd prefers one
run codesign --force --sign - build/chargecap build/chargecapd
run codesign --force --sign - $app

(( dry )) || print "Built build/chargecap, build/chargecapd and $app. Next: scripts/install.sh"
