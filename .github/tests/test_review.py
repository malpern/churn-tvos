"""Exercise the hosted verification step offline with isolated event data."""
import base64
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest

STEP = textwrap.dedent((Path(__file__).parents[1] / "workflows/ai-review.yml").read_text().split("        run: |\n")[1])
HEAD = "a" * 40
BODY = (f"No problems found.\n<!-- churn-review:v2 provider=codex pr=3 head={HEAD} run=7 attempt=2 -->"
        "\n\nCodex reviewed aaaaaaaaaa\n\n    Checked the new code.")


class Verification(unittest.TestCase):
    def verify(self, bodies, login="malpern", fork=False, author="malpern", base="main",
               repository="malpern/churn-tvos", kind="User"):
        repo = repository
        pr = dict(number=3, user=dict(login=author), base=dict(ref=base),
                  head=dict(sha=HEAD, repo=dict(full_name="other/fork" if fork else repo)))
        with tempfile.TemporaryDirectory() as tmp:
            event = Path(tmp) / "event.json"
            event.write_text(json.dumps(dict(pull_request=pr)))
            signing = Path(tmp) / "signing"
            subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", signing], check=True)
            public = " ".join(signing.with_suffix(".pub").read_text().split()[:2])
            step = STEP.replace("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJtfhXsBiuR48ra+hS/Pk/ffb9+Et1ew99TSSiUekaGn", public)

            def sign(body):
                if body.endswith("unsigned"):
                    return body
                result = subprocess.run(["/usr/bin/ssh-keygen", "-Y", "sign", "-n", "churn-review", "-f", signing],
                                        input=body.replace("tampered", "original").encode(), capture_output=True, check=True)
                return body + "\n\n<!-- signature " + base64.b64encode(result.stdout).decode() + " -->"

            comments = [dict(user=dict(login=login, type=kind), body=sign(b)) for b in bodies]
            fake = ("import subprocess, time\n"
                    f"subprocess.check_output = lambda *a, **kw: {json.dumps([comments])!r}\n"
                    "time.sleep = lambda seconds: None\n")
            return subprocess.run([sys.executable, "-I", "-c", fake + step], cwd=tmp, capture_output=True,
                                  env=dict(GITHUB_EVENT_PATH=str(event), GITHUB_REPOSITORY=repo,
                                           GITHUB_RUN_ID="7", GITHUB_RUN_ATTEMPT="2")).returncode

    def test_accepts_both_reviewers(self):
        for provider in ("codex", "claude"):
            self.assertEqual(self.verify([BODY.replace("codex", provider)]), 0)

    def test_requires_one_complete_current_report(self):
        for bodies in ([], [BODY + "unsigned"], [BODY + "tampered"], [BODY, BODY], [BODY.replace(HEAD, "b"*40)],
                       [BODY.replace("run=7", "run=8")], [BODY.replace("pr=3", "pr=5")], [BODY.replace("attempt=2", "attempt=1")],
                       [BODY.replace("No problems found.", "1 problems: 1 important.")], [BODY.split("\n\n")[0]]):
            self.assertNotEqual(self.verify(bodies), 0)

    def test_rejects_forks_and_other_authors(self):
        self.assertNotEqual(self.verify([BODY], fork=True), 0)
        for change in [dict(login="other"), dict(author="other"), dict(base="other"),
                       dict(repository="other/repo"), dict(kind="Bot")]:
            with self.subTest(**change):
                self.assertNotEqual(self.verify([BODY], **change), 0)


if __name__ == "__main__":
    unittest.main()
