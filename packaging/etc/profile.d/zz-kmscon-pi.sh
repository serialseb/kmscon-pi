# /etc/profile.d/zz-kmscon-pi.sh — POSIX sh, sourced by every login shell.
#
# Purpose: on the bare physical console of tty1, hand the session to kmscon.
# This file MUST stay a fast no-op in every other case (ssh, pts, the desktop,
# and — critically — kmscon's OWN child login shell), and must NEVER exit or
# kill the user's login shell on its own. It only delegates; all the real logic
# and the "never lock out" guarantees live in /usr/bin/kmscon-pi-launch, which
# is *sourced* so that a successful kmscon session can log the shell out.
#
# Named zz-* so it runs after the distro profile.d snippets (PATH etc. set).

# Re-entrancy guard: kmscon's child shell is a login shell too and re-sources
# this. KMSCON_PI_ACTIVE is exported by the launcher into that child → bail.
if [ -z "${KMSCON_PI_ACTIVE:-}" ]; then

  # Config gate (absent file or ENABLE!=1 → no-op).
  [ -r /etc/default/kmscon-pi ] && . /etc/default/kmscon-pi

  # Console-only / ssh-safe guard: TERM=linux is the kernel VT (ssh → vt220/
  # xterm, kmscon's child → xterm-256color); -t 1 = interactive; tty must be the
  # configured physical VT; launcher present. All must hold or we do nothing.
  if [ "${KMSCON_PI_ENABLE:-0}" = 1 ] \
     && [ "$TERM" = linux ] \
     && [ -t 1 ] \
     && [ "$(tty 2>/dev/null)" = "/dev/tty${KMSCON_PI_TTY:-1}" ] \
     && [ -x /usr/bin/kmscon-pi-launch ]; then
    . /usr/bin/kmscon-pi-launch
  fi

fi
