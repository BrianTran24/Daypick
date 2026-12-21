#!/usr/bin/env python3
"""Daypick local pre-commit check. Only inspect Git identities and index blobs."""
import gzip
import hashlib
import io
import os
from pathlib import Path
import re
import subprocess
import sys
import zlib

LIMIT = 16 * 1024 * 1024
PRIVATE_DIRS = {".idea", "xcuserdata", "deriveddata", "backups"}
PRIVATE_NAMES = {"workspace.json", "collaboration.json", "id_rsa", "id_ed25519", ".env"}
PRIVATE_SUFFIXES = (".enc", ".key", ".pem", ".p8", ".p12", ".pfx", ".keychain",
                    ".keychain-db", ".mobileprovision", ".provisionprofile", ".iml", ".xcuserstate")
RULES = {
    "private key": rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY(?: BLOCK)?-----",
    "GitHub credential": rb"(?:gh[pousr]_[A-Za-z0-9_]{30,}|github_pat_[A-Za-z0-9_]{40,})",
    "cloud service or API credential": rb"(?:AKIA|ASIA)[A-Z0-9]{16}|AIza[\w-]{35}|(?:sk-|xox[bpars]-|glpat-)[\w-]{20,}",
    "authorization data": rb"(?i)\b(?:bearer|basic)[ \t]+[a-z0-9_./+=-]{20,}|https?://[^/\s:@]+:[^/\s@]+@",
    "plaintext credential": (
        rb"""(?i)\b(?:[\w-]*?(?:token|password|passphrase|secret|api[_-]?key|private[_-]?key))"""
        rb"""["']?[ \t]*[:=][ \t]*(?:["'][^"'\r\n\\]{12,}["']|[a-z0-9_+/=-]{20,})"""
    ),
    "personal email address": rb"(?i)[\w.+-]+@(?:gmail|googlemail|outlook|hotmail|icloud|qq|163|126|yahoo)\.com\b",
    "local user directory": rb"/Users/[A-Za-z0-9._-]+/|/private/var/folders/[a-z0-9]{2}/",
    "Xcode development team ID": rb"""["']?DEVELOPMENT_TEAM["']?\s*[:=]\s*["']?[A-Z0-9]{10}\b""",
}
RULES = {label: re.compile(pattern) for label, pattern in RULES.items()}


# Reviewed test literals, matched by exact bytes and path. Never exempt a whole test file.
FIXTURES = {
    "tests/GitTests.swift": {"3e55290b401d6a7b"},
    "tests/GitHubOAuthTests.swift": {"0eb1aba114e4993d"},
    "tests/MultiRepositoryTests.swift": {"c0cf4b11aa2d494f", "ea64a53aed59c9e3", "5bbfcdb92b4ac079"},
    "tests/NativeTests.swift": {"4a632336faec8a38"},
    "tests/RepositorySyncTests.swift": {"cba9bcf6ddf009f4", "4a632336faec8a38"},
    "tests/StorageTests.swift": {"837fda61d46ffe48"},
}


def git(*args):
    return subprocess.check_output(["git", "--no-replace-objects", *args], stderr=subprocess.DEVNULL)


def private_path(path):
    path = path.lower()
    *folders, name = path.split("/")
    return (bool(PRIVATE_DIRS.intersection(folders)) or name in PRIVATE_NAMES
            or name.endswith(PRIVATE_SUFFIXES) or (name.startswith(".env.") and name != ".env.example")
            or path == "daypickpreview/daypickpreview.xcodeproj/project.xcproj")


def staged_blobs():
    # Parse NUL-delimited paths, including renames as delete + add. No diff drivers.
    raw = git("diff", "--cached", "--raw", "--no-abbrev", "--no-renames",
              "--no-ext-diff", "--no-textconv", "--diff-filter=ACMT", "-z", "--")
    parts = iter(raw.split(b"\0")[:-1])
    for header in parts:
        _, mode, _, oid, _ = header.split()
        path = os.fsdecode(next(parts))
        if mode != b"160000":  # A submodule records a commit, not a file.
            yield path, oid


def check_file(path, oid):
    if private_path(path):
        return "local configuration, data or key file"
    if int(git("cat-file", "-s", oid)) > LIMIT:
        return "file exceeds the scan limit"
    data = git("cat-file", "blob", oid)
    if data.startswith(b"\x1f\x8b"):
        with gzip.GzipFile(fileobj=io.BytesIO(data)) as archive:
            data = archive.read(LIMIT + 1)
        if len(data) > LIMIT:
            return "exceeds the scan limit after decompression"
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        data = data.decode("utf-16").encode()
    for label, pattern in RULES.items():
        for match in pattern.finditer(data):
            if path in FIXTURES and hashlib.sha256(match[0]).hexdigest()[:16] in FIXTURES[path]:
                continue
            line = data.count(b"\n", 0, match.start()) + 1
            return f"line {line}: possible {label}"
    return None


def check():
    failed = False
    for role, label in [("AUTHOR", "author"), ("COMMITTER", "committer")]:
        ident = git("var", "GIT_" + role + "_IDENT")
        email = re.search(rb"<([^<>]+)>", ident)
        if not email or not email[1].lower().endswith((
            b"@users.noreply.github.com", b"@noreply.github.com",
            b"@example.com", b"@example.org", b"@example.net", b".invalid",
        )):
            print(f"The {label} email may be public. Use the noreply address that GitHub provides.", file=sys.stderr)
            failed = True
    for path, oid in staged_blobs():
        problem = check_file(path, oid)
        if problem:
            print(f"{path!r} {problem}", file=sys.stderr)
            failed = True
    if failed:
        print("Daypick blocked the commit. Check the staging area, fix the problem and stage again.", file=sys.stderr)
    return int(failed)


def install():
    # Install a local copy. Switching branches cannot silently replace the hook.
    if subprocess.run(["git", "config", "--get", "core.hooksPath"],
                      stdout=subprocess.DEVNULL).returncode != 1:
        sys.exit("A custom hooks directory is configured. Call make check-staged from your existing hook.")
    target = Path(os.fsdecode(git("rev-parse", "--git-path", "hooks/pre-commit").rstrip(b"\n")))
    source = Path(__file__).read_bytes()
    target.parent.mkdir(exist_ok=True)
    if target.is_symlink() or (target.exists() and target.read_bytes() != source):
        sys.exit("A different pre-commit hook already exists and was kept. Compare the differences first.")
    if not target.exists():
        with target.open("xb") as stream:
            stream.write(source)
    target.chmod(0o755)
    print("Daypick's commit check is now enabled for this repository.")


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--install"]:
            install()
        elif len(sys.argv) == 1:
            sys.exit(check())
        else:
            sys.exit("Unsupported argument.")
    except (OSError, EOFError, UnicodeError, subprocess.CalledProcessError, ValueError, zlib.error):
        sys.exit("Daypick couldn't complete the check. Check your Git configuration, staged files and file permissions.")
