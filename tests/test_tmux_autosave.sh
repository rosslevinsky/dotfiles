#!/usr/bin/env bash
#
# bin/tmux-autosave, and the lines in tmux/tmux.conf that run it, against tmux servers of their
# own on private sockets, with a temporary HOME and stubs in place of tmux-resurrect's save and
# restore scripts. No running session is touched, and nothing is saved in the real home.
#
# tmux-autosave acts only on a server whose socket is named "default", so each server here has a
# directory of its own with a socket named "default" in it.
#
# Needs tmux. Without it the suite skips, except in CI, where it fails: CI installs tmux, so a
# skip there would mean the checks never ran.

set -uo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$DOTFILES/bin/tmux-autosave"
# tmux-resurrect's real save script, where it is installed: only read, and pointed at a temporary
# save directory.
REAL_SAVE="$HOME/.tmux/plugins/tmux-resurrect/scripts/save.sh"
PASS=0; FAIL=0
check(){ if eval "$2"; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; fi; }

if ! command -v tmux >/dev/null 2>&1; then
  if [ -n "${CI:-}" ]; then echo "FAIL tmux is not installed"; exit 1; fi
  echo "skip: tmux is not installed"; exit 0
fi

ROOT="$(mktemp -d)"
H="$ROOT/home"; mkdir -p "$H"
export TMPDIR="$ROOT/tmp"; mkdir -p "$TMPDIR"
export XDG_DATA_HOME="$ROOT/xdg"
RDIR="$ROOT/resurrect"
SOCKS=""; LOOPS=""
cleanup() {
  for p in $LOOPS; do kill "$p" 2>/dev/null; done
  for s in $SOCKS; do tmux -S "$s" kill-server 2>/dev/null; done
  rm -rf "$ROOT"
}
trap cleanup EXIT

# Each server's pane runs sleep, started through /bin/sh, not the user's shell: that shell would
# read its startup files from the real home, through settings such as ZDOTDIR that a temporary
# HOME doesn't change.
t() { local s="$1"; shift; HOME="$H" SHELL=/bin/sh TMUX= tmux -S "$s" "$@"; }
# A new server: fresh NAME [CONFIG [SOCKET-NAME]]. Sets $S to its socket.
fresh() {
  mkdir -p "$ROOT/$1"; S="$ROOT/$1/${3:-default}"
  t "$S" -f "${2:-/dev/null}" new-session -d -s "$1" -x 80 -y 20 "sleep 3600" 2>/dev/null
  SOCKS="$SOCKS $S"
}
run() { HOME="$H" TMUX= bash "$SCRIPT" "$@"; }

LOG="$ROOT/log"; : > "$LOG"
# The stub save, made like tmux-resurrect's: a file named by the second, and "last" moved to it
# when it differs from the one "last" points to, or the new file deleted when it doesn't. Two
# saves in one second write one file, and the second deletes it. It logs which server it was sent
# to, and notes a save that starts while another runs.
STUB="$ROOT/save.sh"
cat > "$STUB" <<EOF
#!/usr/bin/env bash
mkdir "$ROOT/busy" 2>/dev/null || echo overlap >> "$ROOT/overlaps"
echo "save \$1 \${TMUX%%,*}" >> "$LOG"
: > "$ROOT/started"
d="\$(tmux show -gqv @resurrect-dir)"; mkdir -p "\$d"
f="\$d/tmux_resurrect_\$(date +%Y%m%dT%H%M%S).txt"
tmux list-windows -a -F '#{session_name} #{window_index}' > "\$f"
if ! cmp -s "\$f" "\$d/last"; then ln -fs "\$(basename "\$f")" "\$d/last"; else rm "\$f"; fi
sleep "\$(cat "$ROOT/pause" 2>/dev/null || echo 0)"
rmdir "$ROOT/busy"
EOF
# The stub restore, run in the order tmux-resurrect's runs: the pre-restore-all hook, a window
# made, which sets off any new-window hook, then the post-restore-all hook.
RSTUB="$ROOT/restore.sh"
cat > "$RSTUB" <<EOF
#!/usr/bin/env bash
echo restore-start >> "$LOG"
eval "\$(tmux show -gqv @resurrect-hook-pre-restore-all)"
tmux new-window -d -n restored "sleep 3600"
sleep 1
echo restore-end >> "$LOG"
eval "\$(tmux show -gqv @resurrect-hook-post-restore-all)"
EOF
# A restore that fails part way, before its post-restore-all hook.
RFAIL="$ROOT/restore-fail.sh"
cat > "$RFAIL" <<EOF
#!/usr/bin/env bash
echo restore-start >> "$LOG"
eval "\$(tmux show -gqv @resurrect-hook-pre-restore-all)"
exit 1
EOF
chmod +x "$STUB" "$RSTUB" "$RFAIL"
saves() { grep -c '^save' "$LOG"; }
restores() { grep -c '^restore-start' "$LOG"; }
reset() { : > "$LOG"; rm -f "$ROOT/overlaps" "$ROOT/started" "$ROOT/pause"; }
# No save started between a restore's start and end, and one came after the last restore.
saved_after_restore() {
  awk '/^restore-start/{r=1} /^restore-end/{r=0; e=1; a=0; next} /^save/{if (r) bad=1; if (e) a=1}
       END {exit !(e && a && !bad)}' "$LOG"
}
waitfor() { for _ in $(seq 100); do eval "$1" && return 0; sleep 0.1; done; return 1; }
# Set a server up the way tmux.conf and tmux-resurrect would: the two scripts, the save
# directory, and the restore hooks.
setup() {
  t "$1" set -g @resurrect-save-script-path "$STUB"
  t "$1" set -g @resurrect-restore-script-path "$RSTUB"
  t "$1" set -g @resurrect-dir "$RDIR"
  t "$1" set -g @resurrect-hook-pre-restore-all "bash '$SCRIPT' restore-begin \"\${TMUX%%,*}\""
  t "$1" set -g @resurrect-hook-post-restore-all "bash '$SCRIPT' restore-end \"\${TMUX%%,*}\""
}

fresh a; A="$S"
[ -S "$A" ] || { echo "FAIL tmux server did not start"; exit 1; }
setup "$A"

echo "== now =="
check "usage without a socket"            "run now >/dev/null 2>&1; [ \$? = 2 ]"
check "a socket that isn't there: nothing" "run now '$ROOT/none/default' && [ \"\$(saves)\" = 0 ]"
check "no save before the server is ready" "run now '$A' && [ \"\$(saves)\" = 0 ] && [ -z \"\$(t '$A' show -gqv @autosave-last)\" ]"
t "$A" set -g @autosave-ready 1
check "then a save"                       "run now '$A' && [ \"\$(saves)\" = 1 ]"
check "  quiet, to this server"           "[ \"\$(cat '$LOG')\" = 'save quiet $A' ]"
check "  and its time is kept"            "[ \$(( \$(date +%s) - \$(t '$A' show -gqv @autosave-last) )) -le 5 ]"
reset; t "$A" set -gu @resurrect-save-script-path
check "without resurrect, nothing"        "run now '$A' && [ \"\$(saves)\" = 0 ]"
t "$A" set -g @resurrect-save-script-path "$STUB"

reset; rm -rf "$RDIR"
run now "$A"; t "$A" new-window -d "sleep 3600"; run now "$A"; run now "$A"
check "saves one after another: 'last' still names a file" "[ \"\$(saves)\" = 3 ] && [ -e '$RDIR/last' ]"
check "  each in a second of its own"     "[ \"\$(ls '$RDIR' | grep -c '^tmux_resurrect_')\" = 2 ]"
if [ -x "$REAL_SAVE" ]; then
  reset; rm -rf "$RDIR"; t "$A" set -g @resurrect-save-script-path "$REAL_SAVE"
  run now "$A"; run now "$A"; run now "$A"
  check "with tmux-resurrect's own save, 'last' still names a file" "[ -e '$RDIR/last' ] && grep -q '^window' '$RDIR/last'"
  t "$A" set -g @resurrect-save-script-path "$STUB"
else
  echo "  skip tmux-resurrect is not installed, so its own save is not tried"
fi

reset; echo 2 > "$ROOT/pause"
run now "$A" & first=$!
waitfor "[ -e '$ROOT/started' ]"
check "a request during a save returns at once" "run now '$A' && [ \"\$(saves)\" = 1 ]"
wait "$first"
check "  and that save goes round once more" "[ \"\$(saves)\" = 2 ] && [ ! -e '$ROOT/overlaps' ]"
reset; echo 1 > "$ROOT/pause"
for _ in 1 2 3 4 5; do run now "$A" & done; wait
check "five at once never overlap"        "[ ! -e '$ROOT/overlaps' ] && [ \"\$(saves)\" -ge 1 ] && [ \"\$(saves)\" -le 5 ]"
reset
LOCK="$TMPDIR/tmux-autosave-$(id -u)-$(t "$A" display-message -p '#{pid}')"
# A process id that is no longer running.
sh -c 'exit 0' & DEAD=$!; wait "$DEAD"
mkdir "$LOCK"
check "a fresh lock held elsewhere: no save" "run now '$A' && [ \"\$(saves)\" = 0 ]"
touch -t 202001010000 "$LOCK"; echo 1 > "$ROOT/pause"
for _ in 1 2 3 4 5; do run now "$A" & done; wait
check "a lock left by a dead save is taken, by one at a time" "[ \"\$(saves)\" -ge 1 ] && [ ! -e '$ROOT/overlaps' ] && [ ! -e '$LOCK' ] && [ ! -e '$LOCK.take' ]"
reset; mkdir "$LOCK"; echo "$DEAD" > "$LOCK/pid"
check "a lock whose owner died is taken"  "run now '$A' && [ \"\$(saves)\" = 1 ] && [ ! -e '$LOCK' ]"
reset; mkdir "$LOCK"; echo "$$" > "$LOCK/pid"; touch -t 202001010000 "$LOCK"
check "an old lock whose owner lives is left alone" "run now '$A' && [ \"\$(saves)\" = 0 ] && [ \"\$(cat '$LOCK/pid')\" = '$$' ]"
rm -rf "$LOCK"
reset; mkdir "$LOCK" "$LOCK.take"; touch -t 202001010000 "$LOCK" "$LOCK.take"
run now "$A"; run now "$A"
check "a takeover lock left by a dead process is cleared" "[ \"\$(saves)\" = 1 ] && [ ! -e '$LOCK.take' ]"

EMPTY="$ROOT/save-empty.sh"
printf '#!/bin/sh\nd="$(tmux show -gqv @resurrect-dir)"; : > "$d/tmux_resurrect_empty.txt"; ln -fs tmux_resurrect_empty.txt "$d/last"\n' > "$EMPTY"
chmod +x "$EMPTY"; t "$A" set -g @resurrect-save-script-path "$EMPTY"; t "$A" set -gu @autosave-last
check "a save that leaves an empty file doesn't count" "run now '$A' && [ -z \"\$(t '$A' show -gqv @autosave-last)\" ]"
t "$A" set -g @resurrect-save-script-path "$STUB"; rm -f "$RDIR/tmux_resurrect_empty.txt"; run now "$A"

echo "== restores run by hand =="
reset
check "restore-begin holds saves back"    "run restore-begin '$A' && run now '$A' && [ \"\$(saves)\" = 0 ]"
check "  restore-end saves what waited"   "run restore-end '$A' && [ \"\$(saves)\" = 1 ] && [ -z \"\$(t '$A' show -gqv @autosave-restoring)\" ]"
# A process id that is no longer running.
reset; t "$A" set -g @autosave-restoring "$DEAD"
check "the mark of a restore that died is ignored" "run now '$A' && [ \"\$(saves)\" = 1 ]"
t "$A" set -gu @autosave-restoring
reset; echo 2 > "$ROOT/pause"
run now "$A" & first=$!
waitfor "[ -e '$ROOT/started' ]"
run restore-begin "$A"
check "restore-begin waits for a running save to finish" "[ ! -e '$ROOT/busy' ]"
wait "$first"; run restore-end "$A"
reset; t "$A" set-hook -g after-new-window "run -b \"bash '$SCRIPT' now '$A'\""
t "$A" run-shell "$RSTUB"
waitfor "saved_after_restore"
check "a restore's new window is saved only after it ends" "saved_after_restore"
t "$A" set-hook -gu after-new-window

echo "== status =="
reset; t "$A" set -gu @autosave-last
check "no save yet, in the first interval: quiet" "[ -z \"\$(run status '$A')\" ]"
run now "$A"
check "a recent save: quiet"              "[ -z \"\$(run status '$A')\" ]"
t "$A" set -g @autosave-last "$(( $(date +%s) - 3600 ))"
check "an hour old: a red warning"        "run status '$A' | grep -qF 'last save 60m ago'"
t "$A" set -g @autosave-last "$(( $(date +%s) - 1700 ))"
check "28 minutes: quiet"                 "[ -z \"\$(run status '$A')\" ]"
mv "$RDIR" "$RDIR.away"
check "'last' missing after a save: a red warning" "run status '$A' | grep -qF 'no saved sessions'"
mv "$RDIR.away" "$RDIR"
t "$A" set -gu @resurrect-save-script-path; t "$A" set -g @autosave-last 1
check "without resurrect: quiet"          "[ -z \"\$(run status '$A')\" ]"
t "$A" set -g @resurrect-save-script-path "$STUB"

echo "== another server =="
fresh o /dev/null other; O="$S"; setup "$O"; t "$O" set -g @autosave-ready 1; reset
check "a socket not named default: no save" "run now '$O' && [ \"\$(saves)\" = 0 ]"
t "$O" set -g @autosave-last 1
check "  no warning"                      "[ -z \"\$(run status '$O')\" ]"
check "  and no loop"                     "run start '$O' && [ -z \"\$(t '$O' show -gqv @autosave-loop)\" ]"

echo "== start =="
# A server that has just started, with a save to restore.
reset; [ -e "$RDIR/last" ] || { echo "FAIL no save to restore"; exit 1; }
fresh c; C="$S"; setup "$C"; t "$C" set -g @autosave-interval 1
t "$C" set-hook -g after-new-window "run -b \"bash '$SCRIPT' now '$C'\""
check "a save asked for before start waits" "run now '$C' && [ \"\$(saves)\" = 0 ]"
HOME="$H" TMUX= bash "$SCRIPT" start "$C" & loop=$!; LOOPS="$LOOPS $loop"
waitfor "[ \"\$(saves)\" -ge 3 ]"
check "start restores the last save once" "[ \"\$(restores)\" = 1 ] && t '$C' list-windows -F '#W' | grep -qx restored"
check "  saves only after the restore"    "saved_after_restore"
check "  marks the server ready"          "[ \"\$(t '$C' show -gqv @autosave-ready)\" = 1 ]"
check "  and saves on its interval"       "[ \"\$(saves)\" -ge 3 ]"
check "  and records itself"              "[ \"\$(t '$C' show -gqv @autosave-loop)\" = '$loop' ]"
HOME="$H" TMUX= bash "$SCRIPT" start "$C" & second=$!; LOOPS="$LOOPS $second"
waitfor "! kill -0 '$second' 2>/dev/null"
check "a second start exits at once, without a restore" "! kill -0 '$second' 2>/dev/null && [ \"\$(t '$C' show -gqv @autosave-loop)\" = '$loop' ] && [ \"\$(restores)\" = 1 ]"
t "$C" kill-server
waitfor "! kill -0 '$loop' 2>/dev/null"
check "the loop ends with the server"     "! kill -0 '$loop' 2>/dev/null"

reset; fresh d; D="$S"; setup "$D"; t "$D" set -g @autosave-restore off
HOME="$H" TMUX= bash "$SCRIPT" start "$D" & LOOPS="$LOOPS $!"
waitfor "[ -n \"\$(t '$D' show -gqv @autosave-ready)\" ]"
check "@autosave-restore off: no restore" "[ \"\$(t '$D' show -gqv @autosave-ready)\" = 1 ] && [ \"\$(restores)\" = 0 ]"
t "$D" kill-server

reset; fresh e; E="$S"; setup "$E"; t "$E" set -g @resurrect-dir "$ROOT/empty"
HOME="$H" TMUX= bash "$SCRIPT" start "$E" & LOOPS="$LOOPS $!"
waitfor "[ -n \"\$(t '$E' show -gqv @autosave-ready)\" ]"
check "nothing saved yet: no restore, ready at once" "[ \"\$(t '$E' show -gqv @autosave-ready)\" = 1 ] && [ \"\$(restores)\" = 0 ]"
t "$E" kill-server

reset; fresh f; F="$S"; setup "$F"; t "$F" set -g @resurrect-restore-script-path "$RFAIL"
HOME="$H" TMUX= bash "$SCRIPT" start "$F" & LOOPS="$LOOPS $!"
waitfor "[ -n \"\$(t '$F' show -gqv @autosave-failed)\" ]"
check "a failed startup restore leaves saves off" "[ \"\$(t '$F' show -gqv @autosave-failed)\" = 1 ] && [ -z \"\$(t '$F' show -gqv @autosave-ready)\" ] && run now '$F' && [ \"\$(saves)\" = 0 ]"
check "  and the status line says so"     "run status '$F' | grep -qF 'restore failed'"
check "  until a restore by hand ends"    "run restore-end '$F' && [ \"\$(saves)\" = 1 ] && [ -z \"\$(t '$F' show -gqv @autosave-failed)\" ] && [ -z \"\$(run status '$F')\" ]"
t "$F" kill-server

reset; fresh h; HS="$S"; setup "$HS"; t "$HS" set -g @autosave-starting "$DEAD"
run start "$HS" &
waitfor "[ -n \"\$(t '$HS' show -gqv @autosave-failed)\" ]"
check "a loop that died during the startup restore: saves stay off" "[ \"\$(t '$HS' show -gqv @autosave-failed)\" = 1 ] && [ -z \"\$(t '$HS' show -gqv @autosave-ready)\" ] && [ \"\$(restores)\" = 0 ]"
t "$HS" kill-server

reset; fresh g; G="$S"; setup "$G"
for _ in 1 2 3; do HOME="$H" TMUX= bash "$SCRIPT" start "$G" & LOOPS="$LOOPS $!"; done
waitfor "[ -n \"\$(t '$G' show -gqv @autosave-ready)\" ]"; sleep 1
check "three starts at once restore once" "[ \"\$(restores)\" = 1 ]"
t "$G" kill-server

echo "== the sample tmux.conf =="
# The config at the temporary HOME, with this script installed where setup.sh puts it and a tpm
# that sets the options tmux-resurrect would, pointing at the stubs.
mkdir -p "$H/.local/bin" "$H/.tmux/plugins/tpm"
ln -s "$SCRIPT" "$H/.local/bin/tmux-autosave"
cat > "$H/.tmux/plugins/tpm/tpm" <<EOF
#!/bin/sh
tmux set -g @resurrect-save-script-path "$STUB"
tmux set -g @resurrect-restore-script-path "$RSTUB"
EOF
chmod +x "$H/.tmux/plugins/tpm/tpm"
# A machine's local.conf that names the save folder only after a slow command: the restore must
# still look there.
mkdir -p "$H/.config/tmux"
printf "run 'sleep 2'\nset -g @resurrect-dir '%s'\n" "$RDIR" > "$H/.config/tmux/local.conf"
reset
fresh b "$DOTFILES/tmux/tmux.conf"; B="$S"
check "the config loads"                  "[ -S '$B' ]"
check "continuum is gone"                 "! grep -q continuum '$DOTFILES/tmux/tmux.conf' && [ -z \"\$(t '$B' show -gqv @continuum-restore)\" ]"
check "status-right asks for the warning" "t '$B' show -gv status-right | grep -qF 'tmux-autosave status #{q:socket_path}'"
for h in after-new-window after-split-window after-new-session after-rename-window after-rename-session; do
  check "$h saves"                        "t '$B' show-hooks -g $h | grep -qF 'tmux-autosave now #{q:socket_path}'"
done
waitfor "saved_after_restore"
check "the server restores the last save as it starts, from local.conf's save folder" "[ \"\$(restores)\" = 1 ] && t '$B' list-windows -F '#W' | grep -qx restored"
check "  and saves only after the restore" "saved_after_restore"
BLOOP="$(t "$B" show -gqv @autosave-loop)"; LOOPS="$LOOPS $BLOOP"
check "loading it starts the loop"        "[ -n '$BLOOP' ] && kill -0 '$BLOOP' 2>/dev/null"
check "a reload starts no second loop and no restore" "t '$B' source-file '$DOTFILES/tmux/tmux.conf' >/dev/null 2>&1 && sleep 1 && [ \"\$(t '$B' show -gqv @autosave-loop)\" = '$BLOOP' ] && kill -0 '$BLOOP' && [ \"\$(restores)\" = 1 ]"
reset
t "$B" new-window -d "sleep 3600"
waitfor "[ \"\$(saves)\" -ge 1 ]"
check "a new window saves at once"        "[ \"\$(saves)\" -ge 1 ] && grep -qF 'save quiet $B' '$LOG'"
reset
t "$B" run-shell "$RSTUB"
waitfor "saved_after_restore"
check "a restore run by hand saves only after it ends" "saved_after_restore"
# prefix + Ctrl-s, pressed through a client in control mode. send-keys -K needs tmux 3.4.
reset
( sleep 5 ) | t "$B" -C attach >/dev/null 2>&1 &
waitfor "[ -n \"\$(t '$B' list-clients -F '#{client_name}')\" ]"
CLIENT="$(t "$B" list-clients -F '#{client_name}' | head -1)"
if [ -n "$CLIENT" ] && t "$B" send-keys -K -c "$CLIENT" C-b C-s 2>/dev/null; then
  waitfor "[ \"\$(saves)\" -ge 1 ]"
  check "prefix + Ctrl-s saves through tmux-autosave" "grep -qF 'save quiet $B' '$LOG'"
else
  echo "  skip this tmux can't send keys to a client, so prefix + Ctrl-s is not tried"
fi
rm "$H/.local/bin/tmux-autosave"
check "without the script it still loads" "t '$B' source-file '$DOTFILES/tmux/tmux.conf'"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
