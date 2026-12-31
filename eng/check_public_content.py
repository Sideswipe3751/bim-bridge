"""Fail before pushing personal data. Only print categories and object IDs."""
from __future__ import annotations

import argparse
import io
from pathlib import Path
import re
import subprocess
import sys
import zipfile

SAFE = {b"users.noreply.github.com", b"example.invalid", b"example.org", b"example.com", b"example.net"}
EMAIL = re.compile(rb"(?i)(?<![\w.+-])([\w.+-]{1,80})@([a-z0-9.-]{1,200}\.[a-z]{2,24})\b")
PROFILE = re.compile(
    rb"(?i)(?:[a-z]:|file:/*|^|[^a-z0-9_])[/\\]+(?:users|home|documents and settings)[/\\]+"
    rb"(?!public[/\\]|default[/\\]|shared[/\\])[^/\\\s$%<>{}*'\"|]{1,100}"
    rb"|(?:[/\\]|^|[a-z]:)OneDrive(?: - [^/\\\x00\r\n]{1,100})?[/\\]+(?:documents|desktop|pictures)[/\\]"
)
SECRET = re.compile(
    rb"(?<![\w-])(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|"
    rb"sk-(?:proj-|svcacct-)?[A-Za-z0-9_-]{32,}|sk_(?:test|live)_[a-zA-Z0-9]{20,}|"
    rb"AKIA[A-Z0-9]{16}(?!\w)|xox[bpars]-[\w-]{15,}|-----BEGIN (?:OPENSSH |RSA |EC |ENCRYPTED )?PRIVATE KEY-----)"
)
BLOCKED = {".zip", ".7z", ".tar", ".gz", ".rar", ".dmp", ".exe", ".dll", ".pdb", ".pyc",
           ".rfa", ".rvt", ".dwg", ".dxf", ".pfx", ".p12", ".key", ".snk", ".pem", ".bak",
           ".log", ".sqlite", ".bundle", ".b64key"}
LOCAL_FILES = {".env", ".git-credentials", ".netrc", "install-state.json", "mcp.generated.json"}
MAX_BLOB = 32 * 1024 * 1024
MAX_ZIP = 1024 * 1024 * 1024
OID = re.compile(rb"[a-f0-9]{40}(?:[a-f0-9]{24})?")
ZERO = {b"0" * 40, b"0" * 64}


class Rejected(Exception):
    pass


def reject(reason, identifier=b""):
    if not OID.fullmatch(identifier):
        identifier = b""
    raise Rejected(reason + (" in object " + identifier[:12].decode() if identifier else ""))


def scan(data, identifier=b"", *, third_party=False):
    # Scan binary debug records and UTF-16 as well as ordinary UTF-8.
    raw = data.replace(b"\0", b"") if b"\0" in data else data
    lower = raw.lower()
    if any(word in lower for word in (b"users", b"home", b"onedrive", b"documents and settings", b"%")):
        value = re.sub(rb"(?i)%([0-9a-f]{2})", lambda m: bytes([int(m[1], 16)]), raw) if b"%" in raw else raw
        if PROFILE.search(value):
            reject("personal filesystem path", identifier)
    if not third_party and b"@" in raw:
        for match in EMAIL.finditer(raw):
            local, domain = (part.lower() for part in match.groups())
            if domain not in SAFE and not (local == b"noreply" and domain == b"github.com"):
                reject("non-placeholder email address", identifier)
    if any(p in raw for p in (b"gh", b"sk-", b"sk_", b"AKIA", b"xox", b"PRIVATE KEY")) and SECRET.search(raw):
        reject("possible credential", identifier)


def path_check(raw, identifier=b"", *, at_root=True):
    scan(raw, identifier)
    value = raw.decode("utf8", "replace").replace("\\", "/").lower()
    leaf = value.split("/")[-1]
    if (leaf in LOCAL_FILES or (leaf.startswith(".env.") and leaf != ".env.example")
            or Path(leaf).suffix in BLOCKED or value.startswith((".kimi-code/", "bim bridge_claude code/"))
            or (at_root and value == ".mcp.json")):
        reject("local configuration, model, archive or build artifact", identifier)


def git(*args, data=None):
    return subprocess.check_output(["git", "--no-replace-objects", *args], input=data, stderr=subprocess.PIPE)


def scan_header(data, oid):
    for line in data.partition(b"\n\n")[0].splitlines():
        if line.startswith((b"author ", b"committer ", b"tagger ")):
            if not re.search(rb"(?i)<(?:[\w.+-]+@users\.noreply\.github\.com|noreply@github\.com)> \d+ [+-]\d{4}$", line):
                reject("use a GitHub noreply author, committer or tagger address", oid)
    scan(data, oid)


def inspect_objects(oids):
    roots = set()
    # Stream objects to avoid storing a second copy of the repository.
    with subprocess.Popen(["git", "--no-replace-objects", "cat-file", "--batch"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
        try:
            for oid in dict.fromkeys(oids):
                if not OID.fullmatch(oid):
                    reject("invalid object ID")
                proc.stdin.write(oid + b"\n")
                proc.stdin.flush()
                fields = proc.stdout.readline().split()
                if len(fields) != 3 or fields[0] != oid:
                    reject("object missing", oid)
                size = int(fields[2])
                if size > MAX_BLOB:
                    reject("oversize object requires review", oid)
                body = proc.stdout.read(size)
                if len(body) != size or proc.stdout.read(1) != b"\n":
                    reject("truncated Git object", oid)
                if fields[1] in (b"commit", b"tag"):
                    scan_header(body, oid)
                    if fields[1] == b"commit":
                        roots.add(body.split(b"\n", 1)[0].removeprefix(b"tree "))
                elif fields[1] == b"blob":
                    if body.startswith((b"PK\x03\x04", b"MZ")):
                        reject("archive or executable in source", oid)
                    scan(body, oid)
                elif fields[1] == b"tree":
                    # Check every tree entry even when one blob is reused under a new name.
                    pos = 0
                    while pos < size:
                        end = body.index(b"\0", pos)
                        mode, name = body[pos:end].split(b" ", 1)
                        if mode == b"160000":
                            reject("embedded Git repository", oid)
                        path_check(name, oid, at_root=oid in roots)
                        if name.lower() in (b".kimi-code", b"bim bridge_claude code"):
                            reject("local-only directory", oid)
                        pos = end + 1 + len(oid) // 2
                else:
                    reject("unrecognized Git object", oid)
        finally:
            proc.stdin.close()
    if proc.returncode:
        reject("Git object inspection failed")


def history(tips):
    if not tips:
        return
    if not all(OID.fullmatch(t) for t in tips):
        reject("invalid revision input")
    if git("rev-parse", "--is-shallow-repository").strip() != b"false":
        reject("full history required for privacy checks")
    objects = git("rev-list", "--objects", "--no-object-names", "--stdin",
                  data=b"\n".join(tips) + b"\n").splitlines()
    inspect_objects(objects + tips)


def staged():
    oids = []
    for name in git("diff", "--cached", "--name-only", "--diff-filter=ACMRT", "-z", "--no-renames").split(b"\0"):
        if name:
            path_check(name)
    for row in git("ls-files", "--stage", "-z").split(b"\0"):
        if not row:
            continue
        header, name = row.split(b"\t", 1)
        mode, oid, stage = header.split()
        if mode == b"160000" or stage != b"0":
            reject("embedded repository or unresolved index", oid)
        path_check(name, oid)
        oids.append(oid)
    for role in ("GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"):
        scan_header(b"author " + git("var", role).strip(), b"")
    inspect_objects(oids)


def archive(file, budget=None, depth=0):
    if budget is None:
        budget = [MAX_ZIP, 30000]
    if depth > 3:
        reject("archive nesting limit exceeded")
    with zipfile.ZipFile(file) as z:
        scan(z.comment)
        for item in z.infolist():
            budget[0] -= item.file_size
            budget[1] -= 1
            if budget[0] < 0 or budget[1] < 0 or item.file_size > 192 * 1024 * 1024:
                reject("archive size or count limit exceeded")
            scan(item.filename.encode() + b"\n" + item.comment + b"\n" + item.extra)
            name = item.filename.lower().replace("\\", "/")
            if name.endswith((".pdb", ".pyc", ".pfx", ".p12", ".key", ".snk")):
                reject("debug, cache or key file in package")
            data = z.read(item)
            if data.startswith(b"PK\x03\x04"):
                archive(io.BytesIO(data), budget, depth + 1)
            else:
                # Bundled libraries may credit authors. Still check paths and credential markers.
                vendor = any(s in name for s in ("/runtime/python/", "/node_modules/", "/site-packages/"))
                scan(data, third_party=vendor)


def main():
    p = argparse.ArgumentParser()
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--staged", action="store_true")
    mode.add_argument("--pre-push", action="store_true")
    mode.add_argument("--history", nargs="+")
    mode.add_argument("--archive", type=Path)
    args = p.parse_args()
    if args.staged:
        staged()
    elif args.pre_push:
        tips = []
        for line in sys.stdin.buffer:
            src, oid, dest, remote = line.split()
            if oid not in ZERO:
                scan(dest)
                tips.append(oid)
        history(tips)
    elif args.history:
        history([git("rev-parse", "--verify", "--end-of-options", ref).strip() for ref in args.history])
    else:
        archive(args.archive)


if __name__ == "__main__":
    try:
        main()
    except Rejected as exc:
        sys.exit("Privacy check refused: " + str(exc))
    except Exception as exc:
        sys.exit("Privacy check could not complete (" + type(exc).__name__ + "). Nothing was approved.")
    print("Privacy check passed.")
