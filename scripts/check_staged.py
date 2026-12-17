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
    "私钥": rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY(?: BLOCK)?-----",
    "GitHub 凭据": rb"(?:gh[pousr]_[A-Za-z0-9_]{30,}|github_pat_[A-Za-z0-9_]{40,})",
    "云服务或 API 凭据": rb"(?:AKIA|ASIA)[A-Z0-9]{16}|AIza[\w-]{35}|(?:sk-|xox[bpars]-|glpat-)[\w-]{20,}",
    "授权信息": rb"(?i)\b(?:bearer|basic)[ \t]+[a-z0-9_./+=-]{20,}|https?://[^/\s:@]+:[^/\s@]+@",
    "明文凭据": (
        rb"""(?i)\b(?:[\w-]*?(?:token|password|passphrase|secret|api[_-]?key|private[_-]?key))"""
        rb"""["']?[ \t]*[:=][ \t]*(?:["'][^"'\r\n\\]{12,}["']|[a-z0-9_+/=-]{20,})"""
    ),
    "个人邮箱": rb"(?i)[\w.+-]+@(?:gmail|googlemail|outlook|hotmail|icloud|qq|163|126|yahoo)\.com\b",
    "本机用户目录": rb"/Users/[A-Za-z0-9._-]+/|/private/var/folders/[a-z0-9]{2}/",
    "Xcode 开发团队标识": rb"""["']?DEVELOPMENT_TEAM["']?\s*[:=]\s*["']?[A-Z0-9]{10}\b""",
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
        return "本机配置、数据或密钥文件"
    if int(git("cat-file", "-s", oid)) > LIMIT:
        return "文件超过扫描上限"
    data = git("cat-file", "blob", oid)
    if data.startswith(b"\x1f\x8b"):
        with gzip.GzipFile(fileobj=io.BytesIO(data)) as archive:
            data = archive.read(LIMIT + 1)
        if len(data) > LIMIT:
            return "解压后超过扫描上限"
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        data = data.decode("utf-16").encode()
    for label, pattern in RULES.items():
        for match in pattern.finditer(data):
            if path in FIXTURES and hashlib.sha256(match[0]).hexdigest()[:16] in FIXTURES[path]:
                continue
            line = data.count(b"\n", 0, match.start()) + 1
            return f"第 {line} 行疑似含有{label}"
    return None


def check():
    failed = False
    for role, label in [("AUTHOR", "作者"), ("COMMITTER", "提交者")]:
        ident = git("var", "GIT_" + role + "_IDENT")
        email = re.search(rb"<([^<>]+)>", ident)
        if not email or not email[1].lower().endswith((
            b"@users.noreply.github.com", b"@noreply.github.com",
            b"@example.com", b"@example.org", b"@example.net", b".invalid",
        )):
            print(f"{label}邮箱可能公开，请使用 GitHub 提供的 noreply 地址。", file=sys.stderr)
            failed = True
    for path, oid in staged_blobs():
        problem = check_file(path, oid)
        if problem:
            print(f"{path!r} {problem}", file=sys.stderr)
            failed = True
    if failed:
        print("Daypick 已阻止提交。请检查暂存区，处理后重新暂存。", file=sys.stderr)
    return int(failed)


def install():
    # Install a local copy. Switching branches cannot silently replace the hook.
    if subprocess.run(["git", "config", "--get", "core.hooksPath"],
                      stdout=subprocess.DEVNULL).returncode != 1:
        sys.exit("已配置自定义钩子目录，请从现有钩子调用 make check-staged。")
    target = Path(os.fsdecode(git("rev-parse", "--git-path", "hooks/pre-commit").rstrip(b"\n")))
    source = Path(__file__).read_bytes()
    target.parent.mkdir(exist_ok=True)
    if target.is_symlink() or (target.exists() and target.read_bytes() != source):
        sys.exit("已有不同的 pre-commit 钩子，已保留。请先核对差异。")
    if not target.exists():
        with target.open("xb") as stream:
            stream.write(source)
    target.chmod(0o755)
    print("已启用 Daypick 本仓库提交检查。")


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["--install"]:
            install()
        elif len(sys.argv) == 1:
            sys.exit(check())
        else:
            sys.exit("不支持的参数。")
    except (OSError, EOFError, UnicodeError, subprocess.CalledProcessError, ValueError, zlib.error):
        sys.exit("Daypick 无法完成检查，请核对 Git 配置、暂存文件和文件权限。")
