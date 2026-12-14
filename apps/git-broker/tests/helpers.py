import subprocess

from git_broker.backend import Backend


def git(cwd, *args):
    return subprocess.check_output(
        ["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid", *args],
        cwd=cwd,
        text=True,
    ).strip()


class LocalBackend(Backend):
    """Local upstream injection exists only in tests, never in the production API."""

    def __init__(self, state, upstream):
        super().__init__(
            state,
            {
                "project": {"github": "owner/project", "write_prefixes": ["robot/"]},
                "collaborator": {
                    "github": "outsider/project",
                    "write_prefixes": ["robot/"],
                },
                "readonly": {
                    "github": "outsider/readonly",
                },
            },
            "upstream-secret" * 4,
            write_owner="owner",
        )
        self.provider.app = {"owner": "owner"}
        self.provider.github_token = lambda path: "installation-token"
        self.local = upstream

    def upstream(self, repo):
        return str(self.local)

    def environment(self, authenticated=None):
        env = super().environment(authenticated)
        env["GIT_ALLOW_PROTOCOL"] = "file"
        env["GIT_CONFIG_COUNT"] = str(int(env["GIT_CONFIG_COUNT"]) + 1)
        i = int(env["GIT_CONFIG_COUNT"]) - 1
        env[f"GIT_CONFIG_KEY_{i}"] = "protocol.file.allow"
        env[f"GIT_CONFIG_VALUE_{i}"] = "always"
        return env
