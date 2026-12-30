# Oracle Cloud (Always Free)

Creates the server that [`../compose/`](../compose/) runs on, on Oracle's
Always Free tier. Two scripts, no Terraform: one VM on one network does not
need state to manage.

| File | Runs where | Does |
|---|---|---|
| `create-server.sh` | Oracle's Cloud Shell, by hand | Makes the network, opens ports 22/80/443, creates the VM and an SSH key |
| `bootstrap.sh` | On the VM, by itself, on first boot | Opens the host firewall, installs Docker, sets the domain, runs `../compose/provision.sh` |

## Running it

Sign in at <https://cloud.oracle.com>, open Cloud Shell (the `>_` icon, top
right), and run:

```bash
curl -fsSL https://raw.githubusercontent.com/Aboiaboiaboi/sentinelops/main/deploy/oracle/create-server.sh -o create-server.sh
bash create-server.sh
```

It prints the site's address when the VM exists. The VM then installs
everything on its own. If Oracle has no free machine available the script says
so and keeps asking, about once a minute. If the session closes, run it again:
it picks up where it stopped.

For deploy-on-push, set two values in the repository's Actions settings:

- Secret `DEPLOY_SSH_KEY`: the output of `cat ~/.ssh/sentinelops-deploy` in Cloud Shell
- Variable `DEPLOY_DOMAIN`: the `….sslip.io` name the script printed

## Decisions worth knowing before changing anything

**2 OCPU and 4 GB, not the full free 12 GB.** Oracle may reclaim an Always Free
VM that looks idle for 7 days, meaning CPU, network *and* memory all under 20%.
CPU and network will be, on a quiet site. Memory is what keeps it: this stack
sits around 1.35 GB, which is well over 20% of 4 GB and barely over 20% of 6.

**ARM, not x86.** The free shape is Ampere. Every image this project runs,
the five scanner tools included, publishes an arm64 build at its pinned tag.

**No bucket.** Report PDFs are a cache the API rebuilds on demand, so they stay
in a volume on the VM. Set `STORAGE_BUCKET` in `.env` to change that.

**SSH is open to every address.** GitHub's runners have no fixed IP. The image
accepts keys only.

**The address lasts as long as the VM.** Stopping and starting keeps it;
terminating the VM loses it, and the domain with it.
