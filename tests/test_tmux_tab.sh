#!/usr/bin/env bash
#
# The tab-color hook, claude/hooks/tmux-tab.sh, fed the JSON each Claude Code or Codex event
# sends. A hook only fires inside a session, so the script is run directly here, against a tmux
# server of its own on a private socket: no running session is touched.
#
# Needs tmux. Without it the suite skips, except in CI, where it fails: CI installs tmux, so a
# skip there would mean the checks never ran.

set -uo pipefail

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$DOTFILES/claude/hooks/tmux-tab.sh"
SETTINGS="$DOTFILES/claude/settings.json"
CODEX_HOOKS="$DOTFILES/codex/hooks.json"
PASS=0; FAIL=0
check(){ if eval "$2"; then PASS=$((PASS+1)); printf '  ok   %s\n' "$1"; else FAIL=$((FAIL+1)); printf '  FAIL %s\n' "$1"; fi; }

if ! command -v tmux >/dev/null 2>&1; then
  if [ -n "${CI:-}" ]; then echo "FAIL tmux is not installed"; exit 1; fi
  echo "skip: tmux is not installed"; exit 0
fi

RED='bg=red,fg=white,bold'; YELLOW='bg=yellow,fg=black'
GREEN='bg=colour28,fg=white'; BLUE='bg=colour25,fg=white'

ROOT="$(mktemp -d)"
S="tt-$$"
C="tc-$$"
trap 'tmux -L "$S" kill-server 2>/dev/null; tmux -L "$C" kill-server 2>/dev/null; rm -rf "$ROOT"' EXIT
tmux -L "$S" -f /dev/null new-session -d -s t -x 80 -y 20 || { echo "FAIL tmux server did not start"; exit 1; }
PANE="$(tmux -L "$S" display-message -p -t t '#{pane_id}')"
SOCK="$(tmux -L "$S" display-message -p -t t '#{socket_path}')"
[ -n "$PANE" ] && [ -S "$SOCK" ] || { echo "FAIL no pane or socket"; exit 1; }
# The script reaches the server through $TMUX, as it does inside a session.
TMUXV="$SOCK,0,0"

# A window option's value, or UNSET when it has none. A failed tmux call prints ERROR, so a
# broken server can't pass for an unset option.
opt() {
  local out
  out="$(tmux -L "$S" show-options -wq -t "$PANE" "$1" 2>&1)" || { echo ERROR; return; }
  case $out in
    "") echo UNSET ;;
    "$1 ''") echo "" ;;
    "$1 "*) out="${out#"$1" }"; out="${out#\"}"; echo "${out%\"}" ;;
    *) echo ERROR ;;
  esac
}
# $1 = the style before the event, "" for none; $2 = who has a prompt open: a subagent's ID, @
# for the session, or "" for nobody, except that a red tab with "" is the session's; $3 = 1 for
# an open Codex question. The color letter follows the style, and a recorded color is cleared.
prep() {
  local l=""
  case $1 in "$RED") l=r ;; "$YELLOW") l=y ;; "$GREEN") l=g ;; "$BLUE") l=b ;; esac
  if [ -n "$l" ]; then tmux -L "$S" set-option -w -t "$PANE" @cc_c "$l"
  else tmux -L "$S" set-option -wu -t "$PANE" @cc_c; fi
  tmux -L "$S" set-option -wu -t "$PANE" @cc_done
  if [ -n "${3:-}" ]; then tmux -L "$S" set-option -w -t "$PANE" @cc_q 1
  else tmux -L "$S" set-option -wu -t "$PANE" @cc_q; fi
  if [ -n "$1" ]; then tmux -L "$S" set-option -w -t "$PANE" window-status-style "$1"
  else tmux -L "$S" set-option -wu -t "$PANE" window-status-style; fi
  local h="$2"; [ -n "$h" ] || [ "$l" != r ] || h=@
  if [ -n "$h" ]; then tmux -L "$S" set-option -w -t "$PANE" @cc_wait " $h "
  else tmux -L "$S" set-option -wu -t "$PANE" @cc_wait; fi
}
# No recorded color: unset, or the empty value a cleared one leaves, which the script reads alike.
no_done() { case "$(opt @cc_done)" in UNSET|"") return 0 ;; esac; return 1; }
# Who has a prompt open, as words: "a1 @", or none.
holders() {
  local v; v="$(opt @cc_wait)"
  case $v in ERROR) echo ERROR; return ;; UNSET) v="" ;; esac
  set -- $v; [ $# -gt 0 ] && echo "$*" || echo none
}
# $1 = the argument, $2 = the event's JSON. Records its stdout, stderr and exit code.
hook() {
  printf '%s' "$2" | TMUX="$TMUXV" TMUX_PANE="$PANE" TMUX_TAB_SKIP_OWNER=1 CLAUDE_CODE_ENTRYPOINT="${ENTRY-cli}" bash "$SCRIPT" "$1" >"$ROOT/out" 2>&1
  echo "rc=$?" >> "$ROOT/out"
}
quiet() { [ "$(cat "$ROOT/out")" = "rc=0" ]; }
# $1 = argument, $2 = JSON, $3 = style expected after, $4 = style before, $5 = holder before,
# $6 = 1 for an open question before.
is() { prep "${4:-}" "${5:-}" "${6:-}"; hook "$1" "$2"; quiet && [ "$(opt window-status-style)" = "$3" ]; }
stop() { jq -nc --arg m "$1" '{hook_event_name:"Stop", last_assistant_message:$m}'; }
# A Stop with one background shell still running, as Claude Code sends it.
bgstop() { jq -nc --arg m "$1" '{hook_event_name:"Stop", last_assistant_message:$m,
  background_tasks:[{id:"b1", type:"shell", status:"running", description:"sleep", command:"sleep 45"}]}'; }
tool() { jq -nc --arg a "$1" '{hook_event_name:"PostToolUse", agent_id:$a}'; }

echo "== each event sets its color, prints nothing and exits 0 =="
check "ask is red"                       "is ask '{}' '$RED'"
check "a permission notice is red"       "is notify '{\"notification_type\":\"permission_prompt\"}' '$RED'"
check "an MCP form notice is red"        "is notify '{\"notification_type\":\"elicitation_dialog\"}' '$RED'"
check "a notice keeps a subagent's red"  "is notify '{\"notification_type\":\"permission_prompt\"}' '$RED' '$RED' a1 && [ \"\$(holders)\" = a1 ]"
check "  so the subagent's end still clears it" \
                                         "is notify '{\"notification_type\":\"permission_prompt\"}' '$RED' '$RED' a1 && hook work '{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"a1\"}' && quiet && [ \"\$(opt window-status-style)\" = '$BLUE' ]"
check "a notice keeps an open question"  "is notify '{\"notification_type\":\"permission_prompt\"}' '$RED' '$RED' '' 1 && [ \"\$(opt @cc_q)\" = 1 ]"
check "a notice on a blue tab is red"    "is notify '{\"notification_type\":\"elicitation_url_dialog\"}' '$RED' '$BLUE' && [ \"\$(holders)\" = @ ]"
check "an idle notice changes nothing"   "is notify '{\"notification_type\":\"idle_prompt\"}' '$GREEN' '$GREEN'"
check "a notice with no type, nothing"   "is notify '{}' UNSET"
check "a tool call is blue"              "is work \"\$(tool '')\" '$BLUE' '$GREEN'"
check "a prompt is blue"                 "is work '{\"hook_event_name\":\"UserPromptSubmit\"}' '$BLUE' '$GREEN'"
check "fail is yellow"                   "is fail '{\"error\":\"rate_limit\"}' '$YELLOW'"
check "clear unsets the style"           "is clear '{}' UNSET '$GREEN'"
check "clear unsets the holder"          "is clear '{}' UNSET '$RED' a1 && [ \"\$(holders)\" = none ]"
check "an unknown argument, nothing"     "is bogus '{}' UNSET"
check "no argument, nothing"             "is '' '{}' UNSET"
check "input that isn't JSON, nothing"   "is notify 'not json' UNSET"

echo "== a red tab turns blue only on a tool call from whoever raised it =="
check "a subagent's prompt records it"   "is ask '{\"agent_id\":\"a1\"}' '$RED' && [ \"\$(holders)\" = a1 ]"
check "the session's prompt joins a subagent's" "is ask '{}' '$RED' '' a1 && [ \"\$(holders)\" = 'a1 @' ]"
check "  and a second subagent's"        "is ask '{\"agent_id\":\"a2\"}' '$RED' '' a1 && [ \"\$(holders)\" = 'a1 a2' ]"
check "  and the same one twice is listed once" \
                                         "is ask '{\"agent_id\":\"a1\"}' '$RED' '' a1 && [ \"\$(holders)\" = a1 ]"
two() { prep "$RED" a1; hook ask '{"agent_id":"a2"}'; }
check "two open prompts: one answered stays red" \
                                         "two && hook work \"\$(tool a2)\" && quiet && [ \"\$(opt window-status-style)\" = '$RED' ] && [ \"\$(holders)\" = a1 ]"
check "  and both answered is blue"      "two && hook work \"\$(tool a2)\" && hook work \"\$(tool a1)\" && quiet && [ \"\$(opt window-status-style)\" = '$BLUE' ] && [ \"\$(holders)\" = none ]"
check "  a turn ending between them shows its color" \
                                         "two && hook done \"\$(stop Done.)\" && hook work \"\$(tool a2)\" && hook work '{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"a1\"}' && quiet && [ \"\$(opt window-status-style)\" = '$GREEN' ]"
check "the session's and a subagent's: the session's answer leaves red" \
                                         "prep '$RED' a1; hook ask '{}' && hook work \"\$(tool '')\" && quiet && [ \"\$(opt window-status-style)\" = '$RED' ] && [ \"\$(holders)\" = a1 ]"
check "the session's turn end closes its own prompt" \
                                         "is done \"\$(stop 'Skipped it.')\" '$GREEN' '$RED' @ && [ \"\$(holders)\" = none ]"
check "  but not a subagent's beside it" "prep '$RED' a1; hook ask '{}' && hook done \"\$(stop Done.)\" && quiet && [ \"\$(opt window-status-style)\" = '$RED' ] && [ \"\$(holders)\" = a1 ] && [ \"\$(opt @cc_done)\" = g ]"
check "checks read the letter, not the style's text" \
                                         "prep 'fg=white,bg=colour28' ''; tmux -L '$S' set-option -w -t '$PANE' @cc_c g; hook ask '{\"agent_id\":\"a1\"}' && [ \"\$(opt @cc_done)\" = g ]"
check "  a notice on red text in another order changes nothing" \
                                         "prep 'fg=white,bg=red,bold' a1; tmux -L '$S' set-option -w -t '$PANE' @cc_c r; hook notify '{\"notification_type\":\"permission_prompt\"}' && [ \"\$(holders)\" = a1 ]"
check "the subagent's own call: blue"    "is work \"\$(tool a1)\" '$BLUE' '$RED' a1 && [ \"\$(holders)\" = none ]"
check "another subagent's call: red"     "is work \"\$(tool a2)\" '$RED' '$RED' a1"
check "the session's call: still red"    "is work \"\$(tool '')\" '$RED' '$RED' a1"
check "the session's own red: blue"      "is work \"\$(tool '')\" '$BLUE' '$RED'"
check "a subagent can't clear the session's red" \
                                         "is work \"\$(tool a1)\" '$RED' '$RED'"
check "a prompt clears the session's red" "is work '{\"hook_event_name\":\"UserPromptSubmit\"}' '$BLUE' '$RED' @ && [ \"\$(holders)\" = none ]"
RELAY="$(jq -nc '{hook_event_name:"UserPromptSubmit", prompt:"<agent-message from=\"a2\">\n[Subagent hand-back] done"}')"
NOTE="$(jq -nc '{hook_event_name:"UserPromptSubmit", prompt:"<task-notification>\n<task-id>a2</task-id>"}')"
check "a prompt you type clears a subagent's red too" \
                                         "is work '{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"go on\"}' '$BLUE' '$RED' a1 && [ \"\$(holders)\" = none ]"
check "  as does one that only mentions a relay" \
                                         "is work '{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"see <agent-message x\"}' '$BLUE' '$RED' a1"
check "a relayed result keeps a subagent's open prompt" \
                                         "is work \"\$RELAY\" '$RED' '$RED' a1 && [ \"\$(holders)\" = a1 ] && [ \"\$(opt @cc_c)\" = r ]"
check "  as does a task notice"          "is work \"\$NOTE\" '$RED' '$RED' a1 && [ \"\$(holders)\" = a1 ]"
check "  but clears the session's"       "is work \"\$RELAY\" '$BLUE' '$RED' @ && [ \"\$(holders)\" = none ]"
check "  and the subagent's answer then clears it" \
                                         "is work \"\$RELAY\" '$RED' '$RED' a1 && hook work \"\$(tool a1)\" && quiet && [ \"\$(opt window-status-style)\" = '$BLUE' ]"
check "a subagent leaves green"          "is work \"\$(tool a1)\" '$GREEN' '$GREEN'"
check "a subagent leaves yellow"         "is work \"\$(tool a1)\" '$YELLOW' '$YELLOW'"
check "an ID can't inject a command"     "is work \"\$(tool \"x' ; kill-server ; '\")\" '$GREEN' '$GREEN' && tmux -L '$S' has-session -t t"
check "the subagent's end clears its red" "is work '{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"a1\"}' '$BLUE' '$RED' a1"
check "another subagent's end: still red" "is work '{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"a2\"}' '$RED' '$RED' a1"
check "a subagent's end leaves green"    "is work '{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"a1\"}' '$GREEN' '$GREEN'"
check "the end of a turn keeps a subagent's red" \
                                         "is done \"\$(stop Done.)\" '$RED' '$RED' a1 && [ \"\$(holders)\" = a1 ]"
check "  and records the turn's color"    "is done \"\$(stop Done.)\" '$RED' '$RED' a1 && [ \"\$(opt @cc_done)\" = g ]"
check "  then the subagent's end shows it" \
                                         "is done \"\$(stop Done.)\" '$RED' '$RED' a1 && hook work '{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"a1\"}' && quiet && [ \"\$(opt window-status-style)\" = '$GREEN' ] && no_done && [ \"\$(holders)\" = none ]"
check "  as does its own tool call, for a question" \
                                         "is done \"\$(stop Which?)\" '$RED' '$RED' a1 && hook work \"\$(tool a1)\" && quiet && [ \"\$(opt window-status-style)\" = '$YELLOW' ]"
check "a subagent's red over green records it" \
                                         "is ask '{\"agent_id\":\"a1\"}' '$RED' '$GREEN' && [ \"\$(opt @cc_done)\" = g ] && hook work '{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"a1\"}' && quiet && [ \"\$(opt window-status-style)\" = '$GREEN' ]"
check "  and over yellow"                "is ask '{\"agent_id\":\"a1\"}' '$RED' '$YELLOW' && [ \"\$(opt @cc_done)\" = y ]"
check "  but not over blue"              "is ask '{\"agent_id\":\"a1\"}' '$RED' '$BLUE' && no_done && hook work '{\"hook_event_name\":\"SubagentStop\",\"agent_id\":\"a1\"}' && quiet && [ \"\$(opt window-status-style)\" = '$BLUE' ]"
check "  and keeps a color already recorded" \
                                         "is done \"\$(stop Done.)\" '$RED' '$RED' a1 && hook ask '{\"agent_id\":\"a2\"}' && quiet && [ \"\$(opt @cc_done)\" = g ]"
check "the session's red over green records nothing" \
                                         "is ask '{}' '$RED' '$GREEN' && no_done"
check "  but not another subagent's call" \
                                         "is done \"\$(stop Done.)\" '$RED' '$RED' a1 && hook work \"\$(tool a2)\" && quiet && [ \"\$(opt window-status-style)\" = '$RED' ] && [ \"\$(opt @cc_done)\" = g ]"
check "  and a relayed result drops the recorded color" \
                                         "is done \"\$(stop Done.)\" '$RED' '$RED' a1 && hook work \"\$RELAY\" && hook work \"\$(tool a1)\" && quiet && [ \"\$(opt window-status-style)\" = '$BLUE' ] && no_done"
check "the end of a turn paints the session's own red" \
                                         "is done \"\$(stop Done.)\" '$GREEN' '$RED'"

echo "== the end of a turn: yellow for a question, blue while work runs, green otherwise =="
done_is() { is done "$(stop "$1")" "$2"; }
check "a question"                       "done_is 'Should I merge it?' '$YELLOW'"
check "no question"                      "done_is 'Merged and pushed.' '$GREEN'"
check "a question in the second to last paragraph" \
                                         "done_is \$'Which one?\n\nThe rest is done.' '$YELLOW'"
check "a question three paragraphs back" "done_is \$'Which one?\n\nDone.\n\nAll green.' '$GREEN'"
check "blank lines with spaces split paragraphs" \
                                         "done_is \$'Why?\n  \nDone.\n \t\nAll green.' '$GREEN'"
check "CRLF line endings"                "done_is \$'Why?\r\n\r\nDone.\r\n\r\nAll green.' '$GREEN'"
check "a URL's query string"             "done_is 'See https://x.example/a?b=1 for it.' '$GREEN'"
check "a URL then a real question"       "done_is 'Is https://x.example/a?b=1 right?' '$YELLOW'"
check "inline code"                      "done_is 'Run \`ls -d ?\` again.' '$GREEN'"
check "a fenced block"                   "done_is \$'Done:\n\n\`\`\`sh\nls ?\n\n[ -f x ] || echo why?\n\`\`\`\nAll set.' '$GREEN'"
check "a tilde fence"                    "done_is \$'Done.\n\n~~~sh\necho why?\n~~~\nAll set.' '$GREEN'"
check "a longer fence holding a short one" \
                                         "done_is \$'Done.\n\n\`\`\`\`\n\`\`\`\nwhy?\n\`\`\`\n\`\`\`\`\nAll set.' '$GREEN'"
check "inline triple backticks aren't a fence" \
                                         "done_is \$'Done.\n\n\`\`\`inline\`\`\`\n\nShip it?' '$YELLOW'"
check "a mixed line doesn't close a tilde fence" \
                                         "done_is \$'Done.\n\n~~~\n~~~\`\nwhy?\n~~~\nAll set.' '$GREEN'"
check "a mixed line doesn't close a backtick fence" \
                                         "done_is \$'Done.\n\n\`\`\`\n\`\`\`~\nwhy?\n\`\`\`\nAll set.' '$GREEN'"
check "a backtick line inside a tilde fence" \
                                         "done_is \$'Done.\n\n~~~\n\`\`\`\n~~~\n\nShip it?' '$YELLOW'"
check "a tilde line inside a backtick fence" \
                                         "done_is \$'Done.\n\n\`\`\`\n~~~\n\`\`\`\n\nShip it?' '$YELLOW'"
check "a shorter run doesn't close a fence" \
                                         "done_is \$'Done.\n\n\`\`\`\`\n\`\`\`\nwhy?\n\`\`\`\`\nAll set.' '$GREEN'"
check "a closing run may be longer"      "done_is \$'\`\`\`\nwhy?\n\`\`\`\`\`\n\nShip it?' '$YELLOW'"
check "a question after a fenced block"  "done_is \$'\`\`\`\nls ?\n\`\`\`\n\nShip it?' '$YELLOW'"
check "an unclosed fence runs to the end" "done_is \$'Done.\n\n\`\`\`\nls ?' '$GREEN'"
check "an empty message is yellow"       "is done '{\"hook_event_name\":\"Stop\"}' '$YELLOW'"
check "a non-string message is yellow"   "is done '{\"last_assistant_message\":42}' '$YELLOW'"
NUL="$(jq -nc '{hook_event_name:"Stop", last_assistant_message:"Done.\u0000"}')"
check "the NUL input really holds a NUL"  "[ \"\$(printf '%s' \"\$NUL\" | jq -r '.last_assistant_message | explode | last')\" = 0 ]"
check "a NUL in the message is quiet"    "is done \"\$NUL\" '$GREEN'"
check "non-ASCII text"                   "done_is 'Fertig — ça va?' '$YELLOW'"
check "background work running is blue"  "is done \"\$(bgstop Started.)\" '$BLUE' '$BLUE' && [ \"\$(opt @cc_c)\" = b ]"
check "  over a green tab"               "is done \"\$(bgstop Started.)\" '$BLUE' '$GREEN'"
check "  and with an empty message"      "is done \"\$(bgstop '')\" '$BLUE'"
check "  but a question is still yellow" "is done \"\$(bgstop 'Should I merge it?')\" '$YELLOW'"
check "an empty list is green"           "is done '{\"hook_event_name\":\"Stop\",\"last_assistant_message\":\"Done.\",\"background_tasks\":[]}' '$GREEN'"
# An artifact's live-update watch, as Claude Code lists it, and a monitor that does finish.
AW='{"id":"m1","type":"monitor","status":"running","description":"live updates for artifact https://x.example/artifact/x (auto-armed on publish)"}'
MON='{"id":"m2","type":"monitor","status":"running","description":"watch CI run 42"}'
SH='{"id":"b1","type":"shell","status":"running","description":"sleep","command":"sleep 45"}'
# $1 = the message, $2 = background_tasks as JSON, $3 = style expected after, $4 = style before.
tasks_is() { is done "$(jq -nc --arg m "$1" --argjson t "$2" \
  '{hook_event_name:"Stop", last_assistant_message:$m, background_tasks:$t}')" "$3" "$4"; }
check "only artifact watches are green"  'tasks_is Done. "[$AW,$AW]" "$GREEN" "$BLUE" && [ "$(opt @cc_c)" = g ]'
check "  or yellow for a question"       'tasks_is "Ship it?" "[$AW]" "$YELLOW" "$BLUE"'
check "  but with a shell, blue"         'tasks_is Done. "[$AW,$SH]" "$BLUE" "$GREEN"'
check "any other monitor is blue"        'tasks_is Done. "[$MON]" "$BLUE" "$GREEN"'
check "a list that isn't one is green"   'tasks_is Done. "\"x\"" "$GREEN" "$BLUE"'
check "  entries that aren't objects count" 'tasks_is Done. "[\"x\",1]" "$BLUE" "$GREEN"'
check "under a subagent's red, blue is recorded" \
                                         "is done \"\$(bgstop Started.)\" '$RED' '$RED' a1 && [ \"\$(opt @cc_done)\" = b ] && hook work \"\$(tool a1)\" && quiet && [ \"\$(opt window-status-style)\" = '$BLUE' ] && [ \"\$(opt @cc_c)\" = b ]"
check "the report turn's end is green"   "is done \"\$(bgstop Started.)\" '$BLUE' && hook work '{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"<task-notification>\\n<task-id>b1</task-id>\"}' && hook done '{\"hook_event_name\":\"Stop\",\"last_assistant_message\":\"Done.\",\"background_tasks\":[]}' && quiet && [ \"\$(opt window-status-style)\" = '$GREEN' ]"

echo "== a session's start: green, or on a resume the color of its last reply =="
# $1 = the source, $2 = the transcript's path. Prints the SessionStart event.
sstart() { jq -nc --arg s "$1" --arg t "${2:-}" '{hook_event_name:"SessionStart", source:$s, transcript_path:$t}'; }
# Claude Code's and Codex's transcript lines for an assistant reply.
# $2 = the reply's message id; Claude Code writes one line per block, each with the reply's id.
cc_line() { jq -nc --arg m "$1" --arg i "${2:-msg_$RANDOM}" '{type:"assistant", message:{id:$i, role:"assistant", content:[{type:"text", text:$m}]}}'; }
cx_line() { jq -nc --arg m "$1" '{type:"response_item", payload:{type:"message", role:"assistant", content:[{type:"output_text", text:$m}]}}'; }
TR="$ROOT/transcript.jsonl"
check "a new session is green"           "is start \"\$(sstart startup)\" '$GREEN' && [ \"\$(opt @cc_c)\" = g ]"
check "  over a red tab, and clears it"  "is start \"\$(sstart startup)\" '$GREEN' '$RED' a1 1 && [ \"\$(holders)\" = none ] && [ \"\$(opt @cc_q)\" = UNSET ]"
check "/clear is green"                  "is start \"\$(sstart clear)\" '$GREEN' '$YELLOW'"
check "a new session ignores a transcript" \
                                         "cc_line 'Which one?' > '$TR' && is start \"\$(sstart startup '$TR')\" '$GREEN'"
check "a resume ending on a question is yellow" \
                                         "{ cc_line 'Done.'; cc_line 'Which one?'; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW' && [ \"\$(opt @cc_c)\" = y ]"
check "a resume ending without one is green" \
                                         "{ cc_line 'Which one?'; cc_line 'Done.'; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$GREEN'"
check "  the last reply counts, past tool lines" \
                                         "{ cc_line 'Which one?'; echo '{\"type\":\"user\"}'; echo '{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\"}]}}'; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  a question in code is green"    "cc_line \$'Run:\n\n\`\`\`\nls ?\n\`\`\`' > '$TR' && is start \"\$(sstart resume '$TR')\" '$GREEN'"
check "a Codex resume ending on a question is yellow" \
                                         "cx_line 'Ship it?' > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "a Codex fork is read too"         "cx_line 'Ship it?' > '$TR' && is start \"\$(sstart fork '$TR')\" '$YELLOW'"
check "a broken line is skipped"         "{ cc_line 'Which one?'; echo '{not json'; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "a missing transcript is green"    "is start \"\$(sstart resume '$ROOT/none.jsonl')\" '$GREEN'"
check "a transcript with no reply is green" \
                                         "echo '{\"type\":\"user\"}' > '$TR' && is start \"\$(sstart resume '$TR')\" '$GREEN'"
check "every text block of the last reply counts" \
                                         "{ cc_line 'Done.' m1; cc_line \$'Which one?\n\n' m2; cc_line 'Everything else is complete.' m2; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  in Codex too"                   "jq -nc '{type:\"response_item\",payload:{type:\"message\",role:\"assistant\",content:[{type:\"output_text\",text:\"Which one?\\n\\n\"},{type:\"output_text\",text:\"Everything else is complete.\"}]}}' > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  but not an earlier reply's"     "{ cc_line 'Which one?' m1; cc_line 'Done.' m2; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$GREEN'"
check "a reply before 3000 other lines counts" \
                                         "{ cc_line 'Which one?'; for i in \$(seq 1 3000); do echo '{\"type\":\"progress\"}'; done; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "a line of another shape is skipped alone" \
                                         "{ echo '{\"type\":\"response_item\",\"payload\":\"legacy\",\"role\":\"assistant\"}'; cx_line 'Ship it?'; echo '{\"type\":\"assistant\",\"message\":\"odd\"}'; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  past 60 tool calls after it"     "{ cc_line 'Which one?'; for i in \$(seq 1 60); do echo '{\"type\":\"assistant\",\"message\":{\"id\":\"t'\$i'\",\"content\":[{\"type\":\"tool_use\",\"input\":{}}]}}'; done; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  a reply of 60 blocks, read whole" "{ cc_line 'Which one?' m1; for i in \$(seq 1 59); do cc_line 'Continuation.' m1; done; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  JSON with other spacing"         "printf '{\"type\" :\t\"assistant\",\"message\":{\"id\":\"m1\",\"content\":[{\"type\"  :  \"text\",\"text\":\"Which one?\"}]}}\n' > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  past 250 tool calls naming text"  "{ cc_line 'Which one?' m1; for i in \$(seq 1 250); do echo '{\"type\":\"assistant\",\"message\":{\"id\":\"t'\$i'\",\"content\":[{\"type\":\"tool_use\",\"input\":{\"type\":\"text\",\"text\":\"data\"}}]}}'; done; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  with no newline at the end"      "{ cc_line 'Done.' m1; cc_line 'Which one?' m2 | tr -d '\n'; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  before a half-written line"      "{ cc_line 'Which one?' m1; printf '{\"type\":\"assistant\",\"message\":{\"id\":\"m2\",\"content\":[{\"type\":\"text\",\"text\":\"Do'; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  split by another reply's line"   "{ cc_line 'Which one?' m1; cc_line 'Other.' m2; cc_line 'Continuation.' m1; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$YELLOW'"
check "  but not past a line with no id"   "{ cc_line 'Which one?' m1; cx_line 'Other.'; cc_line 'Continuation.' m1; } > '$TR' && is start \"\$(sstart resume '$TR')\" '$GREEN'"
check "a headless run's end leaves the tab" "ENTRY=sdk-cli is clear '{}' '$GREEN' '$GREEN' && [ \"\$(opt @cc_c)\" = g ]"
check "  and so does its start"            "ENTRY=sdk-cli is start \"\$(sstart startup)\" '$YELLOW' '$YELLOW'"
check "  an interactive session's end clears it" "ENTRY=cli is clear '{}' UNSET '$GREEN'"
check "  as does one with no entry point"  "ENTRY= is clear '{}' UNSET '$GREEN'"
check "a path with a space"              "cx_line 'Ship it?' > '$ROOT/a b.jsonl' && is start \"\$(sstart resume '$ROOT/a b.jsonl')\" '$YELLOW'"

echo "== Codex: its question tool returns before you answer, and Esc fires Interrupt =="
QT=request_user_input_async
cx() { jq -nc --arg e "$1" --arg t "${2:-}" --arg a "${3:-}" '{hook_event_name:$e, tool_name:$t, agent_id:$a}'; }
check "the session's question is red and marked" \
                                         "is ask \"\$(cx PreToolUse $QT)\" '$RED' '$BLUE' && [ \"\$(opt @cc_q)\" = 1 ] && [ \"\$(holders)\" = @ ] && [ \"\$(opt @cc_c)\" = r ]"
check "its own result leaves it red"     "is work \"\$(cx PostToolUse $QT)\" '$RED' '$RED' '' 1 && [ \"\$(opt @cc_q)\" = 1 ]"
check "the end of the turn keeps it red" "is done \"\$(stop 'Pick A or B.')\" '$RED' '$RED' '' 1 && [ \"\$(opt @cc_q)\" = 1 ]"
check "  as does a question in the text" "is done \"\$(stop 'Which one?')\" '$RED' '$RED' '' 1"
check "a prompt answers it: blue"        "is work '{\"hook_event_name\":\"UserPromptSubmit\"}' '$BLUE' '$RED' '' 1 && [ \"\$(opt @cc_q)\" = UNSET ]"
check "the session's next tool call leaves it red" \
                                         "is work \"\$(cx PostToolUse Bash)\" '$RED' '$RED' '' 1 && [ \"\$(opt @cc_q)\" = 1 ]"
check "  and so does the turn's end"     "is ask \"\$(cx PreToolUse $QT)\" '$RED' && hook work \"\$(cx PostToolUse $QT)\" && hook work \"\$(cx PostToolUse Bash)\" && hook done \"\$(stop Done.)\" && quiet && [ \"\$(opt window-status-style)\" = '$RED' ]"
check "a subagent's call leaves it red"  "is work \"\$(cx PostToolUse Bash a1)\" '$RED' '$RED' '' 1 && [ \"\$(opt @cc_q)\" = 1 ]"
check "a subagent's question is marked"  "is ask \"\$(cx PreToolUse $QT a1)\" '$RED' && [ \"\$(holders)\" = a1 ] && [ \"\$(opt @cc_q)\" = 1 ]"
check "  its result leaves it red"       "is work \"\$(cx PostToolUse $QT a1)\" '$RED' '$RED' a1 1"
check "  and so does its end"            "is work \"\$(cx SubagentStop '' a1)\" '$RED' '$RED' a1 1"
check "typing the answer to a subagent's question clears it" \
                                         "is ask \"\$(cx PreToolUse $QT a1)\" '$RED' && hook work \"\$(cx PostToolUse $QT a1)\" && hook work '{\"hook_event_name\":\"UserPromptSubmit\",\"prompt\":\"A\"}' && quiet && [ \"\$(opt window-status-style)\" = '$BLUE' ] && [ \"\$(holders)\" = none ]"
check "  until a prompt"                 "is ask \"\$(cx PreToolUse $QT a1)\" '$RED' && hook work \"\$(cx SubagentStop '' a1)\" && hook work '{\"hook_event_name\":\"UserPromptSubmit\"}' && quiet && [ \"\$(opt window-status-style)\" = '$BLUE' ] && [ \"\$(opt @cc_q)\" = UNSET ]"
check "a blocking question clears on its result" \
                                         "is ask \"\$(cx PreToolUse request_user_input)\" '$RED' && [ \"\$(opt @cc_q)\" = UNSET ] && is work \"\$(cx PostToolUse request_user_input)\" '$BLUE' '$RED'"
check "Interrupt is yellow and clears all" \
                                         "is fail \"\$(cx Interrupt)\" '$YELLOW' '$RED' a1 1 && [ \"\$(opt @cc_q)\" = UNSET ] && [ \"\$(holders)\" = none ]"
check "clear unsets the mark"            "is clear '{}' UNSET '$RED' '' 1 && [ \"\$(opt @cc_q)\" = UNSET ]"
check "a permission prompt keeps the mark" \
                                         "is ask \"\$(cx PermissionRequest Bash)\" '$RED' '$RED' '' 1 && [ \"\$(opt @cc_q)\" = 1 ]"
check "  so its approval leaves it red"  "is ask \"\$(cx PermissionRequest Bash)\" '$RED' '$RED' '' 1 && hook work \"\$(cx PostToolUse Bash)\" && quiet && [ \"\$(opt window-status-style)\" = '$RED' ]"
check "fail clears a recorded color"     "is done \"\$(stop Done.)\" '$RED' '$RED' a1 && hook fail '{}' && quiet && no_done && [ \"\$(opt window-status-style)\" = '$YELLOW' ]"
check "clear clears a recorded color"    "is done \"\$(stop Done.)\" '$RED' '$RED' a1 && [ \"\$(opt @cc_done)\" = g ] && hook clear '{}' && quiet && no_done && [ \"\$(opt window-status-style)\" = UNSET ]"

echo "== outside tmux, and without jq =="
check "outside tmux it does nothing"     "prep '' ''; printf '{}' | env -u TMUX_PANE TMUX=\"\$TMUXV\" bash '$SCRIPT' ask && [ \"\$(opt window-status-style)\" = UNSET ]"
mkdir "$ROOT/nojq"
for t in bash cat env tmux; do ln -s "$(command -v "$t")" "$ROOT/nojq/$t"; done
nojq() { prep "$3" ""; printf '%s' "$2" | PATH="$ROOT/nojq" TMUX="$TMUXV" TMUX_PANE="$PANE" TMUX_TAB_SKIP_OWNER=1 CLAUDE_CODE_ENTRYPOINT=cli "$ROOT/nojq/bash" "$SCRIPT" "$1"; opt window-status-style; }
# A session whose PATH finds an older tmux first, one that can't talk to the server, as a window
# started with PATH=/bin:/usr/bin:...:/usr/local/bin does. The script must use the server's own
# binary, which $TMUX names by the server's pid. With pid 0, as $TMUXV has, it falls back to PATH.
mkdir "$ROOT/oldtmux"
printf '#!/bin/sh\necho "server exited unexpectedly" >&2\nexit 1\n' > "$ROOT/oldtmux/tmux"; chmod +x "$ROOT/oldtmux/tmux"
SPID="$(tmux -L "$S" display-message -p '#{pid}')"
oldtmux() { prep "$RED" ""; printf '{}' | PATH="$ROOT/oldtmux:$PATH" TMUX="$SOCK,$1,0" TMUX_PANE="$PANE" TMUX_TAB_SKIP_OWNER=1 CLAUDE_CODE_ENTRYPOINT=cli bash "$SCRIPT" work; opt window-status-style; }
check "an older tmux first on PATH: still blue"     "[ \"\$(oldtmux '$SPID')\" = '$BLUE' ]"
check "  (without the server's pid, PATH decides)" "[ \"\$(oldtmux 0)\" = '$RED' ]"
# A pid the server no longer has may belong to another program by now, which is never run. Here
# that program is a working tmux under another name: run, it would color the tab.
mkdir "$ROOT/other"; cp "$(command -v tmux)" "$ROOT/other/other"
"$ROOT/other/other" -L "$S-o" -f /dev/null new-session -d -s o
OTHER="$("$ROOT/other/other" -L "$S-o" display-message -p '#{pid}')"
check "  a pid that isn't tmux's is never run"    "[ -n '$OTHER' ] && kill -0 '$OTHER' && [ \"\$(oldtmux '$OTHER')\" = '$RED' ]"
"$ROOT/other/other" -L "$S-o" kill-server 2>/dev/null
# A tmux function carried in the environment is not the tmux on PATH; the wrapper must not call it.
fnhook() { prep "$RED" ""; ( tmux() { return 1; }; export -f tmux; printf '{}' | TMUX="$TMUXV" TMUX_PANE="$PANE" TMUX_TAB_SKIP_OWNER=1 CLAUDE_CODE_ENTRYPOINT=cli bash "$SCRIPT" work ) 2>/dev/null; opt window-status-style; }
check "  an exported tmux function is passed over"  "[ \"\$(fnhook)\" = '$BLUE' ]"
# An upgrade can replace the server's file while it runs. On Linux /proc still reaches it.
if [ -d /proc/self ] && [ -e "/proc/$SPID/exe" ]; then
  U="$S-up"; mkdir "$ROOT/up"; cp "$(readlink -f "/proc/$SPID/exe")" "$ROOT/up/tmux"
  "$ROOT/up/tmux" -L "$U" -f /dev/null new-session -d -s u -x 80 -y 20
  UPID="$("$ROOT/up/tmux" -L "$U" display-message -p '#{pid}')"
  USOCK="$("$ROOT/up/tmux" -L "$U" display-message -p '#{socket_path}')"
  UPANE="$("$ROOT/up/tmux" -L "$U" display-message -p -t u '#{pane_id}')"
  rm "$ROOT/up/tmux"
  printf '{}' | PATH="$ROOT/oldtmux:$PATH" TMUX="$USOCK,$UPID,0" TMUX_PANE="$UPANE" TMUX_TAB_SKIP_OWNER=1 CLAUDE_CODE_ENTRYPOINT=cli bash "$SCRIPT" work
  check "  a server whose file was replaced: still blue" "[ \"\$('/proc/$UPID/exe' -S '$USOCK' show-options -wqv -t '$UPANE' window-status-style)\" = '$BLUE' ]"
  "/proc/$UPID/exe" -S "$USOCK" kill-server 2>/dev/null
fi
check "no jq: a tool call is still blue" "[ \"\$(nojq work '{}' '$RED')\" = '$BLUE' ]"
check "no jq: done is yellow"            "[ \"\$(nojq done \"\$(stop Done.)\" '')\" = '$YELLOW' ]"

echo "== the settings wire every event to the script =="
wired() { jq -e --arg e "$1" --arg a "$2" --arg m "${3:-}" \
  '[.hooks[$e][] | select((.matcher // "") == $m) | .hooks[].command]
   | index("bash ~/.claude/hooks/tmux-tab.sh " + $a) != null' "$SETTINGS" >/dev/null; }
check "PreToolUse on a question dialog"  "wired PreToolUse ask 'AskUserQuestion|ExitPlanMode'"
check "PermissionRequest"                "wired PermissionRequest ask"
check "Notification"                     "wired Notification notify"
check "Stop"                             "wired Stop done"
check "StopFailure"                      "wired StopFailure fail"
for e in UserPromptSubmit PostToolUse PostToolUseFailure SubagentStop; do check "$e" "wired $e work"; done
check "SessionStart, but not compaction" "wired SessionStart start 'startup|resume|clear'"
check "SessionEnd"                       "wired SessionEnd clear"
check "the codex guard is still first"   "jq -e '.hooks.PreToolUse[0].hooks[0].command | test(\"guard-codex-exec\")' '$SETTINGS' >/dev/null"

echo "== Codex's hooks.json wires its events to the same script =="
cx_wired() { jq -e --arg e "$1" --arg a "$2" --arg m "${3:-}" \
  '[.hooks[$e][] | select((.matcher // "") == $m) | .hooks[] | select(.type == "command") | .command]
   | index("bash ~/.claude/hooks/tmux-tab.sh " + $a) != null' "$CODEX_HOOKS" >/dev/null; }
check "PreToolUse on the question tools" "cx_wired PreToolUse ask '^request_user_input'"
check "PermissionRequest"                "cx_wired PermissionRequest ask"
check "Stop"                             "cx_wired Stop done"
check "Interrupt"                        "cx_wired Interrupt fail"
for e in UserPromptSubmit PostToolUse SubagentStop; do check "$e" "cx_wired $e work"; done
check "SessionStart, but not compaction" "cx_wired SessionStart start '^(startup|resume|clear|fork)\$'"
check "SessionEnd"                       "cx_wired SessionEnd clear"
check "only events Codex has"            "jq -e '.hooks | keys - [\"PreToolUse\",\"PermissionRequest\",\"Stop\",\"Interrupt\",\"UserPromptSubmit\",\"PostToolUse\",\"SubagentStop\",\"SessionStart\",\"SessionEnd\"] == []' '$CODEX_HOOKS' >/dev/null"
check "every timeout fits Codex's limits" "jq -e '[.hooks | to_entries[] | .key as \$k | .value[].hooks[].timeout | . > 0 and . <= (if (\$k == \"SessionEnd\" or \$k == \"Interrupt\") then 3 else 5 end)] | all' '$CODEX_HOOKS' >/dev/null"
check "the question matcher matches both question tools" \
                                         "jq -e '[\"request_user_input\",\"request_user_input_async\"] | map(test(\"^request_user_input\")) | all' -n >/dev/null"

echo "== only the session that owns the pane colors its tab =="
# A stand-in agent, run in the test pane through its shell, runs the hook as a session would.
# $1 = how: fg runs it as a child, shc through sh -c as Claude Code does, detached in a new
# session with no terminal, as a tool's or a detached job's child is. $2 = the argument, $3 = the
# event's file, $4 = a file it writes when done.
cat > "$ROOT/agent.py" <<'PY'
import os, subprocess, sys
how, script, arg, ev, done = sys.argv[1:6]
if how == "detached":   # a second agent, in a session of its own, runs the hook
    subprocess.run([sys.executable, __file__, "fg", script, arg, ev, done + ".x"],
                   start_new_session=True)
else:
    cmd = {"fg": ["bash", script, arg],
           "shc": ["sh", "-c", 'bash "$0" "$1"', script, arg]}[how]
    with open(ev) as f:
        subprocess.run(cmd, stdin=f)
open(done, "w").close()
PY
PY3="$(command -v python3 || true)"
# $1 = what runs in the pane before the agent's own arguments. Waits up to 10 seconds.
inpane() {
  local how=$1; shift
  rm -f "$ROOT/done"
  printf '{}' > "$ROOT/ev"
  tmux -L "$S" send-keys -t "$PANE" "TMUX_PANE=$PANE CLAUDE_CODE_ENTRYPOINT=cli $* $how '$SCRIPT' $EVT '$ROOT/ev' '$ROOT/done'${BG:+ &}" Enter
  local i=0; while [ ! -f "$ROOT/done" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
  [ -f "$ROOT/done" ]
}
# $1 = how, $2 = the style expected after a start over blue; the rest go to inpane.
owned() { local how=$1 want=$2; shift 2; prep "$BLUE" ""; inpane "$how" "$@" && [ "$(opt window-status-style)" = "$want" ]; }
if [ -z "$PY3" ]; then
  if [ -n "${CI:-}" ]; then check "python3 is installed" false; else echo "skip: python3 is not installed"; fi
else
  sleep 0.5   # the pane's shell reads keys once it has started
  EVT=start
  check "an agent on the pane's terminal colors it"  "owned fg '$GREEN' '$PY3' '$ROOT/agent.py'"
  check "  and through sh -c"                        "owned shc '$GREEN' '$PY3' '$ROOT/agent.py'"
  check "a detached agent leaves the tab"            "owned detached '$BLUE' '$PY3' '$ROOT/agent.py'"
  EVT=clear
  check "  and its end doesn't clear it"             "owned detached '$BLUE' '$PY3' '$ROOT/agent.py'"
  check "the owner's end clears it"                  "owned fg UNSET '$PY3' '$ROOT/agent.py'"
  # A process outside the pane, here this test, with the pane's TMUX_PANE.
  outside() { prep "$GREEN" ""; printf '{}' | TMUX="$TMUXV" TMUX_PANE="$PANE" CLAUDE_CODE_ENTRYPOINT=cli bash "$SCRIPT" clear; [ "$(opt window-status-style)" = "$GREEN" ]; }
  check "a process outside the pane leaves the tab"  outside
  # A job started with & from the pane's shell keeps the terminal but not its foreground.
  check "a background job in the pane leaves the tab" "BG=1 owned fg '$BLUE' '$PY3' '$ROOT/agent.py'"
  check "  while the foreground owner still clears it" "owned fg UNSET '$PY3' '$ROOT/agent.py'"
  # An agent that kept the terminal but runs under another session, named claude here.
  mkdir -p "$ROOT/bin"; ln -sf "$PY3" "$ROOT/bin/claude"
  cat > "$ROOT/nest.py" <<PY
import subprocess, sys
subprocess.run(["$PY3", "$ROOT/agent.py"] + sys.argv[1:])
PY
  "$ROOT/bin/claude" -c 'import time; time.sleep(2)' & np=$!; sleep 0.3
  if ps -o args= -p $np 2>/dev/null | awk '{print $1}' | grep -q '\(^\|/\)claude$'; then
    EVT=start
    check "an agent under another session leaves the tab" "owned fg '$BLUE' '$ROOT/bin/claude' '$ROOT/nest.py'"
  else
    echo "skip: ps here doesn't name a linked python claude"
  fi
  wait $np 2>/dev/null
fi

echo "== the sample tmux.conf: the current tab keeps its color, with orange ends =="
# A server of its own with the sample config, HOME pointed at an empty folder so no plugin or
# local.conf loads. The hook colors the current window, and the checks expand the label as the
# status line does: #[...] marks a change of style.
mkdir -p "$ROOT/home"
ct() { HOME="$ROOT/home" TMUX= tmux -L "$C" "$@"; }
ct -f "$DOTFILES/tmux/tmux.conf" new-session -d -s c -x 120 -y 10 2>/dev/null
CPANE="$(ct display-message -p -t c '#{pane_id}' 2>/dev/null)"
CSOCK="$(ct display-message -p -t c '#{socket_path}' 2>/dev/null)"
check "the sample config loads"          "[ -n '$CPANE' ] && [ \"\$(ct show -gv @tab-name 2>/dev/null)\" != '' ]"
chook() { printf '%s' "$2" | TMUX="$CSOCK,0,0" TMUX_PANE="$CPANE" TMUX_TAB_SKIP_OWNER=1 CLAUDE_CODE_ENTRYPOINT=cli bash "$SCRIPT" "$1" >/dev/null 2>&1; }
cur()   { ct display-message -p -t "$CPANE" '#{T:window-status-current-format}'; }
name()  { ct display-message -p -t "$CPANE" '#{T:@tab-name}'; }
mid()   { [ "$(cur)" = " #[$1]$(name)#[default] " ]; }
check "with no color the tab is plain" "[ \"\$(cur)\" = \" \$(name) \" ]"
check "green after a turn"               "chook done '{\"last_assistant_message\":\"Done.\"}' && mid '$GREEN'"
check "yellow after a question"          "chook done '{\"last_assistant_message\":\"Ship it?\"}' && mid '$YELLOW'"
check "red on a prompt"                  "chook ask '{}' && mid '$RED'"
check "blue while it works"              "chook work '{\"hook_event_name\":\"UserPromptSubmit\"}' && mid '$BLUE'"
check "plain after the session ends" "chook clear '{}' && [ \"\$(cur)\" = \" \$(name) \" ]"
check "an other tab shows the plain label" "[ \"\$(ct display-message -p -t \"$CPANE\" '#{T:window-status-format}')\" = \" \$(name) \" ]"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
