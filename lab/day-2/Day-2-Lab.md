# Day 2 Lab — Groups/Subgroups + First Real Pipelines (Python & Java)

> Companion to Day 1 (infra ✅). Runbook. ~90–150 min. All commands run on **<lab-host>** (the shared Ubuntu server).
> Target: 3 apps live on intranet GitLab, 3 green pipelines, artifacts + JUnit reports wired.

## 0. Preflight (1 min)

```bash
docker compose -f ~/DevSecOps-in-10days-GitLab-/lab/docker-compose.yml ps
# gitlab + gitlab-runner + sonarqube-db + sonarqube + vault should be Up; gitlab (healthy)
```

## 1. Create the group structure (GitLab UI, ~5 min)

Top → **Groups → New group → Create group**:

| Step | Name | Path | Visibility |
|---|---|---|---|
| 1 | `DevSecOps-Platform` | `DevSecOps-Platform` | Private |
| 2 | under it: **Subgroup** `project-alpha` | `project-alpha` | Private |
| 3 | under it: **Subgroup** `project-beta` | `project-beta` | Private |

Create these projects (blank — **no README/.gitignore/license**):

| Namespace | Project |
|---|---|
| DevSecOps-Platform | `central-ci-templates` |
| DevSecOps-Platform → project-alpha | `python-order-service` |
| DevSecOps-Platform → project-alpha | `java-payment-service` |
| DevSecOps-Platform → project-alpha | `go-inventory-service` |
| DevSecOps-Platform → project-beta | `python-auth-service` |

> Empty repos on purpose: we push first commit from the CLI. Initialized repos → non-fast-forward pain.

## 2. Create a push PAT (~2 min)

Profile → **Edit profile → Access tokens** → **Add new token**
- Name: `day2-push` · Scope: **`write_repository`** · Expiration: short (e.g. 7 days)
- Copy it (shown once), then on the server:

```bash
export GITLAB_PAT=glpat-...
```

## 3. Transfer + extract the lab kit

Copy `day2-lab.tar.gz` to the server (from wherever you downloaded it), e.g.:

```bash
mkdir -p ~/day2-lab && tar -xzf day2-lab.tar.gz -C ~/day2-lab --strip-components=1
ls ~/day2-lab
```

## 4. Push all three apps (~2 min)

```bash
cd ~/day2-lab
bash setup.sh
```

Expected: 3× `main -> main` push output + 3 pipeline URLs.

## 5. Watch the pipelines go green (~10–15 min; first Maven/pip downloads are slow)

- Each project → **Build → Pipelines**. Stages: `build` → `test`.
- First Java build: full Maven Central download (~2–4 min) then cached (`.m2` cache keyed `m2-<branch>`).
- **Python jobs run fully offline**: the shared server's egress filter blocks `pypi.org` from job containers
  (TLS handshake timeout, confirmed). All deps are committed under `vendor/` (wheels, cp312+cp313, offline-tested)
  and installed with `pip install --no-index --find-links=vendor`. Do not add `pip install` of anything outside `requirements.txt`.
- JUnit reports land in the MR/pipeline **Tests** tab.
- Download the Java jar from the pipeline's **artifacts** (`target/*.jar`).

Verify checklist:
- [ ] `python-order-service` pipeline green · tests tab shows 4 tests
- [ ] `python-auth-service` pipeline green · tests tab shows 3 tests
- [ ] `java-payment-service` pipeline green · tests tab shows 3 tests · jar downloadable
- [ ] `go-inventory-service` pipeline green (`go vet` + `go test`, stdlib only — zero downloads)
- [ ] Caches keyed per branch (change in a new branch → run twice, compare timings)

## 6. Inspect the wiring (learn-by-clicking, ~10 min)

1. Pipeline detail → expand `unit-tests` job → read **trace** top-to-bottom; note `gl-runner-...` working dir line and the long-poll logs in `docker compose logs gitlab-runner` while it runs.
2. Project → **Settings → CI/CD → General pipelines** — find the resolved YAML (UI renders the merged config).
3. Project → **Build → Pipeline artifacts** — browsing `report.xml` inline.
4. Runner → project page tells which runner picked the job (`docker-runner`).

## 7. Break It to Learn It (~20 min, pick 2)

| # | Break | What to observe |
|---|---|---|
| 1 | In `test_orders.py`, assert `{"status": "not-ok"}` | Pipeline red at `unit-tests`; trace shows assertion; fix → green |
| 2 | Rename `requirements.txt` in the YAML only | Fails with "No such file or directory" — config ≠ FS truth |
| 3 | Delete the `build` stage from YAML | Pipeline still creates — validates what GitLab actually requires |
| 4 | Push a branch, change a dep version | Watch cache key hit/miss; `PIP_CACHE_DIR` effect |
| 5 | Set job `when: manual` temporarily | Job blocked; learn manual gating (needed Day 7) |

## 8. Finish

Report: paste `docker compose ps` + one green pipeline URL per project + which break-it you tried.
Then I'll mark Day 2 Lab ✅ in the tracker (README) and commit.

## Notes / gotchas

- **Go app is fully offline by construction** (stdlib `net/http`/`encoding/json`, no modules) — it also makes a perfect
  Day-5 Kaniko image (`FROM scratch`, ~5 MB).
- **Python egress is blocked by the server's filter** (host reaches pypi.org; job containers get TLS handshake timeouts).
  Mitigation: `vendor/` wheels committed in both Python apps. If you ever regenerate them: on any machine with PyPI access,
  `pip download -r requirements.txt -d vendor --python-version 3.12 --platform manylinux2014_x86_64 --only-binary=:all:`
  (keep the cp313 set too if running pytest locally).
- **PAT scope** must be `write_repository` (not `read_repository`). If push 403s → wrong scope/expired; regenerate.
- Push URL uses `oauth2:` username — works for CE 3000-port intranet over plain HTTP (intranet-only lab). PAT is passed per-command, never stored in `.git/config`.
- Java first run downloads the internet; don't Ctrl-C it. Subsequent runs reuse `.m2` cache.
- Offline/flaky Maven Central? Run `mvn -B dependency:go-offline` locally once or retry — known lab flakiness.
- `cache:paths` lives inside job workspace — that's why we point `.m2/repository` and `.cache/pip` at `$CI_PROJECT_DIR` (runner cleans workspace otherwise).

## Cleanup (optional)

Groups/projects persist on the intranet GitLab — leave them; Day 3 reuses the same repos.
To redo from scratch: delete the 3 app projects, re-create empty, re-run `bash setup.sh`.
