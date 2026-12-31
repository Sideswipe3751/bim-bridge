"""Install this checkout's reviewed privacy checks into the shared Git hooks directory."""
from pathlib import Path
import os
import shlex
import subprocess
import sys

MARK = b"# BIM Bridge privacy check v1\n"


def install():
    root = Path(__file__).resolve().parents[1]
    def git(*args):
        return subprocess.check_output(["git", "-C", str(root), *args], text=True).strip()

    if subprocess.run(["git", "-C", str(root), "config", "--get", "core.hooksPath"],
                      stdout=subprocess.DEVNULL).returncode != 1:
        raise RuntimeError("Custom hook directory detected. Integrate the privacy checks into the existing hooks.")
    hooks = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir")) / "hooks"
    hooks.mkdir(exist_ok=True)
    python = shlex.quote(Path(sys.executable).as_posix())
    guard = hooks / "bim-bridge-privacy.py"
    scripts = {guard: MARK + Path(__file__).with_name("check_public_content.py").read_bytes()}
    for name, arg in (("pre-commit", "--staged"), ("pre-push", "--pre-push")):
        cmd = f'exec {python} -I -B "$(dirname "$0")/{guard.name}" {arg}\n'
        scripts[hooks / name] = b"#!/bin/sh\n" + MARK + cmd.encode("utf-8")
    for path in scripts:
        if path.is_symlink() or (path.exists() and MARK not in path.read_bytes()[:80]):
            raise RuntimeError("Existing hook found. Integrate without replacing it.")
    for path, body in scripts.items():
        tmp = path.with_name(path.name + ".new")
        with tmp.open("xb") as f:
            f.write(body.replace(b"\r\n", b"\n"))
        tmp.chmod(0o755)
        os.replace(tmp, path)
    print("Installed commit and push privacy checks for this clone and all its linked worktrees.")


if __name__ == "__main__":
    install()
