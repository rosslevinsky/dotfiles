#!/usr/bin/env bash
#
# Colors the tmux tab of a Claude Code or Codex session by what the session needs from you. The
# hooks in claude/settings.json and codex/hooks.json call it with one argument, the event's
# meaning, and the event's JSON on stdin. The two send the same field names for what it reads.
# Outside tmux it does nothing. It always exits 0 and prints nothing, so it never blocks a hook
# or answers a permission request.
#
#   argument  color                 when
#   --------  --------------------  --------------------------------------------------------------
#   ask       red    bg=red         a permission prompt or a question dialog is open
#   notify    red, or nothing       a notice: red for a prompt or an MCP form, unless already red
#   done      yellow bg=yellow      the turn ended with a "?" in its last two paragraphs
#             blue                  the turn ended with no "?" and background work still running
#                                   (an artifact's live-update watch doesn't count, below)
#             green  bg=colour28    the turn ended with no "?" and nothing left running
#   fail      yellow                the turn ended on an API error, or Esc interrupted it (Codex)
#   work      blue   bg=colour25    a prompt was sent, a tool finished, or a subagent ended (below)
#   start     green, or yellow      the session started: green, waiting for your first prompt; on
#                                   a resume, the color its last reply would have given its turn
#   clear     tmux's own style      the session ended
#
# The tab you are looking at shows tmux's window-status-current-style, not these colors.
#
# Yellow and green are a guess from the final message, which Claude Code passes to the Stop hook.
# Fenced code, inline code and URLs are removed first, since a "?" there asks nothing. A request
# with no "?" shows green (or blue, below), and a rhetorical question shows yellow.
#
# Claude Code's Stop event lists the background work still in flight: shells, subagents, monitors
# and workflows. While any runs, the session is still working, so a turn that ends without a
# question shows blue, not green. When that work finishes, Claude Code starts a new turn to report
# it, and that turn's end sets the color again. Codex sends no such list.
#
# The list also holds a watch for comments on each artifact the session published, which Claude
# Code opens on publish and again on resume. It never ends and reports nothing, so it is not work
# the session will come back from, and it would keep the tab blue for good. It is a monitor, like
# a CI watch or a log tail that does count, and only its description tells it apart: it starts
# "live updates for artifact". That text is undocumented and may change; the match is the
# endless_watch definition in the jq below, its one place. If Claude Code adds a field saying a
# task never ends, match on that instead.
#
# A subagent's tool calls fire the same hooks as the session's, with its ID. A red tab turns blue
# only on a tool call from whoever raised the prompt, since only that call shows it was answered.
# A subagent's tool call never turns a yellow or green tab blue: the turn's end already showed
# whether background work was still running. The other way round, the end of
# the session's turn keeps a subagent's red, since its prompt is still open, and records the
# turn's color. When the subagent's red clears, the tab shows that color, not the blue of a tool
# call.
#
# Codex's question tool, request_user_input_async, shows its question and returns at once, and
# the session can keep working. Nothing but your next prompt shows you answered. So the question
# keeps the tab red, whoever asked it, until a prompt, an Interrupt or the session's end.
#
# Window options hold the state:
#   @cc_c     the color shown, as a letter: r, y, g or b. Checks read it, not the style's text.
#   @cc_wait  who has a prompt open, a list like " a1 @ ": a subagent's ID, or @ for the session.
#             Two prompts can be open at once, and red clears only when the last one is answered.
#   @cc_q     set while a question is open
#   @cc_done  the letter of a finished turn's color, kept while red covers it
# Each event is one chain of tmux commands, and tmux runs a chain without running another
# client's commands in between, so a hook running at the same moment can't split a check from the
# change it decides. A prompt you type clears all of it. A subagent's result, which Claude Code
# relays as a prompt, clears all but the other subagents' open prompts.
#
# In Claude Code, Esc fires no hook, so an interrupted turn stays blue until the next event. Codex
# fires Interrupt, which the hooks map to fail. The color belongs to
# the window, so two sessions in panes of one window share it, and the last event wins: one pane's
# finished turn can paint green over the other pane's open prompt.
#
# Portable to macOS's bash 3.2. Needs tmux, and jq for everything but blue, clear and a start's
# green.

RED='bg=red,fg=white,bold'
YELLOW='bg=yellow,fg=black'
GREEN='bg=colour28,fg=white'   # plain "green" is too close to yellow on many terminals
BLUE='bg=colour25,fg=white'

# A headless run, claude -p or an SDK, started from inside a pane inherits that pane's TMUX_PANE
# and runs these hooks too, so its end would clear the tab of the session that started it.
# Claude Code names a headless run sdk-* in CLAUDE_CODE_ENTRYPOINT, and the hook leaves it alone.
case ${CLAUDE_CODE_ENTRYPOINT:-} in sdk*) cat >/dev/null; exit 0 ;; esac

# Every tmux command goes to the binary of the server named in $TMUX, not the first tmux on PATH.
# A session can inherit a PATH whose first tmux is another one: a window started with a short
# PATH such as /bin:/usr/bin:/usr/local/bin finds the system's older tmux before the newer one
# that runs the server. An older client can't talk to a newer server, so each command fails,
# the owner check below passes because it can't read the pane, and the tab never colors.
#
# $TMUX is "socket,server pid,session". On Linux the script runs /proc/<pid>/exe itself, which
# still works after an upgrade replaced the file. Elsewhere ps names the program, but by the name
# it was started with, a bare "tmux" when PATH found it, so lsof's first txt entry, the program's
# file, gives the path then. The program must be named tmux, so a pid now used by some other
# program, even one named tmux-something, is never run. Otherwise the tmux on PATH is used:
# type -P finds only a file, never a tmux function the environment may carry, which the wrapper
# below would call forever.
server_tmux() {
  local pid exe=
  pid=${TMUX%,*}; pid=${pid##*,}
  case $pid in ''|0|*[!0-9]*) pid= ;; esac
  if [ -n "$pid" ] && [ -e "/proc/$pid/exe" ]; then
    exe=$(readlink "/proc/$pid/exe" 2>/dev/null)
    case ${exe##*/} in tmux|"tmux (deleted)") [ -x "/proc/$pid/exe" ] && { printf '%s\n' "/proc/$pid/exe"; return 0; } ;; esac
  elif [ -n "$pid" ]; then
    exe=$(ps -o comm= -p "$pid" 2>/dev/null)
    case $exe in /*) ;; *) exe=$(lsof -a -p "$pid" -d txt -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1) ;; esac
    case ${exe##*/} in tmux) [ -f "$exe" ] && [ -x "$exe" ] && { printf '%s\n' "$exe"; return 0; } ;; esac
  fi
  type -P tmux
}
[ -n "${TMUX_PANE:-}" ] && TMUX_BIN=$(server_tmux 2>/dev/null) && [ -n "$TMUX_BIN" ] \
  || { cat >/dev/null; exit 0; }
tmux() { "$TMUX_BIN" "$@"; }
input=$(cat)

# Only the session that owns the pane may color its tab. Any process started from a pane inherits
# its TMUX_PANE, so without this check a session started some other way colors and clears a tab
# that is not its own: a claude -p or codex exec that a session or a script starts, a detached
# job whose parent has exited, or Codex's shared app-server, which runs the hooks of every
# interactive Codex session with the TMUX_PANE of the pane that first started it.
#
# The agent is the nearest ancestor of this script that is not a shell, since the hook may run
# through sh -c. It owns the pane when it has the pane's terminal, it is in that terminal's
# foreground process group, the pane's own process is one of its ancestors (or the agent
# itself), and no claude or codex process stands between the two. Claude Code runs its tools
# with no terminal, and a detached job or the app-server has none, so each fails the first test;
# a job started with & or nohup from the pane's shell fails the second; a child that kept the
# terminal under another session fails the last. A wrapper between the pane's shell and the
# agent, such as a script, npm's node or caffeinate, passes. A node-hosted session is not named
# claude or codex, so the last test misses a child of one that kept its terminal and its process
# group; neither Claude Code nor Codex starts a tool that way. Naming node there would refuse
# npm's Codex, whose own process runs under node.
#
# One ps call lists every process. If ps or the pane's terminal can't be read, the check passes,
# so the tab still colors where it can't run. TMUX_TAB_SKIP_OWNER=1 skips it, for the tests,
# which run the script with no session.
owner_ok() {
  local tty pid
  [ "${TMUX_TAB_SKIP_OWNER:-}" = 1 ] && return 0
  tty=$(tmux display-message -p -t "$TMUX_PANE" '#{pane_tty}' 2>/dev/null) || return 0
  pid=$(tmux display-message -p -t "$TMUX_PANE" '#{pane_pid}' 2>/dev/null) || return 0
  [ -n "$tty" ] && [ -n "$pid" ] || return 0
  ps -A -o pid= -o ppid= -o pgid= -o tpgid= -o tty= -o args= 2>/dev/null \
    | awk -v self=$$ -v pane="$pid" -v tty="${tty#/dev/}" '
    # The name is the first word of the command line, the name the process was started by, without
    # its folder. comm would not do: on macOS it names the file a link points to, and the link
    # for Claude Code points to a file named for its version. A login shell is named -bash.
    { c = $6; sub(/.*\//, "", c); sub(/^-/, "", c)
      par[$1] = $2; pg[$1] = $3; fg[$1] = $4; tt[$1] = $5; nm[$1] = c; n++ }
    END {
      if (n == 0 || !(self in par)) exit 0            # ps gave nothing usable
      shell = "^(sh|bash|dash|zsh|ksh|mksh|ash|fish)$"
      a = par[self]; hops = 0
      while (a > 1 && nm[a] ~ shell && hops++ < 64) a = par[a]
      if (tt[a] != tty || pg[a] != fg[a]) exit 1
      if (a == pane) exit 0
      p = par[a]; hops = 0
      while (p > 1 && p != pane && hops++ < 256) {
        if (nm[p] ~ /^(claude|codex)$/) exit 1
        p = par[p]
      }
      exit (p == pane && nm[p] !~ /^(claude|codex)$/) ? 0 : 1
    }'
}
owner_ok || exit 0

# A resumed session's last reply is in its transcript, not in the event. Its text is added to the
# event as last_assistant_message, so it gets the same verdict as a turn's end. Claude Code writes
# {"type":"assistant","message":{"id":...,"content":[{"type":"text",...}]}} lines, one block a
# line, so the text blocks sharing the last reply's id are joined; Codex writes
# {"type":"response_item","payload":{"type":"message","role":"assistant","content":[
# {"type":"output_text",...}]}}, the whole reply on one line. The transcript is read from its end,
# through lines naming an assistant and a text block, and the read stops once it has every block of
# the last reply, looking for them past up to 50 lines of other replies. So a long transcript is read
# quickly, and tool calls or other lines after the reply don't hide it. A line of another shape is
# skipped. Neither format is documented; if none matches, the tab is green.
if [ "${1:-}" = start ]; then
  tp=$(printf '%s' "$input" | jq -r 'select(.source == "resume" or .source == "fork")
    | .transcript_path | strings' 2>/dev/null)
  if [ -n "$tp" ] && [ -r "$tp" ]; then
    # tac reads a file from its end; macOS has tail -r instead. Either joins a last line with no
    # newline to the line before it, so such a file gets one, read through a pipe. The fixed-string
    # grep goes first because it is the fastest at dropping long tool-call lines. The C locale
    # keeps grep fast, and from calling a line with invalid UTF-8 binary.
    if command -v tac >/dev/null 2>&1; then backward() { tac "$@"; }; else backward() { tail -r "$@"; }; fi
    input=$(if [ -z "$(tail -c 1 "$tp")" ]; then backward "$tp"; else { cat "$tp"; echo; } | backward; fi \
      | LC_ALL=C grep -F 'text"' | LC_ALL=C grep -E '"type"[[:space:]]*:[[:space:]]*"(output_)?text"' \
      | LC_ALL=C grep -E '"(type|role)"[[:space:]]*:[[:space:]]*"assistant"' \
      | jq -cnR --argjson ev "$input" '
      # Each reply line, from the end: its id (null for Codex, whose reply is one line) and text.
      def replies: inputs | fromjson? | objects | try (
        if .type == "assistant" then {k: ((.message.id | strings) // null), c: .message.content}
        elif .type == "response_item" and .payload.type == "message"
             and .payload.role == "assistant" then {k: null, c: .payload.content}
        else empty end
        | {k, t: [.c | arrays | .[] | objects | select(.type == "text" or .type == "output_text")
                  | .text | strings]}
        | select(.t != [])) catch empty;
      # The first reply line, and the lines before it with the same id, looked for past up to 50
      # lines of other replies. A line with no id is a whole reply, so it stops the read. first stops
      # the read.
      first(foreach (replies, {end: true}) as $r ({s: false, t: [], n: 0, out: false};
          if $r.end or .out then .out = true
          elif .s | not then {s: true, k: $r.k, t: $r.t, n: 0, out: ($r.k == null)}
          elif $r.k == null then .out = true
          elif $r.k == .k then .t = $r.t + .t
          else .n += 1 | .out = (.n >= 50) end;
          select(.out))) as $m
      | if $m.s then $ev + {last_assistant_message: ($m.t | join("\n"))} else $ev end' 2>/dev/null) \
      || input='{}'
  fi
fi

# One jq call reads what the script needs from the event, one value a line: the event's name, the
# notice type, the subagent's ID (empty for the session itself), the tool's name, the final
# message's verdict ("question" or "none"), 1 when a prompt came from Claude Code rather than from
# you, and 1 when the turn ended with background work running. The message never passes through
# the shell. Without jq, all seven are empty.
{ read -r event; read -r notice; read -r agent; read -r tool; read -r verdict; read -r relayed
  read -r busy; } <<EOF
$(printf '%s' "$input" | jq -r '
  def word: strings | gsub("[^A-Za-z0-9_-]"; "");
  # The live-update watch of an artifact, which never ends: see the note at the top.
  def endless_watch: (.description? | strings | startswith("live updates for artifact")) // false;
  # Drops fenced code blocks, line by line in order, as CommonMark reads them: a fence opens on a
  # run of 3 or more backticks or tildes (a backtick run may not have a backtick after it), and
  # closes on a run of the same character, at least as long, with nothing after it. An unclosed
  # block runs to the end.
  def fence: [capture("^ {0,3}(?<r>`{3,}|~{3,})(?<i>.*)$")] | first;
  def unfenced:
    reduce split("\n")[] as $l ({f: null, out: []};
      ($l | fence) as $m
      | if .f == null then
          if $m != null and ($m.r[0:1] == "~" or ($m.i | test("`") | not))
          then .f = $m.r else .out += [$l] end
        elif $m != null and $m.r[0:1] == .f[0:1] and ($m.r | length) >= (.f | length)
             and ($m.i | test("^[ \\t]*$"))
        then .f = null
        else . end)
    | .out | join("\n");
  def verdict:
    gsub("\r"; "")
    | unfenced
    | gsub("`[^`\\n]*`"; "")
    | gsub("https?://[^\\s)>\\]]*"; "")
    | [splits("\\n[ \\t]*\\n") | select(test("\\S"))] | .[-2:] | join("\n")
    | if test("\\S") | not then "" elif test("\\?") then "question" else "none" end;
  (.hook_event_name | word) // "", (.notification_type | word) // "", (.agent_id | word) // "",
  (.tool_name | word) // "",
  (.last_assistant_message | strings | verdict) // "",
  # Claude Code relays the result of a background subagent to the session as a prompt.
  (if ((.prompt | strings | test("^\\s*<(agent-message|task-notification)[ >]")) // false) then "1" else "" end),
  (if ((.background_tasks | arrays | map(select(endless_watch | not)) | length) // 0) > 0
   then "1" else "" end)' 2>/dev/null)
EOF

P=$TMUX_PANE
tok=${agent:-@}   # who this event is from, as @cc_wait lists it
e() { printf '%s' "${1//,/#,}"; }   # a style, with its commas escaped for use inside #{?...}
HAS="#{m:* $tok *,#{@cc_wait}}"; ANY="#{m:*[! ]*,#{@cc_wait}}"
# The style for a letter held in option $1: g and y as named, anything else blue.
style_of() { echo "#{?#{==:#{$1},g},$(e "$GREEN"),#{?#{==:#{$1},y},$(e "$YELLOW"),$(e "$BLUE")}}"; }
SET="set-option -w -t '$P'"; SETF="set-option -wF -t '$P'"; UNSET="set-option -wu -t '$P'"
run() { tmux if-shell -F -t "$P" "$1" "$2" "${3:-}" >/dev/null 2>&1; }   # $1 = condition; then, else

paint() {   # $1 = the style, $2 = its letter: the commands that show it
  echo "$SET window-status-style '$1' ; $SET @cc_c '$2'"
}
reset_to() {   # $1 = the style and $2 its letter, or both "": clears all state
  local show="$UNSET window-status-style ; $UNSET @cc_c"
  [ -z "$1" ] || show="$(paint "$1" "$2")"
  run 1 "$show ; $UNSET @cc_wait ; $UNSET @cc_q ; $UNSET @cc_done"
}
# Adds this event's sender to the prompts open and paints red. A subagent's red over a finished
# turn's green or yellow records that letter first, so the tab returns to it, not to blue.
raise_red() {   # $1 = "any" to paint over anything, "unless-red" for a notice; $2 = 1 marks a question
  local cond=0 keep="" q=""
  [ "$1" = any ] || cond="#{==:#{@cc_c},r}"
  [ -z "$agent" ] || keep="$SETF @cc_done '#{?#{@cc_done},#{@cc_done},#{?#{||:#{==:#{@cc_c},g},#{==:#{@cc_c},y}},#{@cc_c},}}' ; "
  [ -z "${2:-}" ] || q=" ; $SET @cc_q 1"
  run "$cond" "" "$keep$SETF @cc_wait '#{s/ $tok / /:@cc_wait}' ; $SETF @cc_wait '#{?#{@cc_wait},#{@cc_wait}, }$tok ' ; $(paint "$RED" r)$q"
}
# Takes this event's sender off the prompts open. When none is left and no question is open, the
# tab shows the recorded turn's color, or else blue. The session's own tool call also does this
# when no prompt is open.
release() {
  local cond="$HAS" red="#{||:#{@cc_q},$ANY}"
  [ -n "$agent" ] || cond="#{||:$HAS,#{?$ANY,0,1}}"
  local cmds="$SETF @cc_wait '#{s/ $tok / /:@cc_wait}'"
  cmds="$cmds ; $SETF window-status-style '#{?$red,$(e "$RED"),$(style_of @cc_done)}'"
  cmds="$cmds ; $SETF @cc_c '#{?$red,r,#{?#{||:#{==:#{@cc_done},g},#{==:#{@cc_done},y}},#{@cc_done},b}}'"
  run "$cond" "$cmds ; $SETF @cc_done '#{?$red,#{@cc_done},}'"
}

case ${1:-} in
  ask)
    if [ "$tool" = request_user_input_async ]; then raise_red any 1; else raise_red any; fi ;;
  notify)
    case $notice in
      permission_prompt|elicitation_dialog|elicitation_url_dialog) raise_red unless-red ;;
    esac ;;
  # A question shows yellow even with background work running, since it waits for you. Otherwise
  # running work shows blue. An empty message, or one that is only code, with nothing running, is
  # a turn that ended on a tool call: look at it.
  # The session's own prompt is closed once its turn ends, whatever closed it. Under an open
  # question or a subagent's prompt, the color is recorded and the tab stays red.
  done)
    if [ "$verdict" = question ]; then c=$YELLOW l=y
    elif [ -n "$busy" ]; then c=$BLUE l=b
    elif [ "$verdict" = none ]; then c=$GREEN l=g
    else c=$YELLOW l=y; fi
    held="#{||:#{@cc_q},$ANY}"
    cmds="$SETF @cc_wait '#{s/ @ / /:@cc_wait}'"
    cmds="$cmds ; $SETF window-status-style '#{?$held,#{window-status-style},$(e "$c")}'"
    run 1 "$cmds ; $SETF @cc_c '#{?$held,#{@cc_c},$l}' ; $SETF @cc_done '#{?$held,$l,}'" ;;
  fail)   reset_to "$YELLOW" y ;;
  # A subagent that ends after a denied prompt makes no further tool call, so its end clears it.
  work)
    if [ "$event" = UserPromptSubmit ] && [ -z "$relayed" ]; then
      # You can't type while a prompt's dialog is open, so a prompt of yours shows none is open.
      reset_to "$BLUE" b
    elif [ "$event" = UserPromptSubmit ]; then
      # A subagent's result, relayed as a prompt: another subagent's prompt may still be open.
      # The input says nothing of where a prompt came from, so a prompt you type that starts with
      # one of those tags counts as relayed too, and the next one you type clears the rest.
      cmds="$SETF @cc_wait '#{s/ @ / /:@cc_wait}' ; $UNSET @cc_q ; $UNSET @cc_done"
      run 1 "$cmds ; $SETF window-status-style '#{?$ANY,$(e "$RED"),$(e "$BLUE")}' ; $SETF @cc_c '#{?$ANY,r,b}'"
    elif [ "$tool" = request_user_input_async ]; then
      :   # its result comes back before you answer, so it is not a sign that you did
    else
      release
    fi ;;
  # You can't have a dialog open at a session's start, so it is never red.
  start)
    if [ "$verdict" = question ]; then reset_to "$YELLOW" y; else reset_to "$GREEN" g; fi ;;
  clear)  reset_to "" "" ;;
esac
exit 0
