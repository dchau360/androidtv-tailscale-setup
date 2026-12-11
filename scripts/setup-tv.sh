#!/usr/bin/env bash
# Set up an Android TV / Google TV box for remote access: Tailscale (always-on VPN at boot) and
# Termux with sshd started at boot by Termux:Boot. Runs on the computer, talks to the TV over adb.
#
#   scripts/setup-tv.sh install   <tv-ip[:port]> --ssh-key ~/.ssh/<key>.pub [--no-tailscale] [--replace-termux]
#   scripts/setup-tv.sh autostart <tv-ip[:port]>      # re-apply "Tailscale at boot" on its own
#   scripts/setup-tv.sh verify    <tv-ip[:port]> --ssh-key ~/.ssh/<key>.pub [--reboot]
#   scripts/setup-tv.sh keep-adb  <tv-ip[:port]> [--apk FILE]  # optional: Wireless debugging back on at boot
#   scripts/setup-tv.sh alias     <tv-ip[:port]> --name NAME --ssh-key ~/.ssh/<key>.pub [--magicdns] [--ip <tailscale-ip> | --host <name>.<tailnet>.ts.net] [--rc FILE]
#
# install does Tailscale first (install, sign-in, start at boot), then Termux + sshd.
#
# <tv-ip> alone tries port 5555 (Network debugging), then the Wireless debugging port the TV
# advertises on the network (adb mdns).
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="$HERE/apks"
PKG_TERMUX=com.termux
PKG_BOOT=com.termux.boot
PKG_TS=com.tailscale.ipn
PKG_KEEPER=io.github.androidtvsetup.adbwifi

usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 1; }
say() { printf '\n== %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

CMD="${1:-}"; [ -n "$CMD" ] || usage; shift
TV=""; SSH_KEY=""; NO_TS=0; REPLACE=0; REBOOT=0; KEEPER_APK=""; ALIAS_NAME=""; TS_IP=""; RC=""; MAGICDNS=0; TS_HOST=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ssh-key) [ $# -ge 2 ] || usage; SSH_KEY="$2"; shift ;;
    --ssh-key=*) SSH_KEY="${1#--ssh-key=}" ;;
    --no-tailscale) NO_TS=1 ;;
    --replace-termux) REPLACE=1 ;;
    --reboot) REBOOT=1 ;;
    --apk) [ $# -ge 2 ] || usage; KEEPER_APK="$2"; shift ;;
    --name) [ $# -ge 2 ] || usage; ALIAS_NAME="$2"; shift ;;
    --ip) [ $# -ge 2 ] || usage; TS_IP="$2"; shift ;;
    --rc) [ $# -ge 2 ] || usage; RC="$2"; shift ;;
    --magicdns) MAGICDNS=1 ;;
    --host) [ $# -ge 2 ] || usage; TS_HOST="${2%.}"; MAGICDNS=1; shift ;;
    -h|--help) usage ;;
    -*) die "unknown option $1" ;;
    *) [ -z "$TV" ] || usage; TV="$1" ;;
  esac
  shift
done
[ -n "$TV" ] || usage
HOST="${TV%%:*}"
SSH_PRIV="${SSH_KEY%.pub}"

need() { command -v "$1" >/dev/null || die "$1 not found. $2"; }
need adb "Install it: brew install android-platform-tools"
need curl "Install curl."
need python3 "Install Python 3."
SHA256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }

# --- adb connection ------------------------------------------------------------------------------
DEV=""
state() { adb devices | awk -v d="$1" '$1==d {print $2}'; }
mdns_port() { adb mdns services 2>/dev/null | awk -v h="$HOST" 'index($NF, h":") == 1 && /_adb-tls-connect/ {print $NF}' | tail -1; }
# adb may list a wireless-debugging device under its service name instead of host:port.
mdns_serial() { adb mdns services 2>/dev/null | awk -v h="$HOST" 'index($NF, h":") == 1 && /_adb-tls-connect/ {print $1"."$2}' | tail -1; }

try_connect() {  # $1 = host:port; waits for the "Allow debugging?" prompt to be accepted
  local d="$1" i
  adb connect "$d" >/dev/null 2>&1 || true
  [ "$(state "$d")" = device ] && { DEV="$d"; return 0; }
  local alt; alt="$(mdns_serial)"
  [ -n "$alt" ] && [ "$(state "$alt")" = device ] && { DEV="$alt"; return 0; }
  if [ "$(state "$d")" = unauthorized ]; then
    echo "On the TV: accept \"Allow debugging?\" and choose Always allow from this computer." >&2
    for i in $(seq 1 24); do
      sleep 5
      [ "$(state "$d")" = device ] && { DEV="$d"; return 0; }
      [ $((i % 4)) -eq 0 ] && { adb disconnect "$d" >/dev/null 2>&1 || true; adb connect "$d" >/dev/null 2>&1 || true; }
    done
  fi
  return 1
}

# Last wireless-debugging port that worked per TV: the TV's network advertisement of its port is
# patchy, while the port itself stays the same until the next reboot.
PORTS_FILE="${XDG_CACHE_HOME:-$HOME/.cache}/androidtv-tailscale-setup/adb-ports"
saved_port() { [ -f "$PORTS_FILE" ] && awk -v h="$HOST" '$1==h {print $2}' "$PORTS_FILE" | tail -1; }
save_port() {
  local port="${1##*:}"
  [[ "$1" == "$HOST:"* ]] && [ "$port" != 5555 ] || return 0
  mkdir -p "$(dirname "$PORTS_FILE")"
  { [ -f "$PORTS_FILE" ] && awk -v h="$HOST" '$1!=h' "$PORTS_FILE"; echo "$HOST $port"; } > "$PORTS_FILE.tmp"
  mv "$PORTS_FILE.tmp" "$PORTS_FILE"
}

connect() {
  local p
  if [[ "$TV" == *:* ]]; then try_connect "$TV" && { save_port "$TV"; echo "adb: connected to $DEV"; return; }
  else
    try_connect "$HOST:5555" && { echo "adb: connected to $DEV"; return; }
    p="$(mdns_port)"
    [ -n "$p" ] && try_connect "$p" && { save_port "$p"; echo "adb: connected to $DEV (wireless debugging)"; return; }
    p="$(saved_port)"
    [ -n "$p" ] && nc -z -w 3 "$HOST" "$p" 2>/dev/null && try_connect "$HOST:$p" \
      && { echo "adb: connected to $DEV (wireless debugging, last known port)"; return; }
  fi
  adb kill-server >/dev/null 2>&1 || true; adb start-server >/dev/null 2>&1 || true
  local i; for i in 1 2 3 4 5 6; do p="$(mdns_port)"; [ -n "$p" ] && break; sleep 2; done  # discovery restarts
  [ -n "$p" ] && try_connect "$p" && { save_port "$p"; echo "adb: connected to $DEV"; return; }
  die "can't reach $TV over adb. On the TV turn on Developer options → Network debugging (or
Wireless debugging; pair once with: adb pair $HOST:<pairing-port>) and keep it on this network.
With Wireless debugging on, the TV's screen shows its address and port: pass both as <tv-ip>:<port>
(the network lookup of that port is sometimes empty)."
}

# Wireless debugging drops the connection now and then (and may change port): reconnect.
A() {
  local out rc
  out="$(adb -s "$DEV" "$@" 2>&1)" && rc=0 || rc=$?
  if [ $rc -ne 0 ] && grep -qE "device offline|not found|closed|no devices" <<<"$out"; then
    echo "adb: connection dropped, reconnecting…" >&2
    adb disconnect "$DEV" >/dev/null 2>&1 || true
    sleep 3; connect >&2
    out="$(adb -s "$DEV" "$@" 2>&1)" && rc=0 || rc=$?
  fi
  [ -z "$out" ] || printf '%s\n' "$out"; return $rc
}
has_pkg() { A shell pm list packages | tr -d '\r' | grep -qx "package:$1"; }
ui_text() { A shell 'uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; cat /sdcard/ui.xml; rm -f /sdcard/ui.xml' 2>/dev/null || true; }

# --- downloads (official sources, checksum-verified) ---------------------------------------------
gh_asset_url() {  # repo regex -> first matching browser_download_url of the latest release
  curl -fsSL "https://api.github.com/repos/$1/releases/latest" |
    python3 -c 'import json,re,sys; r=json.load(sys.stdin); print(next(a["browser_download_url"] for a in r["assets"] if re.search(sys.argv[1], a["name"])))' "$2"
}
urlname() { python3 -c 'import sys,urllib.parse,posixpath; print(urllib.parse.unquote(posixpath.basename(sys.argv[1])))' "$1"; }
fetch() {  # url file (kept in apks/ so re-runs don't download again)
  [ -s "$2" ] && return 0
  curl -fsSL -o "$2.part" "$1" && mv "$2.part" "$2"
}
verify_sum() {  # file sumsfile
  local want; want="$(grep -F "$(basename "$1")" "$2" | awk '{print $1}' | head -1 || true)"
  [ -z "$want" ] && want="$(awk '{print $1}' "$2" | head -1)"
  [ "$(SHA256 "$1" | awk '{print $1}')" = "$want" ] || { rm -f "$1"; die "checksum mismatch for $(basename "$1")"; }
  echo "checksum OK: $(basename "$1")"
}

download_all() {
  mkdir -p "$CACHE"
  local abi u s
  abi="$(A shell getprop ro.product.cpu.abilist | tr -d '\r' | cut -d, -f1)"
  case "$abi" in arm64-v8a|armeabi-v7a|x86_64|x86) ;; *) die "unexpected CPU type '$abi'";; esac
  echo "Device CPU: $abi (Android $(A shell getprop ro.build.version.release | tr -d '\r'))"

  u="$(gh_asset_url termux/termux-app "github-debug_${abi}\\.apk$")"
  s="$(gh_asset_url termux/termux-app 'github-debug_sha256sums$')"
  TERMUX_APK="$CACHE/$(urlname "$u")"; fetch "$u" "$TERMUX_APK"; fetch "$s" "$CACHE/termux-app.sha256sums"
  verify_sum "$TERMUX_APK" "$CACHE/termux-app.sha256sums"

  u="$(gh_asset_url termux/termux-boot 'github.*\.apk$')"
  s="$(gh_asset_url termux/termux-boot 'checksums-sha256\.txt$')"
  BOOT_APK="$CACHE/$(urlname "$u")"; fetch "$u" "$BOOT_APK"; fetch "$s" "$CACHE/termux-boot.sha256"
  verify_sum "$BOOT_APK" "$CACHE/termux-boot.sha256"

  if [ "$NO_TS" = 0 ]; then
    local name
    name="$(curl -fsSL https://pkgs.tailscale.com/stable/ | grep -oE 'tailscale-android-universal-[0-9.]+\.apk' | sort -uV | tail -1)"
    [ -n "$name" ] || die "couldn't find the Tailscale APK on pkgs.tailscale.com"
    TS_APK="$CACHE/$name"
    fetch "https://pkgs.tailscale.com/stable/$name" "$TS_APK"
    curl -fsSL -o "$TS_APK.sha256" "https://pkgs.tailscale.com/stable/$name.sha256"
    verify_sum "$TS_APK" "$TS_APK.sha256"
  fi
}

install_apk() {  # pkg apk
  local out i
  for i in 1 2 3 4; do
    out="$(A install -r "$2" 2>&1)" || true
    grep -q '^Success' <<<"$out" && { echo "installed $1"; return 0; }
    if grep -qE 'UPDATE_INCOMPATIBLE|SHARED_USER_INCOMPATIBLE' <<<"$out"; then
      [ "$REPLACE" = 1 ] || die "a Termux app from another source (Play Store / F-Droid) is on the TV, and it
can't be mixed with the GitHub builds. Re-run with --replace-termux to uninstall com.termux and
com.termux.boot first. That DELETES anything stored in Termux on the TV."
      A uninstall "$PKG_BOOT" >/dev/null 2>&1 || true
      A uninstall "$PKG_TERMUX" >/dev/null 2>&1 || true
      continue
    fi
    if grep -q 'VERIFICATION_FAILURE' <<<"$out"; then
      echo "Google Play Protect is checking $1: on the TV choose Install anyway / Allow. Retrying in 15 s…" >&2
      sleep 15; continue
    fi
    echo "$out" >&2; sleep 3
  done
  die "could not install $1"
}

# --- Tailscale ----------------------------------------------------------------------------------
ts_connected() { A shell ip -4 -o addr 2>/dev/null | grep -qE 'tun[0-9]+ +inet 100\.'; }

ts_autostart() {
  # Always-on VPN without lockdown: connects at boot; other apps keep normal internet if it's down.
  A shell settings put secure always_on_vpn_app $PKG_TS >/dev/null
  A shell settings put secure always_on_vpn_lockdown 0 >/dev/null
  A shell dumpsys deviceidle whitelist +$PKG_TS >/dev/null
  echo "Tailscale is the always-on VPN (no lockdown): it connects at boot."
}

ts_signin() {  # waits (up to 15 min) for the user to sign in on the TV
  if ts_connected; then echo "Tailscale is already signed in and connected."; return 0; fi
  A shell am start -n $PKG_TS/.MainActivity >/dev/null
  cat <<'EOF'
Sign in to Tailscale on the device now (keep its screen unlocked). On a TV the script presses
Get Started / Log in for you; on a phone tap them yourself. Then either
  - scan the QR code on the TV with a phone that is signed in to your tailnet, or
  - enter the code printed below under Machines → Add device in the Tailscale admin console, or
  - on a phone, finish the sign-in in its browser,
and accept the VPN connection prompt if one appears. Waiting for it to connect…
EOF
  local i ui code shown=""
  for i in $(seq 1 180); do
    ts_connected && { echo "Tailscale is connected."; return 0; }
    ui="$(ui_text)"
    if grep -q 'text="Get Started"' <<<"$ui"; then
      A shell input keyevent 23 >/dev/null
    elif grep -q 'text="Log in"' <<<"$ui" && ! grep -q 'Scan this QR code' <<<"$ui"; then
      A shell input keyevent 23 >/dev/null
    fi
    code="$(grep -oE 'text="[0-9a-z]{12,}"' <<<"$ui" | head -1 | cut -d'"' -f2 || true)"
    if [ -n "$code" ] && [ "$code" != "$shown" ]; then echo "Admin-console code: $code"; shown="$code"; fi
    [ $((i % 24)) -eq 0 ] && echo "…still waiting for the Tailscale sign-in on the TV"
    sleep 5
  done
  die "Tailscale didn't connect within 15 minutes. Finish signing in on the TV, then run install again
(it skips what's already done), or use --no-tailscale to set up only Termux + SSH."
}

# --- install ------------------------------------------------------------------------------------
cmd_install() {
  [ -n "$SSH_KEY" ] || die "--ssh-key ~/.ssh/<key>.pub is required"
  [ -f "$SSH_KEY" ] || die "SSH key not found: $SSH_KEY"
  case "$(head -c 4 "$SSH_KEY")" in ssh-|ecds) ;; *) die "$SSH_KEY is not a public key (.pub)";; esac
  connect
  say "Downloading APKs"
  download_all

  if [ "$NO_TS" = 0 ]; then
    say "Tailscale (first)"
    has_pkg $PKG_TS && ts_connected || install_apk "$PKG_TS" "$TS_APK"
    A shell dumpsys deviceidle whitelist +$PKG_TS >/dev/null
    ts_signin
    ts_autostart
  fi

  say "Installing Termux"
  # Termux before Termux:Boot (they share a user id and must come from the same source).
  install_apk "$PKG_TERMUX" "$TERMUX_APK"
  install_apk "$PKG_BOOT" "$BOOT_APK"

  say "Android settings for Termux"
  A shell pm grant $PKG_TERMUX android.permission.READ_EXTERNAL_STORAGE >/dev/null 2>&1 || true
  A shell pm grant $PKG_TERMUX android.permission.WRITE_EXTERNAL_STORAGE >/dev/null 2>&1 || true
  # Android 10+ won't let Termux start from the background (boot) without "Display over other apps".
  # Some phones (OnePlus / Oppo / Realme, Xiaomi) refuse to let adb change it: ask the user instead.
  if ! A shell appops set $PKG_TERMUX SYSTEM_ALERT_WINDOW allow >/dev/null 2>&1; then
    echo "This device doesn't let adb allow \"Display over other apps\" for Termux, which it needs to start at boot."
    echo "It's open on the device now: switch it ON for Termux. (Waiting up to 3 minutes; keep the screen unlocked.)"
    A shell am start -a android.settings.action.MANAGE_OVERLAY_PERMISSION -d package:$PKG_TERMUX >/dev/null 2>&1 || true
    local _w
    for _w in $(seq 1 36); do
      A shell appops get $PKG_TERMUX SYSTEM_ALERT_WINDOW 2>/dev/null | grep -q 'allow' && break
      sleep 5
    done
    if A shell appops get $PKG_TERMUX SYSTEM_ALERT_WINDOW 2>/dev/null | grep -q 'allow'; then
      echo "Display over other apps: allowed."
    else
      echo "WARNING: still not allowed. Without it sshd may not start at boot: Settings → Apps → Termux →" >&2
      echo "Display over other apps. (OnePlus/Oppo: Developer options → Disable permission monitoring lets adb do it.)" >&2
    fi
  fi
  # Battery-optimization exemption: keeps Termux:Boot out of the "never used" standby bucket after
  # every reboot (where its boot job would wait until someone opens it) and keeps sshd alive.
  for p in $PKG_TERMUX $PKG_BOOT; do A shell dumpsys deviceidle whitelist +$p >/dev/null; done
  echo "storage, display over other apps, battery exemption: done"

  say "Pushing the SSH setup"
  local stage; stage="$(mktemp -d)"; mkdir -p "$stage/termux-ssh"
  cp "$HERE/scripts/termux-ssh-setup.sh" "$stage/termux-ssh/setup.sh"
  cp "$SSH_KEY" "$stage/termux-ssh/authorized_key.pub"
  A shell rm -rf /sdcard/Download/termux-ssh /sdcard/Download/termux-ssh.log >/dev/null
  A push "$stage/termux-ssh" /sdcard/Download/ >/dev/null
  rm -rf "$stage"

  say "First launch of Termux:Boot and Termux"
  # Termux:Boot only receives the boot broadcast after it has been opened once.
  # Termux unpacks its base system on first launch and then shows its welcome text. A Termux that
  # was already used is ready at once (its open session may not show that text at all).
  local fresh=0 i
  never_launched() { A shell dumpsys package "$1" | grep -q "notLaunched=true"; }
  never_launched $PKG_TERMUX && fresh=1
  A shell am start -n $PKG_BOOT/.BootActivity >/dev/null; sleep 3
  A shell am start -n $PKG_TERMUX/.app.TermuxActivity >/dev/null
  if [ "$fresh" = 1 ]; then
    for i in $(seq 1 60); do ui_text | grep -q 'termux.dev' && break; sleep 3; done
  fi
  sleep 3

  say "Running the SSH setup inside Termux (a few minutes)"
  A shell am start -n $PKG_TERMUX/.app.TermuxActivity >/dev/null
  sleep 1
  A shell input text "'bash /sdcard/Download/termux-ssh/setup.sh 2>&1 | tee /sdcard/Download/termux-ssh.log'" >/dev/null
  A shell input keyevent 66 >/dev/null
  for i in $(seq 1 180); do
    A shell cat /sdcard/Download/termux-ssh.log 2>/dev/null | grep -qE 'SSH-SETUP-DONE|^E: ' && break
    sleep 5
  done
  local log; log="$(A shell cat /sdcard/Download/termux-ssh.log 2>/dev/null || true)"
  A shell rm -f /sdcard/Download/termux-ssh.log >/dev/null 2>&1 || true
  grep -q 'SSH-SETUP-DONE' <<<"$log" || { tail -20 <<<"$log" >&2; die "Termux setup did not finish; see the log above (it is also on the TV screen)."; }
  echo "sshd is running on port 8022"

  ssh -p 8022 -i "$SSH_PRIV" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=15 \
    "termux@$HOST" 'echo "SSH OK as $(whoami)"' 2>/dev/null || echo "WARNING: SSH test over the LAN failed" >&2

  case "$DEV" in *:5555) ;; *)
    echo
    echo "This device uses Wireless debugging, which Android turns off at every reboot. Optional, to keep"
    echo "adb available after reboots (adb then stays on for computers you've paired):"
    echo "  $0 keep-adb $TV" ;;
  esac
  say "Done. Check that everything comes back after a reboot with:"
  echo "  $0 verify $TV --ssh-key $SSH_KEY --reboot"
  [ "$NO_TS" = 1 ] || { echo "Add an SSH alias using the TV's Tailscale address:"
    echo "  $0 alias $TV --name <tv-alias> --ssh-key $SSH_KEY"; }
}

# --- autostart (Tailscale as always-on VPN) ------------------------------------------------------
cmd_autostart() {
  connect
  has_pkg $PKG_TS || die "Tailscale is not installed on the TV"
  ts_autostart
  ts_connected && echo "Tailscale is connected now." || echo "Tailscale isn't connected: open it on the TV and sign in." >&2
}

# --- keep-adb (optional helper app) --------------------------------------------------------------
# Android 11+ Wireless debugging listens on a random port and is switched off at every reboot.
# adb-wifi-keeper/ is a tiny app with no UI that turns it back on after boot.
build_keeper() {
  local proj="$HERE/adb-wifi-keeper" jh sdk
  jh="${JAVA_HOME:-}"
  [ -n "$jh" ] || for c in /opt/homebrew/opt/openjdk@17 /usr/local/opt/openjdk@17 /usr/lib/jvm/java-17-openjdk*; do [ -x "$c/bin/java" ] && { jh="$c"; break; }; done
  sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
  [ -n "$sdk" ] || for c in "$HOME/Library/Android/sdk" /opt/homebrew/share/android-commandlinetools "$HOME/Android/Sdk"; do [ -d "$c/platforms" ] && { sdk="$c"; break; }; done
  [ -n "$jh" ] && [ -n "$sdk" ] || die "building the helper needs JDK 17 and the Android SDK (platform 35)
(brew install openjdk@17 android-commandlinetools; sdkmanager 'platforms;android-35' 'build-tools;35.0.0'),
or pass a built APK with --apk FILE."
  echo "Building adb-wifi-keeper…" >&2
  echo "sdk.dir=$sdk" > "$proj/local.properties"
  (cd "$proj" && JAVA_HOME="$jh" ANDROID_HOME="$sdk" ./gradlew -q assembleDebug) >&2
  echo "$proj/app/build/outputs/apk/debug/app-debug.apk"
}

cmd_keep_adb() {
  connect
  case "$DEV" in
    *:5555) echo "Connected on port 5555 (Network debugging): that setting usually survives reboots on this"
            echo "box, so the helper isn't needed. Install it anyway with: $0 keep-adb <tv-ip>:<wireless-port>"
            return ;;
  esac
  local sdk; sdk="$(A shell getprop ro.build.version.sdk | tr -d '\r')"
  [ "$sdk" -ge 30 ] 2>/dev/null || die "Wireless debugging needs Android 11 (SDK 30) or later; this TV is SDK $sdk."
  local apk="$KEEPER_APK"; [ -n "$apk" ] || apk="$(build_keeper)"
  [ -f "$apk" ] || die "APK not found: $apk"
  install_apk $PKG_KEEPER "$apk"
  # Lets it change the Wireless debugging setting. Only adb can grant this.
  if ! A shell pm grant $PKG_KEEPER android.permission.WRITE_SECURE_SETTINGS >/dev/null 2>&1; then
    die "the device refused to let adb grant the helper its permission (OnePlus / Oppo / Realme and
Xiaomi phones block this by default). Turn on, in Developer options:
  - OnePlus / Oppo / Realme: Disable permission monitoring
  - Xiaomi: USB debugging (Security settings)
then run this again. You can switch it back off afterwards; the grant stays."
  fi
  A shell dumpsys deviceidle whitelist +$PKG_KEEPER >/dev/null
  # Opening it once takes it out of the "stopped" state, so it receives the boot broadcast.
  A shell am start -n $PKG_KEEPER/.MainActivity >/dev/null
  sleep 2
  A shell logcat -d -s AdbWifiKeeper 2>/dev/null | grep -q 'scheduled: ok' \
    && echo "adb-wifi-keeper installed: Wireless debugging will turn itself back on after each reboot." \
    || echo "WARNING: the helper didn't report in; check: adb shell logcat -s AdbWifiKeeper" >&2
  echo "Note: it can only come back on a Wi-Fi network the device trusts (\"Always allow on this network\")."
}

ts_cli() {
  if command -v tailscale >/dev/null; then echo tailscale
  elif [ -x /Applications/Tailscale.app/Contents/MacOS/Tailscale ]; then echo /Applications/Tailscale.app/Contents/MacOS/Tailscale
  fi
}

# --- alias (SSH shortcut over Tailscale in the shell's rc file) --------------------------------
ALIAS_MARK="# androidtv-tailscale-setup"

cmd_alias() {
  [ -n "$SSH_KEY" ] || die "--ssh-key ~/.ssh/<key>.pub is required"
  [[ "$ALIAS_NAME" =~ ^[A-Za-z0-9_][A-Za-z0-9_-]*$ ]] || die "--name NAME is required (letters, digits, _ or -)"
  # Target: the TV's Tailscale 100.x address, or with --magicdns its <name>.<tailnet>.ts.net name
  # (keeps working if the address changes; needs MagicDNS on in the tailnet).
  local target="" ip="$TS_IP"
  if [ -n "$TS_HOST" ]; then
    [[ "$TS_HOST" =~ ^[A-Za-z0-9-]+\.[A-Za-z0-9.-]+\.ts\.net$ ]] || die "not a MagicDNS name (<name>.<tailnet>.ts.net): $TS_HOST"
    target="$TS_HOST"
  else
    if [ -z "$ip" ]; then
      (connect >/dev/null 2>&1) || die "can't reach the TV over adb to read its Tailscale address.
Pass it instead: --ip <tailscale-ip> (or --host <name>.<tailnet>.ts.net); see 'tailscale status'."
      connect >/dev/null 2>&1
      ip="$(ts_ip || true)"
      [ -n "$ip" ] || die "Tailscale isn't connected on the TV (no 100.x address). Sign in on the TV, or pass --ip."
    fi
    [[ "$ip" =~ ^100\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "not a Tailscale IPv4 address: $ip"
    target="$ip"
    if [ "$MAGICDNS" = 1 ]; then
      local cli; cli="$(ts_cli)"
      [ -n "$cli" ] || die "--magicdns needs the Tailscale CLI on this computer to look up the TV's name.
Pass the name instead: --host <name>.<tailnet>.ts.net"
      target="$("$cli" status --json 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin); ip = sys.argv[1]
if not (d.get("CurrentTailnet") or {}).get("MagicDNSEnabled"):
    sys.exit("MagicDNS is off in this tailnet: turn it on in the admin console (DNS page), or leave out --magicdns.")
for p in (d.get("Peer") or {}).values():
    if ip in (p.get("TailscaleIPs") or []):
        print(p["DNSName"].rstrip(".")); break
else:
    sys.exit("no device with address " + ip + " in tailscale status")
' "$ip")" || die "MagicDNS name lookup failed (see above)"
    fi
  fi

  local rc="$RC"
  if [ -z "$rc" ]; then
    case "$(basename "${SHELL:-zsh}")" in bash) rc="$HOME/.bashrc" ;; *) rc="$HOME/.zshrc" ;; esac
  fi
  touch "$rc"
  # Same name already used by something this script didn't write: don't touch it.
  if grep -E "^[[:space:]]*alias[[:space:]]+$ALIAS_NAME=" "$rc" | grep -vqF "$ALIAS_MARK"; then
    die "$rc already has an alias '$ALIAS_NAME' that this script didn't add. Pick another --name, or remove it first."
  fi

  local line="alias $ALIAS_NAME='ssh -p 8022 -i $SSH_PRIV -o IdentitiesOnly=yes termux@$target'  $ALIAS_MARK"
  local backup; backup="$rc.bak-$(date +%Y%m%d%H%M%S)"
  cp "$rc" "$backup"
  local tmp; tmp="$(mktemp)"
  # Drop an earlier line for this name written by this script, then append the new one.
  grep -vE "^alias $ALIAS_NAME=.*$ALIAS_MARK\$" "$rc" > "$tmp" || true
  printf '%s\n' "$line" >> "$tmp"
  cat "$tmp" > "$rc"; rm -f "$tmp"
  echo "Added to $rc (backup: $backup):"
  echo "  $line"

  ssh -p 8022 -i "$SSH_PRIV" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o BatchMode=yes \
    -o ConnectTimeout=15 "termux@$target" true 2>/dev/null \
    && echo "Tested: SSH over Tailscale works. Run 'source $rc' (or open a new terminal), then: $ALIAS_NAME" \
    || echo "WARNING: couldn't log in over Tailscale just now; the alias is saved anyway." >&2
}

# --- verify ---------------------------------------------------------------------------------------

ts_ip() { A shell ip -4 -o addr 2>/dev/null | awk '$2 ~ /^tun/ && $4 ~ /^100\./ {sub(/\/.*/,"",$4); print $4; exit}'; }

cmd_verify() {
  [ -n "$SSH_KEY" ] || die "--ssh-key ~/.ssh/<key>.pub is required"
  local i ip="" has_ts=unknown
  # Termux can't read network interfaces; adb can. Read the Tailscale address now, because a
  # reboot usually turns Network / Wireless debugging off.
  if [ "$REBOOT" = 1 ]; then connect; elif (connect >/dev/null 2>&1); then connect >/dev/null 2>&1; fi
  if [ -n "$DEV" ]; then
    if has_pkg $PKG_TS; then
      has_ts=yes
      for i in $(seq 1 6); do ip="$(ts_ip || true)"; [ -n "$ip" ] && break; sleep 5; done
      [ -n "$ip" ] || echo "WARNING: Tailscale is installed but not connected on the TV." >&2
    else
      has_ts=no
    fi
  fi

  if [ "$REBOOT" = 1 ]; then
    say "Rebooting the TV"
    A reboot >/dev/null 2>&1 || true
    sleep 20
  fi
  say "Waiting for SSH on $HOST:8022"
  for i in $(seq 1 60); do
    ssh -p 8022 -i "$SSH_PRIV" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 \
      -o BatchMode=yes "termux@$HOST" true 2>/dev/null && break
    sleep 5
  done
  ssh -p 8022 -i "$SSH_PRIV" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 "termux@$HOST" \
    'echo "LAN SSH OK — up $(uptime | sed "s/.*up *//; s/,.*//")"' || die "SSH over the LAN failed"

  if [ "$has_ts" = no ]; then echo "(Tailscale isn't installed on the TV: skipping the Tailscale check)"; return; fi
  if [ -z "$ip" ]; then
    echo "Couldn't read the TV's Tailscale address (adb unreachable, or Tailscale not connected)."
    echo "Find it with 'tailscale status' and test:  ssh -p 8022 -i $SSH_PRIV termux@<tailscale-ip> uptime"
    return
  fi
  say "Waiting for SSH over Tailscale"
  # After a reboot Tailscale (always-on VPN) needs a little longer than sshd to come up.
  for i in $(seq 1 36); do
    ssh -p 8022 -i "$SSH_PRIV" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o BatchMode=yes \
      -o ConnectTimeout=5 "termux@$ip" true 2>/dev/null && break
    sleep 5
  done
  ssh -p 8022 -i "$SSH_PRIV" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 "termux@$ip" \
    'echo "Tailscale SSH OK"' || die "SSH over Tailscale failed (is Tailscale set to start at boot? run: $0 autostart $TV)"
  echo "Tailscale address: $ip"
  echo "Add an SSH alias for it:  $0 alias $TV --name <tv-alias> --ssh-key $SSH_KEY --ip $ip"
}

case "$CMD" in
  install) cmd_install ;;
  autostart) cmd_autostart ;;
  verify) cmd_verify ;;
  keep-adb) cmd_keep_adb ;;
  alias) cmd_alias ;;
  *) usage ;;
esac
