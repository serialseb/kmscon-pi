# Migrating a Pi from the local `/usr/local` build to the `kmscon-pi` package

You're moving a Raspberry Pi from the **hand-compiled seb.house build**
(`/usr/local/bin/kmscon-cap`, launched by the `~/.bashrc` tty1 block) to the
**packaged** `kmscon-pi` (apt feed at `https://packages.serialseb.com`, autostart
via `kmscon-pi enable`). Do it carefully — kmscon takes over tty1 and a bad
takeover can black out the console. **None of this is reversible-by-magic; keep
SSH open the whole time.**

## Where you left off (context)

- **Built & live:** CI builds `kmscon-pi3` / `kmscon-pi5` weekly; signed apt feed
  is live; `apt update && apt upgrade` works hands-off once the feed is registered.
- **Added (PR #2):** the package now ships the launcher + `kmscon-pi enable/disable`
  (the proven watchdog launch, console-only, off by default).
- **NOT tested:** the actual console takeover in *packaged* form on real hardware,
  and the ~1-in-8 takeover reliability. That's what this migration validates.

## Golden rules

1. **Keep SSH access open** from another machine for the whole migration — it's
   your escape hatch if tty1 goes black.
2. **The desktop is your safe state.** `desktop -r` (or boot to graphical) always
   comes up. If anything is wrong, get back there.
3. **Only ONE thing may launch kmscon on tty1.** Don't run the old `~/.bashrc`
   block and the new `kmscon-pi enable` autostart at the same time.
4. **Don't delete the `/usr/local` build until the package is proven** on that box.
5. **Do the less-critical box first** (the headless one before the desktop one).

## Coexistence facts (so nothing surprises you)

- Old build: `/usr/local/bin/kmscon` + `/usr/local/bin/kmscon-cap` (cap on the
  `-cap` copy). New build: `/usr/bin/kmscon` (cap set by the package `postinst`).
  **Different paths — they don't overwrite each other.**
- `/usr/local/bin` precedes `/usr/bin` on `PATH`, so a bare `kmscon` still resolves
  to the *old* binary. The package launcher always calls `/usr/bin/kmscon` by
  absolute path, so autostart is unambiguous — but remember this when testing by hand.
- `seatd` stays enabled (the desktop needs it). kmscon here uses `--no-libseat`.

## Steps

### 0. Merge PR #2
So the package actually contains the launcher. Then wait for the `main` build to
publish (feed + release update automatically).

### 1. Install the package alongside the old build
```sh
curl -sL https://raw.githubusercontent.com/serialseb/kmscon-pi/main/install.sh | sudo bash
```
This registers the feed and installs `kmscon-pi3` (or `-pi5`). The old build is
untouched. Confirm: `dpkg -s kmscon-pi3 | grep Version` and `getcap /usr/bin/kmscon`
(should show `cap_sys_tty_config=ep`).

Make sure your console user is in the needed groups (kmscon runs as you, not root):
```sh
groups | grep -o -e video -e input        # want both; if missing:
sudo usermod -aG video,input "$USER"       # then re-login
```

### 2. Test the PACKAGED binary by hand (autostart still OFF)
From **SSH** or a spare VT (tty2–tty6), with the desktop stopped and tty1 active.
Easiest: `c` (console) to drop the desktop, switch to a free VT, and run:
```sh
TERM=xterm-256color COLORTERM=truecolor \
  /usr/bin/kmscon --vt=2 --no-libseat --term xterm-256color --verbose --login
```
Success = it paints a console and `terminal: Display` shows in `--verbose` output.
Inside it, check truecolor + tmux:
```sh
awk 'BEGIN{for(i=0;i<256;i++)printf"\033[48;2;%d;%d;%dm ",255-i,i,128;print"\033[0m"}'
tmux new -d && tmux ls && tmux kill-server
```
Exit the shell to drop kmscon. If this fails, **stop here** — fix the binary/caps
before touching autostart. `desktop` to recover.

### 3. Disable the OLD autostart
In `~/.bashrc`, comment out (don't delete yet) the entire `Auto-launch kmscon on
the bare text console` block (the `if [ "$TERM" = linux ] … fi`). Keep it saved —
it's your rollback. Verify: a fresh tty1 login now gives a **plain** shell.

### 4. Enable the PACKAGED autostart
```sh
sudo kmscon-pi enable            # watchdog on, retries 3, tty1 (defaults)
sudo kmscon-pi status            # confirm ENABLE=1
```
Now log in on **tty1** (keep SSH open). kmscon should take over. If it doesn't,
the watchdog drops you to a normal shell within ~10s — no lockout. Check the
breadcrumb either way:
```sh
cat ~/.kmscon.outcome     # verdict + last log of each attempt
cat ~/.kmscon.log         # full last-attempt kmscon --verbose output
```

### 5. Gauge & debug the ~1/8 reliability
Reboot a few times into the console and count successes. This is the deferred hard
part. The miss is a **GPU / DRM-master handover race** — the desktop (lightdm +
labwc, via seatd) not having fully released the GPU when kmscon grabs DRM master.
Levers to try (on hardware):
- Bump `KMSCON_PI_RETRIES` in `/etc/default/kmscon-pi` (or `kmscon-pi enable
  --retries 5`); retry only helps if the contention is *transient*.
- Ensure the switch fully stops the compositor before kmscon runs — look at the
  `console` / `chvt 1` timing in `~/.bashrc`; a short wait for `/dev/dri/card0` to
  be free may help.
- Compare a **headless** box (no desktop → no GPU contention) vs the desktop box;
  if headless is reliable and desktop isn't, it confirms the handover root cause.
- Track the upstream libseat fix (the seb.house weekly watcher) — the real
  long-term fix is the rootless/libseat path, which removes this race entirely.

### 6. Retire the local build (only once the package is proven on that box)
```sh
sudo rm -f /usr/local/bin/kmscon /usr/local/bin/kmscon-cap
sudo ldconfig
# delete the saved ~/.bashrc block; optionally remove ~/build/kmscon-v10
```
Leave `seatd` enabled. Done — the box now tracks weekly updates via `apt upgrade`.

## Rollback (any time)
```sh
sudo kmscon-pi disable             # stop the packaged autostart
# uncomment the saved ~/.bashrc tty1 block to restore the /usr/local build
```
And `desktop -r` is always the safe landing.

## Reference
- Enable/knobs: `README.md` → "Enable on the console"; config in
  `/etc/default/kmscon-pi`.
- Origin recipe & deeper history: `serialseb/seb.house` → `deb/pi/vt/HANDOVER.md`,
  `kmscon-build-v10.sh`, the `~/.bashrc` tty1 block.
- Logs to watch: `~/.kmscon.outcome` (verdicts), `~/.kmscon.log` (last attempt).
