# Git broker

NASA holds the GitHub App key. The VM receives a broker token for repository
reads, work-branch pushes, and pull request creation.

## Branch and repository policy

- NASA configures the GitHub owner namespace eligible for phone-free writes.
  A collaborator repository is readable when explicitly listed. It is writable
  only on configured branch prefixes, with one-use phone approval for the exact
  repository, branch, commit, and expected remote tip.
- The broker allows creation and fast-forward updates of `robot/*` branches
  in repositories covered by that owner’s GitHub App installation. Ordinary pushes and review
  requests require no phone approval. The broker disallows tag writes, branch
  deletion, and non-fast-forward updates.
- The broker reads the upstream default branch before pushing and refuses the
  update if the branch is the default or the default cannot be determined.
  Keep `main` and the default branch protected on the provider and exclude the
  bot from direct-push bypass. Provider enforcement also covers a concurrent
  default-branch change between the check and push.
- A PR uses a `robot/*` source branch in the same owned repository.
  The base defaults to the remote default branch and can be selected explicitly.
  There is no endpoint for merging, auto-merge, settings, arbitrary API calls,
  or deployment. The Nix PR release process still governs merging and rollout.

Pushes upload a Git bundle with one exact ref, proposed commit, and expected
remote tip. The broker uses a bare cache and disposable staging repositories.
It checks the object graph, verifies ancestry, and applies an exact upstream
lease. It disables credential helpers, configured hooks, redirects from Git
commands, and inherited Git tracing. Only the selected upstream receives
an upstream credential. Collaborator writes use the separate collaborator token.
Provider failures are returned without raw diagnostics.

## Client

```sh
git-broker repositories
git-broker clone github.jmalexan.com ~/dev/site
cd ~/dev/site
git switch -c robot/my-change
# Edit, test and commit locally.
git-broker push
git-broker review --title "Describe the change" --body-file /tmp/review.md
```

Use `git-broker fetch` to refresh remote tracking branches when needed. For an
existing clone, bind it locally with `git-broker use github.jmalexan.com` for the
site or `git-broker use github.nix` for Nix. The `github.REPOSITORY` alias resolves
in the configured App owner's namespace. The server verifies that the App is
installed on the selected repo before caching it and requests a token for that
one repo.

The NASA broker has a 256 MiB bundle limit. It transfers full snapshots and does
not handle Git LFS payloads, shallow clones, submodule recursion, or empty
upstream repositories.

For an authorized collaborator branch push, fetch first and use
`git-broker push --reason "Describe the requested update"`. The phone approval
is consumed by the broker immediately before the upstream push. Collaborator
pull requests are outside the broker's write policy.

## Credentials and activation

Create a GitHub App with Contents and Pull requests write permissions and install
it on the owner account's repositories. Configure protections without a bot bypass.
The collaborator credential can stay in the file for existing read
access. The previously supported plaintext file format is treated as that GitHub
credential.

From a trusted Nix checkout with access to the agenix recipients, use
`agenix -e secrets/git-broker-upstream.age`. Preserve the existing collaborator
token under `github` and add the App ID and JSON-escaped PEM under `github_app`:

```json
{
  "github": "EXISTING_COLLABORATOR_READ_CREDENTIAL",
  "github_app": {
    "id": 12345,
    "owner": "jmalexan",
    "private_key": "PEM_CONTENT"
  }
}
```

Only the encrypted change belongs in Git. Keep the App key and token out of
chat, command-line arguments, Git URLs, and application logs. Repositories
installed under the configured App owner use dynamic aliases, so this setup
requires no edit to `secrets/git-broker-repositories.age`. The legacy token can
read listed collaborator repositories and authorize Git transport only after a
collaborator push is approved. Use the
current single-repository `github-bot` for the bootstrap Nix release PR.

After an approved release, bind a clone to its GitHub alias, fetch, and push
a new `robot/*` branch. Open a PR against the default branch to verify the
review path. On GitHub, set a rule that protects the default branch (and
`main` if it is not the default), with the broker App excluded from bypass.

`nix build .#checks.x86_64-linux.git-broker` runs local upstream tests and
a verified TLS client round trip. It uses disposable credentials and repos.
