# Nix systems

This flake manages three machines and one NixOS container:

| Name | Platform | Channel | Role |
| --- | --- | --- | --- |
| `nasa` | NixOS x86_64 | 26.05 | NAS, storage, and self-hosted services |
| `home` | NixOS container on `nasa` | 26.05 | General home automation shell environment |
| `htpc` | NixOS x86_64 | unstable | Plasma Bigscreen media client |
| `Book` | nix-darwin aarch64 | unstable | Personal workstation |

Shared system policy lives in `modules/`, shared values in `lib/vars.nix`, and
host ownership starts in `hosts/<host>/default.nix`. NAS services are explicitly
listed by `hosts/nasa/services/default.nix`; adding a file does not silently
enable it.

## Routine commands

If you use direnv, run `direnv allow` in the checkout to load the default dev
shell automatically. Start your editor or Pi from that shell so it can find
`nixd` on `PATH`.

```console
nix develop
nix fmt
nix flake check --no-build --all-systems
nix build .#checks.x86_64-linux.lint
nix run .#package-diff -- nasa
```

Successful pushes to `main` deploy the exact tested revision to `nasa` and
`htpc` through an ephemeral Tailscale GitHub Actions runner. Deploy the Mac
separately with `darwin-rebuild switch --flake .#Book`; its `update-now`
command remains the manual shortcut. See `docs/updates.md` for deployment and
credential-rotation details.

## Updates

The internal System updates dashboard discovers flake, GitHub Actions, and
container-image updates. It shows closure forecasts and upstream release notes,
runs scans on demand, and can open reviewable update PRs.

Container images use two policies:

- Versioned releases retain their version tag and receive tag/digest update PRs.
- Intentional rolling channels such as `stable` and `latest` retain the channel
  name while the dashboard refreshes the pinned digest in a reviewable PR.

Nothing auto-merges. See [docs/updates.md](docs/updates.md) for credential
setup, review, and deployment details.

## Operations

- [Architecture and ownership](docs/architecture.md)
- [Updates dashboard and deployment](docs/updates.md)
- [NAS backups and restore](docs/nasa-recovery.md)
- [BookOrbit manga metadata](docs/bookorbit-metadata.md)
- [RomM library links with Igir](docs/romm-igir.md)
- [qBittorrent ROM filename collisions](docs/qbittorrent-rom-filename-collisions.md)
- [HTPC remote and playback](docs/htpc-remote.md)
- [Rex remote terminals](docs/rex.md)

Secrets are encrypted with agenix. `secrets.nix` is the recipient inventory;
encrypted payloads remain safe to commit, but decrypted material must never be
added to the repository.
