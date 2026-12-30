# Infrastructure

Four directories, four different jobs. Read the one that matches what you're
actually deploying.

| Directory | What it is | State |
|---|---|---|
| [`compose/`](compose/) | The application layer — the Docker Compose stack (app, Postgres, Redis, Caddy, and the Prometheus/Grafana/Loki monitoring stack) that runs on any Linux VM and names no cloud. | **Live.** This is what actually runs in production. |
| [`oracle/`](oracle/) | Two shell scripts that create the VM underneath `compose/` on Oracle Cloud's Always Free tier. | **Live target.** Where `deploy.yml` deploys. |
| [`aws/`](aws/) | Terraform for the infrastructure *underneath* `compose/` on AWS: one EC2 instance, one S3 bucket, an IAM role, a security group. Six resources — proportionate to what a single VM needs. | **Retired.** Ran the site in `ap-south-1` until the AWS free plan ended. Still works if pointed at a paid account. |
| [`gcp/`](gcp/) | Terraform for a full managed-services deployment on GCP — dedicated VPC, Cloud SQL, Memorystore, Cloud Run, Workload Identity Federation. Forty-odd resources. | **Frozen.** Applied for real once, then the billing account lapsed. Kept as the "one cloud, done properly" reference. Its `.tf` files are renamed `.tf.frozen` so Terraform, Checkov and this project's own scanner all skip them. See [`gcp/README.md`](gcp/README.md). |

The short version: `oracle/` + `compose/` is the deployment. `aws/` and `gcp/`
are no longer wired to anything.
