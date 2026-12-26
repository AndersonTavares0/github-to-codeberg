#!/usr/bin/env python3
"""Read-only GitHub repository picker. stdout is reserved for migration rows."""
import http.client
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

PER_PAGE = 30
REPO_RE = re.compile(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def prompt(label):
    print(label, end="", file=sys.stderr, flush=True)
    return input()


def fetch_page(token, page):
    query = urllib.parse.urlencode({"per_page": PER_PAGE, "page": page, "sort": "full_name"})
    req = urllib.request.Request(
        "https://api.github.com/user/repos?" + query,
        headers={"Authorization": "token " + token,
                 "Accept": "application/vnd.github+json",
                 "User-Agent": "github-to-codeberg-picker"})
    with urllib.request.build_opener(NoRedirect).open(req, timeout=30) as response:
        if response.status != 200:
            raise ValueError("GitHub returned HTTP {}".format(response.status))
        raw = response.read(10485761)
        if len(raw) > 10485760:
            raise ValueError("Unexpectedly large GitHub response")
        value = json.loads(raw.decode("utf-8"))
    if not isinstance(value, list):
        raise ValueError("GitHub returned an unexpected repository list")
    repos = []
    for item in value:
        if not isinstance(item, dict):
            continue
        name, full = item.get("name"), item.get("full_name")
        if (isinstance(name, str) and isinstance(full, str) and
                REPO_RE.fullmatch(full) and full.rsplit("/", 1)[-1].lower() == name.lower()):
            repos.append({"full_name": full, "private": item.get("private") is not False or item.get("visibility", "public") != "public",
                          "archived": bool(item.get("archived"))})
    return repos


def row_number(value):
    if re.fullmatch(r"[0-9]{1,9}", value):
        return int(value)
    return 0


def line_picker(login, token, input_fn=prompt, output=sys.stderr, selected=None):
    """Portable fallback; commands: filter, next, prev, toggle number, review, export, q."""
    pages, page, query = {}, 1, ""
    if selected is None:
        selected = {}
    while True:
        if page not in pages:
            print("Loading GitHub page {}...".format(page), file=output)
            pages[page] = fetch_page(token, page)
        if not pages[page] and page > 1:
            print("Already on the last page.", file=output)
            page -= 1
        visible = [r for r in pages[page] if query.casefold() in r["full_name"].casefold()]
        print("\nGitHub repositories | page {} | filter={!r} | selected {}".format(
            page, query, len(selected)), file=output)
        for i, repo in enumerate(visible, 1):
            flags = ("private" if repo["private"] else "public") + (", archived" if repo["archived"] else "")
            mark = "[x]" if repo["full_name"] in selected else "[ ]"
            print("{:2}. {} {}  ({})".format(i, mark, repo["full_name"], flags), file=output)
        print("Commands: number=toggle | f TEXT=filter page, f=clear | n/p=page | r=review | e=export | q=cancel", file=output)
        try:
            command = input_fn("picker> ").strip()
        except (EOFError, KeyboardInterrupt):
            return []
        if command.lower() in ("q", "quit", "cancel"):
            return []
        if command.lower() == "n":
            page += 1
        elif command.lower() == "p":
            page = max(1, page - 1)
        elif command == "f" or command.startswith("f "):
            query = command[2:].strip()
        elif command.lower() in ("r", "review"):
            result = review(selected, login, input_fn, output)
            if result is not None:
                return result
        elif command.lower() in ("e", "export"):
            export_selection(selected, login, input_fn, output)
        elif 1 <= row_number(command) <= len(visible):
            repo = visible[row_number(command) - 1]
            if repo["full_name"] in selected:
                del selected[repo["full_name"]]
            else:
                selected[repo["full_name"]] = repo
        else:
            print("Unknown command.", file=output)


def review(selected, login, input_fn=prompt, output=sys.stderr):
    """Review and edit source->destination rows; returns rows, or None to continue."""
    while True:
        if not selected:
            print("Nothing selected.", file=output)
            return None
        rows = [(repo, selected[repo].get("_target", "{}/{}".format(
            login, repo.split("/", 1)[1]))) for repo in selected]
        destinations = [target.casefold() for _, target in rows]
        print("\nReview selection", file=output)
        for i, (source, target) in enumerate(rows, 1):
            print("{}. {} -> {}".format(i, source, target), file=output)
        if len(destinations) != len(set(destinations)):
            print("Duplicate destinations detected; edit before confirming.", file=output)
        print("Enter=confirm | edit NUMBER owner/repo | q=back", file=output)
        try:
            command = input_fn("review> ").strip()
        except (EOFError, KeyboardInterrupt):
            return []
        if not command:
            if len(destinations) == len(set(destinations)):
                return rows
        elif command.lower() in ("q", "back"):
            return None
        else:
            parts = command.split()
            if len(parts) == 3 and parts[0].lower() == "edit":
                idx, destination = row_number(parts[1]) - 1, parts[2]
                if 0 <= idx < len(rows) and valid_target(destination, login) and not any(
                        j != idx and row[1].casefold() == destination.casefold()
                        for j, row in enumerate(rows)):

                    # Preserve the reviewed edit in the in-memory selection map.
                    selected[rows[idx][0]]["_target"] = destination
                else:
                    print("Invalid or duplicate destination.", file=output)
            else:
                print("Invalid review command.", file=output)


def valid_target(target, login):
    return (REPO_RE.fullmatch(target) and target.split("/")[0].lower() == login.lower()
            and ".." not in target and not target.lower().endswith(".git")
            and not any(part == "." or part.startswith("-") for part in target.split("/")))


def export_selection(selected, login, input_fn=prompt, output=sys.stderr):
    rows = [(src, info.get("_target", "{}/{}".format(login, src.split("/", 1)[1])))
            for src, info in selected.items()]
    if len({dst.lower() for _, dst in rows}) != len(rows):
        print("Review duplicate destinations before exporting.", file=output)
        return
    if not rows:
        print("Nothing selected to export.", file=output)
        return
    try:
        path = input_fn("Export path (existing files are never overwritten): ").strip()
    except (EOFError, KeyboardInterrupt):
        return
    if not path:
        return
    try:
        # Exclusive create is atomic and avoids overwriting private names accidentally.
        with open(path, "x", encoding="utf-8", newline="\n",
                  opener=lambda name, flags: os.open(name, flags, 0o600)) as stream:
            for source, target in rows:
                stream.write("{} {}\n".format(source, target))
        print("Exported {} rows to {}.".format(len(rows), path), file=output)
    except FileExistsError:
        print("Export refused: file already exists.", file=output)
    except OSError as exc:
        print("Export failed: {}".format(exc), file=output)


def browse(screen, keys, token, selected, pages, position=None):
    """Return a command to the line-based review/export step."""
    page, cursor, query = position if position is not None else (1, 0, "")
    filtering = False
    while True:
        height, width = screen.getmaxyx()
        if height < 9 or width < 48:
            return "lines"
        if page not in pages:
            screen.erase()
            screen.addstr(0, 0, "Loading GitHub page {}...".format(page))
            screen.refresh()
            pages[page] = fetch_page(token, page)
        if not pages[page] and page > 1:
            page -= 1
        items = [r for r in pages[page] if query.lower() in r["full_name"].lower()]
        cursor = max(0, min(cursor, len(items) - 1))
        size = height - 5
        start = cursor // size * size
        screen.erase()
        screen.addnstr(0, 0, "GitHub  /  page {}  /  {} selected".format(page, len(selected)),
                       width - 1, keys.A_BOLD)
        screen.addnstr(1, 0, "Filter this page: " + query + ("_" if filtering else ""), width - 1)
        if not items:
            screen.addstr(3, 0, "No matches on this page.")
        for i in range(start, min(start + size, len(items))):
            repo = items[i]
            name = repo["full_name"]
            line = "[{}] {}{}  {}".format("x" if name in selected else " ",
                                         "PRIVATE" if repo["private"] else "public ",
                                         " archived" if repo["archived"] else "", name)
            screen.addnstr(i - start + 3, 0, line, width - 1, keys.A_REVERSE if i == cursor else 0)
        screen.addnstr(height - 2, 0, "Up/down move   Space select   Left/right page", width - 1)
        screen.addnstr(height - 1, 0, "Enter apply   Esc clear" if filtering else
                       "/ filter   r review   e export   q quit", width - 1)
        screen.refresh()
        key = screen.getch()
        if filtering:
            if key in (10, 13, 27):
                filtering = False
                if key == 27:
                    query = ""
            elif key in (8, 127, keys.KEY_BACKSPACE):
                query = query[:-1]
            elif 32 <= key <= 126:
                query += chr(key)
            cursor = 0
        elif key == ord("/"):
            filtering = True
        elif key in (keys.KEY_DOWN, keys.KEY_UP):
            cursor += 1 if key == keys.KEY_DOWN else -1
        elif key == keys.KEY_RIGHT and pages.get(page + 1) != []:
            page, cursor = page + 1, 0
        elif key == keys.KEY_LEFT:
            page, cursor = max(1, page - 1), 0
        elif key == 32 and items:
            repo = items[cursor]
            name = repo["full_name"]
            if name in selected:
                del selected[name]
            else:
                selected[name] = repo
        elif key in (ord("r"), ord("e"), ord("q")):
            if position is not None:
                position[:] = [page, cursor, query]
            return chr(key)


def screen_picker(login, token):
    selected, pages = {}, {}
    position = [1, 0, ""]
    try:
        import curses
    except ImportError:
        return line_picker(login, token)
    while True:
        # Bash captures stdout for queue rows. Keep terminal control bytes on stderr.
        saved = os.dup(1)
        try:
            os.dup2(2, 1)
            command = curses.wrapper(browse, curses, token, selected, pages, position)
        except curses.error:
            command = "lines"
        finally:
            os.dup2(saved, 1)
            os.close(saved)
        if command == "lines":
            return line_picker(login, token, selected=selected)
        if command == "q":
            return []
        if command == "e":
            export_selection(selected, login)
        else:
            rows = review(selected, login)
            if rows is not None:
                return rows


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if len(argv) != 1 or not REPO_RE.fullmatch(argv[0] + "/repo"):
        print("Usage: picker.py CODEBERG_LOGIN", file=sys.stderr)
        return 2
    token = os.environ.pop("GITHUB_TOKEN", "")
    if not token or any(ch.isspace() for ch in token):
        print("Set GITHUB_TOKEN in the environment.", file=sys.stderr)
        return 2
    login = argv[0]
    if not re.fullmatch(r"[A-Za-z0-9._-]+", login) or login in (".", ".."):
        print("Invalid Codeberg login.", file=sys.stderr)
        return 2
    try:
        use_screen = (os.environ.get("PICKER_SCREEN") == "true" and
                      os.environ.get("TERM", "dumb") != "dumb" and
                      sys.stdin.isatty() and sys.stderr.isatty())
        rows = screen_picker(login, token) if use_screen else line_picker(login, token)
    except KeyboardInterrupt:
        return 0
    except (OSError, ValueError, http.client.HTTPException) as exc:
        print("Could not read GitHub repositories ({}). Check token access and connectivity.".format(
            getattr(exc, "code", "request failed")), file=sys.stderr)
        return 1
    for source, target in rows:
        print("{} {}".format(source, target))
    return 0


if __name__ == "__main__":
    sys.exit(main())
