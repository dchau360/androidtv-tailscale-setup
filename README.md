# androidtv-tailscale-setup

Make an Android TV / Google TV box reachable from anywhere:

- **Tailscale**, connecting at boot as the TV's always-on VPN (other apps keep normal internet
  if it's down).
- **Termux + sshd** on port 8022 (key login only), started at boot by **Termux:Boot**.

Tested on Chromecast with Google TV (Android 14, 32-bit), NVIDIA Shield (Android 11, 64-bit) and
a OnePlus phone (Android 15); see [Android phones](AGENTS.md#android-phones).

## With an AI agent

Open this folder in Claude Code (or another agent) and say:

> Read AGENTS.md and set up my TV at `<tv-ip>`.

It runs the steps and tells you when to do something on the TV (accept prompts, sign in to
Tailscale).

## By hand

1. On the TV: enable **Developer options**, then turn on **Network debugging** (or **Wireless
   debugging** and pair once with `adb pair <tv-ip>:<pairing-port>`).
2. On the computer (needs `adb`, `curl`, `python3`):

   ```bash
   scripts/setup-tv.sh install <tv-ip> --ssh-key ~/.ssh/<key>.pub   # add --no-tailscale to skip Tailscale
   ```

   Accept **Allow debugging?** and any **Play Protect** prompt on the TV.
3. **Tailscale comes first:** when it opens on the TV, sign in by scanning the QR code with your
   phone (or enter the printed code under **Machines → Add device** in the admin console). The
   script waits, sets Tailscale to connect at boot, then installs Termux and SSH.
4. Check everything comes back after a reboot:

   ```bash
   scripts/setup-tv.sh verify <tv-ip> --ssh-key ~/.ssh/<key>.pub --reboot
   ```

5. Add an SSH alias that uses the TV's Tailscale address (works at home and away):

   ```bash
   scripts/setup-tv.sh alias <tv-ip> --name <tv-alias> --ssh-key ~/.ssh/<key>.pub [--magicdns]
   source ~/.zshrc && <tv-alias>
   ```

   `--magicdns` uses the TV's `<tv-name>.<tailnet>.ts.net` name instead of its 100.x address.

   See [troubleshooting](AGENTS.md#troubleshooting) if something doesn't come back.

**Optional — adb after reboots:** TVs with Android 11+ *Wireless debugging* (random port, e.g.
Chromecast with Google TV) switch it off at every reboot. `scripts/setup-tv.sh keep-adb <tv-ip>`
installs a tiny helper app (`adb-wifi-keeper/`) that turns it back on at boot. Not needed on boxes
whose Network debugging on port 5555 survives reboots.

APKs are downloaded from the official GitHub releases of Termux and Termux:Boot and from
pkgs.tailscale.com, and checked against their published SHA-256 sums.
