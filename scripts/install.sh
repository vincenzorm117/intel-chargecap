#!/bin/zsh
# Install chargecap. Run as yourself (not with sudo); it asks for your password when needed.
# Safe to run again: it replaces the installed copy and restarts the services.
#   scripts/install.sh            install
#   scripts/install.sh --dry-run  print what it would do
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

cd "${0:A:h}/.."

# Where things go. The daemon runs as root, so it must sit in a folder only root can
# change; /usr/local/libexec belongs to the Homebrew user and would let any of that
# user's programs swap the binary.
daemon_bin=/Library/PrivilegedHelperTools/chargecapd
cli_bin=/usr/local/bin/chargecap
app=/Applications/ChargeCap.app
daemon_plist=/Library/LaunchDaemons/com.chargecap.daemon.plist
agent_plist=$HOME/Library/LaunchAgents/com.chargecap.menubar.plist

# [Step] Run as the user who'll see the menu bar app
# [Case] Started with sudo: the LaunchAgent would land in root's home
if (( EUID == 0 )); then
  print -u2 "Run this as yourself, not with sudo. It asks for your password when it needs it."
  exit 1
fi

# [Step] Need a build first
# [Case] Not built yet
if [[ ! -x build/chargecapd || ! -x build/chargecap || ! -d build/ChargeCap.app ]]; then
  print -u2 "Nothing to install yet. Run scripts/build.sh first."
  exit 1
fi

# [Step] Refuse on a Mac without the BCLM key: chargecapd would have nothing to control
# [Case] Apple Silicon (hw.optional.arm64 is 1 even under Rosetta); in a dry run, only warn
if [[ $(sysctl -n hw.optional.arm64 2>/dev/null) == 1 ]]; then
  print -u2 "This is an Apple Silicon Mac. chargecap only supports Intel Macs, which have the SMC key BCLM."
  (( dry )) || exit 1
# [Case] Intel, but this model has no BCLM key
elif [[ $(build/chargecap smc read BCLM 2>&1) != 'BCLM ['* ]]; then
  print -u2 "This Mac has no SMC key BCLM, so chargecap can't set a charge limit on it."
  (( dry )) || exit 1
fi

# [Step] Refuse while AlDente runs: both programs write the same SMC key and would fight
# [Case] AlDente or its helper is running; in a dry run, only warn
if pgrep -xq AlDente || pgrep -fq aldente-pro.helper; then
  print -u2 "AlDente is running. Quit it and stop its helper first:"
  print -u2 "  osascript -e 'quit app \"AlDente\"'"
  print -u2 "  sudo launchctl bootout system/com.apphousekitchen.aldente-pro.helper"
  (( dry )) || exit 1
fi

# [Step] Install the binaries
run sudo install -o root -g wheel -m 755 build/chargecapd $daemon_bin
run install -m 755 build/chargecap $cli_bin

# [Step] Install the menu bar app (replace any older copy)
run rm -rf $app
run ditto build/ChargeCap.app $app

# [Step] Install the daemon and (re)start it
run sudo install -o root -g wheel -m 644 packaging/com.chargecap.daemon.plist $daemon_plist
# [Case] Already loaded from an earlier install: stop it first so the new binary is used
if launchctl print system/com.chargecap.daemon >/dev/null 2>&1; then
  run sudo launchctl bootout system/com.chargecap.daemon
  (( dry )) || sleep 1
fi
run sudo launchctl bootstrap system $daemon_plist

# [Step] Install the menu bar LaunchAgent and (re)start it
run mkdir -p ${agent_plist:h}
run install -m 644 packaging/com.chargecap.menubar.plist $agent_plist
# [Case] Already loaded: stop the old app first
if launchctl print gui/$UID/com.chargecap.menubar >/dev/null 2>&1; then
  run launchctl bootout gui/$UID/com.chargecap.menubar
  (( dry )) || sleep 1
fi
run launchctl bootstrap gui/$UID $agent_plist

# [Step] Show the result
# [Case] Dry run: nothing was installed
if (( dry )); then
  print "\nDry run: nothing was changed."
else
  sleep 2
  print "\nInstalled. Current status:\n"
  $cli_bin status
fi
