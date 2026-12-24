# Rex remote terminals

Rex uses ordinary OpenSSH on `nasa`, `home`, `htpc`, `pihole`, and `robots`.
Tailscale provides the private network route, not SSH authentication. Rex runs
as the SSH account and listens only on its personal Unix socket. Nix enables
lingering so this socket and the user manager survive the last SSH logout.
There is no Rex network listener or Tailscale Serve mapping. The regular
OpenSSH listeners keep the NixOS Encrypt-then-MAC defaults first and also offer
`hmac-sha2-256` for Rex on iOS. The separate NASA approval gate is unchanged.

Interactive SSH logins open a normal shell. Tmux is still available on hosts
using the shared Linux Home Manager profile: run `tmux new-session -A -s main`
to attach or start it explicitly.

## Connect from the app

Connect the client device to Tailscale. In Rex for Mac, choose **Add Remote
Host…**. Use the same account and trusted host key you use for ordinary SSH.
On iPhone and iPad, configure a key already authorized for that account under
**Settings → Remote Hosts → SSH Key**, or create a key and have its public
half authorized through the usual owner workflow.

| Host | Address |
| --- | --- |
| NAS | `ssh://jmalexan@nasa.tailf18bf1.ts.net` |
| Development container | `ssh://jmalexan@10.0.1.11` (LAN or NASA's Tailscale subnet route) |
| Media PC | `ssh://jmalexan@htpc.tailf18bf1.ts.net` |
| Pi-hole | `ssh://jmalexan@10.0.1.20` (LAN or NASA's Tailscale subnet route) |
| Agent VM | `ssh://robot@robots` (MagicDNS) |

Use the actual hostname if Tailscale assigned a suffix. The HTPC must be awake;
run `wake-htpc` on the NAS if needed. CLI host registrations do not sync to the
app. From a trusted client, verify ordinary SSH can find Rex, then connect:

```console
ssh robot@robots rex version
rex -S ssh://robot@robots ls
```

For the `robots` host key, see [VM verification](agent-vm.md#migration-and-verification).
This does not change the VM's outbound restrictions or the phone-approved NASA
maintenance path.

## Migration and deployment

Before the rollout, verify your SSH keys for the new addresses from the
client you plan to use. For `home` and Pi-hole from off-LAN, check that your
client uses NASA's approved Tailscale subnet route. Save work before
approval: expect `home` and `robots` to restart, and old `https://…:7297`
connections to disconnect. Re-add saved HTTPS hosts using `ssh://` after
deployment. On hosts still running Tailscale, verify `tailscale serve status`
no longer shows Rex on port 7297. If a manually configured mapping remains,
turn off that specific port, not other Serve mappings.

`home` runs userspace Tailscale for [outbound Git handoffs](agent-vm.md#private-git-handoff-to-home)
with incoming tailnet connections blocked. For Rex, keep using its LAN address
directly or through NASA's subnet route. That route does not grant `robots` LAN access. Pi-hole and HTPC keep their own Tailscale nodes for GitHub Actions
deployments; see [the Pi guide](pihole.md#rex-access).

Rex remains pinned to the official preview channel in `flake.lock`. Update
with `nix flake update rex rex-unstable`, then run the normal checks and deploy.
See the upstream [SSH documentation](https://www.superlogical.com/rex/docs/linux/remote-access#ssh).
