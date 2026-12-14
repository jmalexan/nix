import argparse
import importlib.util
import json
import tempfile
import unittest
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

ROOT = Path(__file__).parent


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


reporter = load_module("dashboard_reporter", ROOT / "reporter.py")
server = load_module("dashboard_server", ROOT / "server.py")


class DashboardTests(unittest.TestCase):
    def setUp(self):
        patcher = mock.patch.object(
            reporter,
            "app_token",
            side_effect=lambda path: nullcontext("github_app_test"),
        )
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_home_assistant_release_post_is_optional(self):
        service = {
            "releaseNotes": {
                "repository": "home-assistant/core",
                "externalUrlPrefix": "https://www.home-assistant.io/blog/",
            }
        }
        item = {"availableTag": "2026.9.0"}
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = json.dumps(
            {
                "body": (
                    "See https://www.home-assistant.io/blog/2026/09/02/"
                    "release-20269/ for details."
                )
            }
        ).encode()
        with mock.patch.object(reporter, "urlopen", return_value=response):
            self.assertEqual(
                reporter.external_release_notes_url(service, item),
                "https://www.home-assistant.io/blog/2026/09/02/release-20269/",
            )

        response.__enter__.return_value.read.return_value = b'{"body": "No post"}'
        with mock.patch.object(reporter, "urlopen", return_value=response):
            self.assertIsNone(reporter.external_release_notes_url(service, item))

    def test_release_note_tags_are_mapped(self):
        self.assertEqual(
            reporter.release_notes_url(
                {"releaseNotes": {"repository": "home-assistant/core"}},
                {"availableTag": "2026.9.0"},
            ),
            "https://github.com/home-assistant/core/releases/tag/2026.9.0",
        )
        self.assertEqual(
            reporter.release_notes_url(
                {
                    "releaseNotes": {
                        "repository": "blakeblackshear/frigate",
                        "tagPrefix": "v",
                        "stripSuffix": "-tensorrt",
                    }
                },
                {"availableTag": "0.17.2-tensorrt"},
            ),
            "https://github.com/blakeblackshear/frigate/releases/tag/v0.17.2",
        )
        self.assertEqual(
            reporter.release_notes_url(
                {
                    "releaseNotes": {
                        "repository": "immich-app/immich",
                        "tagPrefix": "v",
                    }
                },
                {"availableTag": "v3.2.0"},
            ),
            "https://github.com/immich-app/immich/releases/tag/v3.2.0",
        )

    def test_nix_changes_are_version_only(self):
        value = "\x1b[31;1mage: 1.0 → 1.1, 9.9 KiB\x1b[0m\nsource: 46.7 KiB"
        self.assertEqual(reporter.version_change_text(value), "age: 1.0 → 1.1")
        self.assertEqual(
            server.version_change_text("age: 1.0 → 1.1, -2.0 MiB\nsource: 2 KiB"),
            "age: 1.0 → 1.1",
        )

    def test_major_action_channel_selects_latest_major(self):
        refs = "\n".join(
            [
                "abc refs/tags/v4",
                "def refs/tags/v4.2.0",
                "ghi refs/tags/v5",
                "jkl refs/tags/v5.1.0",
            ]
        )
        with mock.patch.object(reporter, "run", return_value=refs):
            self.assertEqual(
                reporter.newest_action_ref("git", "owner/action", "v4"), "v5"
            )

    def test_container_pr_replaces_exact_image_and_digest(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            checkout = root / "checkout"
            state = root / "state"
            checkout.mkdir()
            state.mkdir()
            inventory = {
                "services": [
                    {
                        "name": "app",
                        "repository": "ghcr.io/example/app",
                        "currentTag": "1.0.0",
                        "currentDigest": "sha256:old",
                    }
                ]
            }
            inventory_path = root / "inventory.json"
            inventory_path.write_text(json.dumps(inventory))
            (state / "releases.json").write_text(
                json.dumps(
                    {
                        "items": [
                            {
                                "name": "app",
                                "status": "update",
                                "availableTag": "1.1.0",
                                "releaseNotesUrl": "https://example.invalid/release",
                            }
                        ]
                    }
                )
            )
            (state / "digests.json").write_text(json.dumps({"items": []}))
            module = checkout / "app.nix"
            module.write_text('image = "ghcr.io/example/app:1.0.0@sha256:old";\n')
            args = argparse.Namespace(
                inventory=str(inventory_path),
                state=str(state),
                skopeo="skopeo",
            )
            with mock.patch.object(
                reporter, "resolve_digest", return_value="sha256:new"
            ):
                title, body, target, updates = reporter.prepare_container_pr(
                    args, checkout, "app"
                )
            self.assertEqual(title, "Update app to 1.1.0")
            self.assertEqual(target, "app")
            self.assertIn("Release notes", body)
            self.assertEqual(
                updates,
                {"app": {"tag": "1.1.0", "digest": "sha256:new"}},
            )
            self.assertEqual(
                module.read_text(),
                'image = "ghcr.io/example/app:1.1.0@sha256:new";\n',
            )

    def test_container_pr_all_combines_version_and_digest_updates(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            checkout = root / "checkout"
            state = root / "state"
            checkout.mkdir()
            state.mkdir()
            inventory = {
                "services": [
                    {
                        "name": "app",
                        "repository": "ghcr.io/example/app",
                        "currentTag": "1.0.0",
                        "currentDigest": "sha256:app-old",
                    },
                    {
                        "name": "worker",
                        "repository": "ghcr.io/example/worker",
                        "currentTag": "2.0.0",
                        "currentDigest": "sha256:worker-old",
                    },
                ]
            }
            inventory_path = root / "inventory.json"
            inventory_path.write_text(json.dumps(inventory))
            (state / "releases.json").write_text(
                json.dumps(
                    {
                        "items": [
                            {
                                "name": "app",
                                "status": "update",
                                "availableTag": "1.1.0",
                            },
                            {
                                "name": "worker",
                                "status": "current",
                                "availableTag": "2.0.0",
                            },
                        ]
                    }
                )
            )
            (state / "digests.json").write_text(
                json.dumps(
                    {
                        "items": [
                            {
                                "name": "app",
                                "status": "current",
                                "availableDigest": "sha256:app-old",
                            },
                            {
                                "name": "worker",
                                "status": "update",
                                "availableDigest": "sha256:worker-new",
                            },
                        ]
                    }
                )
            )
            module = checkout / "containers.nix"
            module.write_text(
                'image = "ghcr.io/example/app:1.0.0@sha256:app-old";\n'
                'image = "ghcr.io/example/worker:2.0.0@sha256:worker-old";\n'
            )
            args = argparse.Namespace(
                inventory=str(inventory_path),
                state=str(state),
                skopeo="skopeo",
            )
            with mock.patch.object(
                reporter, "resolve_digest", return_value="sha256:app-new"
            ):
                title, body, target, updates = reporter.prepare_container_pr(
                    args, checkout, "all"
                )

            self.assertEqual(title, "Update 2 container images")
            self.assertEqual(target, "all-containers")
            self.assertIn("`app`: `1.0.0` → `1.1.0`", body)
            self.assertIn("`worker`: refresh the `2.0.0` image digest", body)
            self.assertEqual(
                updates,
                {
                    "app": {"tag": "1.1.0", "digest": "sha256:app-new"},
                    "worker": {"tag": "2.0.0", "digest": "sha256:worker-new"},
                },
            )
            self.assertEqual(
                module.read_text(),
                'image = "ghcr.io/example/app:1.1.0@sha256:app-new";\n'
                'image = "ghcr.io/example/worker:2.0.0@sha256:worker-new";\n',
            )

    def test_empty_agenix_placeholder_disables_prs(self):
        with tempfile.TemporaryDirectory() as root:
            token = Path(root) / "app_key"
            token.write_text("")
            handler = object.__new__(server.DashboardHandler)
            handler.server = SimpleNamespace(app_key_path=token)
            self.assertFalse(handler.app_configured())
            token.write_text("github_app_key_example")
            self.assertTrue(handler.app_configured())

    def test_all_containers_is_an_allowed_pr_target(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            token = root / "app_key"
            token.write_text("github_app_key_example")
            handler = object.__new__(server.DashboardHandler)
            handler.server = SimpleNamespace(
                app_key_path=token,
                container_names={"app"},
                results_root=root / "results",
                queue_root=root / "queue",
                now=lambda: "2026-09-04T00:00:00+00:00",
            )

            handler.queue_pull_request("container", "all")

            result = json.loads((root / "results" / "container--all.json").read_text())
            self.assertEqual(result["status"], "queued")
            queued = list((root / "queue").glob("*.json"))
            self.assertEqual(len(queued), 1)
            self.assertEqual(json.loads(queued[0].read_text())["target"], "all")
            with self.assertRaisesRegex(RuntimeError, "already covers"):
                handler.queue_pull_request("container", "app")

    def test_published_pull_survives_review_request_failure(self):
        pull = {
            "state": "open",
            "number": 115,
            "html_url": "https://github.com/example/repo/pull/115",
        }
        with tempfile.TemporaryDirectory() as root:
            checkout = Path(root)
            (checkout / "workflow.yml").write_text(
                "uses: cachix/install-nix-action@v32"
            )
            args = SimpleNamespace(
                git="git", app_key="key", github_repository="example/repo"
            )
            with (
                mock.patch.object(
                    reporter, "run", side_effect=["workflow.yml", "base"]
                ),
                mock.patch.object(
                    reporter,
                    "github_request",
                    side_effect=[
                        [],
                        {"tree": {"sha": "base-tree"}},
                        {"sha": "blob"},
                        {"sha": "tree"},
                        {"sha": "commit"},
                        {},
                        pull,
                        RuntimeError("GitHub API returned HTTP 422"),
                    ],
                ) as request,
            ):
                result = reporter.publish_pull_request(
                    args, checkout, "title", "body", "action"
                )
        self.assertEqual(result, reporter.pull_request_result(pull))
        self.assertEqual(request.call_args.args[2], "/pulls/115/requested_reviewers")

    def test_merged_action_refreshes_report_once_and_releases_next_update(self):
        for initial_status in ("open", "merged"):
            with (
                self.subTest(initial_status=initial_status),
                tempfile.TemporaryDirectory() as root,
            ):
                state = Path(root)
                results = state / "pr-results"
                target = "cachix/install-nix-action"
                path = results / f"{reporter.result_key('action', target)}.json"
                url = "https://github.com/example/repo/pull/115"
                item = {
                    "name": target,
                    "status": "update",
                    "currentRef": "v31",
                    "availableRef": "v32",
                }
                report = state / "actions.json"
                reporter.atomic_json(report, {"items": [item]})
                reporter.atomic_json(
                    path,
                    {
                        "kind": "action",
                        "target": target,
                        "status": initial_status,
                        "url": url,
                    },
                )
                args = SimpleNamespace(
                    state=state,
                    results=results,
                    inventory=state / "inventory.json",
                    app_key="key",
                    github_repository="example/repo",
                )
                trigger = state / "triggers" / "actions"
                with mock.patch.object(
                    reporter,
                    "github_request",
                    return_value=[
                        {
                            "html_url": url,
                            "state": "closed",
                            "merged_at": "2026-12-14T16:50:24Z",
                        }
                    ],
                ) as request:
                    reporter.pr_status(args)
                    self.assertEqual(request.call_count, int(initial_status == "open"))
                    self.assertTrue(trigger.exists())
                    self.assertEqual(json.loads(path.read_text())["status"], "merged")
                    trigger.unlink()
                    reporter.pr_status(args)
                    self.assertFalse(trigger.exists())
                    self.assertTrue(path.exists())
                    item.update(currentRef="v32", availableRef="v33")
                    reporter.atomic_json(
                        report,
                        {
                            "status": "ok",
                            "checkedAt": "2099-01-01T00:00:00.000000+00:00",
                            "items": [item],
                        },
                    )
                    reporter.pr_status(args)
                    self.assertFalse(path.exists())
                    self.assertFalse(trigger.exists())

    def test_closed_pull_request_state_is_refreshed_only_when_visible(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            state = root / "state"
            results = root / "results"
            state.mkdir()
            results.mkdir()
            token = root / "app_key"
            token.write_text("github_app_key_example")
            inventory = root / "inventory.json"
            inventory.write_text(
                json.dumps(
                    {
                        "services": [
                            {
                                "name": "app",
                                "repository": "example/app",
                                "currentTag": "1.0.0",
                            }
                        ]
                    }
                )
            )
            (state / "releases.json").write_text(
                json.dumps({"items": [{"name": "app", "status": "update"}]})
            )
            result = results / "container--app.json"
            result.write_text(
                json.dumps(
                    {
                        "kind": "container",
                        "target": "app",
                        "status": "complete",
                        "url": "https://github.com/example/repo/pull/7",
                    }
                )
            )
            pull = {
                "html_url": "https://github.com/example/repo/pull/7",
                "number": 7,
                "state": "closed",
                "merged_at": None,
            }
            args = argparse.Namespace(
                app_key=str(token),
                github_repository="example/repo",
                results=str(results),
                state=str(state),
                inventory=str(inventory),
            )
            self.assertIn(
                "container--all",
                reporter.visible_pull_request_keys(state, inventory),
            )
            with mock.patch.object(reporter, "github_request", return_value=[pull]):
                reporter.pr_status(args)
            self.assertEqual(json.loads(result.read_text())["status"], "closed")

            stale = json.loads(result.read_text())
            stale["status"] = "open"
            result.write_text(json.dumps(stale))
            (state / "releases.json").write_text(
                json.dumps({"items": [{"name": "app", "status": "current"}]})
            )
            with mock.patch.object(reporter, "github_request") as request:
                reporter.pr_status(args)
            request.assert_not_called()
            self.assertFalse(result.exists())

    def test_closed_branch_gets_a_fresh_retry_branch(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            checkout = root / "checkout"
            checkout.mkdir()
            (checkout / "changed.nix").write_text("changed")
            token = root / "app_key"
            token.write_text("github_app_key_example")
            args = argparse.Namespace(
                git="git",
                app_key=str(token),
                github_repository="example/repo",
            )
            refs = []

            def fake_run(command, capture=False, cwd=None):
                if "diff" in command:
                    return "changed.nix"
                if "rev-parse" in command:
                    return "base-commit"
                return ""

            def fake_github(token_value, repository, path, method="GET", payload=None):
                if path.startswith("/pulls?"):
                    return [
                        {
                            "html_url": "https://github.com/example/repo/pull/7",
                            "number": 7,
                            "state": "closed",
                            "merged_at": None,
                        }
                    ]
                if path == "/git/commits/base-commit":
                    return {"tree": {"sha": "base-tree"}}
                if path == "/git/blobs":
                    return {"sha": "blob"}
                if path == "/git/trees":
                    return {"sha": "tree"}
                if path == "/git/commits":
                    return {"sha": "commit"}
                if path == "/git/refs":
                    refs.append(payload["ref"])
                    return {}
                if path == "/pulls":
                    return {
                        "html_url": "https://github.com/example/repo/pull/8",
                        "number": 8,
                        "state": "open",
                        "merged_at": None,
                    }
                if path == "/pulls/8/requested_reviewers":
                    self.assertEqual(payload, {"reviewers": ["jmalexan"]})
                    return {}
                raise AssertionError(path)

            with (
                mock.patch.object(reporter, "run", side_effect=fake_run),
                mock.patch.object(reporter, "github_request", side_effect=fake_github),
            ):
                result = reporter.publish_pull_request(
                    args, checkout, "Update app", "Body", "app"
                )
            self.assertEqual(result["status"], "open")
            self.assertIn("-retry-", refs[0])

    def test_merged_combined_pr_is_retired_when_a_new_update_appears(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            state = root / "state"
            results = root / "results"
            state.mkdir()
            results.mkdir()
            token = root / "app_key"
            token.write_text("github_app_key_example")
            inventory = root / "inventory.json"
            inventory.write_text(
                json.dumps(
                    {
                        "services": [
                            {
                                "name": "immich-server",
                                "repository": "ghcr.io/immich-app/immich-server",
                                "currentTag": "v3.1.0",
                            }
                        ]
                    }
                )
            )
            (state / "releases.json").write_text(
                json.dumps(
                    {
                        "items": [
                            {
                                "name": "immich-server",
                                "currentTag": "v3.1.0",
                                "availableTag": "v3.2.0",
                                "status": "update",
                            }
                        ]
                    }
                )
            )
            (state / "digests.json").write_text(json.dumps({"items": []}))
            result = results / "container--all.json"
            result.write_text(
                json.dumps(
                    {
                        "kind": "container",
                        "target": "all",
                        "status": "merged",
                        "url": "https://github.com/example/repo/pull/35",
                        "containerUpdates": {
                            "immich-redis": {
                                "tag": "9",
                                "digest": "sha256:new",
                            }
                        },
                    }
                )
            )
            args = argparse.Namespace(
                app_key=str(token),
                github_repository="example/repo",
                results=str(results),
                state=str(state),
                inventory=str(inventory),
            )

            with mock.patch.object(reporter, "github_request") as request:
                reporter.pr_status(args)

            request.assert_not_called()
            self.assertFalse(result.exists())

    def test_legacy_open_container_pr_remains_conflict_protected(self):
        current = {"immich-server": {"tag": "v3.2.0"}}
        self.assertTrue(
            reporter.container_result_matches({"status": "open"}, current, [])
        )
        self.assertFalse(
            reporter.container_result_matches({"status": "merged"}, current, [])
        )


class AppAuthenticationTests(unittest.TestCase):
    def test_token_is_revoked_after_success_and_failure(self):
        for fails in (False, True):
            with self.subTest(fails=fails), tempfile.TemporaryDirectory() as root:
                key = Path(root) / "key.pem"
                key.write_bytes(b"signing-key")
                helper = mock.Mock()
                helper.installation_token.return_value = ("installation-token", {})
                spec = mock.Mock()
                with (
                    mock.patch.dict(
                        reporter.os.environ,
                        {
                            "UPDATES_GITHUB_APP_HELPER": "helper.py",
                            "UPDATES_GITHUB_APP_ID": "5637230",
                        },
                    ),
                    mock.patch.object(
                        reporter.importlib.util,
                        "spec_from_file_location",
                        return_value=spec,
                    ),
                    mock.patch.object(
                        reporter.importlib.util, "module_from_spec", return_value=helper
                    ),
                ):
                    try:
                        with reporter.app_token(key) as token:
                            self.assertEqual(token, "installation-token")
                            if fails:
                                raise ValueError("publication failed")
                    except ValueError:
                        self.assertTrue(fails)
                helper.installation_token.assert_called_once_with(
                    5637230, b"signing-key"
                )
                helper.api.assert_called_once_with(
                    "installation-token", "/installation/token", method="DELETE"
                )

    def test_auth_failure_does_not_fall_back_to_static_token(self):
        with tempfile.TemporaryDirectory() as root:
            key = Path(root) / "key.pem"
            key.write_bytes(b"invalid-key")
            helper = mock.Mock()
            helper.installation_token.side_effect = ValueError("invalid key")
            with (
                mock.patch.dict(
                    reporter.os.environ,
                    {
                        "UPDATES_GITHUB_APP_HELPER": "helper.py",
                        "UPDATES_GITHUB_APP_ID": "5637230",
                        "GITHUB_TOKEN": "owner-token",
                    },
                ),
                mock.patch.object(
                    reporter.importlib.util,
                    "spec_from_file_location",
                    return_value=mock.Mock(),
                ),
                mock.patch.object(
                    reporter.importlib.util, "module_from_spec", return_value=helper
                ),
                self.assertRaisesRegex(ValueError, "invalid key"),
            ):
                with reporter.app_token(key):
                    self.fail("Must not run without an App token")
            helper.api.assert_not_called()


if __name__ == "__main__":
    unittest.main()
