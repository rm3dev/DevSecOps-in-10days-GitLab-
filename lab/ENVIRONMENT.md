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
| Vault | `hashicorp/vault:latest`, dev mode |

## Networking

- GitLab web `:3000` · SSH `:3001` · Registry `:3050` · SonarQube `:3100` · Vault `:3200`
- `gitlab` hostname resolved via `/etc/hosts` on server and laptop

## Notes

- All GitLab 19.x behaviors match current docs (glrt runner auth tokens, CE feature set).
- Images use floating tags (`:latest`/`:community`) — pin on Day 10/cleanup if reproducibility wanted.
- First snapshot before `compose pull` upgrades = gitlab-data volume (see README "Persistence").
