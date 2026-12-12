<p align="center">
  <img src="packaging/AppIcon.png" alt="ChargeCap's icon: a green battery wearing sunglasses" width="160">
</p>

# chargecap

Keeps a MacBook's battery at a charge limit (80% by default), like AlDente, for a Mac that
stays plugged in, such as a lid-closed home server.

- **chargecapd** is a root LaunchDaemon. It starts at boot, before anyone logs in, and keeps the
  limit applied. It re-checks every 30 seconds, whenever the power source changes, and after wake.
- **chargecap** is the command-line tool. It works over SSH and needs no sudo for admin users.
- **ChargeCap** is a menu bar app with the charge, a limit slider and the extras. It's optional:
  quitting it doesn't stop the limit.

Extras: **top-up** (charge to 100% once, then go back to the limit) and **heat protection**
(pause charging while the battery is at or above 40 °C, and resume below 37 °C).

## How it works

On Intel Macs the SMC (System Management Controller) has a key, `BCLM`, that sets the highest
charge level. chargecapd writes the limit there, and the SMC firmware stops charging at that
level. Because the firmware enforces it, the limit holds while the Mac sleeps and even if
chargecapd isn't running.

| Feature | How |
|---|---|
| Limit | `BCLM` = limit |
| Top-up | `BCLM` = 100 until the battery reports fully charged, then back to the limit |
| Heat pause | `BCLM` = current charge (stops charging) until the battery cools 3 °C below the threshold |

**macOS shows about 3% more than the limit.** The battery reports two charge levels: its own
reading (its gauge's state of charge) and a slightly higher one that macOS displays. The SMC
compares `BCLM` with the battery's own reading, so with an 80% limit charging stops when the
battery reads 80% and macOS's battery icon shows about 83%. The battery really is at 80%.
chargecap leads with the battery's own reading everywhere (the menu bar, its panel, the CLI and
the log) and adds macOS's figure, as in `Battery  80% (macOS shows 83%)`. It decides charging from
the current into the battery rather than either percentage.

**Not included: discharge while plugged in.** This 2018 MacBook Pro has no SMC key that turns
off the charger input (`CH0I`, `CH0J` and `CH0B` don't exist on it). On top of that, running on
battery ends clamshell mode, so a closed-lid Mac would go to sleep. If the battery is above the
limit, it comes down with normal use once you unplug.

Tested on a MacBookPro15,1 (Intel, T2) with macOS 15.8. Apple Silicon Macs use different keys
and aren't supported: `scripts/install.sh` refuses to install on them, or on any Mac without a
`BCLM` key.

## Instructions for you to run

Each step gives the Terminal way and the System Settings way. Where there's only one way, the
step says so.

### A. Before installing: turn off what would conflict

1. **Turn off macOS's own battery management.** It also changes the charge limit.
   - GUI: System Settings → Battery → click (i) next to **Battery Health** → turn off
     **Manage battery longevity** → Done.
   - CLI: none. macOS has no supported command for this setting.
2. **Quit AlDente**, if you have it.
   - GUI: click the AlDente menu bar icon → Quit.
   - CLI: `osascript -e 'quit app "AlDente"'`
3. **Stop AlDente from starting again.** It writes the same `BCLM` key, so the two would fight.
   - GUI: System Settings → General → Login Items & Extensions:
     - Under **Open at Login**, select AlDente and click **−**.
     - Under **Allow in the Background**, turn AlDente off.
   - CLI (stops its root helper): `sudo launchctl bootout system/com.apphousekitchen.aldente-pro.helper`
   - Check: `pgrep -l AlDente` prints nothing.
4. **Check you're an admin.** Only admins can control chargecapd without sudo.
   - GUI: System Settings → Users & Groups shows **Admin** under your name.
   - CLI: `id -Gn | grep -qw admin && echo admin`

### B. Build and install

1. **Build, preview and install.** This step is CLI only. The installer asks for your password
   when it needs sudo.
   ```sh
   cd ~/repos/chargecap
   scripts/build.sh
   scripts/install.sh --dry-run    # shows every command; changes nothing
   scripts/install.sh
   ```
   It installs these files:

   | File | Installed to |
   |---|---|
   | `chargecapd` | `/Library/PrivilegedHelperTools/chargecapd` (root-owned, because it runs as root) |
   | `chargecap` | `/usr/local/bin/chargecap` |
   | `ChargeCap.app` | `/Applications/ChargeCap.app` |
   | Daemon plist | `/Library/LaunchDaemons/com.chargecap.daemon.plist` |
   | Menu bar plist | `~/Library/LaunchAgents/com.chargecap.menubar.plist` |
   **Or use the installer package** if you'd rather click through Installer, or you're setting
   up another Mac. It installs the same files to the same places:
   ```sh
   scripts/build.sh
   scripts/package.sh              # makes build/ChargeCap-0.1.0.pkg
   open build/ChargeCap-0.1.0.pkg  # or: sudo installer -pkg build/ChargeCap-0.1.0.pkg -target /
   ```
   The package stops without changing anything on an Apple Silicon Mac, on a Mac without
   `BCLM`, or while AlDente is running. When it stops, Installer only says the installation
   failed; Window → Installer Log says why. It starts the menu bar app for whoever is logged in
   at the screen. Over SSH, with nobody at the screen, it skips that step; run
   `scripts/install.sh` as that user later to add it. The package is unsigned, so it opens on the
   Mac that built it, but Gatekeeper blocks a downloaded copy. To sign it, set
   `CHARGECAP_INSTALLER_IDENTITY="Developer ID Installer: Your Name (TEAMID)"`.
   **Or download it** from the repository's Releases page: each `ChargeCap-<version>.pkg` there is
   built by GitHub Actions (see Releases below).
2. **Allow the background items.** macOS shows a **Background Items Added** notification.
   - GUI: System Settings → General → Login Items & Extensions → **Allow in the Background**:
     make sure **chargecapd** and **ChargeCap** are on. They may show as "unidentified
     developer", because the build is signed ad hoc. If you have an Apple Developer ID, build
     with `CHARGECAP_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build.sh`
     to sign it as yourself; `security find-identity -v -p codesigning` lists your certificates.
   - CLI: `launchctl print system/com.chargecap.daemon | grep state` should print
     `state = running`.
3. **Start the menu bar app.** The installer starts it now and at every login.
   - GUI: open **ChargeCap** from Applications. The percentage appears in the menu bar.
   - CLI: `open -a ChargeCap`

### C. Daily use

| Task | CLI | Menu bar |
|---|---|---|
| See status | `chargecap status` (`--json` for scripts) | Click the battery percentage |
| Change the limit | `chargecap set 80` | Drag **Charge limit** |
| Charge to 100% once | `chargecap full` (`chargecap full cancel` to stop) | **Charge to 100% once** |
| Heat protection | `chargecap heat 40`, `chargecap heat off` | **Pause charging when hot** with the °C stepper |
| Read the log | `tail -f /var/log/chargecapd.log` | Finder → Go → Go to Folder… → `/var/log` → open `chargecapd.log` |

To check the battery with macOS's own tools:
- GUI: click the battery icon in the menu bar. At the limit it shows **Power Source: Power
  Adapter** and **Battery Is Not Charging**.
- CLI: `pmset -g batt` shows `AC attached; not charging`.

macOS can keep saying "charging" for a few minutes after the SMC stops. The current is the
reliable sign: `chargecap status` shows about 0 mA once it holds.

### D. Check that it works

- **Quick limit test:** run `chargecap status` and note the battery's charge (the first
  number). Run `chargecap set <that %>`. Within a minute, `chargecap status` shows `holding` and a
  current near 0 mA. Then run `chargecap set 80` to put the limit back. Use chargecap's number, not
  macOS's: macOS's is higher, so a limit at it lets the battery keep charging.
- **Survives a restart:**
  - CLI: `sudo fdesetup authrestart`. After the restart, `chargecap status` shows
    `SMC BCLM = 80`.
  - GUI: Apple menu → Restart.
- **Holds over a day:** the battery stays at 78–80% with the lid closed.
  `grep BCLM /var/log/chargecapd.log` shows no unexpected changes.

### E. Uninstall

- CLI: run `scripts/uninstall.sh`. It stops both services, puts `BCLM` back to 100 (the macOS
  default) and removes every installed file.
- GUI follow-up: System Settings → General → Login Items & Extensions should no longer list
  ChargeCap. If `ChargeCap.app` is still in Applications, drag it to the Trash.

## Troubleshooting

- **`State: plugged in but draining`** means the adapter is too weak for the load. For example,
  a 20 W USB-C charger can't power a 15″ MacBook Pro, which came with 87 W. The battery runs down
  while plugged in, whatever the limit. Use a charger of at least the original wattage.
- **`BCLM was changed ... by something else`** in the log means AlDente or macOS's **Manage
  battery longevity** is also setting the limit. Turn them off (step A).
  chargecapd sets the value back within 30 seconds either way.
- **`chargecapd is not running`**: see `tail /var/log/chargecapd.log`. Restart it with
  `sudo launchctl kickstart -k system/com.chargecap.daemon`.

## Development

```sh
swift build && swift test           # all decisions are in Policy.swift, covered by tests
chargecap smc read BCLM TB0T        # read SMC keys (no root needed)
chargecap smc keys CH               # list SMC keys starting with CH

# Run a development daemon without root; it logs what it would write and never writes.
export CHARGECAP_SOCKET=/tmp/cc.sock CHARGECAP_CONFIG=/tmp/cc/config.json
.build/debug/chargecapd --dry-run &
.build/debug/chargecap status
```

Releases: push a version tag and `.github/workflows/release.yml` builds the installer package on
GitHub and attaches it to that release, creating the release if needed:

```sh
git tag v0.2.0 && git push origin v0.2.0   # → ChargeCap-0.2.0.pkg on the v0.2.0 release
```

The tag sets the version (`CHARGECAP_VERSION`), so `packaging/Info.plist` needn't be bumped. The
workflow also builds the package for every pull request, as a downloadable artifact of the run.
`scripts/build.sh` always compiles for Intel, so the Apple Silicon runner makes Intel binaries.

Layout:

| Path | Contents |
|---|---|
| `Sources/CSMC` | C access to AppleSMC, kept in C so the 80-byte kernel struct is exact |
| `Sources/ChargeCapCore` | SMC wrapper, battery readings, config, policy, socket client |
| `Sources/chargecapd` | The daemon. Listens on `/var/run/chargecap.sock` (root:admin, mode 0660) |
| `Sources/chargecap` | The CLI |
| `Sources/ChargeCapBar` | The menu bar app |
| `packaging/` | launchd plists, the app's `Info.plist` and its icon |
| `packaging/pkg/` | The installer package's scripts, layout and welcome pages |
| `scripts/` | Build, install, package and uninstall scripts; each takes `--dry-run` |
| `.github/workflows/release.yml` | Builds the installer package for tags and pull requests |

Settings are stored in `/Library/Application Support/chargecap/config.json`.
