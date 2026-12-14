"""bin/tmux-resurrect-claude: rewrites each saved pane running Claude Code to resume the session
it has open, and leaves every other line, and every pane it can't place, exactly as saved."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "tmux-resurrect-claude"
TMUX_CONF = Path(__file__).resolve().parent.parent / "tmux" / "tmux.conf"

# Pids the stubs report. A live pid is checked against /proc on Linux; these are chosen so no live
# process has them, which setUp checks, so they take the path for a machine with no /proc, where
# the process's name must be claude.
SHELL_1, CLAUDE_1 = 990001, 990002   # pane 1: a shell running claude
CLAUDE_2 = 990003                    # pane 2: claude as the pane's own process
SHELL_3, VIM_3 = 990004, 990005      # pane 3: a shell running vim
SHELL_4, CLAUDE_4 = 990006, 990007   # pane 4: claude with no session file


def pane(window, command, full, title="t", folder="/srv/work"):
    return "\t".join(["pane", "main", str(window), "0", ":", "0", title, ":" + folder, "1",
                      command, ":" + full])


SAVE = "\n".join([
    pane(1, "claude", "claude"),
    pane(2, "claude", ""),
    pane(3, "vim", "vim notes.txt"),
    pane(4, "claude", "claude --resume old-one"),
    "window\tmain\t1\t:one\t1\t:*\tc540,80x24,0,0,1\t:",
    "state\tmain",
    "",
])


class TmuxResurrectClaudeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.config = self.tmp / "config"
        self.sessions = self.config / "sessions"
        self.sessions.mkdir(parents=True)
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        self.stub("tmux", "\n".join([
            f"main\t1\t0\t{SHELL_1}", f"main\t2\t0\t{CLAUDE_2}",
            f"main\t3\t0\t{SHELL_3}", f"main\t4\t0\t{SHELL_4}"]))
        self.stub("ps", "\n".join([
            f"{SHELL_1} 1 -bash", f"{CLAUDE_1} {SHELL_1} claude", f"{CLAUDE_2} 1 /opt/bin/claude",
            f"{SHELL_3} 1 bash", f"{VIM_3} {SHELL_3} vim", f"{SHELL_4} 1 zsh",
            f"{CLAUDE_4} {SHELL_4} claude"]))
        self.save = self.tmp / "save.txt"
        self.save.write_text(SAVE)
        for pid in (SHELL_1, CLAUDE_1, CLAUDE_2, SHELL_3, VIM_3, SHELL_4, CLAUDE_4):
            self.assertFalse(Path(f"/proc/{pid}").exists(), f"pid {pid} is live here")

    def stub(self, name, output):
        path = self.bin / name
        path.write_text("#!/bin/sh\ncat <<'END'\n" + output + "\nEND\n")
        path.chmod(0o755)

    def session_file(self, owner, sid, **fields):
        """The file Claude Code writes for process `owner`; `fields` override what it records."""
        record = {"pid": owner, "sessionId": sid, "procStart": "1", **fields}
        (self.sessions / f"{owner}.json").write_text(json.dumps(record))

    def run_it(self, *args):
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.tmp),
               "CLAUDE_CONFIG_DIR": str(self.config)}
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *args], capture_output=True,
                              text=True, env=env, timeout=30)

    def saved(self):
        return self.save.read_text().split("\n")

    def test_each_claude_pane_resumes_its_open_session(self):
        self.session_file(CLAUDE_1, "aaaa-1111")
        self.session_file(CLAUDE_2, "bbbb-2222")
        r = self.run_it(str(self.save))
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = self.saved()
        self.assertEqual(lines[0], pane(1, "claude", "claude --resume aaaa-1111"))
        self.assertEqual(lines[1], pane(2, "claude", "claude --resume bbbb-2222"))

    def test_everything_else_is_left_as_saved(self):
        self.session_file(CLAUDE_1, "aaaa-1111")
        self.run_it(str(self.save))
        want = SAVE.split("\n")
        got = self.saved()
        self.assertEqual(len(got), len(want))
        for i in range(1, len(want)):
            self.assertEqual(got[i], want[i])

    def test_a_pane_with_no_session_file_keeps_its_old_command(self):
        self.run_it(str(self.save))
        self.assertEqual(self.saved()[3], pane(4, "claude", "claude --resume old-one"))

    def test_after_clear_the_current_session_wins_over_the_command_line(self):
        # The pane was started as `claude --resume old-one`, then /clear opened a new session in
        # the same process. Claude Code rewrites its session file then; the command line stays.
        self.session_file(CLAUDE_4, "new-after-clear")
        r = self.run_it(str(self.save))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.saved()[3], pane(4, "claude", "claude --resume new-after-clear"))

    def test_a_file_for_another_pid_is_not_trusted(self):
        self.session_file(CLAUDE_1, "aaaa-1111", pid=123)
        self.run_it(str(self.save))
        self.assertEqual(self.saved()[0], pane(1, "claude", "claude"))

    def test_without_proc_a_file_whose_pid_now_runs_another_program_is_skipped(self):
        # A Claude Code process left this file, and vim later got its pid.
        self.session_file(VIM_3, "aaaa-1111")
        self.run_it(str(self.save))
        self.assertEqual(self.saved()[2], pane(3, "vim", "vim notes.txt"))

    def test_an_id_that_could_run_more_is_refused(self):
        self.session_file(CLAUDE_1, "x; rm -rf ~")
        self.run_it(str(self.save))
        self.assertEqual(self.saved()[0], pane(1, "claude", "claude"))

    def test_an_unreadable_session_file_changes_nothing(self):
        (self.sessions / f"{CLAUDE_1}.json").write_text("{not json")
        r = self.run_it(str(self.save))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.save.read_text(), SAVE)

    def test_no_change_leaves_the_file_untouched(self):
        before = self.save.stat().st_ino
        self.run_it(str(self.save))
        self.assertEqual(self.save.stat().st_ino, before)

    def test_a_failure_still_exits_0(self):
        (self.bin / "tmux").write_text("#!/bin/sh\nexit 1\n")
        r = self.run_it(str(self.save))
        self.assertEqual(r.returncode, 0)
        self.assertIn("tmux-resurrect-claude:", r.stderr)
        self.assertEqual(self.save.read_text(), SAVE)

    def test_no_argument_exits_0(self):
        self.assertEqual(self.run_it().returncode, 0)

    @unittest.skipUnless(Path("/proc/self/stat").exists(), "needs /proc")
    def test_a_file_from_an_earlier_process_with_the_same_pid_is_skipped(self):
        # A live pid, with a start time that isn't its own.
        live = subprocess.Popen(["sleep", "30"])
        self.addCleanup(lambda: (live.kill(), live.wait()))
        self.stub("tmux", f"main\t1\t0\t{live.pid}")
        self.stub("ps", f"{live.pid} 1 sleep")
        self.session_file(live.pid, "aaaa-1111", procStart="0")
        self.run_it(str(self.save))
        self.assertEqual(self.saved()[0], pane(1, "claude", "claude"))
        # And with its own start time, it is used.
        stat = Path(f"/proc/{live.pid}/stat").read_text()
        start = stat[stat.rfind(")") + 2:].split()[19]
        self.session_file(live.pid, "aaaa-1111", procStart=start)
        self.run_it(str(self.save))
        self.assertEqual(self.saved()[0], pane(1, "claude", "claude --resume aaaa-1111"))

    def role_pane(self, *args, cwd=None):
        """A live process with `args` on its command line as pane 1's Claude Code, with its own
        session file. Returns the line the save then holds for pane 1."""
        live = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)", *args],
                                cwd=cwd or self.tmp)
        self.addCleanup(lambda: (live.kill(), live.wait()))
        self.stub("tmux", "\n".join([f"main\t1\t0\t{live.pid}", f"main\t2\t0\t{CLAUDE_2}",
                                     f"main\t3\t0\t{SHELL_3}", f"main\t4\t0\t{SHELL_4}"]))
        self.stub("ps", f"{live.pid} 1 claude")
        for _ in range(100):   # until the new process's command line is its own, not the fork's
            if b"--" in Path(f"/proc/{live.pid}/cmdline").read_bytes() or not args:
                break
            time.sleep(0.02)
        stat = Path(f"/proc/{live.pid}/stat").read_text()
        self.session_file(live.pid, "aaaa-1111", procStart=stat[stat.rfind(")") + 2:].split()[19])
        r = self.run_it(str(self.save))
        self.assertEqual(r.returncode, 0, r.stderr)
        return self.saved()[0]

    def role(self, name="role.md"):
        path = self.tmp / name
        path.write_text("You are the boss.")
        return path

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_the_role_file_flag_is_kept(self):
        role = self.role()
        self.assertEqual(self.role_pane("--append-system-prompt-file", str(role)),
                         pane(1, "claude", f"claude --resume aaaa-1111 --append-system-prompt-file {role}"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_a_named_session_with_a_first_prompt_keeps_its_role(self):
        # The boss skill starts the boss as:
        #   claude -n boss --append-system-prompt-file <role> /boss
        # The name and the first prompt aren't saved; the resume with the role is, and restore
        # accepts it.
        role = self.role()
        line = self.role_pane("-n", "boss", "--append-system-prompt-file", str(role), "/boss")
        self.assertEqual(line, pane(1, "claude", f"claude --resume aaaa-1111 --append-system-prompt-file {role}"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_the_flag_written_with_an_equals_sign_is_kept(self):
        role = self.role()
        self.assertEqual(self.role_pane(f"--append-system-prompt-file={role}"),
                         pane(1, "claude", f"claude --resume aaaa-1111 --append-system-prompt-file {role}"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_a_relative_path_is_made_absolute_from_the_process_folder(self):
        role = self.role()
        self.assertEqual(self.role_pane("--append-system-prompt-file", "role.md", cwd=self.tmp),
                         pane(1, "claude", f"claude --resume aaaa-1111 --append-system-prompt-file {role}"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_a_path_with_a_space_saves_the_bare_resume(self):
        role = self.role("my role.md")
        self.assertEqual(self.role_pane("--append-system-prompt-file", str(role)),
                         pane(1, "claude", "claude --resume aaaa-1111"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_a_path_with_shell_syntax_saves_the_bare_resume(self):
        role = self.role("r;touch x.md")
        self.assertEqual(self.role_pane("--append-system-prompt-file", str(role)),
                         pane(1, "claude", "claude --resume aaaa-1111"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_a_missing_role_file_saves_the_bare_resume(self):
        self.assertEqual(self.role_pane("--append-system-prompt-file", str(self.tmp / "gone.md")),
                         pane(1, "claude", "claude --resume aaaa-1111"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_prompt_text_after_two_dashes_is_not_the_flag(self):
        role = self.role()
        self.assertEqual(self.role_pane("--", f"--append-system-prompt-file={role}"),
                         pane(1, "claude", "claude --resume aaaa-1111"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_the_value_of_append_system_prompt_is_not_the_flag(self):
        role = self.role()
        self.assertEqual(self.role_pane("--append-system-prompt", f"--append-system-prompt-file={role}"),
                         pane(1, "claude", "claude --resume aaaa-1111"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_a_path_ending_in_a_newline_saves_the_bare_resume(self):
        role = self.role("role.md\n")
        self.assertEqual(self.role_pane("--append-system-prompt-file", str(role)),
                         pane(1, "claude", "claude --resume aaaa-1111"))

    @unittest.skipUnless(Path("/proc/self/cmdline").exists(), "needs /proc")
    def test_a_flag_with_no_path_saves_the_bare_resume(self):
        self.assertEqual(self.role_pane("--append-system-prompt-file"),
                         pane(1, "claude", "claude --resume aaaa-1111"))


PLUGIN = Path.home() / ".tmux" / "plugins" / "tmux-resurrect" / "scripts"
PROCESSES_LINE = re.compile(r"^set -g @resurrect-processes '(.*)'$", re.M)


class TmuxConfTest(unittest.TestCase):
    def test_the_conf_runs_the_hook(self):
        self.assertIn("set -g @resurrect-hook-post-save-layout "
                      "'~/.local/bin/tmux-resurrect-claude'", TMUX_CONF.read_text())

    @unittest.skipUnless((PLUGIN / "process_restore_helpers.sh").exists(),
                         "needs tmux-resurrect at ~/.tmux/plugins")
    def test_of_claude_commands_restore_runs_only_an_exact_resume(self):
        # The conf's own @resurrect-processes value, through the plugin's own matcher.
        value = PROCESSES_LINE.search(TMUX_CONF.read_text()).group(1)
        script = (f'cd "{PLUGIN}"; source helpers.sh; source variables.sh; '
                  'source process_restore_helpers.sh; '
                  'get_tmux_option() { [ "$1" = "$restore_processes_option" ] '
                  '&& printf "%s" "$VALUE" || printf "%s" "$2"; }; '
                  '_process_on_the_restore_list "$CMD"')
        cases = {
            "claude --resume aaaa-1111_B": True,
            "claude --resume aaaa $(touch x)": False,
            "claude --resume aaaa; touch x": False,
            "claude --resume aaaa --append-system-prompt hi": False,
            "claude --resume aaaa-1 --append-system-prompt-file /srv/work/role.md": True,
            "claude --resume aaaa-1 --append-system-prompt-file /srv/alice/.claude/skills/boss/role.md": True,
            "claude --resume aaaa-1 --append-system-prompt-file /srv/a.b/~x_y-z/r.md": True,
            "claude --resume aaaa-1 --append-system-prompt-file role.md": False,
            "claude --resume aaaa-1 --append-system-prompt-file /srv/my role.md": False,
            "claude --resume aaaa-1 --append-system-prompt-file /srv/r;touch x": False,
            "claude --resume aaaa-1 --append-system-prompt-file /srv/$(touch x)": False,
            "claude --resume aaaa-1 --append-system-prompt-file /srv/r.md --x": False,
            "claude --resume aaaa-1 --append-system-prompt-file ": False,
            "claude --resume ": False,
            "claude": False,
        }
        for cmd, want in cases.items():
            r = subprocess.run(["bash", "-c", script], env={"VALUE": value, "CMD": cmd,
                               "PATH": "/usr/bin:/bin"}, capture_output=True, timeout=30)
            self.assertEqual(r.returncode == 0, want, cmd)


if __name__ == "__main__":
    unittest.main()
