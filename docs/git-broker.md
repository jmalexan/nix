# Git broker

NASA holds the upstream GitHub and GitLab credentials. The VM receives a broker
token that can invoke only repository reads, work-branch pushes, and pull or
merge request creation. The Git provider credentials stay on NASA.

## Branch and repository policy

- NASA configures the owner namespaces permitted to write on each provider.
  A configured collaborator repository outside those namespaces is read-only.
- The broker allows creation and fast-forward updates of `robot/*` branches
  in enrolled repositories under those owners. Ordinary pushes and review
  requests require no phone approval. The broker disallows tag writes, branch
  deletion, and non-fast-forward updates.
- The broker reads the upstream default branch before pushing and refuses the
  update if the branch is the default or the default cannot be determined.
  Keep `main` and the default branch protected on the provider and exclude the
  bot from direct-push bypass. Provider enforcement also covers a concurrent
  default-branch change between the check and push.
- A PR or MR uses a `robot/*` source branch in the same owned repository.
  The base defaults to the remote default branch and can be selected explicitly.
  There is no endpoint for merging, auto-merge, settings, arbitrary API calls,
  or deployment. The Nix PR release process still governs merging and rollout.

Pushes upload a Git bundle with one exact ref, proposed commit, and expected
remote tip. The broker uses a bare cache and disposable staging repositories.
It checks the object graph, verifies ancestry, and applies an exact upstream
lease. It disables credential helpers, configured hooks, redirects from Git
commands, and inherited Git tracing. Only the selected upstream receives
an upstream credential. Provider failures are returned without raw diagnostics.

## Client

```sh
git-broker repositories
git-broker clone site ~/dev/site
cd ~/dev/site
git switch -c robot/my-change
# Edit, test and commit locally.
git-broker push
git-broker review --title "Describe the change" --body-file /tmp/review.md
```

Use `git-broker fetch` to refresh remote tracking branches when needed. For an
existing clone, `git-broker use site` binds the alias locally. A GitHub repository
covered by the owner's App installation can also use the alias
`github.REPOSITORY`, for example `git-broker use github.nix`. The alias resolves
only in the configured App owner's namespace. Explicit GitLab aliases come from
`git-broker repositories`. The server verifies that the App is installed on the
selected GitHub repo before caching it and requests a token for that one repo.

The NASA broker has a 256 MiB bundle limit. It transfers full snapshots and does
not handle Git LFS payloads, shallow clones, submodule recursion, or empty
upstream repositories.

## Credentials and activation

Create a GitHub App with Contents and Pull requests write permissions and install
it on the owner account's repositories. Configure protections without a bot bypass.
The read-only collaborator credential can stay in the file for existing read
access. The previously supported plaintext file format is treated as that GitHub
credential.

On GitLab, enroll an owner project with a dedicated project access token with
Developer access and `api` scope for Git push and merge request creation. On
GitLab.com, a project access token requires Premium or Ultimate. With the Free
tier, a dedicated bot account can be added as Developer in the project and use
an API token. Keep protections that block direct pushes to the default branch
for that identity.

The encrypted upstream credential file can contain:

```json
{
  "github": "EXISTING_COLLABORATOR_READ_CREDENTIAL",
  "github_app": {
    "id": 12345,
    "owner": "jmalexan",
    "private_key": "PEM_CONTENT"
  },
  "gitlab": {
    "jmalexan/jmalexan.com": "PROJECT_BOT_TOKEN"
  }
}
```

Add the GitLab repo to the encrypted repository policy, retaining any existing
entries:

```json
{"site":{"gitlab":"jmalexan/jmalexan.com","write_prefixes":["robot/"]}}
```

Encrypt both files on the owner's trusted device for the existing agenix
recipients. Only ciphertext belongs in this repository. The bot credentials
should remain out of chat, command-line arguments, Git URLs, and application
logs. For the GitHub App, configure the installation on the account that matches
the `owner` field. The current single-repository `github-bot` can open the
bootstrap Nix release PR using the existing release procedure.

`nix build .#checks.x86_64-linux.git-broker` runs local upstream tests and
a verified TLS client round trip. It uses disposable credentials and repos.
