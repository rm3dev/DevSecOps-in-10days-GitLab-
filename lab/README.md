# DevSecOps Lab — Infrastructure Setup (Day 1)

Full self-hosted stack for our 10-day DevSecOps sprint, running on one VM via Docker Compose + `kind`.

```
┌──────────────────────────── VM (Docker) ────────────────────────────┐
│  devsecops-net (custom bridge network, Docker DNS by container name)│
│                                                                     │
│   ┌──────────┐   ┌──────────────┐   ┌───────────┐   ┌───────────┐  │
│   │  GitLab  │   │ GitLab Runner│   │ SonarQube │   │   Vault   │  │
│   │ CE + Reg │◄──│ (Docker exec)│   │ + Postgres│   │ (dev mode)│  │
│   │:3000 :3001│  │  docker.sock │   │   :3100   │   │   :3200   │  │
│   │   :3050  │   │              │   │           │   │           │  │
│   └──────────┘   └──────────────┘   └───────────┘   └───────────┘  │
│                                                                     │
│   ┌──────────────────────────────────────────────────────────────┐  │
│   │ kind cluster "devsecops" (control-plane node container)      │  │
│   │ namespaces: dev | stage | prod | security | argocd           │  │
│   │ API: https://<host>:6443   Registry mirror -> host:3050      │  │
│   └──────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────┘
```

---

## Prerequisites

- Linux VM (Ubuntu 22.04 / 24.04 recommended), 16 GB RAM (shared servers work — this lab stack uses ~11 GB)
- Docker Engine + Docker Compose v2 (`docker compose version`)
- `kind` and `kubectl` installed on the host (only needed from Day 6; Day 1 skips it)

> **Port scheme (3000 range, intranet-only):** this lab exposes services on the host's
> `0.0.0.0` in the 3000-range to avoid clashing with other tenants on a shared server.
> Do NOT port-forward these to the internet.

| Service      | Host port | Container port | URL                    |
|--------------|-----------|----------------|------------------------|
| GitLab Web   | 3000      | 80             | http://gitlab:3000     |
| GitLab SSH   | 3001      | 22             | git@gitlab:3001        |
| Registry     | 3050      | 5050           | http://gitlab:3050     |
| SonarQube    | 3100      | 9000           | http://<host>:3100     |
| Vault        | 3200      | 8300           | http://<host>:3200 (server mode, raft) |

## Step 0 — One-time host setup

> ⚠️ Shared server: `/etc/hosts` and `daemon.json` are machine-wide — other tenants see them.
> Check first that the 3000-range ports are free:
> `sudo ss -tln | grep -E ':(3000|3001|3050|3100|3200) ' || echo "ports free"`

**1. Add a hosts entry** on the SERVER so the browser and host Docker daemon resolve `gitlab`:

```bash
echo "127.0.0.1 gitlab" | sudo tee -a /etc/hosts
```

**2. On your LAPTOP** (to reach the lab too): add the server's intranet IP:

```bash
# e.g. server intranet IP 10.20.30.40
echo "<server-intranet-ip> gitlab" | sudo tee -a /etc/hosts
```

**3. Allow the host Docker daemon to talk to the registry over HTTP** (needed for `docker push/pull`):

```bash
sudo mkdir -p /etc/docker
echo '{"insecure-registries": ["localhost:3050", "gitlab:3050"]}' | sudo tee /etc/docker/daemon.json
sudo systemctl restart docker
```

## Step 1 — Start the stack

```bash
cd devsecops/lab
docker compose up -d
docker compose ps
```

## Step 2 — Wait for GitLab (first boot takes ~5–10 min)

```bash
docker compose logs -f gitlab     # wait for "GitLab is ready"
```

Then open **http://gitlab:3000** and log in:

- Username: `root`
- Password: `ChangeMe_12345678` (set via `GITLAB_ROOT_PASSWORD` — change it after first login!)

## Step 3 — Register the Runner

1. In the GitLab UI: **Settings → CI/CD → Runners → "Register an instance runner"** → copy the token.
2. Edit `config/runner/config.toml` and replace `PASTE_RUNNER_TOKEN_HERE` with your token.
3. Restart the runner:

```bash
docker compose restart gitlab-runner
```

4. Verify in the GitLab UI (Settings → CI/CD → Runners) that the runner shows as **online**.

## Step 4 — Create the kind cluster — ⏸ SKIP FOR NOW

`scripts/setup-kind.sh` is STALE (single `devsecops` cluster). Final architecture is
3 separate clusters (dev/stage/prod on :6443/:6444/:6445). The script will be rewritten
before Day 6; Day 1 does not need it.

## Step 5 — Verify everything ✅

| Service   | URL                     | Login / Token        |
|-----------|-------------------------|----------------------|
| GitLab    | http://gitlab:3000      | root / ChangeMe_12345678 |
| Registry  | http://gitlab:3050      | (via GitLab UI)      |
| SonarQube | http://<server>:3100    | admin / admin        |
| Vault     | http://<server>:3200    | token: `dev-root-token` |
| SSH clone | git@gitlab:3001         | (GitLab SSH keys)    |

```bash
kubectl get nodes
kubectl get namespaces
docker compose ps        # all services "Up" / "healthy"
```

---

## Useful commands

```bash
docker compose logs -f <service>   # follow logs (gitlab, gitlab-runner, sonarqube, vault)
docker compose down                # stop everything
docker compose down -v             # stop + wipe all data (fresh start)
```

## Troubleshooting

- **GitLab slow on first boot** — normal. Wait for the healthcheck to pass (`docker compose ps`).
- **Runner offline** — check the token in `config/runner/config.toml`, then `docker compose restart gitlab-runner`.
- **Job containers can't resolve `gitlab`/`sonarqube`/`vault`** — classic network trap, fixed two ways:
  `network_mode = "devsecops-net"` (Docker DNS) and `extra_hosts = ["gitlab:host-gateway", ...]`
  (job containers reach host-published ports: host 3000→container 3000, host 3050→container 3050,
  host 3001→container 3001).
- **Registry push from jobs fails** — in-job `gitlab` resolves to host-gateway (extra_hosts),
  so `git push` / `docker push` to `gitlab:3000` / `gitlab:3050` land on the mapped container.
- **SSH clone** — GitLab serves SSH on host port 3001: `git clone git@gitlab:3001:group/project.git`
- **kind can't pull private images yet** — expected. Registry credentials for kind are handled on Day 5/7 (imagePullSecrets via Vault).

## What's next

**Day 2:** GitLab CI core + creating the Python & Java microservice repos and their first pipelines.
