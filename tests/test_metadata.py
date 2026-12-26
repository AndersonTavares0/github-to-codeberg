"""Unit tests for lib/metadata.py (stdlib only)."""

import base64
import io
import json
import os
import subprocess
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LIB_DIR = os.path.join(ROOT, "lib")
SCRIPT = os.path.join(LIB_DIR, "metadata.py")
sys.path.insert(0, LIB_DIR)

import metadata  # noqa: E402


class TestMetadataExtract(unittest.TestCase):
    def test_login_valid(self):
        self.assertEqual(metadata.extract({"login": "octo_user-1.0"}, "login"), "octo_user-1.0")

    def test_login_invalid(self):
        for bad in ("", ".", "..", "-flag", "has space", "a/b", "café", 123, None):
            with self.subTest(bad=bad):
                with self.assertRaises((ValueError, TypeError)):
                    metadata.extract({"login": bad}, "login")

    def test_login_mode_rejects_extra_arg(self):
        with self.assertRaises(ValueError):
            metadata.main(["login", "unused"], b'{"login":"owner"}')

    def test_source_visibility_and_internal(self):
        self.assertEqual(
            metadata.extract({"full_name": "Owner/Repo", "private": False, "visibility": "public"}, "source", "owner/repo"),
            "false",
        )
        self.assertEqual(
            metadata.extract({"full_name": "owner/repo", "private": False, "visibility": "internal"}, "source", "owner/repo"),
            "true",
        )
        self.assertEqual(
            metadata.extract({"full_name": "owner/repo", "private": True, "visibility": "public"}, "source", "owner/repo"),
            "true",
        )
        self.assertEqual(
            metadata.extract({"full_name": "owner/repo", "private": False}, "source", "owner/repo"),
            "false",
        )
        for bad_vis in ("restricted", None, 1):
            with self.subTest(bad_vis=bad_vis):
                with self.assertRaises(ValueError):
                    metadata.extract(
                        {"full_name": "owner/repo", "private": False, "visibility": bad_vis},
                        "source",
                        "owner/repo",
                    )

    def test_target_internal_is_not_private(self):
        repo = {"full_name": "owner/repo", "private": False, "internal": True}
        self.assertEqual(metadata.extract(repo, "target", "owner/repo"), "false")
        repo["private"] = True
        self.assertEqual(metadata.extract(repo, "target", "owner/repo"), "true")

    def test_target_empty(self):
        for value, expected in ((True, "true"), (False, "false"), (None, "false")):
            with self.subTest(value=value):
                repo = {"full_name": "owner/repo", "private": False, "empty": value}
                self.assertEqual(metadata.extract(repo, "target_empty", "owner/repo"), expected)
        with self.assertRaises(ValueError):
            metadata.extract({"full_name": "owner/other", "private": False}, "target_empty", "owner/repo")

    def test_strict_private_boolean(self):
        for bad in (1, 0, "true", "false", None):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    metadata.extract({"full_name": "owner/repo", "private": bad}, "target", "owner/repo")

    def test_full_name_ascii_and_mismatch(self):
        with self.assertRaises(ValueError):
            metadata.extract({"full_name": "other/repo", "private": False}, "target", "owner/repo")
        # Kelvin sign U+212A lowercases to 'k' in Unicode and must be rejected.
        with self.assertRaises(ValueError):
            metadata.extract({"full_name": "\u212a/repo", "private": False}, "target", "k/repo")

    def test_source_info_and_target_info(self):
        self.assertEqual(
            metadata.extract(
                {"full_name": "owner/repo", "private": True, "default_branch": "develop"},
                "source_info",
                "owner/repo",
            ),
            "true\tdevelop",
        )
        for bad_branch in ("bad..branch", "foo/.bar", "foo.lock/bar", "café", "a b", ".hidden", "end.lock"):
            with self.subTest(bad_branch=bad_branch):
                self.assertEqual(
                    metadata.extract(
                        {"full_name": "owner/repo", "private": False, "default_branch": bad_branch},
                        "target_info",
                        "owner/repo",
                    ),
                    "false\t",
                )
        self.assertEqual(
            metadata.extract(
                {"full_name": "owner/repo", "private": False, "default_branch": "release/v1.0"},
                "source_info",
                "owner/repo",
            ),
            "false\trelease/v1.0",
        )

    def test_duplicate_keys_and_non_dict(self):
        with self.assertRaises(ValueError):
            metadata.main(["source", "owner/repo"], b'{"full_name":"owner/repo","private":true,"private":false}')
        for raw in (b"[]", b"null", b"123", b"{"):
            with self.subTest(raw=raw):
                with self.assertRaises(ValueError):
                    metadata.main(["source", "owner/repo"], raw)

    def test_unknown_field_and_arg_count(self):
        with self.assertRaises(ValueError):
            metadata.extract({"full_name": "owner/repo", "private": False}, "bogus", "owner/repo")
        with self.assertRaises(ValueError):
            metadata.main([], b"{}")
        with self.assertRaises(ValueError):
            metadata.main(["source"], b"{}")
        with self.assertRaises(ValueError):
            metadata.main(["create_payload", "only-name"], b"")

    def test_payload_builders(self):
        self.assertEqual(
            json.loads(metadata.build_create_payload("my-repo", "true")),
            {"name": "my-repo", "private": True},
        )
        self.assertEqual(
            json.loads(metadata.build_create_payload("my-repo", "false")),
            {"name": "my-repo", "private": False},
        )
        self.assertEqual(
            json.loads(metadata.build_branch_payload("main")),
            {"default_branch": "main"},
        )
        for bad_name in ("-bad", "..", ".", "a/b", 'a"b'):
            with self.subTest(bad_name=bad_name):
                with self.assertRaises(ValueError):
                    metadata.build_create_payload(bad_name, "true")
        for bad_branch in ("", "foo/.bar", "foo.lock/bar", "a..b", "café"):
            with self.subTest(bad_branch=bad_branch):
                with self.assertRaises(ValueError):
                    metadata.build_branch_payload(bad_branch)

    def test_payload_modes_do_not_block_on_open_stdin(self):
        proc = subprocess.Popen(
            [sys.executable, "-I", SCRIPT, "create_payload", "demo", "true"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        try:
            stdout_data = proc.stdout.read()
            self.assertEqual(proc.wait(timeout=5), 0)
            self.assertEqual(stdout_data, b'{"name":"demo","private":true}')
        finally:
            if proc.stdin:
                proc.stdin.close()
            if proc.stdout:
                proc.stdout.close()
            if proc.stderr:
                proc.stderr.close()

    def test_basic_auth(self):
        raw = b"user:secr3t+/[*]?&="
        encoded = metadata.main(["basic_auth"], raw)
        self.assertEqual(encoded, base64.b64encode(raw).decode("ascii"))

    def test_redact_stream_handles_cr_and_lf_progress(self):
        out = io.BytesIO()
        data = (
            b"Receiving objects: 50% tok-secret\r"
            b"Receiving objects: 100% b64-secret, done.\n"
            b"tail tok-secret"
        )
        metadata.redact_stream(io.BytesIO(data), out, ["tok-secret", "b64-secret"])
        self.assertEqual(
            out.getvalue(),
            b"Receiving objects: 50% [REDACTED]\r"
            b"Receiving objects: 100% [REDACTED], done.\n"
            b"tail [REDACTED]",
        )

    def test_redaction_discards_oversized_records_and_recovers(self):
        secret = b"placeholder-credential"
        out = io.BytesIO()
        data = b"x" * 69624 + secret + b"\rnormal " + secret + b"\n" + b"x" * 70000
        metadata.redact_stream(io.BytesIO(data), out, [secret.decode("ascii")])
        self.assertEqual(out.getvalue(),
                         b"[OMITTED: oversized Git output]\rnormal [REDACTED]\n"
                         b"[OMITTED: oversized Git output]")

    def test_cli_output_exact_ascii_and_sanitized_errors(self):
        ok = subprocess.run(
            [sys.executable, "-I", SCRIPT, "source", "owner/repo"],
            input=b'{"full_name":"owner/repo","private":false}',
            capture_output=True,
            check=False,
        )
        self.assertEqual(ok.returncode, 0)
        self.assertEqual(ok.stdout, b"false")

        bad = subprocess.run(
            [sys.executable, "-I", SCRIPT, "source", "owner/repo"],
            input=b'{"full_name":"owner/repo","private":"secret-value"}',
            capture_output=True,
            check=False,
        )
        self.assertNotEqual(bad.returncode, 0)
        self.assertNotIn(b"secret-value", bad.stderr)
        self.assertIn(b"Invalid API response", bad.stderr)


if __name__ == "__main__":
    unittest.main()
