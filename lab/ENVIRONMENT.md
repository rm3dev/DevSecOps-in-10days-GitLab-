# Lab Environment (as observed on the shared Ubuntu server, 2026-12-12)

## Host

- Shared Ubuntu server `<lab-host>` (intranet, 0.0.0.0 binding, 3000-range ports)
- 62 GB RAM, 16 cores

## Services (docker compose, `lab/docker-compose.yml`)

| Service | Image/version observed |
|---------|------------------------|
| GitLab CE | **v19.6.3** (GitLab Shell 14.61.0 · Workhorse v19.6.3 · KAS v19.6.3 · Rails 8.0.5.2 · Ruby 3.3.14p208 · PostgreSQL (main+ci) 18.7 · Redis 7.2.16 · API v4) |
| gitlab-runner | 19.6.2 (revision ea3e7b9e) |
| SonarQube | `sonarqube:community` (not yet version-verified) |
| Vault | `hashicorp/vault:latest`, dev mode — **pin `hashicorp/vault:2.2.2` at Day-6 Lab start (decision D10, docs/...#section-11), restart stack, verify `vault version`** |

## Networking

- GitLab web `:3000` · SSH `:3001` · Registry `:3050` · SonarQube `:3100` · Vault `:3200`
- `gitlab` hostname resolved via `/etc/hosts` on server and laptop
- **kind NodePort family (decided 2026-12-15, D9): dev=`31081` · stage=`31082` · prod=`31083`** — hostPort↔containerPort via `extraPortMappings` in kind config (**one recreate sets all three**); smoke `SMOKE_URL=http://<lab-host>:31081/health`, ZAP dev `http://<lab-host>:31081`; 30080 retired (Day-8 reading body verbatim — lab uses 3108x)
- kind API servers: dev `:6443` · stage `:6444` · prod `:6445`

## Notes

- All GitLab 19.x behaviors match current docs (glrt runner auth tokens, CE feature set).
- Images use floating tags (`:latest`/`:community`) — **Vault gets pinned 2.2.2 at Day-6 Lab start (D10)**; rest pin on Day 10/cleanup.
- First snapshot before `compose pull` upgrades = gitlab-data volume (see README "Persistence").
