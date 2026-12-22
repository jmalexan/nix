# NASA Dashboard

Open **https://nasa/** on the home network or Tailscale. If your device doesn't
resolve the short name, use **https://nasa.lan/**. Both use the existing private
CA and local DNS. Short links to individual apps use the `nasa.jmalexan.com`
DNS search domain.

The dashboard is a directory, not a health monitor or sign-in gateway. It
links to browser apps you can open directly. Aliases, machine-only services,
and services hosted elsewhere are not listed. Notifications settings open
from the paired iPhone companion, not from this directory. Each app keeps
its own access controls. The public photo listener does not serve the dashboard.

## Maintenance

Edit the cards in [`apps/dashboard/index.html`](../apps/dashboard/index.html)
when a browser app is added, renamed, or removed. Match the app's HTTPS name
in `hosts/nasa/services` and its local record in `hosts/pihole/records.nix`.
Tile icons are served locally from [`apps/dashboard/icons`](../apps/dashboard/icons).
First-party icons are copied from their tracked assets in this repository.
The other icons are snapshots of the launcher icons served by their apps,
including the VueTorrent icon from the qBittorrent web interface. Sonarr,
Radarr, and Prowlarr come from [Dashboard Icons](https://github.com/homarr-labs/dashboard-icons/tree/a3b1928ca23eb004d33577c7473474aeb0d58bef/png)
([Apache 2.0 license](dashboard-icons-apache-2.0.txt)). The directory needs no
JavaScript and does not query the listed apps or an external icon service.

NASA serves the files directly from the Nix store. There is no separate app
process, database, or build step. NASA's deployment health check verifies the
short HTTPS route and the page title. Pi-hole's health check verifies the DNS
record along with the other local records.
