import os
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).resolve().parents[2] / "shared/scripts/retry-killed.sh"

# Records its arguments and a half-written project, then exits with the next code in $CODES.
COMMAND = """
count=$(($(cat "$STATE/count" 2>/dev/null || echo 0) + 1))
echo "$count" > "$STATE/count"
printf '%s\\n' "$@" > "$STATE/args"
cat "$STATE/a project.csproj" >> "$STATE/seen"
printf '<Proj' > "$STATE/a project.csproj"
set -- $CODES
shift $((count - 1))
[ "$1" = KILL ] && kill -9 $$
exit "$1"
"""


class RetryKilledTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.state = Path(temp.name)
        self.project = self.state / "a project.csproj"
        self.project.write_text("<Project/>\n")

    def run_helper(self, codes, *args, restore=True, actions="true"):
        env = dict(os.environ, STATE=str(self.state), CODES=codes, TMPDIR=str(self.state),
                   RETRY_KILLED_DELAY="0", GITHUB_ACTIONS=actions)
        options = ["--restore", str(self.project)] if restore else []
        # /bin/bash is 3.2 on macOS, the version the makefiles use there.
        result = subprocess.run(
            ["/bin/bash", str(SCRIPT), *options, "--", "/bin/bash", "-c", COMMAND, "command", *args],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assertEqual([], list(self.state.glob("retry-killed.*")), "backup left behind")
        return result

    def attempts(self):
        return int((self.state / "count").read_text())

    def test_success_runs_once(self):
        result = self.run_helper("0")
        self.assertEqual((0, 1, ""), (result.returncode, self.attempts(), result.stderr))
        self.assertEqual("<Proj", self.project.read_text(), "the command's edit must be kept")

    def test_ordinary_failures_pass_through(self):
        for code in (1, 2, 130, 136, 138, 143):
            with self.subTest(code=code):
                (self.state / "count").unlink(missing_ok=True)
                result = self.run_helper(f"{code} 0")
                self.assertEqual((code, 1, ""), (result.returncode, self.attempts(), result.stderr))

    def test_killed_then_success(self):
        for kill in ("137", "KILL"):
            with self.subTest(kill=kill):
                (self.state / "count").unlink(missing_ok=True)
                (self.state / "seen").unlink(missing_ok=True)
                self.project.write_text("<Project/>\n")
                result = self.run_helper(f"{kill} 0")
                self.assertEqual((0, 2), (result.returncode, self.attempts()))
                self.assertEqual(1, result.stderr.count("::warning::"))
                self.assertEqual("<Project/>\n" * 2, (self.state / "seen").read_text())

    def test_killed_then_ordinary_failure(self):
        result = self.run_helper("137 3 0")
        self.assertEqual((3, 2), (result.returncode, self.attempts()))

    def test_killed_every_time(self):
        result = self.run_helper("137 137 137 0")
        self.assertEqual((137, 3), (result.returncode, self.attempts()))
        self.assertEqual(3, result.stderr.count("::warning::"))
        self.assertEqual("<Project/>\n", self.project.read_text())

    def test_arguments_are_preserved(self):
        args = ["two words", "", "*", "$HOME", "--", 'quo"te']
        self.assertEqual(0, self.run_helper("137 0", *args).returncode)
        self.assertEqual("\n".join(args) + "\n", (self.state / "args").read_text())

    def test_without_restore_and_outside_actions(self):
        result = self.run_helper("137 0", restore=False, actions="")
        self.assertEqual((0, 2), (result.returncode, self.attempts()))
        self.assertIn("warning: killed (exit 137) on attempt 1 of 3", result.stderr)
        self.assertNotIn("::warning::", result.stderr)

    def test_bad_usage_does_not_run_the_command(self):
        for args in ([], ["--"], ["true"], ["--restore"], ["--restore", "a", "b", "--", "true"]):
            with self.subTest(args=args):
                result = subprocess.run(["/bin/bash", str(SCRIPT), *args], stderr=subprocess.PIPE)
                self.assertEqual(2, result.returncode)

    def test_missing_restore_file_does_not_run_the_command(self):
        self.project.unlink()
        self.assertEqual(1, self.run_helper("0").returncode)
        self.assertFalse((self.state / "count").exists())


if __name__ == "__main__":
    unittest.main()
