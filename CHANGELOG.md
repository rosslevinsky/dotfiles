# Changelog

Each release is named for the month it ships in: `vYEAR.MONTH.N`, where N counts from 0 within
the month. So `v2026.11.0` is that month's first release, and `v2026.11.1` its second.

Each section says what someone using this setup would notice. The newest release is first.

## [2026.12.6] - 2026-12-16

- Codex now runs the codex guard too: `~/.codex/hooks.json` refuses a `codex exec` that could hang
  waiting on stdin, as Claude Code already did. It runs `~/.claude/hooks/guard-codex-exec.py`, the
  copy `setup.sh` already installs. Codex asks you to trust the new hook in `/hooks` once. If
  Codex blocks commands with "can't open file '…/.codex/hooks/guard-codex-exec.py'", your
  `~/.codex/hooks.json` names a guard script that isn't there, and `setup.sh` keeps that file as
  your own. Move it aside, run `setup.sh` again, and copy back any other hooks you want from it;
  see *Your own Codex `hooks.json`* in the README.
- A Claude Code or Codex tab now colors when its session's PATH finds another tmux first. A
  window started with a short PATH, such as `/bin:/usr/bin:/usr/local/bin`, found the system's
  older tmux before the newer one running the server, and that older client could not talk to the
  server, so the tab never colored and nothing said why. The tab-color hook now uses the binary of
  the server named in `$TMUX`.

## [2026.12.5] - 2026-12-14

- `boss` is gone from this repo: the boss skill now starts the boss itself. Run
  `python3 ~/.claude/skills/boss/boss.py start` in a tmux tab, or add an alias such as
  `alias boss='python3 ~/.claude/skills/boss/boss.py start'`. `setup.sh` removes the
  `~/.local/bin/boss` it installed and leaves a file of your own there alone. Update the boss
  skill first: one without `start` is started with
  `claude -n boss --append-system-prompt-file ~/.claude/skills/boss/role.md "/boss"`. On Linux, a
  boss that tmux restores keeps its role as before.

## [2026.12.4] - 2026-12-11

- With the sample `tmux.conf`, a new script, `tmux-autosave`, restores and saves your tmux
  sessions, and tmux-continuum is gone. It saves every 15 minutes, even with no client attached,
  and when you make a window, pane or session or rename one, so a tab you just opened comes back
  after a restart. Before, continuum saved only while its job stayed in the status line, and a
  config reload could drop it: saves then stopped without notice, and a reboot brought back an
  old set of windows. Continuum also skipped its restore when it counted another tmux process
  running. Now the restore runs whenever the default tmux server starts, saves wait until it is
  done, and a `tmux -L` server of your own never saves over your sessions. If that restore
  fails, saves stay off until prefix + Ctrl-r restores, so the bare session never replaces your
  saved ones. prefix + Ctrl-s saves through the script and says whether it saved. When the last save is
  over half an hour old, its file is gone or saves are off, the status line says so in red. Run `setup.sh` to
  install the script; `~/.tmux/plugins/tmux-continuum` is no longer used and can be deleted.

## [2026.12.3] - 2026-12-07

- A Claude Code tab turns green when a turn ends with nothing left running, even after the
  session published an artifact. Before, the watch Claude Code keeps for comments on each
  published artifact counted as background work, and since it never ends, the tab stayed blue.

## [2026.12.2] - 2026-12-02

- A tab keeps its own session's color while that session runs `claude -p`, `codex exec` or a
  detached script that starts them. Before, each of those runs colored the tab as its own, and
  its end cleared the color. The hook now changes a tab only for the session running in its
  pane. An interactive Codex session whose hooks run in Codex's shared background server now
  gets no color instead of coloring the tab that first started that server.

## [2026.12.1] - 2026-12-02

- In the sample `tmux.conf`, the tab you are on keeps its Claude Code or Codex color, so you can
  see whether that session is waiting, asking or working. Only the space at each end is orange,
  to mark it as the current tab. A tab with no session color is all orange, as before.

## [2026.12.0] - 2026-12-01

- `boss` starts the boss session: Claude Code in your home folder, named boss, with the boss
  skill's role loaded at launch and `/boss` as its first prompt. Use it to start the boss the
  first time and after its tab was closed. On Linux, after a tmux restart the session comes back
  with its role on its own, as long as the role's path holds only letters, digits and `. _ / ~ -`;
  on macOS, run `boss` again. `setup.sh` installs it at `~/.local/bin/boss`.
- tmux brings Claude Code back after a restart, in the session each pane had open. After each
  tmux-resurrect save, `tmux-resurrect-claude` saves every pane running Claude Code as
  `claude --resume <id>`, with its `--append-system-prompt-file` when it had one, and the sample
  `tmux.conf` restores that command. `setup.sh` installs
  it at `~/.local/bin/tmux-resurrect-claude`.
- In tmux, each Claude Code or Codex session's tab shows what the session needs: red for a
  permission prompt or a question, yellow for a finished turn that asked something, green for one
  that didn't, and blue while it works, background shells and subagents included. A session
  starts green, or on a resume the color of its last reply. `setup.sh` installs the hook at
  `~/.claude/hooks/tmux-tab.sh`, and the base settings wire it for Claude Code. Where Codex is,
  `setup.sh` also installs `~/.codex/hooks.json`; Codex runs it once you trust it in `/hooks`.
- In the sample `tmux.conf`, the tab you are on is black on orange instead of green text. Tabs
  have one space between them instead of two, and none once they don't all fit. Windows are
  renumbered when one closes, so a window's number can change.

## [2026.11.3] - 2026-11-17

- `claude-resume` lists your Claude Code sessions from every folder and resumes the one you pick
  in the folder it started in. `setup.sh` installs it at `~/.local/bin/claude-resume`. On Windows,
  where `setup.sh` doesn't run, run it from a checkout with `py bin\claude-resume`.
- CI's secret scan, and its skip for files a pull request already tested, run from the actions
  in `.github/actions/kit/`.

## [2026.11.2] - 2026-11-08

- Releases have versions. Each one is tagged, listed on the repo's Releases page with its notes,
  and described in this file.
