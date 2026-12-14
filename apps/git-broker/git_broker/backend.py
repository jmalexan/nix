"""Git operations over server-owned bare caches; never check out repository code."""

import base64
import contextlib
import fcntl
import json
import os
import re
import signal
import subprocess
import tempfile
from pathlib import Path
from urllib.parse import quote

from pydantic import BaseModel, ConfigDict, Field, model_validator

from .provider import Provider, ProviderError

OID = r"^[0-9a-f]{40}$"
ALIAS = r"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}$"


class Repo(BaseModel):
    model_config = ConfigDict(extra="forbid")
    github: str | None = Field(
        default=None,
        pattern=r"^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}$",
    )
    gitlab: str | None = Field(
        default=None,
        pattern=r"^[A-Za-z0-9][A-Za-z0-9_.-]{0,254}/[A-Za-z0-9_.-]{1,255}$",
    )
    write_prefixes: list[str] = Field(default_factory=list)

    @property
    def host(self):
        return "github.com" if self.github else "gitlab.com"

    @property
    def path(self):
        return self.github or self.gitlab

    @model_validator(mode="after")
    def valid(self):
        if bool(self.github) == bool(self.gitlab) or self.path.split("/")[1] in (
            ".",
            "..",
        ):
            raise ValueError("Specify one exact GitHub or GitLab repository")
        for prefix in self.write_prefixes:
            if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*/", prefix):
                raise ValueError("Write prefixes must be top-level branch namespaces")
        return self


class BrokerError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status, self.message = status, message


class Backend:
    def __init__(self, state, repositories, upstream_token, write_owners=None):
        self.state = Path(state).resolve()
        self.state.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.repositories = {
            alias: Repo.model_validate(repo) for alias, repo in repositories.items()
        }
        if any(not re.fullmatch(ALIAS, alias) for alias in self.repositories):
            raise ValueError("Invalid repository alias")
        names = [(repo.host, repo.path.lower()) for repo in self.repositories.values()]
        if len(names) != len(set(names)):
            raise ValueError("Each repository must have one alias")
        credentials = (
            json.loads(upstream_token)
            if upstream_token.startswith("{")
            else {"github": upstream_token}
        )
        self.github_token = credentials.get("github")
        self.provider = Provider(credentials.get("github_app"))
        self.gitlab_tokens = {
            path.lower(): token for path, token in credentials.get("gitlab", {}).items()
        }
        self.write_owners = {
            host: {owner.lower() for owner in owners}
            for host, owners in (write_owners or {}).items()
        }
        for repo in self.repositories.values():
            if repo.github and self.provider.app and self.write_prefixes(repo):
                continue
            token = self.credential(repo)
            if (
                not isinstance(token, str)
                or len(token) < 16
                or any(ord(c) < 33 or ord(c) > 126 for c in token)
            ):
                raise ValueError("Missing or invalid upstream credential")
        # One server process owns this state directory. Remove transfers left by
        # a crash; bare caches and lock files are retained.
        for transfer in self.state.glob("*.bundle"):
            transfer.unlink()

    def repo(self, alias):
        try:
            return self.repositories[alias]
        except KeyError:
            if self.provider.app and re.fullmatch(
                r"github\.[A-Za-z0-9_.-]{1,100}", alias
            ):
                name = alias.removeprefix("github.")
                if name not in (".", ".."):
                    repo = Repo(
                        github=f"{self.provider.app['owner']}/{name}",
                        write_prefixes=["robot/"],
                    )
                    if self.write_prefixes(repo):
                        return repo
            raise BrokerError(404, "Repository is not allowed") from None

    def upstream(self, repo):
        return f"https://{repo.host}/{repo.path}.git"

    def credential(self, repo):
        if repo.github:
            if self.provider.app and self.write_prefixes(repo):
                try:
                    return self.provider.github_token(repo.path)
                except ProviderError:
                    raise BrokerError(
                        403, "GitHub App could not access repository"
                    ) from None
            return self.github_token
        return self.gitlab_tokens.get(repo.path.lower())

    def write_prefixes(self, repo):
        owner = repo.path.split("/")[0].lower()
        return (
            ["robot/"]
            if (
                "robot/" in repo.write_prefixes
                and owner in self.write_owners.get(repo.host, ())
            )
            else []
        )

    def remote_head(self, repo, cache):
        head = self.git(
            cache,
            "ls-remote",
            "--symref",
            self.upstream(repo),
            "HEAD",
            authenticated=repo,
        )
        return next(
            (
                line.removeprefix("ref: ").removesuffix("\tHEAD")
                for line in head.splitlines()
                if line.startswith("ref: refs/heads/") and line.endswith("\tHEAD")
            ),
            None,
        )

    def environment(self, authenticated=None):
        env = {
            "PATH": os.environ["PATH"],
            "HOME": str(self.state),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ALLOW_PROTOCOL": "https",
            "GIT_SSL_CAINFO": os.environ.get(
                "SSL_CERT_FILE", "/etc/ssl/certs/ca-certificates.crt"
            ),
        }
        config = [
            ("core.hooksPath", "/dev/null"),
            ("credential.helper", ""),
            ("http.followRedirects", "false"),
            ("protocol.allow", "never"),
            ("protocol.https.allow", "always"),
            ("maintenance.auto", "false"),
            ("gc.auto", "0"),
            ("fetch.fsckObjects", "true"),
            ("transfer.fsckObjects", "true"),
        ]
        # Only the selected upstream receives its credential.
        if authenticated is not None:
            repo = authenticated
            username = "x-access-token" if repo.github else "oauth2"
            value = base64.b64encode(
                f"{username}:{self.credential(repo)}".encode()
            ).decode()
            config.append(
                (
                    f"http.https://{repo.host}/{repo.path}.git.extraHeader",
                    "Authorization: Basic " + value,
                )
            )
        env["GIT_CONFIG_COUNT"] = str(len(config))
        for i, (key, value) in enumerate(config):
            env[f"GIT_CONFIG_KEY_{i}"] = key
            env[f"GIT_CONFIG_VALUE_{i}"] = value
        return env

    def git(
        self,
        cwd,
        *arguments,
        authenticated=None,
        status=503,
        message="Git operation failed",
        timeout=180,
    ):
        try:
            process = subprocess.Popen(
                ["git", *arguments],
                cwd=cwd,
                env=self.environment(authenticated),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                start_new_session=True,
            )
            try:
                stdout, _ = process.communicate(timeout=timeout)
            except subprocess.TimeoutExpired:
                # Kill Git's HTTPS/pack helpers too, not only the parent process.
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                process.communicate()
                raise BrokerError(status, message) from None
        except OSError:
            raise BrokerError(status, message) from None
        if process.returncode:
            raise BrokerError(status, message)
        return stdout.decode("utf-8", errors="replace").strip()

    @contextlib.contextmanager
    def locked(self, alias):
        repo = self.repo(alias)
        if alias not in self.repositories:
            # Confirm dynamic GitHub access before allocating persistent disk state.
            self.credential(repo)
            alias = alias.lower()
        with (self.state / (alias + ".lock")).open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            cache = self.state / (alias + ".git")
            if not cache.exists():
                self.git(self.state, "init", "--bare", "--template=", str(cache))
            yield repo, cache

    def refresh(self, repo, cache):
        self.git(
            cache,
            "fetch",
            "--prune",
            "--no-tags",
            self.upstream(repo),
            "+refs/heads/*:refs/heads/*",
            "+refs/tags/*:refs/tags/*",
            authenticated=repo,
        )

    def snapshot(self, alias, destination):
        with self.locked(alias) as (repo, cache):
            self.refresh(repo, cache)
            refs = self.git(
                cache, "for-each-ref", "--format=%(refname)", "refs/heads/"
            ).splitlines()
            if not refs:
                raise BrokerError(409, "Repository has no branches yet")
            default = self.remote_head(repo, cache)
            if default not in refs:
                default = refs[0]
            self.git(cache, "symbolic-ref", "HEAD", default)
            self.git(
                cache,
                "bundle",
                "create",
                str(destination),
                "--branches",
                "--tags",
                "HEAD",
            )

    def writable_ref(self, repo, branch):
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._/-]{0,199}", branch):
            raise BrokerError(422, "Invalid branch")
        if not branch.startswith(tuple(self.write_prefixes(repo))):
            raise BrokerError(403, "Branch is outside the allowed write namespaces")
        ref = "refs/heads/" + branch
        self.git(
            self.state, "check-ref-format", ref, status=422, message="Invalid branch"
        )
        return ref

    def open_review(self, alias, branch, title, body, base):
        try:
            return self.create_review(alias, branch, title, body, base)
        except ProviderError:
            raise BrokerError(409, "Upstream rejected the review request") from None

    def create_review(self, alias, branch, title, body, base):
        with self.locked(alias) as (repo, cache):
            ref = self.writable_ref(repo, branch)
            default = self.remote_head(repo, cache)
            if default is None or ref == default:
                raise BrokerError(
                    403, "Default branch is protected or could not be verified"
                )
            target = base or default.removeprefix("refs/heads/")
            self.git(
                cache,
                "check-ref-format",
                "refs/heads/" + target,
                status=422,
                message="Invalid base branch",
            )
            if target == branch:
                raise BrokerError(422, "Source and destination branches must differ")
            token = self.credential(repo)
            if repo.github:
                result = self.provider.call(
                    "https://api.github.com/repos/" + repo.path + "/pulls",
                    token,
                    {"head": branch, "base": target, "title": title, "body": body},
                )
                number = result.get("number")
                url = self.upstream(repo).removesuffix(".git") + f"/pull/{number}"
            else:
                result = self.provider.call(
                    "https://gitlab.com/api/v4/projects/"
                    + quote(repo.path, safe="")
                    + "/merge_requests",
                    token,
                    {
                        "source_branch": branch,
                        "target_branch": target,
                        "title": title,
                        "description": body,
                    },
                )
                number = result.get("iid")
                url = (
                    self.upstream(repo).removesuffix(".git")
                    + f"/-/merge_requests/{number}"
                )
            if type(number) is not int or number < 1:
                raise BrokerError(502, "Upstream returned an invalid review number")
            return {"url": url}

    def push(self, alias, branch, commit, expected, bundle):
        ref = self.writable_ref(self.repo(alias), branch)
        if not re.fullmatch(OID, commit) or not re.fullmatch(OID, expected):
            raise BrokerError(422, "SHA-1 commit IDs are required")
        if commit == "0" * 40:
            raise BrokerError(403, "Branch deletion is not permitted")
        with self.locked(alias) as (repo, cache):
            self.refresh(repo, cache)
            # for-each-ref can also match descendants; resolve the exact ref.
            refs = self.git(
                cache,
                "for-each-ref",
                "--format=%(refname) %(objectname)",
                "refs/heads/",
            )
            actual = dict(line.split(" ", 1) for line in refs.splitlines()).get(
                ref, "0" * 40
            )
            if actual != expected:
                raise BrokerError(409, "Remote branch changed; fetch before pushing")
            # Imported objects stay in a disposable bare repository. Rejected
            # uploads never accumulate in the trusted upstream cache.
            with tempfile.TemporaryDirectory(prefix="git-broker-upload-") as temporary:
                staging = Path(temporary)
                self.git(self.state, "init", "--bare", "--template=", str(staging))
                (staging / "objects/info/alternates").write_text(
                    str(cache / "objects") + "\n"
                )
                self.git(
                    staging,
                    "bundle",
                    "verify",
                    str(bundle),
                    status=422,
                    message="Invalid or incomplete Git bundle",
                )
                self.git(
                    staging,
                    "bundle",
                    "unbundle",
                    str(bundle),
                    status=422,
                    message="Invalid Git bundle",
                )
                kind = self.git(
                    staging,
                    "cat-file",
                    "-t",
                    commit,
                    status=422,
                    message="Commit is missing from bundle",
                )
                if kind != "commit":
                    raise BrokerError(422, "A commit is required")
                self.git(
                    staging,
                    "fsck",
                    "--strict",
                    "--no-dangling",
                    commit,
                    status=422,
                    message="Invalid commit graph",
                )
                if expected != "0" * 40:
                    self.git(
                        staging,
                        "merge-base",
                        "--is-ancestor",
                        expected,
                        commit,
                        status=409,
                        message="Non-fast-forward push is not permitted",
                    )
                default = self.remote_head(repo, cache)
                if default is None or ref == default:
                    raise BrokerError(
                        403, "Default branch is protected or could not be verified"
                    )
                lease = "" if expected == "0" * 40 else expected
                # An exact lease protects against upstream races; ancestry was checked above.
                self.git(
                    staging,
                    "push",
                    "--porcelain",
                    "--force-with-lease=" + ref + ":" + lease,
                    self.upstream(repo),
                    commit + ":" + ref,
                    authenticated=repo,
                    status=409,
                    message="Upstream rejected push; fetch and request a new approval",
                )
                return {"branch": branch, "commit": commit}
