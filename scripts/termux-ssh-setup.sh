#!/data/data/com.termux/files/usr/bin/bash
# Runs INSIDE Termux on the TV (setup-tv.sh pushes it and types the command for you).
# Installs OpenSSH, authorises the pushed public key (key login only), and writes a
# Termux:Boot script that takes a wake lock and starts sshd (port 8022) at every boot.
# Safe to run again.
set -e
SRC=/sdcard/Download/termux-ssh
APT_OPTS=(-y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
export DEBIAN_FRONTEND=noninteractive

# A fresh Termux ships older libraries than current packages expect: upgrade first.
pkg update "${APT_OPTS[@]}"
pkg upgrade "${APT_OPTS[@]}"
dpkg --configure -a
pkg install "${APT_OPTS[@]}" openssh termux-api

mkdir -p ~/.ssh && chmod 700 ~/.ssh
touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
if [ -f "$SRC/authorized_key.pub" ]; then
  KEY="$(awk '{print $1" "$2}' "$SRC/authorized_key.pub")"
  grep -qF "$KEY" ~/.ssh/authorized_keys || cat "$SRC/authorized_key.pub" >> ~/.ssh/authorized_keys
fi

CFG="$PREFIX/etc/ssh/sshd_config"
grep -q '^PasswordAuthentication no' "$CFG" || echo 'PasswordAuthentication no' >> "$CFG"

mkdir -p ~/.termux/boot
cat > ~/.termux/boot/start-sshd <<'BOOT'
#!/data/data/com.termux/files/usr/bin/sh
# Wake lock first: it starts Termux's foreground service so Android keeps sshd alive.
termux-wake-lock
sshd
BOOT
chmod +x ~/.termux/boot/start-sshd

termux-wake-lock || true
pgrep -x sshd >/dev/null || sshd
rm -rf "$SRC"
echo "== SSH-SETUP-DONE: sshd on port 8022"
