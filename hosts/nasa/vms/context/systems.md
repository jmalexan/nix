# Operating robots

## Environment

- Login: `robot` on `robots`, via Rex or ordinary SSH (`ssh robot@robots`).
- Development: `/home/robot/dev`; 2 vCPUs, 8 GiB guest RAM ceiling, persistent 64 GiB disk.
- Agent permissions: system-PATH Codex and Claude Code use the VM as their local
  sandbox and skip local command approvals. External reads through authorized
  access paths need no extra chat confirmation; external writes need task or
  delivery authorization, otherwise ask. NASA access and releases retain their
  separate approval gates. Bundled agent clients may impose their own settings.
- Memory: free-page reporting returns unused guest pages to NASA automatically;
  the guest always sees 8 GiB, but host RAM is shared and not reserved. Compressed
  swap (up to 2 GiB logical capacity) buffers brief concurrent-agent/build spikes.
- Tools: Git, Nix/flakes, fish, direnv, tmux, Codex, Claude Code, Pi, bubblewrap,
  `github-bot`, and `nasa-approved-access`. The default PATH also includes
  `python3`, `jq`, `rg`, `fd`, `file`, `shellcheck`, `zip`, and `unzip`.
  Use a project's Nix development shell or `nix shell` for additional tools.
  The account has no sudo.
- Context: `robot-guide` prints this reference. Global Codex instructions are in
  `~/.codex/AGENTS.md`. Claude Code reads the same guide from `~/.claude/CLAUDE.md`
  and Pi reads it from `~/.pi/agent/AGENTS.md`.
  Start a new agent session after changing the deployed guide. A non-default
  `CODEX_HOME` needs equivalent instructions; do not copy personal auth/config.
- These files are versioned in `jmalexan/nix` under `hosts/nasa/vms/context/` and
  installed by Nix/Home Manager. Propose lasting updates there, not by editing
  generated symlinks. Store project-specific knowledge inside that project.
- Engram stores project notes under `~/.engram` on robots. Run `engram tui`
  to inspect them. The shared guide uses the CLI without a daemon, transcript
  hooks, cloud sync or separate inference. Recalled text enters the active
  model’s context and counts toward its usage. Project filters are not access
  controls.

Run `pi` from a project directory and use `/login` to connect a model provider.

## Git repositories

Inspect `/etc/robot/repositories.json`. To start the configured infrastructure repo:

```sh
mkdir -p ~/dev
cd ~/dev
git clone https://github.com/jmalexan/nix.git
cd nix
git switch -c robot/topic
github-bot git push -u origin robot/topic
```

The clone is public. The push example is for an authorized completed change;
`github-bot` uses the infrastructure App, scoped to this repository. Follow the
repo's `AGENTS.md` and `docs/deployments.md` when preparing its release PR.

For an owner repository, use `git-broker clone/fetch/push` and
`git-broker review` once the GitHub App is installed.
Public repos can still be cloned over HTTPS. The broker keeps upstream
credentials on NASA. It permits direct updates only to `robot/*` work branches
and can open same-repository pull requests. These actions do not
require phone approval. Collaborator pushes require one-use phone approval and an allowed branch prefix. Delivery can
be a branch only. See docs/git-broker.md in the Nix repository.

## NASA and applications

| System | Entry point | Access here |
| --- | --- | --- |
| Approve | https://approve.nasa.jmalexan.com | Requester credential; human approves on their device |
| Updates | https://updates.nasa.jmalexan.com | Dashboard; releases still use the Nix PR workflow |
| NASA host | `nasa-approved-access --reason 'Specific task' -- COMMAND` | Explicit phone approval, dedicated account, no sudo, 15-minute limit |
| Other NASA apps | HTTPS routes in `hosts/nasa/services/nginx.nix` | Consult their repo docs/API; additional credentials are not implied |
| Personal home/Mac/HTPC | Separate environments | No direct agent access |

Use authenticated app APIs first. For host files or operations an API cannot
perform, the packaged approval client is available from any directory; the
repository's `tools/nasa-access.py --approved` honors the same requester path.
Only the request-creation token is present. It cannot approve or claim requests.
Use `nasa-journalctl -u SERVICE --since today --no-pager -n 100` for NASA logs.
NASA's persistent journal is shared read-only at `/var/log/nasa-journal`.
The `Agent Workspace` folder in NASA's `smb` share is available read/write at
`/mnt/agent-workspace` for task files. Both mounts are available without sudo or
an SSH connection to NASA. Other host file access requires the approved
connection flow.

NASA HTTPS, the approved gate, DNS, and public web/package downloads are allowed.
The host firewall and `tag:agent` policy block ordinary host SSH/Rex and other
private-network access. An access failure is not permission to change that policy.

CI deploys approved Nix changes and checks guest readiness. Updating the guest
configuration restarts robots when its runtime closure changes. Host-only app edits
keep it running; guest tools, packages, mounts, credentials, and boot changes may
restart it, so save work before merging those releases.
The full recovery/migration guide is `docs/agent-vm.md` in the Nix repo.

## Current scope and follow-ups

Private collaborator-repo access is available only when the broker is configured
in repositories.json. AI tool authentication must be configured intentionally for this
workspace; no personal login directory is preloaded. App tokens are added only
for the particular app/task that needs them.

Approve/Updates design follow-ups and notification actions remain documented in
`docs/microapp-design-followups.md`; do not lose them during infrastructure work.

## WIP previews

`preview start NAME --app approve|updates|backups --repo CHECKOUT` starts a
resource-limited, disposable app at `https://NAME.preview.nasa.jmalexan.com`.
Use `preview list`, `preview refresh NAME`, `preview watch NAME`, and
`preview stop NAME`. Multiple previews can run together; use separate worktrees
for independently edited versions. No SSH tunnel is needed. Private wildcard
DNS must be configured once; see `docs/previews.md` in the Nix repository for
setup, browser checks, lifetime limits, and custom servers. Do not use production
credentials or connect preview processes to production workers.
