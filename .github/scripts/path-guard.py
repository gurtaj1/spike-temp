# Stage I (I3, M3): the path-guard check. Given a PR's commits in a bare repo (fetched, never
# checked out), refuses agent work that touches what an agent must not change. Reads git
# objects only (rev-list, cat-file, diff-tree, ls-tree); never runs anything from the PR.
# path-guard.yml runs this file and reads protected-paths.txt from a checkout of main, never
# from the PR, since the agent App can write .github/scripts/.
#
# A PR is agent work if its author is a bot (type Bot, or a login ending in [bot]) or its
# head branch starts with agent/. Agent work is refused if any commit, or the PR as a whole:
#   - touches a path in protected-paths.txt (renames count as delete + add, so both sides)
#   - touches anything under .github/, .devcontainer/ or .vscode/ (any component, any case)
#   - touches .claude/ or .mcp.json, .gitmodules or a .git path (any component, any case)
#   - adds or changes a symlink, a submodule, or a mode other than 100644 or 100755
#   - sets a filter, diff or merge attribute in a .gitattributes
#   - has a path outside printable ASCII, or is a merge commit
# Rules from push-check.py (stage G). Other PRs pass with a note: workflow PRs by people
# legitimately touch .github/.
#
# Usage: path-guard.py <git dir> <base sha> <head sha> <protected-paths file>
#          --author <login> --author-type <type> --head-ref <ref>
#   base: main's commit; the PR's commits are base..head.
# Prints REFUSE <reason> lines (paths shown as printable ASCII), counts and fixed words.
# Exit status: 0 passed, 1 refused, 2 couldn't check.
import re
import subprocess
import sys

MAX_COMMITS = 250
MAX_PATHS = 3000
SHA = re.compile(r"^[0-9a-f]{40}$")
LOGIN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]{0,38}(\[bot\])?$")
REF = re.compile(r"^[A-Za-z0-9._/-]{1,255}$")
PROTECTED_DIRS = {".github", ".devcontainer", ".vscode"}
PROTECTED_AGENT_CONFIG = {".claude", ".mcp.json"}
ALLOWED_MODES = {b"100644", b"100755"}

refusals = []


def refuse(msg):
    refusals.append(msg)


def git(gitdir, *args):
    env = {"PATH": "/usr/bin:/bin", "HOME": "/nonexistent", "LC_ALL": "C",
           "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0",
           "GIT_SSH_COMMAND": "/usr/bin/false", "GIT_ASKPASS": "/usr/bin/false"}
    cmd = ["git", "--no-pager", "--git-dir", gitdir,
           "-c", "core.hooksPath=/dev/null", "-c", "credential.helper=", "-c", "protocol.allow=never",
           "-c", "core.fsmonitor=false", "-c", "gc.auto=0", "-c", "core.quotePath=true"] + list(args)
    r = subprocess.run(cmd, capture_output=True, env=env, cwd="/", timeout=120)
    if r.returncode != 0:
        raise RuntimeError(f"git {args[0]} failed (exit {r.returncode})")
    return r.stdout


def show_path(b):
    """PR-made bytes for a public log: printable ASCII only, anything else as \\xNN."""
    return "".join(chr(c) if 0x20 <= c <= 0x7E and c != 0x5C else "\\x%02x" % c for c in b)


def load_protected(path):
    """One entry per line: ending in / is a folder prefix, anything else an exact path."""
    entries = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#"):
                entries.append(line.lower())
    if not entries:
        raise ValueError("protected-paths.txt has no entries")
    return entries


def check_path(path, where, protected):
    """path: bytes, as git stores it."""
    if not path or any(not 0x20 <= c <= 0x7E for c in path):
        refuse(f"{where}: a path has characters outside printable ASCII: {show_path(path)}")
        return
    low = path.decode().lower()
    for e in protected:
        if (e.endswith("/") and low.startswith(e)) or low == e:
            refuse(f"{where}: changes {show_path(path)}, a protected path ({e})")
    for p in low.split("/"):
        if p in PROTECTED_DIRS:
            refuse(f"{where}: changes {show_path(path)}, under {p}/ (ignoring case)")
        if p in PROTECTED_AGENT_CONFIG:
            refuse(f"{where}: changes {show_path(path)}, agent configuration ({p})")
        if p == ".git":
            refuse(f"{where}: changes {show_path(path)}, a .git path")
        if p == ".gitmodules":
            refuse(f"{where}: changes {show_path(path)}, submodule config")


def check_attributes(gitdir, blob, path, where):
    data = git(gitdir, "cat-file", "blob", blob.decode())
    if re.search(rb"(^|\s)-?(filter|diff|merge)(=|\s|$)", data, re.M):
        refuse(f"{where}: {show_path(path)} sets a filter, diff or merge attribute")


def parse_raw_z(out):
    """diff-tree -r -z --raw: ':old new oldsha newsha status\\0path\\0', renames off."""
    items = out.split(b"\0")
    i = 0
    while i < len(items) - 1:
        meta = items[i]
        if not meta.startswith(b":"):
            raise RuntimeError("unexpected diff-tree output")
        old_mode, new_mode, _old_sha, new_sha, status = meta[1:].split(b" ")
        path = items[i + 1]
        i += 2
        yield old_mode, new_mode, new_sha, status, path


def check_diff(gitdir, out, where, protected):
    n = 0
    for old_mode, new_mode, new_sha, status, path in parse_raw_z(out):
        n += 1
        if n > MAX_PATHS:
            refuse(f"{where}: changes more than {MAX_PATHS} paths")
            break
        check_path(path, where, protected)
        for mode in (old_mode, new_mode):
            if mode == b"120000":
                refuse(f"{where}: {show_path(path)} is a symlink")
            elif mode == b"160000":
                refuse(f"{where}: {show_path(path)} is a submodule")
        if new_mode not in ALLOWED_MODES and new_mode not in (b"000000", b"120000", b"160000"):
            refuse(f"{where}: {show_path(path)} has mode {new_mode.decode()}")
        if path.split(b"/")[-1].lower() == b".gitattributes" and status != b"D" and new_mode in ALLOWED_MODES:
            check_attributes(gitdir, new_sha, path, where)
    return n


def parse_args(argv):
    if len(argv) != 11 or argv[5] != "--author" or argv[7] != "--author-type" or argv[9] != "--head-ref":
        return None
    gitdir, base, head, protected = argv[1:5]
    author, author_type, head_ref = argv[6], argv[8], argv[10]
    if not (SHA.match(base) and SHA.match(head) and LOGIN.match(author) and REF.match(head_ref)
            and author_type in ("User", "Bot", "Organization")):
        return None
    return gitdir, base, head, protected, author, author_type, head_ref


def main():
    args = parse_args(sys.argv)
    if not args:
        print("usage: path-guard.py <git dir> <base sha> <head sha> <protected-paths file> "
              "--author <login> --author-type <User|Bot> --head-ref <ref>")
        return 2
    gitdir, base, head, protected_file, author, author_type, head_ref = args
    agent = author_type == "Bot" or author.endswith("[bot]") or head_ref.startswith("agent/")
    try:
        protected = load_protected(protected_file)
        commits = git(gitdir, "rev-list", "--reverse", f"{base}..{head}").decode().split()
        merges = git(gitdir, "rev-list", "--min-parents=2", f"{base}..{head}").decode().split()
        print(f"path-guard: {len(commits)} commits, {len(merges)} merge commits, "
              f"{len(protected)} protected entries, agent work: {'yes' if agent else 'no'}")
        if not agent:
            print(f"path-guard: pass (note: author {author} is not a bot and the head branch "
                  "isn't agent/, so the paths aren't checked)")
            return 0
        if not commits:
            refuse("the PR adds no commits on top of main")
        if len(commits) > MAX_COMMITS:
            refuse(f"the PR has {len(commits)} commits, more than {MAX_COMMITS}")
            commits = commits[:MAX_COMMITS]
        if merges:
            refuse(f"the PR has {len(merges)} merge commits; agent work must be a straight line")
        for sha in commits:
            out = git(gitdir, "diff-tree", "-r", "-z", "--no-renames", "--no-commit-id", "--raw",
                      "--no-ext-diff", "--no-textconv", "--root", sha)
            check_diff(gitdir, out, f"commit {sha[:7]}", protected)
        base_for_diff = git(gitdir, "merge-base", base, head).strip().decode()
        out = git(gitdir, "diff-tree", "-r", "-z", "--no-renames", "--raw", "--no-ext-diff",
                  "--no-textconv", base_for_diff, head)
        n = check_diff(gitdir, out, "the PR as a whole", protected)
        print(f"path-guard: the PR as a whole changes {n} paths")
    except (RuntimeError, ValueError, OSError, subprocess.TimeoutExpired) as e:
        print(f"path-guard: FAIL: couldn't check: {e}")
        return 2
    for r in dict.fromkeys(refusals):
        print(f"REFUSE {r}")
    if refusals:
        print(f"path-guard: FAIL: {len(set(refusals))} problems")
        return 1
    print("path-guard: pass")
    return 0


if __name__ == "__main__":
    sys.exit(main())
