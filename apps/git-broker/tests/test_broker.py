import json
import subprocess

import pytest
from fastapi.testclient import TestClient
from git_broker.api import create_app
from git_broker.backend import Backend, BrokerError, Repo
from helpers import git


def commit_bundle(local, tmp_path, branch="robot/work"):
    git(local, "checkout", "-B", branch)
    (local / "README").write_text("changed\n")
    git(local, "commit", "-am", "Change")
    commit = git(local, "rev-parse", "HEAD")
    bundle = tmp_path / "incoming.bundle"
    git(local, "bundle", "create", str(bundle), "refs/heads/" + branch)
    return commit, bundle


def test_snapshot_and_push_then_reject_non_fast_forward(repository, tmp_path):
    backend, local, upstream = repository
    snapshot = tmp_path / "snapshot.bundle"
    backend.snapshot("project", snapshot)
    clone = tmp_path / "clone"
    git(tmp_path, "clone", str(snapshot), str(clone))
    assert git(clone, "branch", "--show-current") == "main"
    assert (clone / "README").read_text() == "initial\n"
    commit, bundle = commit_bundle(local, tmp_path)
    assert (
        backend.push("project", "robot/work", commit, "0" * 40, bundle)["commit"]
        == commit
    )
    assert git(upstream, "rev-parse", "robot/work") == commit
    base = git(local, "rev-parse", "main")
    with pytest.raises(BrokerError) as error:
        backend.push("project", "robot/work", base, commit, bundle)
    assert error.value.status == 409
    assert git(upstream, "rev-parse", "robot/work") == commit


def test_api_requires_client_auth_and_rejects_other_repositories(repository, tmp_path):
    backend, _, _ = repository
    client = TestClient(create_app(backend, "c" * 32))
    assert client.get("/v1/repositories").status_code == 401
    assert client.get("/v1/repositories/project/snapshot").status_code == 401
    headers = {"Authorization": "Bearer " + "c" * 32}
    result = client.get("/v1/repositories", headers=headers)
    assert result.status_code == 200
    assert "upstream-secret" not in result.text
    assert (
        client.get("/v1/repositories/other/snapshot", headers=headers).status_code
        == 404
    )
    response = client.get("/v1/repositories/project/snapshot", headers=headers)
    assert (
        response.status_code == 200 and response.headers["cache-control"] == "no-store"
    )
    assert not list(backend.state.glob("*.bundle"))


@pytest.mark.parametrize(
    "branch",
    [
        "main",
        "refs/heads/robot/work",
        "robot/../main",
        "robot//work",
        "robot/work.lock",
        "robot/work\nmain",
    ],
)
def test_forbidden_refs_never_mutate_upstream(repository, tmp_path, branch):
    backend, local, upstream = repository
    before = git(upstream, "show-ref")
    commit, bundle = commit_bundle(local, tmp_path)
    with pytest.raises(BrokerError):
        backend.push("project", branch, commit, "0" * 40, bundle)
    assert git(upstream, "show-ref") == before


def test_readonly_stale_invalid_and_delete_pushes_fail_closed(repository, tmp_path):
    backend, local, upstream = repository
    commit, bundle = commit_bundle(local, tmp_path)
    for alias, branch, oid, expected, source in [
        ("readonly", "robot/work", commit, "0" * 40, bundle),
        ("project", "robot/work", commit, "a" * 40, bundle),
        ("project", "robot/work", "0" * 40, "0" * 40, bundle),
    ]:
        with pytest.raises(BrokerError):
            backend.push(alias, branch, oid, expected, source)
    bundle.write_bytes(b"not a git bundle")
    with pytest.raises(BrokerError) as error:
        backend.push("project", "robot/work", commit, "0" * 40, bundle)
    assert error.value.status == 422
    assert "robot/work" not in git(upstream, "show-ref")


def test_api_push_and_size_limits(repository, tmp_path):
    backend, local, upstream = repository
    commit, bundle = commit_bundle(local, tmp_path)
    client = TestClient(create_app(backend, "c" * 32))
    headers = {"Authorization": "Bearer " + "c" * 32}
    path = "/v1/repositories/project/push"
    params = {
        "branch": "robot/work",
        "commit": commit,
        "expected": "0" * 40,
        "approval": "p" * 24,
    }
    assert (
        client.post(path, params=params, content=bundle.read_bytes()).status_code == 401
    )
    assert (
        client.post(
            path, params=params, headers=headers, content=bundle.read_bytes()
        ).status_code
        == 200
    )
    assert git(upstream, "rev-parse", "robot/work") == commit
    limited = TestClient(create_app(backend, "c" * 32, max_bytes=10))
    assert (
        limited.post(
            path, params=params, headers=headers, content=bundle.read_bytes()
        ).status_code
        == 413
    )
    assert not list(backend.state.glob("*.bundle"))


def test_upstream_credentials_are_not_persisted_or_inherited(repository, monkeypatch):
    backend, _, _ = repository
    monkeypatch.setenv("GIT_TRACE", "1")
    monkeypatch.setenv("GITHUB_TOKEN", "unrelated-personal-token")
    env = Backend.environment(backend)
    assert "GITHUB_TOKEN" not in env and "GIT_TRACE" not in env
    assert "upstream-secret" not in json.dumps(env)
    upstream = Backend.environment(backend, authenticated=backend.repo("project"))
    assert any(
        k.startswith("GIT_CONFIG_VALUE_") and v.startswith("Authorization: Basic ")
        for k, v in upstream.items()
    )
    assert not list(backend.state.glob("*token*"))


@pytest.mark.parametrize(
    "repo", ["../nix", "owner/..", "https://github.com/o/r", "owner/repo.git/extra"]
)
def test_repository_urls_are_not_user_controlled(repo):
    with pytest.raises(ValueError):
        Repo(github=repo)


def test_push_lease_rejects_an_upstream_race(repository, tmp_path, monkeypatch):
    backend, local, upstream = repository
    old, bundle = commit_bundle(local, tmp_path)
    backend.push("project", "robot/work", old, "0" * 40, bundle)
    (local / "README").write_text("second change\n")
    git(local, "commit", "-am", "Second")
    new = git(local, "rev-parse", "HEAD")
    incoming = tmp_path / "second.bundle"
    git(local, "bundle", "create", str(incoming), "refs/heads/robot/work")
    rival = git(
        local,
        "commit-tree",
        "HEAD^{tree}",
        "-p",
        old,
        "-m",
        "Concurrent upstream commit",
    )
    original = backend.git

    def racing(cwd, *arguments, **kwargs):
        if arguments[0] == "push":
            git(local, "push", "origin", rival + ":refs/heads/robot/work")
        return original(cwd, *arguments, **kwargs)

    monkeypatch.setattr(backend, "git", racing)
    with pytest.raises(BrokerError) as error:
        backend.push("project", "robot/work", new, old, incoming)
    assert error.value.status == 409
    assert git(upstream, "rev-parse", "robot/work") == rival


def test_upstream_error_is_sanitized(repository, tmp_path, monkeypatch):
    backend, _, _ = repository

    class FailedProcess:
        returncode = 1

        def communicate(self, timeout=None):
            return b"", b"upstream-secret PRIVATE SOURCE"

    monkeypatch.setattr(subprocess, "Popen", lambda *args, **kwargs: FailedProcess())
    client = TestClient(create_app(backend, "c" * 32))
    response = client.get(
        "/v1/repositories/project/snapshot",
        headers={"Authorization": "Bearer " + "c" * 32},
    )
    assert response.status_code == 503
    assert (
        "upstream-secret" not in response.text and "PRIVATE SOURCE" not in response.text
    )


def test_rejected_uploaded_objects_do_not_pollute_persistent_cache(
    repository, tmp_path
):
    backend, local, _ = repository
    accepted, bundle = commit_bundle(local, tmp_path)
    backend.push("project", "robot/work", accepted, "0" * 40, bundle)
    git(local, "checkout", "-B", "robot/divergent", "main")
    (local / "README").write_text("unapproved divergent history\n")
    git(local, "commit", "-am", "Divergent")
    rejected = git(local, "rev-parse", "HEAD")
    divergent = tmp_path / "divergent.bundle"
    git(local, "bundle", "create", str(divergent), "refs/heads/robot/divergent")
    with pytest.raises(BrokerError) as failure:
        backend.push("project", "robot/work", rejected, accepted, divergent)
    assert failure.value.status == 409
    with pytest.raises(BrokerError):
        backend.git(backend.state / "project.git", "cat-file", "-e", rejected)


def test_default_branch_inside_write_namespace_is_protected(repository, tmp_path):
    backend, local, upstream = repository
    base = git(upstream, "rev-parse", "main")
    git(upstream, "update-ref", "refs/heads/robot/default", base)
    git(upstream, "symbolic-ref", "HEAD", "refs/heads/robot/default")
    commit, bundle = commit_bundle(local, tmp_path)
    with pytest.raises(BrokerError) as failure:
        backend.push("project", "robot/default", commit, base, bundle)
    assert failure.value.status == 403
    assert git(upstream, "rev-parse", "robot/default") == base


def test_legacy_token_never_authorizes_a_push(repository, tmp_path):
    backend, local, _ = repository
    backend.provider.app = None
    commit, bundle = commit_bundle(local, tmp_path)
    assert backend.credential(backend.repo("project")) == backend.github_token
    with pytest.raises(BrokerError) as failure:
        backend.push("project", "robot/work", commit, "0" * 40, bundle)
    assert failure.value.status == 403


def test_create_review_only_for_owned_work_branches(repository, monkeypatch):
    backend, _, _ = repository
    calls = []

    def create(url, token, body):
        calls.append((url, token, body))
        return {"number": 23}

    monkeypatch.setattr(backend.provider, "call", create)
    api = TestClient(create_app(backend, "c" * 32))
    headers = {"Authorization": "Bearer " + "c" * 32}
    for alias, branch in [("readonly", "robot/work"), ("project", "main")]:
        response = api.post(
            f"/v1/repositories/{alias}/reviews",
            headers=headers,
            json={"branch": branch, "title": "Propose change"},
        )
        assert response.status_code == 403
    assert not calls
    response = api.post(
        "/v1/repositories/project/reviews",
        headers=headers,
        json={"branch": "robot/work", "title": "Propose change"},
    )
    assert response.status_code == 200
    assert response.json()["url"] == "https://github.com/owner/project/pull/23"
    assert calls == [
        (
            "https://api.github.com/repos/owner/project/pulls",
            "installation-token",
            {
                "head": "robot/work",
                "base": "main",
                "title": "Propose change",
                "body": "",
            },
        )
    ]


def test_git_timeout_kills_the_entire_helper_process_group(repository, monkeypatch):
    import signal

    backend, _, _ = repository
    killed = []

    class TimedOutProcess:
        pid = 123456
        returncode = -9
        calls = 0

        def communicate(self, timeout=None):
            self.calls += 1
            if self.calls == 1:
                raise subprocess.TimeoutExpired("git", timeout)
            return b"", b""

    monkeypatch.setattr(subprocess, "Popen", lambda *args, **kwargs: TimedOutProcess())
    monkeypatch.setattr(
        "git_broker.backend.os.killpg", lambda pid, sig: killed.append((pid, sig))
    )
    with pytest.raises(BrokerError):
        backend.git(backend.state, "push", timeout=0.01)
    assert killed == [(123456, signal.SIGKILL)]


def test_github_app_mints_for_one_owned_repository(repository, monkeypatch):
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from git_broker.provider import Provider, ProviderError

    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    provider = Provider(
        {
            "id": 123,
            "owner": "owner",
            "private_key": key.private_bytes(
                serialization.Encoding.PEM,
                serialization.PrivateFormat.PKCS8,
                serialization.NoEncryption(),
            ).decode(),
        }
    )
    backend, _, _ = repository
    backend.provider = provider
    assert backend.repo("github.new-repo").github == "owner/new-repo"
    with pytest.raises(BrokerError):
        backend.repo("github.outsider/new-repo")

    calls = []
    installation = {"account": {"login": "outsider"}, "id": 7}

    def fake_api(url, token, body=None):
        calls.append((url, body))
        return installation if body is None else {"token": "installation-token"}

    monkeypatch.setattr(provider, "call", fake_api)
    with pytest.raises(ProviderError):
        provider.github_token("owner/new-repo")
    assert len(calls) == 1
    installation["account"]["login"] = "owner"
    assert provider.github_token("owner/new-repo") == "installation-token"
    assert calls[-1] == (
        "https://api.github.com/app/installations/7/access_tokens",
        {
            "repositories": ["new-repo"],
            "permissions": {"contents": "write", "pull_requests": "write"},
        },
    )


def test_collaborator_push_requires_exact_one_use_approval(repository, tmp_path):
    import time

    backend, local, upstream = repository
    commit, bundle = commit_bundle(local, tmp_path)
    params = {"branch": "robot/work", "commit": commit, "expected": "0" * 40}
    scope = {"repository": "outsider/project", **params}
    headers = {"Authorization": "Bearer " + "c" * 32}

    class Gate:
        def __init__(self):
            self.available = True
            self.finishes = []

        def claim(self, approval, requested):
            if approval != "p" * 24 or requested != scope or not self.available:
                raise BrokerError(403, "No exact approval")
            self.available = False
            return time.time() + 60

        def finish(self, approval, outcome):
            self.finishes.append((approval, outcome))

    gate = Gate()
    api = TestClient(create_app(backend, "c" * 32, approval_gate=gate))
    path = "/v1/repositories/collaborator/push"

    def push(**extra):
        return api.post(
            path,
            params={**params, **extra},
            headers=headers,
            content=bundle.read_bytes(),
        )

    assert push().status_code == 403
    assert push(approval="p" * 24, branch="robot/other").status_code == 403
    assert gate.available
    assert push(approval="p" * 24).status_code == 200
    assert gate.finishes == [("p" * 24, "completed")]
    assert git(upstream, "rev-parse", "robot/work") == commit
    assert push(approval="p" * 24).status_code == 409
    assert backend.credential(backend.repo("collaborator")) == backend.github_token
