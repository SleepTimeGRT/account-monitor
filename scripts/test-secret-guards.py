#!/usr/bin/env python3
"""Exercise secret hooks using isolated repositories and synthetic credentials."""

import os
from pathlib import Path
import secrets
import shutil
import string
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
GUARD_FILES = (
    ".gitleaks.toml",
    ".githooks/pre-commit",
    ".githooks/pre-push",
    "scripts/check-secrets.sh",
)


class SecretGuardTests(unittest.TestCase):
    def setUp(self):
        for relative in GUARD_FILES:
            self.assertTrue(
                (ROOT / relative).is_file(),
                "Required secret guard file is missing: " + relative,
            )
        self.assertIsNotNone(shutil.which("git"), "git is required")
        self.assertIsNotNone(shutil.which("gitleaks"), "gitleaks is required")
        self.temporary = tempfile.TemporaryDirectory(prefix="secret-guard-test-")
        self.addCleanup(self.temporary.cleanup)
        self.base = Path(self.temporary.name)
        self.repo = self.base / "repository"
        self.repo.mkdir()
        isolated_home = self.base / "home"
        isolated_home.mkdir()
        self.env = {
            **os.environ,
            "HOME": str(isolated_home),
            "XDG_CONFIG_HOME": str(isolated_home / ".config"),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_AUTHOR_NAME": "Secret Guard Test",
            "GIT_AUTHOR_EMAIL": "guard@example.invalid",
            "GIT_COMMITTER_NAME": "Secret Guard Test",
            "GIT_COMMITTER_EMAIL": "guard@example.invalid",
            "GIT_TERMINAL_PROMPT": "0",
        }
        # Never inherit a caller's repository/index routing into the fixtures.
        for key in tuple(self.env):
            if key.startswith("GIT_CONFIG_") and key not in {
                "GIT_CONFIG_NOSYSTEM", "GIT_CONFIG_GLOBAL"
            }:
                del self.env[key]
            if key in {"GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"}:
                del self.env[key]
        self.git("init", "--quiet")
        self.git("config", "core.hooksPath", ".githooks")
        self.git("config", "commit.gpgsign", "false")
        for relative in GUARD_FILES:
            destination = self.repo / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / relative, destination)

    def git(self, *arguments, required=True):
        result = subprocess.run(
            ["git", *arguments], cwd=self.repo, env=self.env,
            text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            timeout=30, check=False,
        )
        if required:
            self.assertEqual(result.returncode, 0, "Fixture git command failed")
        return result

    @staticmethod
    def fake_token(kind="oat01"):
        # Assemble at runtime so the test source itself contains no credential.
        suffix = "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(64))
        return "sk-" + "ant-" + kind + "-" + suffix

    def write_and_stage(self, value):
        (self.repo / "sample.txt").write_text(value + "\n", encoding="utf-8")
        self.git("add", "sample.txt")

    def commit(self, *, bypass=False):
        arguments = ["-c", "core.hooksPath=/dev/null"] if bypass else []
        return self.git(*arguments, "commit", "--quiet", "-m", "fixture", required=False)

    def assert_redacted(self, result, secret):
        self.assertFalse(
            secret in result.stdout + result.stderr,
            "Secret scanner output exposed the synthetic credential",
        )

    def push(self):
        remote = self.base / "remote.git"
        self.git("init", "--quiet", "--bare", str(remote))
        return self.git("push", str(remote), "HEAD:refs/heads/main", required=False)

    def test_clean_staged_commit_is_allowed(self):
        """A guard that rejects every commit must not pass the suite."""
        self.write_and_stage("ordinary project documentation")
        self.assertEqual(self.commit().returncode, 0, "Clean staged commit was rejected")

    def test_access_token_staged_commit_is_blocked_and_redacted(self):
        """Removing access-token detection or output redaction breaks this test."""
        token = self.fake_token()
        self.write_and_stage("credential=" + token)
        result = self.commit()
        self.assertNotEqual(result.returncode, 0, "Staged access token was committed")
        self.assert_redacted(result, token)

    def test_refresh_token_staged_commit_is_blocked_and_redacted(self):
        """Refresh-token detection must work independently of access tokens."""
        token = self.fake_token("ort01")
        self.write_and_stage("credential=" + token)
        result = self.commit()
        self.assertNotEqual(result.returncode, 0, "Staged refresh token was committed")
        self.assert_redacted(result, token)

    def test_clean_worktree_does_not_hide_staged_token(self):
        """Scanning the worktree instead of the index would permit this commit."""
        token = self.fake_token()
        self.write_and_stage("credential=" + token)
        (self.repo / "sample.txt").write_text("credential removed\n", encoding="utf-8")
        result = self.commit()
        self.assertNotEqual(result.returncode, 0, "A token remaining in the index was committed")
        self.assert_redacted(result, token)

    def test_inline_allow_comment_does_not_bypass_guard(self):
        """Omitting the ignore-allow flag would permit this annotated token."""
        token = self.fake_token()
        self.write_and_stage("credential=" + token + " # gitleaks:allow")
        result = self.commit()
        self.assertNotEqual(result.returncode, 0, "Inline annotation bypassed the secret guard")
        self.assert_redacted(result, token)

    def test_default_rules_remain_enabled(self):
        """Replacing default rules with only OAuth rules would permit this token."""
        suffix = "".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(36))
        token = "ghp" + "_" + suffix
        self.write_and_stage("credential=" + token)
        result = self.commit()
        self.assertNotEqual(result.returncode, 0, "A default-rule credential was committed")
        self.assert_redacted(result, token)

    def test_clean_history_push_is_allowed(self):
        """A guard that blocks every push must not pass the suite."""
        self.write_and_stage("ordinary project documentation")
        self.assertEqual(self.commit().returncode, 0, "Clean fixture commit was rejected")
        self.assertEqual(self.push().returncode, 0, "Clean history push was rejected")

    def test_missing_scanner_blocks_clean_commit_and_push(self):
        """A missing scanner must fail closed and explain how to restore scanning."""
        self.write_and_stage("ordinary project documentation")
        self.assertEqual(self.commit(bypass=True).returncode, 0, "Fixture commit failed")
        self.write_and_stage("updated project documentation")
        isolated_bin = self.base / "without-scanner"
        isolated_bin.mkdir()
        (isolated_bin / "git").symlink_to(shutil.which("git"))
        (isolated_bin / "sh").symlink_to("/bin/sh")
        self.env["PATH"] = str(isolated_bin)
        self.assertIsNone(shutil.which("gitleaks", path=self.env["PATH"]))
        for operation in (self.commit, self.push):
            with self.subTest(operation=operation.__name__):
                result = operation()
                self.assertNotEqual(result.returncode, 0, "Missing scanner allowed a git operation")
                self.assertIn(
                    "Gitleaks is required", result.stdout + result.stderr,
                    "Missing scanner did not provide an actionable diagnostic",
                )

    def test_deleted_historical_token_blocks_push_and_is_redacted(self):
        """Scanning only HEAD would miss the credential in the earlier commit."""
        token = self.fake_token()
        self.write_and_stage("credential=" + token)
        self.assertEqual(self.commit(bypass=True).returncode, 0, "Fixture commit failed")
        self.write_and_stage("credential removed")
        self.assertEqual(self.commit(bypass=True).returncode, 0, "Fixture cleanup commit failed")
        self.assertEqual(self.git("status", "--porcelain", "--untracked-files=no").stdout, "")
        result = self.push()
        self.assertNotEqual(result.returncode, 0, "Push allowed a credential in deleted history")
        self.assert_redacted(result, token)

    def test_token_on_another_local_branch_blocks_push(self):
        """Omitting --all would miss credentials on a branch other than HEAD."""
        self.write_and_stage("ordinary project documentation")
        self.assertEqual(self.commit(bypass=True).returncode, 0, "Fixture commit failed")
        original_branch = self.git("branch", "--show-current").stdout.strip()
        self.git("checkout", "--quiet", "-b", "fixture-secret-branch")
        token = self.fake_token()
        self.write_and_stage("credential=" + token)
        self.assertEqual(self.commit(bypass=True).returncode, 0, "Fixture secret commit failed")
        self.git("checkout", "--quiet", original_branch)
        result = self.push()
        self.assertNotEqual(result.returncode, 0, "Push omitted credentials on another local branch")
        self.assert_redacted(result, token)


if __name__ == "__main__":
    unittest.main(verbosity=2)
