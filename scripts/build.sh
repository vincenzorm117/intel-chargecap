#!/bin/zsh
# Build chargecap, chargecapd and ChargeCap.app into build/.
#   scripts/build.sh            build
#   scripts/build.sh --dry-run  print the commands instead
#
# Always builds for Intel (x86_64), even on an Apple Silicon Mac, since chargecap only runs on Intel.
# The version comes from packaging/Info.plist; set CHARGECAP_VERSION=1.2.3 to override it, as the
# release workflow does with the tag's version.
#
# Signs ad hoc by default. To sign with your Developer ID instead, so macOS shows your name
# rather than "unidentified developer", name the certificate:
#   CHARGECAP_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build.sh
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

# [Step] Pick the signing identity, and check a named one exists before spending time on a build
identity=${CHARGECAP_SIGN_IDENTITY:--}
sign_opts=()
# [Case] A real certificate: check it's in the keychain; sign with hardened runtime and a timestamp
if [[ $identity != - ]]; then
  if ! security find-identity -v -p codesigning | grep -qF -- "\"$identity\""; then
    print -u2 "No valid code-signing identity named \"$identity\". Installed identities:"
    security find-identity -v -p codesigning >&2
    exit 1
  fi
  sign_opts=(--options runtime --timestamp)
fi

# [Step] Compile everything in release mode, for Intel
run swift build -c release --arch x86_64
bin=$(swift build -c release --arch x86_64 --show-bin-path)

# [Step] Lay out build/: the two command-line binaries and the app bundle
app=build/ChargeCap.app
run rm -rf build
run mkdir -p $app/Contents/MacOS $app/Contents/Resources
run cp $bin/chargecap $bin/chargecapd build/
run cp $bin/ChargeCapBar $app/Contents/MacOS/ChargeCap
run cp packaging/Info.plist $app/Contents/Info.plist
# [Case] A version was given: stamp it into the app, which scripts/package.sh reads it from
if [[ -n ${CHARGECAP_VERSION:-} ]]; then
  run /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $CHARGECAP_VERSION" $app/Contents/Info.plist
fi

# [Step] Make the app icon: every size macOS asks for, from the one 1024px picture
iconset=build/AppIcon.iconset
run mkdir -p $iconset
# sips names each file it writes; keep that quiet, but not the dry run's own output
sips_out=/dev/null
(( dry )) && sips_out=/dev/stdout
for px in 16 32 128 256 512; do
  run sips -z $px $px packaging/AppIcon.png --out $iconset/icon_${px}x${px}.png >$sips_out
  run sips -z $((px * 2)) $((px * 2)) packaging/AppIcon.png --out $iconset/icon_${px}x${px}@2x.png >$sips_out
done
run iconutil -c icns $iconset -o $app/Contents/Resources/AppIcon.icns
run rm -rf $iconset

# [Step] Sign; macOS requires a signature to run on Intel too, and launchd prefers one
run codesign --force $sign_opts --sign $identity build/chargecap build/chargecapd
run codesign --force $sign_opts --sign $identity $app

# [Case] Ad hoc: say how to get a named signature
if [[ $identity == - ]] && (( ! dry )); then
  print "Signed ad hoc, so macOS lists it as from an unidentified developer."
  print "To sign as yourself, set CHARGECAP_SIGN_IDENTITY (see the top of this script)."
fi
(( dry )) || print "Built build/chargecap, build/chargecapd and $app. Next: scripts/install.sh"
