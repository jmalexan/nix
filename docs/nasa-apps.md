# NASA Apps

Open **https://apps** on the home network or Tailscale. The full hostname is
**https://apps.nasa.jmalexan.com**. Like other NASA apps, it uses the private CA
and local DNS. Short links need the `nasa.jmalexan.com` DNS search domain.

The dashboard is a directory, not a health monitor or sign-in gateway. It
links to the browser apps on NASA; aliases, machine-only services (such as
Ollama and Git Broker), and services hosted elsewhere are not listed. Each app
keeps its own access controls. The public photo listener does not serve the
dashboard.

## Maintenance

Edit the cards in [`apps/dashboard/index.html`](../apps/dashboard/index.html)
when a browser app is added, renamed, or removed. Match the app's HTTPS name
in `hosts/nasa/services` and its local record in `hosts/pihole/records.nix`.
The HTML contains the links, so the directory still works without JavaScript.
Search runs in the page without querying any of the listed apps.

NASA serves the files directly from the Nix store. There is no separate app
process, database, or build step. NASA's deployment health check verifies the
short HTTPS route and the page title. Pi-hole's health check verifies the DNS
record along with the other local records.
