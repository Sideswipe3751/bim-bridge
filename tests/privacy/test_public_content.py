import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "eng"))
import check_public_content as guard

PERSONAL = b"C:" + b"\\Users\\" + b"FixtureUser\\OneDrive\\Build\\File.dll"
PRIVATE = b"fixture@" + b"invalid-mail.test"
REPLY = b"bot@users.noreply.github.com"


class PrivacyTests(unittest.TestCase):
    def test_personal_paths(self):
        for data in (PERSONAL, PERSONAL.replace(b"\\", b"/"), PERSONAL.replace(b"\\", b"\\\\"),
                     PERSONAL.decode().encode("utf-16le"), PERSONAL.replace(b"\\", b"%5C"),
                     b"/ho" + b"me/someuser/test", b"/Us" + b"ers/fixture/Desktop"):
            with self.subTest(n=len(data)), self.assertRaises(guard.Rejected):
                guard.scan(b"\0" + data)

    def test_redacted_failures(self):
        for data in (PRIVATE, b"ghp" + b"_" + b"Z" * 36, PERSONAL):
            with self.assertRaises(guard.Rejected) as err:
                guard.scan(data)
            self.assertNotIn(data.decode(), str(err.exception))
        guard.scan(b"%USERPROFILE%/Documents")
        guard.scan(REPLY)
        guard.scan(b"fixture@example.invalid")

    def test_author_and_tagger(self):
        for field in (b"author", b"committer", b"tagger"):
            for mail in (PRIVATE, b"someone@localhost", b"fixture@example.com"):
                with self.assertRaises(guard.Rejected):
                    guard.scan_header(field + b" Name <" + mail + b"> 1234 +0000\n\nmsg", b"")

    def test_nested_release(self):
        def packed(name, data):
            output = io.BytesIO()
            with zipfile.ZipFile(output, "w") as z:
                z.writestr(name, data)
            return output.getvalue()
        guard.archive(io.BytesIO(packed("host/helper.dll", b"clean")))
        for name, content in (("x.dll", PERSONAL), ("x.pdb", b"x"), ("cache.pyc", b"x"),
                              ("x.addin", PERSONAL.decode().encode("utf-16le"))):
            with self.assertRaises(guard.Rejected):
                guard.archive(io.BytesIO(packed("inner.zip", packed(name, content))))

    def test_deleted_in_later_commit_still_blocks_push(self):
        script = Path(guard.__file__).resolve()
        with tempfile.TemporaryDirectory() as folder:
            def run(*args):
                return subprocess.check_output(["git", *args], cwd=folder, stderr=subprocess.STDOUT)
            run("init", "-q")
            run("config", "user.email", REPLY.decode())
            run("config", "user.name", "Fixture")
            run("config", "commit.gpgsign", "false")
            run("config", "core.hooksPath", "no-hooks")
            f = Path(folder) / "note"
            f.write_bytes(PERSONAL)
            run("add", "note")
            run("commit", "-qm", "fixture")
            run("rm", "note")
            run("commit", "-qm", "remove")
            sha = run("rev-parse", "HEAD").strip()
            inp = b"refs/heads/example " + sha + b" refs/heads/example " + b"0" * len(sha) + b"\n"
            test = subprocess.run([sys.executable, "-I", "-B", str(script), "--pre-push"],
                                  cwd=folder, input=inp, capture_output=True)
            self.assertNotEqual(test.returncode, 0)
            self.assertIn(b"personal filesystem path", test.stderr)
            self.assertNotIn(PERSONAL, test.stderr)


if __name__ == "__main__":
    unittest.main()
