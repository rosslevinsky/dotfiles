"""bin/claude-resume: reads sessions from every folder, titles them, filters, and resumes one in
its own folder."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "bin" / "claude-resume"


def write_session(projects, folder, sid, records, age=0):
    d = projects / folder
    d.mkdir(parents=True, exist_ok=True)
    path = d / f"{sid}.jsonl"
    path.write_text("".join(json.dumps(r, separators=(",", ":")) + "\n" for r in records))
    t = time.time() - age
    os.utime(path, (t, t))
    return path


def user(cwd, content, **extra):
    return {"type": "user", "cwd": cwd, "message": {"role": "user", "content": content}, **extra}


class ClaudeResumeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.config = self.tmp / "config"
        self.projects = self.config / "projects"
        self.alpha = self.tmp / "alpha"
        self.beta = self.tmp / "beta"
        self.alpha.mkdir()
        self.beta.mkdir()
        self.bin = self.tmp / "bin"
        self.bin.mkdir()
        # A stand-in for claude that reports the folder it ran in and its arguments.
        fake = self.bin / "claude"
        fake.write_text('#!/bin/sh\necho "ran in $(pwd -P) with $*"\n')
        fake.chmod(0o755)

    def run_it(self, *args, stdin=""):
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.tmp),
               "CLAUDE_CONFIG_DIR": str(self.config)}
        return subprocess.run([sys.executable, "-I", str(SCRIPT), *args], input=stdin,
                              capture_output=True, text=True, env=env, timeout=30)

    def add_both(self):
        write_session(self.projects, "-alpha", "aaaa", [
            {"type": "permission-mode", "permissionMode": "auto"},
            user(str(self.alpha), "<command-name>/clear</command-name>"),
            user(str(self.alpha), [{"type": "tool_result", "content": "x"}]),
            user(str(self.alpha), "fix   the\ninvoice parser"),
            {"type": "ai-title", "aiTitle": "Invoice parser fix"},
        ], age=100)
        write_session(self.projects, "-beta", "bbbb", [
            user(str(self.beta), [{"type": "text", "text": "build the deck"}]),
            {"type": "ai-title", "aiTitle": "Deck build"},
            {"type": "custom-title", "customTitle": "first name"},
            {"type": "custom-title", "customTitle": "Quarterly deck"},
        ], age=10)

    def test_lists_every_folder_newest_first_with_the_best_title(self):
        self.add_both()
        r = self.run_it("--list")
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = r.stdout.splitlines()
        self.assertEqual(len(lines), 2)
        # Not a terminal, so no header: rows are ID, LAST USED, FOLDER, NAME, TITLE.
        cols = [re.split(r" {3,}", line.rstrip()) for line in lines]
        self.assertEqual(cols[0][0], "bbbb")
        self.assertEqual(cols[0][2:], ["~/beta", "Quarterly deck", "Deck build"])  # the last name wins
        self.assertEqual(cols[1][2], "~/alpha")
        self.assertEqual(cols[1][-1], "Invoice parser fix")
        # Columns line up: each title starts at the same position.
        self.assertEqual(lines[0].index("Deck build"), lines[1].index("Invoice parser fix"))

    def test_wide_characters_keep_columns_aligned_and_piped_titles_whole(self):
        long = "word " * 40 + "needle"
        write_session(self.projects, "-alpha", "aaaa", [user(str(self.alpha), long),
                                                         {"type": "custom-title", "customTitle": "デッキ"}], age=5)
        write_session(self.projects, "-beta", "bbbb", [user(str(self.beta), "plain"),
                                                       {"type": "custom-title", "customTitle": "deck"}])
        lines = self.run_it("--list").stdout.splitlines()
        self.assertTrue(lines[1].endswith("needle"))  # not a terminal: the title is whole
        m = self.load()
        # デッキ takes 6 columns, so it pads like a 6-letter name and the titles line up.
        self.assertEqual(m.cols("デッキ"), 6)
        self.assertEqual(m.pad("デッキ", 8), "デッキ  ")
        self.assertEqual(m.cols(m.clip("デッキデッキ", 5)), 5)
        self.assertEqual(m.clip_left("~/a/long/folder", 8), "…/folder")
        self.assertEqual(m.cols(lines[0][:lines[0].index("plain")]),
                         m.cols(lines[1][:lines[1].index("word")]))

    def load(self):
        import importlib.machinery
        import warnings
        with warnings.catch_warnings():
            warnings.simplefilter("ignore")
            return importlib.machinery.SourceFileLoader("cr", str(SCRIPT)).load_module()

    def test_the_picker_has_a_header_and_no_name_column_when_nothing_is_named(self):
        write_session(self.projects, "-alpha", "aaaa", [user(str(self.alpha), "fix the parser")])
        lines = self.run_it(stdin="\n").stdout.splitlines()
        self.assertEqual(re.split(r" {3,}", lines[0].strip()), ["#", "LAST USED", "FOLDER", "TITLE"])
        self.assertEqual(re.split(r" {3,}", lines[1].strip())[2:], ["~/alpha", "fix the parser"])
        self.add_both()
        header = self.run_it(stdin="\n").stdout.splitlines()[0]
        self.assertEqual(re.split(r" {3,}", header.strip()), ["#", "LAST USED", "FOLDER", "NAME", "TITLE"])

    def test_falls_back_to_the_first_typed_prompt(self):
        write_session(self.projects, "-alpha", "aaaa", [
            user(str(self.alpha), "<local-command-stdout>hi</local-command-stdout>"),
            user(str(self.alpha), "fix   the\ninvoice parser"),
        ])
        r = self.run_it("--list")
        self.assertIn("fix the invoice parser", r.stdout)

    def test_text_beside_an_image_counts_and_a_made_title_alone_is_enough(self):
        write_session(self.projects, "-alpha", "aaaa", [
            user(str(self.alpha), [{"type": "image", "source": {}}, {"type": "text", "text": "what is this"}]),
        ])
        write_session(self.projects, "-beta", "bbbb", [
            {"type": "ai-title", "aiTitle": "Only a made title", "cwd": str(self.beta)},
        ])
        out = self.run_it("--list").stdout
        self.assertIn("what is this", out)
        self.assertIn("Only a made title", out)

    def test_skips_a_session_with_no_prompt_and_bad_lines(self):
        write_session(self.projects, "-alpha", "aaaa", [{"type": "mode", "mode": "normal"}])
        (self.projects / "-alpha" / "cccc.jsonl").write_text('not json\n[1]\n')
        r = self.run_it("--list")
        self.assertEqual(r.returncode, 1)
        self.assertIn("no sessions", r.stderr)

    def test_words_filter_on_title_and_folder(self):
        self.add_both()
        self.assertEqual(len(self.run_it("--list", "INVOICE").stdout.splitlines()), 1)
        self.assertEqual(len(self.run_it("--list", "beta", "deck").stdout.splitlines()), 1)
        r = self.run_it("--list", "deck", "invoice")
        self.assertEqual(r.returncode, 1)
        self.assertIn("no sessions match", r.stderr)

    def test_resumes_in_the_sessions_own_folder(self):
        self.add_both()
        r = self.run_it(stdin="2\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(f"ran in {self.alpha.resolve()} with --resume aaaa", r.stdout)

    def test_cancel_and_bad_answers_start_nothing(self):
        self.add_both()
        for answer in ("\n", "", "9\n", "x\n"):
            r = self.run_it(stdin=answer)
            self.assertEqual(r.returncode, 1, answer)
            self.assertNotIn("ran in", r.stdout)

    def test_a_missing_folder_is_reported_not_entered(self):
        self.add_both()
        self.beta.rmdir()
        r = self.run_it(stdin="1\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("folder is gone", r.stderr)
        self.assertNotIn("ran in", r.stdout)

    def run_windows_path(self, claude_exit):
        """resume() with its Windows branch forced on, in a child so its SIGINT change stays there."""
        (self.bin / "claude").write_text(f'#!/bin/sh\necho "ran in $(pwd -P) with $*"\nexit {claude_exit}\n')
        code = ("import importlib.machinery, sys\n"
                f"m = importlib.machinery.SourceFileLoader('cr', {str(SCRIPT)!r}).load_module()\n"
                f"sys.exit(m.resume({str(self.alpha)!r}, 'aaaa', windows=True))\n")
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.tmp)}
        return subprocess.run([sys.executable, "-I", "-W", "ignore", "-c", code], cwd=str(self.beta),
                              capture_output=True, text=True, env=env, timeout=30)

    def test_windows_waits_for_claude_in_the_folder_and_returns_its_status(self):
        r = self.run_windows_path(3)
        self.assertEqual(r.returncode, 3, r.stderr)
        self.assertIn(f"ran in {self.alpha.resolve()} with --resume aaaa", r.stdout)

    def test_claude_found_through_a_relative_path_entry_still_runs(self):
        self.add_both()
        env = {"PATH": "bin:/usr/bin:/bin", "HOME": str(self.tmp), "CLAUDE_CONFIG_DIR": str(self.config)}
        r = subprocess.run([sys.executable, "-I", str(SCRIPT)], input="2\n", cwd=str(self.tmp),
                           capture_output=True, text=True, env=env, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn(f"ran in {self.alpha.resolve()} with --resume aaaa", r.stdout)

    def test_fzf_gets_utf8_whatever_the_locale(self):
        write_session(self.projects, "-alpha", "aaaa", [user(str(self.alpha), "deck \U0001f680")])
        # A stand-in fzf that checks its input decodes as UTF-8 and picks the first row, after the header.
        (self.bin / "fzf").write_text("#!/bin/sh\nexec /usr/bin/env python3 -I -c 'import sys; "
                                      "l = sys.stdin.buffer.read().decode(\"utf-8\"); "
                                      "sys.stdout.buffer.write(l.splitlines()[1].encode(\"utf-8\"))'\n")
        (self.bin / "fzf").chmod(0o755)
        code = ("import importlib.machinery, locale, sys\n"
                "locale.getpreferredencoding = lambda *a: 'cp1252'\n"
                f"m = importlib.machinery.SourceFileLoader('cr', {str(SCRIPT)!r}).load_module()\n"
                "s = m.all_sessions()\n"
                "print(m.pick_fzf(s)['id'])\n")
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.tmp), "CLAUDE_CONFIG_DIR": str(self.config)}
        r = subprocess.run([sys.executable, "-I", "-W", "ignore", "-c", code], capture_output=True,
                           text=True, env=env, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "aaaa")

    def test_no_claude_on_path_is_reported(self):
        self.add_both()
        (self.bin / "claude").unlink()
        r = self.run_it(stdin="1\n")
        self.assertEqual(r.returncode, 1)
        self.assertIn("claude is not on PATH", r.stderr)

    def test_a_title_the_output_cannot_encode_is_replaced_not_fatal(self):
        write_session(self.projects, "-alpha", "aaaa", [user(str(self.alpha), "deck \u2603 \U0001f680")])
        env = {"PATH": f"{self.bin}:/usr/bin:/bin", "HOME": str(self.tmp),
               "CLAUDE_CONFIG_DIR": str(self.config), "PYTHONIOENCODING": "ascii"}
        r = subprocess.run([sys.executable, str(SCRIPT), "--list"], capture_output=True, text=True,
                           env=env, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("deck ? ?", r.stdout)

    def test_no_projects_folder_and_unknown_option(self):
        self.assertEqual(self.run_it("--list").returncode, 1)
        r = self.run_it("--nope")
        self.assertEqual(r.returncode, 2)
        self.assertIn("unknown option", r.stderr)


if __name__ == "__main__":
    unittest.main()
