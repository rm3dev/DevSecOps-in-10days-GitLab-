# DevSecOps Lab — Infrastructure Setup (Day 1)

Full self-hosted stack for our 10-day DevSecOps sprint, running on one VM via Docker Compose + `kind`.

```
┌──────────────────────────── VM (Docker) ────────────────────────────┐
│  devsecops-net (custom bridge network, Docker DNS by container name)│
│                                                                     │
│   ┌──────────┐   ┌──────────────┐   ┌───────────┐   ┌───────────┐  │
│   │  GitLab  │   │ GitLab Runner│   │ SonarQube │   │   Vault   │  │
│   │ CE + Reg │◄──│ (Docker exec)│   │ + Postgres│   │ (dev mode)│  │
│   │ :80 :5050│   │  docker.sock │   │   :9000   │   │   :8200   │  │
│   └──────────┘   └──────────────┘   └───────────┘   └───────────┘  │
│                                                                     │
│   ┌──────────────────────────────────────────────────────────────┐  │
│   │ kind cluster "devsecops" (control-plane node container)      │  │
│   │ namespaces: dev | stage | prod | security | argocd           │  │
│   │ API: https://<host>:6443   Registry mirror -> host:5050      │  │
│   └──────────────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────────────┘
```

---

## Prerequisites

- Linux VM (Ubuntu 22.04 / 24.04 recommended), 16 GB RAM
- Docker Engine + Docker Compose v2 (`docker compose version`)
- `kind` and `kubectl` installed on the host

## Step 0 — One-time host setup

**1. Add a hosts entry** so your browser and the host Docker daemon can resolve `gitlab`:

```bash
echo "127.0.0.1 gitlab" | sudo tee -a /etc/hosts
```

**2. Allow the host Docker daemon to talk to the registry over HTTP** (needed for `docker push/pull` from CI jobs):

```bash
sudo mkdir -p /etc/docker
echo '{"insecure-registries": ["gitlab:5050"]}' | sudo tee /etc/docker/daemon.json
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

Then open **http://gitlab** and log in:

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

## Step 4 — Create the kind cluster

```bash
bash scripts/setup-kind.sh
```

This creates the `devsecops` cluster with namespaces: `dev`, `stage`, `prod`, `security`, `argocd`.

## Step 5 — Verify everything ✅

| Service   | URL                     | Login / Token        |
|-----------|-------------------------|----------------------|
| GitLab    | http://gitlab           | root / ChangeMe_12345678 |
| Registry  | http://gitlab:5050      | (via GitLab UI)      |
| SonarQube | http://localhost:9000   | admin / admin        |
| Vault     | http://localhost:8200   | token: `dev-root-token` |
| kind      | `kubectl get nodes`     | —                    |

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
- **Job containers can't resolve `gitlab`/`sonarqube`/`vault`** — this is the classic network trap; it's already fixed via `network_mode = "devsecops-net"` in the runner config.
- **kind can't pull private images yet** — expected. Registry credentials for kind are handled on Day 5/7 (imagePullSecrets via Vault).

## What's next

**Day 2:** GitLab CI core + creating the Python & Java microservice repos and their first pipelines.
