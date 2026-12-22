# Rex remote terminals

Rex uses ordinary OpenSSH on `nasa`, `home`, `htpc`, `pihole`, and `robots`.
Tailscale provides the private network route, not SSH authentication. Rex runs
as the SSH account and listens only on its personal Unix socket. Nix enables
lingering so this socket and the user manager survive the last SSH logout.
There is no Rex network listener or Tailscale Serve mapping.

## Connect from the app

Connect the client device to Tailscale. In Rex for Mac, choose **Add Remote
Host…**. Use the same account and trusted host key you use for ordinary SSH.
On iPhone and iPad, configure a key already authorized for that account under
**Settings → Remote Hosts → SSH Key**, or create a key and have its public
half authorized through the usual owner workflow.

| Host | Address |
| --- | --- |
| NAS | `ssh://jmalexan@nasa.tailf18bf1.ts.net` |
| Development container | `ssh://jmalexan@home.tailf18bf1.ts.net` |
| Media PC | `ssh://jmalexan@htpc.tailf18bf1.ts.net` |
| Pi-hole | `ssh://jmalexan@pihole.tailf18bf1.ts.net` |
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
client you plan to use. For `home`, verify on the LAN at `10.0.1.11` first;
the tailnet address will accept OpenSSH after deployment. Save work before
approval: the `home` container and `robots` VM will restart, and sessions on
old `https://…:7297` connections will disconnect. Re-add saved HTTPS hosts
using `ssh://` after deployment. Verify that `tailscale serve status` no
longer shows Rex on port 7297; if a manually configured mapping remains,
turn off that specific port, not other Serve mappings.

The `home` container keeps its existing Tailscale node state. It now uses a
TUN interface, and the container firewall only opens TCP 22 on that interface.
The LAN connection is unchanged. If enrolling a new `home` node, run
`sudo tailscale up --hostname=home --accept-dns=false` there from a trusted LAN
SSH session. For Pi-hole enrollment, see [the Pi guide](pihole.md#rex-access).

Rex remains pinned to the official preview channel in `flake.lock`. Update
with `nix flake update rex rex-unstable`, then run the normal checks and deploy.
See the upstream [SSH documentation](https://www.superlogical.com/rex/docs/linux/remote-access#ssh).
