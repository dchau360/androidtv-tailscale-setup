# Notes for AI agents: set up an Android TV box with Tailscale + Termux SSH

The user wants an Android TV / Google TV box (Chromecast with Google TV, NVIDIA Shield, Fire TV,
Mi Box…) reachable from anywhere:

- **Tailscale** on the TV, connecting by itself at boot (always-on VPN, without lockdown).
- **Termux** with **sshd** (port 8022, key login only) started at boot by **Termux:Boot**.

Everything runs from the user's computer over adb with `scripts/setup-tv.sh`. Follow the steps in
order. Placeholders: `<tv-ip>` is the TV's LAN address, `<key>` an SSH key name,
`<tailscale-ip>` the TV's 100.x address, `<tv-alias>` a short name the user picks.

## Rules

- **Never print, log or commit secrets**: private keys, Tailscale auth keys, API keys.
- **Keep the user's own values out of this repository**: LAN and Tailscale addresses, device and
  tailnet names, e-mail addresses, key names. Docs and code use placeholders.
- **Things only the user can do — ask, then wait:** accepting "Allow debugging?" on the TV,
  accepting the Google Play Protect prompt, signing in to Tailscale (QR code or admin-console
  code), accepting the VPN prompt. Show them a screenshot when it helps:
  `adb -s <device> exec-out screencap -p > screen.png`.
- **Ask before** uninstalling apps (`--replace-termux` deletes all data in Termux on the TV),
  rebooting the TV (`verify --reboot`), or editing the user's shell config.
- **Tailscale account changes** (ACLs, tags, removing devices) are the user's to make in the
  admin console.
- APKs come only from the official sources the script uses (GitHub releases of termux/termux-app
  and termux/termux-boot, pkgs.tailscale.com), and the script checks their SHA-256 sums. Don't
  substitute other mirrors.

## Steps

### 0. On the computer

- `adb`: `brew install android-platform-tools` (macOS) or the distro's `android-tools` package.
- `curl`, `python3`, `ssh`.
- An SSH key for the TV. Ask whether to reuse one; otherwise make a dedicated one:
  `ssh-keygen -t ed25519 -N "" -f ~/.ssh/<key>`.
- Tailscale on the computer, signed in to the same tailnet, to use the Tailscale address later.

### 1. On the TV (the user does this)

1. **Settings → System → About → Android TV OS build** (on some boxes **Device Preferences →
   About → Build**): press OK 7 times to enable Developer options.
2. **Developer options → Network debugging** on (port 5555). Boxes without it have **Wireless
   debugging** instead: turn it on, choose **Pair device with pairing code**, then on the computer
   `adb pair <tv-ip>:<pairing-port>` and enter the code. The script finds the connection port by
   itself (`adb mdns services`).
3. Note the TV's IP address (**Settings → Network**).

### 2. Install everything

```bash
scripts/setup-tv.sh install <tv-ip> --ssh-key ~/.ssh/<key>.pub
```

Add `--no-tailscale` for Termux + SSH only. Tell the user before starting that they'll need to
sign in to Tailscale on the TV early on. What it does, in order:

1. Connects over adb. The first time the TV asks **"Allow debugging?"**: the user chooses
   **Always allow from this computer** (the script waits up to 2 minutes).
2. Reads the TV's CPU type and downloads the matching Termux build, Termux:Boot and the Tailscale
   APK into `apks/` (git-ignored), checking each checksum.
3. **Tailscale first:**
   - Installs it (skipped if it's already installed and connected). If the script reports
     **Google Play Protect**, the user picks **Install anyway / Allow** on the TV; it retries.
   - Opens it and presses **Get Started → Log in** on the TV, then prints the admin-console code
     and waits up to 15 minutes for the TV to connect. **Ask the user to sign in now**: scan the
     QR code on the TV with a phone signed in to their tailnet, or enter the printed code under
     **Machines → Add device** in the admin console, and accept the VPN prompt on the TV if one
     appears. The script carries on by itself once the TV has a 100.x address.
   - Sets Tailscale as the always-on VPN with lockdown off (`settings put secure
     always_on_vpn_app com.tailscale.ipn`, `always_on_vpn_lockdown 0`), so it connects at boot,
     and exempts it from battery optimization.
4. Installs Termux and Termux:Boot (same Play Protect note).
5. Grants Termux storage access and **Display over other apps**, and exempts Termux and
   Termux:Boot from battery optimization (without it, Termux:Boot's boot job waits until someone
   opens the app).
6. Opens Termux:Boot once (it only gets the boot broadcast after one launch) and Termux once (it
   unpacks its base system), pushes `scripts/termux-ssh-setup.sh` and the public key, and types
   the setup command into Termux. That upgrades Termux, installs OpenSSH, authorises the key,
   turns off password login and writes `~/.termux/boot/start-sshd`. Takes a few minutes.
7. Tests SSH on the LAN.

If the sign-in times out, the script stops before Termux. Run `install` again once the user has
signed in: every step is safe to repeat and Tailscale is skipped when already connected. To check
the connection by hand: `adb -s <device> shell ip -4 -o addr` shows a `tun` interface with a
100.x address.

`scripts/setup-tv.sh autostart <tv-ip>` re-applies only the "Tailscale at boot" settings (for a
TV where Tailscale was installed some other way).

### 3. Verify after a reboot (ask first)

```bash
scripts/setup-tv.sh verify <tv-ip> --ssh-key ~/.ssh/<key>.pub --reboot
```

Reads the TV's Tailscale address over adb first, reboots the TV, waits for sshd on the LAN, then
waits for Tailscale to come up and logs in through it. The address is read before the reboot
because **every reboot turns Network debugging (port 5555) off on many boxes**, and often Wireless
debugging too. Without `--reboot`, when adb isn't reachable, the script can't read the address
and says so: find it with `tailscale status` on the computer (macOS app:
`/Applications/Tailscale.app/Contents/MacOS/Tailscale status`) and test
`ssh -p 8022 -i ~/.ssh/<key> termux@<tailscale-ip> uptime`.

### 4. SSH alias (ask before editing the user's shell config)

Ask the user for a short name, then:

```bash
scripts/setup-tv.sh alias <tv-ip>[:<port>] --name <tv-alias> --ssh-key ~/.ssh/<key>.pub
```

The alias always goes over **Tailscale**, so it works at home and away:

- default: the TV's Tailscale address (100.x), read over adb, or given with `--ip <tailscale-ip>`
  (from `tailscale status`, or printed by `verify`). Anything that isn't a 100.x address is
  refused.
- `--magicdns`: the TV's MagicDNS name `<tv-name>.<tailnet>.ts.net` instead, looked up with the
  Tailscale CLI on this computer. Keeps working if the TV's address changes; needs MagicDNS on in
  the tailnet (the script checks). Or give the name directly with `--host <tv-name>.<tailnet>.ts.net`.

It writes to `~/.zshrc` (or `~/.bashrc` for bash; `--rc FILE` for another file), backs the file up
first, tags its line with `# androidtv-tailscale-setup` so running it again replaces that line
instead of adding a second one, refuses a name the user already uses for their own alias, and
tests SSH through it. Then the user runs `source ~/.zshrc` (or opens a new terminal), and
`<tv-alias>` opens a shell; `<tv-alias> 'uptime'` runs one command.

The line it writes:

```bash
alias <tv-alias>='ssh -p 8022 -i ~/.ssh/<key> -o IdentitiesOnly=yes termux@<tailscale-ip>'  # androidtv-tailscale-setup
alias <tv-alias>='ssh -p 8022 -i ~/.ssh/<key> -o IdentitiesOnly=yes termux@<tv-name>.<tailnet>.ts.net'  # with --magicdns
```

If you write an alias by hand with an option containing square brackets, such as
`-o "HostKeyAlias=[<lan-ip>]:8022"`, quote it: zsh otherwise treats the brackets as a file pattern
(`no matches found`).

### 5. Optional: keep Wireless debugging on after reboots (ask first)

Only for TVs using Android 11+ **Wireless debugging** (random port, switched off by every reboot),
such as Chromecast with Google TV. Boxes with **Network debugging** on fixed port 5555 that stays
on across reboots (e.g. NVIDIA Shield) don't need it. `install` mentions it when it applies.

```bash
scripts/setup-tv.sh keep-adb <tv-ip>[:<port>]      # add --apk FILE to use an already-built APK
```

It builds `adb-wifi-keeper/` (needs JDK 17 and Android SDK platform 35), installs it, grants it
`WRITE_SECURE_SETTINGS` over adb and opens it once (Android sends no boot broadcast to an app that
was never opened). The app has no UI: at each boot it waits for the network, turns Wireless
debugging on (`Settings.Global adb_wifi_enabled`) and retries if Android switches it off again.
Check it with `adb shell logcat -s AdbWifiKeeper`. Tell the user the trade-off: adb then stays on
for computers they've paired, and it only comes back on a Wi-Fi network the TV trusts (**Always
allow on this network**). Termux can't do this itself: on Android 14 the `settings` and `content`
shell tools need permissions an app can't be granted.

## Android phones

The same script works on a phone (tested on a OnePlus with Android 15). Differences:

- **Pairing:** phones usually only offer Wireless debugging. Use **Pair device with pairing
  code** and have the user run `adb pair <phone-ip>:<pairing-port>` (they type the code), then
  pass `<phone-ip>:<port>` from the Wireless debugging screen.
- **Existing Termux:** many phones already have one. Check its signing key matches the GitHub
  build before installing (`apksigner verify --print-certs` on the APK pulled with `adb pull`,
  compared with the GitHub APK). If it matches, the install keeps all its data; the setup adds
  OpenSSH, the key and the boot script, upgrades packages, and turns off SSH password login, so
  tell the user. If it doesn't match, the user decides about `--replace-termux` (deletes its data).
- **Always-on VPN:** ask first. On a phone it also stops any other VPN app from running, and
  keeps Tailscale connected all the time.
- **Screen lock:** the phone must stay unlocked while the script runs (Tailscale sign-in, the
  permission page, typing into Termux). With the user's OK, raise the timeout for the run and put
  it back afterwards: `adb shell settings get system screen_off_timeout`, then `settings put
  system screen_off_timeout 1800000`, and restore the old value at the end.
- **Tailscale sign-in** happens in the phone's browser; the user taps **Get Started → Log in**.
- **"Display over other apps":** OnePlus / Oppo / Realme and Xiaomi don't let adb set it. The
  script then opens that page on the phone and waits for the user to switch it on for Termux.
- **After a reboot nothing starts until the phone is unlocked once** (Android starts no apps
  before the first unlock). On a OnePlus, after unlocking, Tailscale came back in under a minute;
  sshd and Wireless debugging took about 5 minutes (OnePlus delays apps that start at boot).
- **OnePlus battery manager:** without it, Android showed *"Always-on VPN couldn't connect"* at
  boot. On each app (Tailscale, Termux, Termux:Boot, ADB Wi-Fi Keeper): Settings → Apps → App
  management → the app → Battery usage → **Allow background activity** (and **Allow auto launch**
  if the phone has it; search Settings for "auto launch").
- **Wireless debugging on a network:** the first time `keep-adb` turns it on after a reboot,
  Android asks to allow it on the current Wi-Fi. Tick **Always allow on this network**, or it
  asks after every reboot and stays off until answered.
- **Rooted phones:** check `adb shell getprop persist.adb.tcp.port`. If it's `5555` (it can be set
  as root: `su -c 'setprop persist.adb.tcp.port 5555'`), adb listens on port 5555 after every
  reboot, about 30 s after boot and before the first unlock, as long as USB debugging stays on.
  Then `keep-adb` isn't needed: connect with `<phone-ip>` (the script tries 5555 first). The first
  connection on 5555 shows the separate "Allow USB debugging?" prompt; tick **Always allow**.
- `keep-adb` works on a phone too (it only brings adb back on Wi-Fi networks the phone trusts). On
  OnePlus / Oppo / Realme the permission grant needs Developer options → **Disable permission
  monitoring** (Xiaomi: **USB debugging (Security settings)**) turned on first; it can be turned
  off again afterwards. Point out the trade-off: a phone holds more personal data than a TV.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `can't reach <tv-ip> over adb` / `Connection refused` | Network debugging is off (reboots turn it off), or the box uses Wireless debugging | Turn it on again on the TV; for Wireless debugging pair once with `adb pair`. To keep it on across reboots: `keep-adb` (step 5) |
| Wireless debugging is on but the script still can't find it | The TV's network advertisement of its port is patchy | The script remembers the last port that worked for each TV (`~/.cache/androidtv-tailscale-setup/adb-ports`) and tries it; after a reboot the port changes, so pass the address and port shown on the TV's Wireless debugging screen once: `<tv-ip>:<port>` |
| `failed to authenticate` / `unauthorized` | "Allow debugging?" not accepted | Accept it on the TV with **Always allow**; disconnecting and reconnecting brings it back |
| `INSTALL_FAILED_VERIFICATION_FAILURE` | Google Play Protect is checking the sideloaded app | Accept **Install anyway / Allow** on the TV; the script retries |
| `INSTALL_FAILED_UPDATE_INCOMPATIBLE` or `SHARED_USER_INCOMPATIBLE` | A Termux or Termux:Boot from the Play Store / F-Droid is already installed; the two apps share a user id and must come from the same source | With the user's OK (it deletes Termux's data), re-run with `--replace-termux` |
| adb says `device offline` partway through | Wireless debugging dropped the connection (the port can change) | The script reconnects by itself; otherwise just run it again |
| `CANNOT LINK EXECUTABLE … cannot locate symbol` during setup | Fresh Termux has older libraries than new packages need | The setup upgrades first (`pkg upgrade`, `dpkg --configure -a`); run it again |
| SSH works until a reboot, then nothing on 8022 | Termux:Boot never opened, battery optimization on, or "Display over other apps" off | Re-run `install` (it applies all three); check `adb shell dumpsys deviceidle whitelist` lists `com.termux` and `com.termux.boot` |
| Tailscale isn't connected after a reboot | Not set as always-on VPN, or never signed in | `scripts/setup-tv.sh autostart <tv-ip>`; open Tailscale on the TV to check sign-in |
| `Tailscale didn't connect within 15 minutes` | Sign-in not finished, or the VPN prompt on the TV not accepted | Finish on the TV, then run `install` again |
| `SecurityException: uid 2000 does not have android.permission.MANAGE_APP_OPS_MODES` | The phone (OnePlus / Oppo / Realme, Xiaomi) blocks adb from changing app permissions | The script opens the page instead: switch **Display over other apps** on for Termux. OnePlus/Oppo: Developer options → **Disable permission monitoring** also lets adb do it |
| `Cannot bind netlink socket` when running `ip addr` in Termux | Android doesn't let apps read network interfaces | Use `adb shell ip -4 -o addr` from the computer instead |

## Files

- `scripts/setup-tv.sh` — runs on the computer: `install` (Tailscale first, then Termux + SSH), `autostart`, `verify`.
- `scripts/termux-ssh-setup.sh` — runs inside Termux on the TV (pushed by `install`).
- `adb-wifi-keeper/` — optional helper app (Android, Java) that turns Wireless debugging back on after boot.
- `apks/` — download cache (git-ignored).
