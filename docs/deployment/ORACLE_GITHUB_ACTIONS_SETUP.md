# AITOS Oracle Cloud deployment through GitHub Actions

## Scope and safety

- Repository: `growthquantix/tradingbot`.
- The production VM is updated only by the manually dispatched **Deploy AITOS to Oracle Cloud** workflow.
- The workflow requires the explicit `confirm_production_deploy=true` input.
- It deploys the exact 40-character commit SHA image, updates only the `backend` Compose service, leaves PostgreSQL and Redis untouched, and checks `/health`.
- A failed health check attempts to restore the previous backend image.
- The server-side `.env.production` must explicitly contain `ENABLE_PAPER_TRADING=true`. The workflow does not change broker mode or submit orders.
- A restorable database backup must be verified before setting `OCI_DB_BACKUP_VERIFIED=true`.

## GitHub repository variables

Create these repository variables:

| Variable | Value |
|---|---|
| `OCI_HOST` | Oracle VM public IP or DNS name (the current dashboard host is `141.148.198.8`; verify it is the SSH host before setting) |
| `OCI_USER` | Linux SSH user, commonly `opc` for Oracle Linux or `ubuntu` for Ubuntu |
| `OCI_DEPLOY_DIR` | Absolute directory on the VM containing `docker-compose.prod.yml` and the server-side `.env.production` |
| `OCI_APP_PORT` | Host port serving the FastAPI `/health` endpoint (the current dashboard URL uses `8000`; verify on the VM) |
| `GHCR_USERNAME` | GitHub account or machine-user name used for the read-only package token |
| `OCI_DB_BACKUP_VERIFIED` | Set to `true` only after verifying a restorable PostgreSQL backup |

## GitHub repository secrets

Create these repository secrets:

| Secret | Contents |
|---|---|
| `OCI_SSH_PRIVATE_KEY` | Dedicated deployment private key; public key must be installed for the deploy user on the VM |
| `OCI_KNOWN_HOSTS` | Verified SSH host-key line(s) for the VM; do not blindly trust an unverified `ssh-keyscan` result |
| `GHCR_READ_TOKEN` | GitHub token/PAT with read-only access to the `growthquantix/tradingbot` container package |

Do not put SSH keys, registry tokens, broker tokens, or production environment values in the repository, workflow files, issues, or chat.

## One-time Oracle VM preparation

1. Confirm the VM is running and SSH is reachable.
2. Create a dedicated deployment user with permission to run Docker Compose; avoid using root.
3. Install Docker Engine and the Docker Compose plugin.
4. Ensure `OCI_DEPLOY_DIR/docker-compose.prod.yml` exists and is the intended production Compose file.
5. Keep `.env.production` on the VM only. It must explicitly set `ENABLE_PAPER_TRADING=true`. Do not copy it back into Git.
6. Authenticate the VM to GHCR using the read-only package token, or let the workflow perform the first login.
7. Confirm PostgreSQL has a restorable backup and the current backend can be rolled back.
8. Verify the host key from a trusted connection/OCI console and store the matching known-hosts entry in GitHub.

The workflow deliberately does not clone or pull the Git repository on the VM. This avoids overwriting server-side environment files. The VM must already have the production Compose file and its local environment file.

## Running a deployment

1. Merge a reviewed commit to `main`; the existing build workflow publishes both `latest` and the immutable commit-SHA image to GHCR.
2. Open **Actions → Deploy AITOS to Oracle Cloud → Run workflow**.
3. Select `main`, set `confirm_production_deploy` to true, and run it.
4. Confirm the workflow reports a successful `/health` check.
5. Verify the dashboard still reports PAPER mode and inspect backend logs and trade execution controls.

## Current limitations to resolve before first production deployment

- The GitHub connector cannot inspect the Oracle VM filesystem, Docker state, network rules, or SSH host key. Those must be verified on the VM.
- The live server's actual deployment directory, Linux user, port mapping, SSH key, and GHCR package visibility are not yet verified.
- The current `.env.production` file was tracked in the public repository. It has been removed from the working tree in this branch; its previous Git history remains. Rotate every real credential that was ever stored in that file and remove exposed credentials from Git history through a separately reviewed history rewrite.
- Never run the production deployment until the VM-side environment file, database backup, paper-mode flag, and rollback path are confirmed.
