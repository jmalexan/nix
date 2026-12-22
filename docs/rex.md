# Rex remote terminals

Use Rex over existing OpenSSH for new connections. Tailscale can provide the
network route without replacing SSH authentication. The NixOS configuration
keeps the account's user manager and Rex's Unix socket alive after SSH logout.
It does not add any SSH listeners, keys, or firewall rules.

`modules/rex.nix` also keeps the existing Rex login server and Tailscale Serve
fallback on `nasa`, `htpc`, `pihole`, `home`, and `robots`. The fallback uses PAM
and maps the owner's Tailscale identity to `jmalexan` (`robot` on `robots`).

Rex is pinned to the official preview channel in `flake.lock`. Update it with
`nix flake update rex rex-unstable`, then run the normal checks and deploy. The
two inputs follow each host's Nixpkgs channel so the binary's glibc matches
the PAM modules it loads at login. The upstream
module installs the CLI, terminfo, PAM policy, and SSH terminal fallback.

## Connect from the app

Connect the client device to Tailscale for tailnet addresses. In Rex for Mac,
choose **Add Remote Host…**. Use the same account and trusted host key you use
for ordinary SSH. On iPhone and iPad, configure a key already authorized for
that account under **Settings → Remote Hosts → SSH Key**, or create a key and
have its public half authorized through the usual owner workflow.

| Host | SSH address | Existing direct fallback |
| --- | --- | --- |
| NAS | `ssh://jmalexan@nasa.tailf18bf1.ts.net` | `https://nasa.tailf18bf1.ts.net:7297` |
| Development container | `ssh://jmalexan@10.0.1.11` (trusted LAN) | `https://home.tailf18bf1.ts.net:7297` |
| Media PC | `ssh://jmalexan@htpc.tailf18bf1.ts.net` | `https://htpc.tailf18bf1.ts.net:7297` |
| Pi-hole | `ssh://jmalexan@pihole.tailf18bf1.ts.net` | `https://pihole.tailf18bf1.ts.net:7297` |
| Agent VM | `ssh://robot@robots` (MagicDNS) | Existing `robots` Rex host |

The `home` container uses userspace Tailscale for Serve. Use its LAN SSH
address when reachable and keep the direct fallback off-LAN. The HTPC must be
awake; run `wake-htpc` on the NAS if needed. CLI host registrations do not sync
to the app. Test the new address before removing any saved fallback.

From a trusted client, verify ordinary SSH can find Rex, then connect:

```console
ssh robot@robots rex version
rex -S ssh://robot@robots ls
```

This does not change the agent VM's outbound access or the phone-approved NASA
maintenance path. For the `robots` host key, see [VM verification](agent-vm.md#migration-and-verification).

## Enrollment and deployment

Deploy `nasa` to update both the NAS and its `home` container; deploy `htpc`
separately using the normal repository deployment workflow. The `home`
container uses Tailscale userspace networking, so it needs no TUN device or
extra device permissions. On its first deployment, enroll it once:

```console
sudo tailscale up --hostname=home --accept-dns=false
```

Open the displayed login URL and authenticate to the same tailnet as the
other hosts. `--accept-dns=false` preserves the container's existing LAN DNS.
Confirm the allocated MagicDNS name with `tailscale status`; if Tailscale
adds a suffix because the name is already taken, use that name in the app.

MagicDNS and HTTPS certificates must be enabled for the tailnet. The module
manages Tailscale Serve on port 7297 and leaves port 443 available for the
NAS web services. Do not manually replace its Serve mapping. No public
HTTP listener or anonymous account access is enabled.

For Pi-hole bootstrap and Tailscale enrollment, see [the Pi guide](pihole.md#rex-access).
It deploys merged changes through the same GitHub Actions workflow.

## Check service health

On each host:

```console
systemctl status rex-login-server rex-tailscale-serve
tailscale serve status
cat /etc/rex/accounts.jsonc
rex terminfo status
```

For NAS logs from the development container, use the copied journal:

```console
nasa-journalctl -u rex-login-server -u rex-tailscale-serve --since today --no-pager
```

For the development container's own logs, use
`journalctl -u rex-login-server -u rex-tailscale-serve`. A Serve unit waiting
in `tailscale wait` usually means the host still needs Tailscale enrollment.

See upstream [installation](https://www.superlogical.com/rex/docs/linux/installation),
[login server](https://www.superlogical.com/rex/docs/linux/login-server), and
[remote access](https://www.superlogical.com/rex/docs/linux/remote-access) documentation.
