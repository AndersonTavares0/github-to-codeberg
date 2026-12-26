"""Offline tests for the repository picker. Run with python3 tests/test_picker.py."""
import http.client
import importlib.util
import io
import os
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("picker", str(ROOT / "lib" / "picker.py"))
picker = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(picker)


class PickerTests(unittest.TestCase):
    def test_fetch_page_validates_and_sends_pagination_auth(self):
        class Response:
            status = 200
            def __enter__(self): return self
            def __exit__(self, *args): pass
            def read(self, size):
                return b'[{"name":"Repo","full_name":"Alice/Repo","private":true,"archived":false}]'
        with mock.patch.object(picker.urllib.request, "build_opener") as build:
            urlopen = build.return_value.open
            urlopen.return_value = Response()
            result = picker.fetch_page("secret", 3)
        request = urlopen.call_args[0][0]
        self.assertIn("page=3", request.full_url)
        self.assertEqual(request.get_header("Authorization"), "token secret")
        self.assertEqual(result[0]["full_name"], "Alice/Repo")
        self.assertTrue(result[0]["private"])

    def test_filter_toggle_review_rename_and_confirm(self):
        repo = {"full_name": "Alice/Repo", "private": True, "archived": False}
        commands = iter(["1", "r", "edit 1 other/new-name", ""])
        stderr = io.StringIO()
        with mock.patch.object(picker, "fetch_page", return_value=[repo]):
            rows = picker.line_picker("other", "token", lambda _: next(commands), stderr)
        self.assertEqual(rows, [("Alice/Repo", "other/new-name")])
        self.assertIn("private", stderr.getvalue())

    def test_cancel_is_empty(self):
        with mock.patch.object(picker, "fetch_page", return_value=[]):
            self.assertEqual(picker.line_picker("me", "token", lambda _: "q", io.StringIO()), [])

    def test_export_never_overwrites_and_is_private(self):
        selected = {"Alice/Repo": {"full_name": "Alice/Repo", "_target": "me/new"}}
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, "repos.txt")
            output = io.StringIO()
            picker.export_selection(selected, "me", lambda _: path, output)
            self.assertEqual(pathlib.Path(path).read_text(), "Alice/Repo me/new\n")
            if os.name != "nt":
                self.assertEqual(os.stat(path).st_mode & 0o777, 0o600)
            picker.export_selection(selected, "me", lambda _: path, output)
            self.assertEqual(pathlib.Path(path).read_text(), "Alice/Repo me/new\n")
            self.assertIn("already exists", output.getvalue())

    def test_duplicate_destinations_cannot_be_confirmed(self):
        selected = {
            "a/one": {"full_name": "a/one", "_target": "me/same"},
            "b/two": {"full_name": "b/two", "_target": "me/same"},
        }
        cmds = iter(["", "q"])
        result = picker.review(selected, "me", lambda _: next(cmds), io.StringIO())
        self.assertIsNone(result)


    def test_navigation_and_filter_across_pages(self):
        keys = mock.Mock(KEY_DOWN=258, KEY_UP=259, KEY_LEFT=260, KEY_RIGHT=261,
                         KEY_BACKSPACE=263, A_BOLD=1, A_REVERSE=2)
        screen = mock.Mock()
        screen.getmaxyx.return_value = (12, 65)
        screen.getch.side_effect = [32, 261, ord("/"), ord("b"), 10, 32, ord("r")]
        first = {"full_name": "org/a", "private": True, "archived": False}
        second = dict(first, full_name="org/b")
        chosen = {}
        with mock.patch.object(picker, "PER_PAGE", 1), mock.patch.object(
                picker, "fetch_page", side_effect=[[first], [second]]):
            action = picker.browse(screen, keys, "token", chosen, {})
        self.assertEqual(action, "r")
        self.assertEqual(set(chosen), {"org/a", "org/b"})

    def test_repeated_next_stays_on_last_page(self):
        keys = mock.Mock(KEY_DOWN=258, KEY_UP=259, KEY_LEFT=260, KEY_RIGHT=261,
                         KEY_BACKSPACE=263, A_BOLD=1, A_REVERSE=2)
        screen = mock.Mock()
        screen.getmaxyx.return_value = (12, 65)
        screen.getch.side_effect = [261, 261, 32, ord("r")]
        repo = {"full_name": "org/a", "private": True, "archived": False}
        chosen = {}
        with mock.patch.object(picker, "PER_PAGE", 1), mock.patch.object(
                picker, "fetch_page", side_effect=[[repo], []]):
            picker.browse(screen, keys, "token", chosen, {})
        self.assertEqual(set(chosen), {"org/a"})

    def test_line_picker_handles_non_numeric_keys_and_caches_last_page(self):
        repo = {"full_name": "org/a", "private": False, "archived": False}
        commands = iter(["\u00b2", "n", "n", "1", "r", "edit \u00b2 me/new", ""])
        output = io.StringIO()
        with mock.patch.object(picker, "fetch_page", side_effect=[[repo], []]) as fetch:
            rows = picker.line_picker("me", "token", lambda _: next(commands), output)
        self.assertEqual(rows, [("org/a", "me/a")])
        self.assertEqual(fetch.call_count, 2)
        self.assertIn("Already on the last page.", output.getvalue())

    def test_review_returns_to_same_page_and_filter(self):
        keys = mock.Mock(KEY_DOWN=258, KEY_UP=259, KEY_LEFT=260, KEY_RIGHT=261,
                         KEY_BACKSPACE=263, A_BOLD=1, A_REVERSE=2)
        screen = mock.Mock()
        screen.getmaxyx.return_value = (12, 65)
        screen.getch.side_effect = [261, ord("/"), ord("b"), 10, ord("r"), 32, ord("q")]
        pages = {1: [{"full_name": "org/a", "private": False, "archived": False}],
                 2: [{"full_name": "org/b", "private": False, "archived": False}]}
        position, selected = [1, 0, ""], {}
        self.assertEqual(picker.browse(screen, keys, "token", selected, pages, position), "r")
        self.assertEqual(position, [2, 0, "b"])
        picker.browse(screen, keys, "token", selected, pages, position)
        self.assertEqual(set(selected), {"org/b"})

    def test_interrupted_response_is_reported(self):
        stderr = io.StringIO()
        with mock.patch.dict(os.environ, {"GITHUB_TOKEN": "secret", "PICKER_SCREEN": "false"}), \
                mock.patch.object(picker, "fetch_page", side_effect=http.client.IncompleteRead(b"")), \
                mock.patch("sys.stderr", stderr):
            self.assertEqual(picker.main(["me"]), 1)
        self.assertIn("Could not read GitHub repositories", stderr.getvalue())
        self.assertNotIn("secret", stderr.getvalue())

    @unittest.skipIf(os.name == "nt", "needs a Unix terminal")
    def test_real_terminal_keeps_stdout_clean(self):
        import fcntl
        import pty
        import select
        import struct
        import termios
        code = (
            "import runpy, sys\n"
            "m = runpy.run_path(sys.argv[1])\n"
            "m['main'].__globals__['fetch_page'] = lambda token, page: "
            "[{'full_name': 'org/a', 'private': True, 'archived': False}]\n"
            "sys.exit(m['main'](['me']))\n")
        master, slave = pty.openpty()
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
        env = dict(os.environ, GITHUB_TOKEN="secret", PICKER_SCREEN="true", TERM="xterm")
        process = subprocess.Popen(
            [sys.executable, "-I", "-c", code, str(ROOT / "lib" / "picker.py")],
            stdin=slave, stdout=subprocess.PIPE, stderr=slave, env=env)
        os.close(slave)
        try:
            seen = b""
            for expected, reply in ((b"r review", b" r"), (b"review> ", b"\n")):
                while expected not in seen:
                    ready, _, _ = select.select([master], [], [], 10)
                    self.assertTrue(ready, "terminal never showed {!r}: {!r}".format(expected, seen))
                    seen += os.read(master, 4096)
                os.write(master, reply)
            stdout, _ = process.communicate(timeout=10)
        finally:
            if process.poll() is None:
                process.kill()
                process.communicate()
            os.close(master)
        self.assertEqual(process.returncode, 0)
        self.assertEqual(stdout, b"org/a me/a\n")

    def test_small_terminal_returns_to_lines(self):
        screen = mock.Mock()
        screen.getmaxyx.return_value = (8, 40)
        self.assertEqual(picker.browse(screen, None, "token", {}, {}), "lines")

    def test_no_redirect_and_invalid_destination(self):
        self.assertIsNone(picker.NoRedirect().redirect_request(None, None, 302, "", {}, "https://example.org"))
        for target in ("other/repo", "me/..", "me/test.git", "me/-bad"):
            self.assertFalse(picker.valid_target(target, "me"))

    def test_clear_filter_and_keep_selection(self):
        first = {"full_name": "org/a", "private": True, "archived": False}
        cmds = iter(["f missing", "f", "1", "n", "1", "r", ""])
        with mock.patch.object(picker, "fetch_page", side_effect=[[first], [dict(first, full_name="org/b")]]):
            rows = picker.line_picker("me", "token", lambda _: next(cmds), io.StringIO())
        self.assertEqual(rows, [("org/a", "me/a"), ("org/b", "me/b")])


if __name__ == "__main__":
    unittest.main()
