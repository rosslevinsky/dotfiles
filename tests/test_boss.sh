#!/usr/bin/env bash
#
# bin/boss against a stub claude, which records the folder it ran in and its arguments, one a
# line (printf, since echo would swallow -n). Nothing real starts.

set -uo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$DOTFILES/bin/boss"
PASS=0; FAIL=0
check(){ if eval "$2"; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; fi; }

ROOT="$(mktemp -d)"
trap 'rm -rf "$ROOT"' EXIT
H="$ROOT/home"; mkdir -p "$H/.claude/skills/boss" "$ROOT/bin" "$ROOT/elsewhere/skills/boss" "$ROOT/work"
echo "You are the boss." > "$H/.claude/skills/boss/role.md"
echo "You are the boss." > "$ROOT/elsewhere/skills/boss/role.md"
cat > "$ROOT/bin/claude" <<STUB
#!/bin/sh
{ pwd; printf "%s\\n" "\$@"; } > "$ROOT/ran"
STUB
chmod +x "$ROOT/bin/claude"

# $@ = extra environment. Runs boss from $ROOT/work; records its exit code, stderr and what ran.
boss() {
  rm -f "$ROOT/ran"
  (cd "$ROOT/work" && env -u CLAUDE_SKILLS_DIR HOME="$H" PATH="$ROOT/bin:$PATH" "$@" bash "$SCRIPT") 2>"$ROOT/err"
  RC=$?
}
ran() { printf '%s\n' "$@" | cmp -s - "$ROOT/ran"; }

boss
check "it starts claude in your home folder, named boss, with the role and /boss" \
  "[ $RC -eq 0 ] && ran '$H' -n boss --append-system-prompt-file '$H/.claude/skills/boss/role.md' /boss"
boss CLAUDE_SKILLS_DIR="$ROOT/elsewhere/skills"
check "CLAUDE_SKILLS_DIR names another skills folder" \
  "[ $RC -eq 0 ] && ran '$H' -n boss --append-system-prompt-file '$ROOT/elsewhere/skills/boss/role.md' /boss"
boss CLAUDE_SKILLS_DIR="../elsewhere/skills"
check "  a relative one is made absolute from where you ran it" \
  "[ $RC -eq 0 ] && ran '$H' -n boss --append-system-prompt-file '$ROOT/work/../elsewhere/skills/boss/role.md' /boss"
boss CLAUDE_SKILLS_DIR="$ROOT/none"
check "without the skill, it exits 1 and starts nothing" "[ $RC -eq 1 ] && [ ! -e '$ROOT/ran' ]"
check "  and says so in one line, naming the file" \
  "[ \$(wc -l < '$ROOT/err') -eq 1 ] && grep -q \"boss skill isn't installed: $ROOT/none/boss/role.md is missing\" '$ROOT/err'"

echo; echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
