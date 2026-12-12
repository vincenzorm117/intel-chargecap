#!/bin/zsh
# Make an installer package, build/ChargeCap-<version>.pkg, from what scripts/build.sh built.
# Opening it in Installer does what scripts/install.sh does, for the person logged in at the screen.
#   scripts/package.sh            make the package
#   scripts/package.sh --dry-run  print the commands instead
#
# The package is unsigned by default. That's fine on the Mac that built it, but a downloaded copy
# is blocked by Gatekeeper. To sign it, name a "Developer ID Installer" certificate:
#   CHARGECAP_INSTALLER_IDENTITY="Developer ID Installer: Your Name (TEAMID)" scripts/package.sh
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

# [Step] Need a build first
# [Case] Not built yet
if [[ ! -x build/chargecapd || ! -x build/chargecap || ! -d build/ChargeCap.app ]]; then
  print -u2 "Nothing to package yet. Run scripts/build.sh first."
  exit 1
fi

# [Step] Pick the signing identity, and check a named one exists before doing any work
identity=${CHARGECAP_INSTALLER_IDENTITY:-}
sign_opts=()
# [Case] A certificate is named: check it's in the keychain
if [[ -n $identity ]]; then
  if ! security find-identity -v | grep -qF -- "\"$identity\""; then
    print -u2 "No valid identity named \"$identity\". Installed identities:"
    security find-identity -v >&2
    exit 1
  fi
  sign_opts=(--sign $identity --timestamp)
fi

# The built app's version: packaging/Info.plist's, or CHARGECAP_VERSION if build.sh was given one
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/ChargeCap.app/Contents/Info.plist)
work=build/pkg
root=$work/root
scripts=$work/scripts
out=build/ChargeCap-$version.pkg

# [Step] Lay out the payload: the files that go to fixed places, as scripts/install.sh puts them.
# The CLI and the per-user LaunchAgent ride in the scripts folder; postinstall installs them.
run rm -rf $work $out
run mkdir -p $root/Applications $root/Library/PrivilegedHelperTools $root/Library/LaunchDaemons $scripts
run ditto build/ChargeCap.app $root/Applications/ChargeCap.app
run install -m 755 build/chargecapd $root/Library/PrivilegedHelperTools/chargecapd
run install -m 644 packaging/com.chargecap.daemon.plist $root/Library/LaunchDaemons/
run install -m 755 packaging/pkg/preinstall packaging/pkg/postinstall build/chargecap $scripts/
run install -m 644 packaging/com.chargecap.menubar.plist $scripts/

# [Step] Stop Installer from "relocating" the app: by default it would update any other copy
# with the same bundle ID it finds (such as build/ChargeCap.app) instead of /Applications
run pkgbuild --analyze --root $root $work/component.plist
run plutil -replace 0.BundleIsRelocatable -bool NO $work/component.plist

# [Step] Build the component package, then wrap it with the welcome pages and the Intel check
run pkgbuild --root $root --component-plist $work/component.plist --scripts $scripts \
  --identifier com.chargecap.pkg --version $version --install-location / \
  $work/chargecap-component.pkg
# [Case] Dry run: show the version substitution instead of writing the file
if (( dry )); then print -r -- "+ sed s/__VERSION__/$version/ packaging/pkg/distribution.xml > $work/distribution.xml"
else sed "s/__VERSION__/$version/" packaging/pkg/distribution.xml > $work/distribution.xml
fi
run productbuild --distribution $work/distribution.xml --package-path $work \
  --resources packaging/pkg/resources $sign_opts $out

# [Step] Say where it is
(( dry )) && print "\nDry run: nothing was changed." && exit 0
[[ -z $identity ]] && print "Unsigned: it opens on this Mac, but Gatekeeper blocks a downloaded copy."
print "Made $out. Open it to install, or: sudo installer -pkg $out -target /"
