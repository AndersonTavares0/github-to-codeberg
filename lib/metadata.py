"""Validate API metadata and build JSON payloads for migrate.sh."""

import base64
import json
import os
import re
import sys

VALID_NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")
BAD_BRANCH_RE = re.compile(r"[\s\x00-\x1f\x7f~^:?*\[\\]")


def _is_ascii(value):
    return isinstance(value, str) and all(ord(ch) < 128 for ch in value)


def _no_duplicate_keys(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError("duplicate JSON key")
        obj[key] = value
    return obj


def _parse_json(raw):
    data = json.loads(raw, object_pairs_hook=_no_duplicate_keys)
    if not isinstance(data, dict):
        raise ValueError("expected JSON object")
    return data


def _validate_login(login):
    if (
        not _is_ascii(login)
        or not VALID_NAME_RE.fullmatch(login)
        or login in (".", "..")
        or login.startswith("-")
    ):
        raise ValueError("invalid login")
    return login


def _validate_branch(branch):
    if not _is_ascii(branch) or not branch:
        return ""
    if (
        BAD_BRANCH_RE.search(branch)
        or ".." in branch
        or "@{" in branch
        or "//" in branch
        or branch.startswith("/")
        or branch.endswith("/")
        or branch == "@"
    ):
        return ""
    for segment in branch.split("/"):
        if not segment or segment.startswith(".") or segment.endswith(".lock"):
            return ""
    return branch


def _extract_repo(data, field, expected):
    full_name = data["full_name"]
    if not _is_ascii(full_name) or not _is_ascii(expected):
        raise ValueError("non-ASCII repository name")
    if full_name.lower() != expected.lower():
        raise ValueError("repository identity mismatch")
    private = data["private"]
    if type(private) is not bool:
        raise ValueError("private must be a boolean")
    if field in ("source", "source_info"):
        # An internal repository must never become public.
        visibility = data.get("visibility", "private" if private else "public")
        if visibility not in ("private", "public", "internal"):
            raise ValueError("invalid visibility")
        private = private or visibility != "public"
    # Targets use only the repository's own flag. Forgejo sets "internal" on a
    # non-private repository whose owner profile is private; it becomes public
    # as soon as the owner changes that profile setting.
    private_str = "true" if private else "false"
    if field in ("source_info", "target_info"):
        branch = _validate_branch(data.get("default_branch", ""))
        return f"{private_str}\t{branch}"
    return private_str


def extract(data, field, expected=""):
    if field == "login":
        return _validate_login(data["login"])
    if field in ("source", "target", "source_info", "target_info"):
        return _extract_repo(data, field, expected)
    if field == "target_empty":
        _extract_repo(data, "target", expected)
        return "true" if data.get("empty") is True else "false"
    raise ValueError("unknown field")


def build_create_payload(name, private_str):
    if (
        not _is_ascii(name)
        or not VALID_NAME_RE.fullmatch(name)
        or name in (".", "..")
        or name.startswith("-")
    ):
        raise ValueError("invalid repository name")
    if private_str not in ("true", "false"):
        raise ValueError("invalid privacy value")
    return json.dumps({"name": name, "private": private_str == "true"}, separators=(",", ":"))


def build_branch_payload(branch):
    valid = _validate_branch(branch)
    if not valid:
        raise ValueError("invalid branch name")
    return json.dumps({"default_branch": valid}, separators=(",", ":"))


def redact_stream(in_stream, out_stream, secrets):
    """Stream lines and carriage-return progress updates while redacting secrets."""
    ordered = sorted({s.encode("utf-8") for s in secrets if s}, key=len, reverse=True)
    limit = 65536
    buf = bytearray()
    oversized = False
    read = getattr(in_stream, "read1", in_stream.read)
    delimiter = re.compile(rb"[\r\n]")

    def emit(ending):
        if oversized:
            segment = b"[OMITTED: oversized Git output]"
        else:
            segment = bytes(buf)
            for secret in ordered:
                segment = segment.replace(secret, b"[REDACTED]")
        out_stream.write(segment + ending)
        out_stream.flush()

    def append(fragment):
        nonlocal oversized
        if not oversized:
            if len(buf) + len(fragment) <= limit:
                buf.extend(fragment)
            else:
                # Never emit a partial record that could split a credential.
                buf.clear()
                oversized = True

    while True:
        chunk = read(4096)
        if not chunk:
            break
        start = 0
        for match in delimiter.finditer(chunk):
            append(chunk[start:match.start()])
            emit(match.group())
            buf.clear()
            oversized = False
            start = match.end()
        append(chunk[start:])
    if buf or oversized:
        emit(b"")


def main(argv, stdin_bytes=None):
    if not argv:
        raise ValueError("missing mode")
    mode = argv[0]
    if mode == "redact_stream":
        if len(argv) != 1:
            raise ValueError("unexpected arguments")
        secrets = [
            os.environ.pop(name, "")
            for name in ("GH_BASIC_AUTH", "CB_BASIC_AUTH", "GITHUB_TOKEN", "CODEBERG_TOKEN")
        ]
        redact_stream(sys.stdin.buffer, sys.stdout.buffer, secrets)
        return ""
    if mode == "create_payload":
        if len(argv) != 3:
            raise ValueError("expected name and privacy")
        return build_create_payload(argv[1], argv[2])
    if mode == "branch_payload":
        if len(argv) != 2:
            raise ValueError("expected branch name")
        return build_branch_payload(argv[1])
    if stdin_bytes is None:
        stdin_bytes = sys.stdin.buffer.read()
    if mode == "basic_auth":
        if len(argv) != 1:
            raise ValueError("unexpected arguments")
        return base64.b64encode(stdin_bytes).decode("ascii")
    if mode == "login":
        if len(argv) != 1:
            raise ValueError("unexpected arguments")
        return extract(_parse_json(stdin_bytes), "login", "")
    if mode in ("source", "target", "source_info", "target_info", "target_empty"):
        if len(argv) != 2:
            raise ValueError("expected repository name")
        return extract(_parse_json(stdin_bytes), mode, argv[1])
    raise ValueError("unknown mode")


if __name__ == "__main__":
    try:
        value = main(sys.argv[1:])
        sys.stdout.buffer.write(value.encode("ascii"))
    except (ValueError, KeyError, TypeError, AttributeError, RecursionError, UnicodeError):
        sys.exit("Invalid API response. Check repository identity and visibility.")
