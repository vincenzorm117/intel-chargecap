#!/bin/zsh
# Remove chargecap and put the battery back to macOS's default (charge to 100%).
# Run as yourself; it asks for your password when needed.
#   scripts/uninstall.sh            uninstall
#   scripts/uninstall.sh --dry-run  print what it would do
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

daemon_bin=/Library/PrivilegedHelperTools/chargecapd
agent_plist=$HOME/Library/LaunchAgents/com.chargecap.menubar.plist

# [Step] Run as the user whose LaunchAgent is being removed
# [Case] Started with sudo
if (( EUID == 0 )); then
  print -u2 "Run this as yourself, not with sudo."
  exit 1
fi

# [Step] Stop the menu bar app
# [Case] Not loaded: nothing to stop
if launchctl print gui/$UID/com.chargecap.menubar >/dev/null 2>&1; then
  run launchctl bootout gui/$UID/com.chargecap.menubar
fi

# [Step] Stop the daemon
# [Case] Not loaded: nothing to stop
if launchctl print system/com.chargecap.daemon >/dev/null 2>&1; then
  run sudo launchctl bootout system/com.chargecap.daemon
fi

# [Step] Put the charge limit back to 100% before the binary that can do it is gone
# [Case] Binary already removed: say how to reset another way
if [[ -x $daemon_bin ]]; then
  run sudo $daemon_bin --reset
else
  print -u2 "chargecapd is already gone; the SMC limit resets to 100% after an SMC reset."
fi

# [Step] Remove the files; the log and settings go too
run sudo rm -f $daemon_bin /Library/LaunchDaemons/com.chargecap.daemon.plist /var/log/chargecapd.log
run sudo rm -rf "/Library/Application Support/chargecap"
# The installer package leaves the CLI and the app owned by root, so these need sudo too
run sudo rm -f /usr/local/bin/chargecap
run rm -f $agent_plist
run sudo rm -rf /Applications/ChargeCap.app

# [Step] Forget the installer package's receipt
# [Case] Installed with the package: drop its receipt so macOS doesn't list it as installed
if pkgutil --pkg-info com.chargecap.pkg >/dev/null 2>&1; then
  run sudo pkgutil --forget com.chargecap.pkg
fi

(( dry )) && print "\nDry run: nothing was changed." || print "\nchargecap removed; the battery will charge to 100% again."
