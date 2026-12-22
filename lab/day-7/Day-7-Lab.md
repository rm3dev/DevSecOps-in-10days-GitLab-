# Day 7 Lab — Build Once, Promote Anywhere (Dev auto → Stage/Prod manual on 3 kind clusters)

> Phase 1 (push model, kubectl) of the promotion arc. Phase 2 (Day 10) = ArgoCD pull.
> Builds on Day 6 (Vault server-mode, JWT handshake, `gitlab-deployer` RBAC, kubeconfigs→KV).
> Date plan 2026-12-18+. Server: shared Ubuntu, 16 cores / 62 GB RAM (verified 2026-12-17).

## Locked decisions (2026-12-18, user-approved)
1. **Manifest strategy = Kustomize** — `k8s/base/` + `k8s/overlays/{dev,stage,prod}/`; **digest pinned once in `base/deployment.yaml`** (identical image everywhere — Build-Once); overlays carry only namespace; Day-10 ArgoCD renders the same tree. (`images:` transformer idea dropped for this arc.)
2. **Runbook first, then execute** (this file), gates as in Day 6; destructive steps need explicit go.
3. **Kind topology = Day-6 applied state** (1 control-plane + 2 workers per cluster) — the reading prompt's "1 node each" is stale; **do not re-create clusters to match it** (errata).
4. Registry **HTTP** `gitlab:3050` (built-in); image ref form `gitlab:3050/devsecops-platform/project-alpha/python-order-service` (namespace/project prefix rule).
5. Digest immutability: only `sha256:` references may cross env boundaries; tags are mutable pointers.
6. Promote-same-digest: CI hands `KANIKO_DIGEST` via **dotenv** (`image-digest.env`, emitted by `kaniko-push.yml` v1.3.0 — verified 2026-12-18) — never tags.
7. Zero static secrets in GitLab: deploy jobs use the Day-6 JWT handshake (`ci-gitlab-dev`, TTL 15m, policy `ci-deploy-dev|stage|prod`).
8. Deploy jobs run **only** on default branch; MR pipelines = manual dry-run only.
9. CE honesty: `when: manual` is NOT an approval control; CE = protected `main` + "Pipelines must succeed" + least-privilege roles + audit events. Real environment approvals = Premium (documented, not claimed).

## Ground truth / prerequisites (verify in Part 0, do not assume)
- Day 6 complete ✅ (pipeline #66; handshake job 260; evidence in `lab/day-6/Day-6-Lab.md`).
- **KV kubeconfigs from 2026-12-17 EXPIRED (24h TokenRequest, created 16:26Z)** → Part A re-creates them. **Re-stored 2026-12-18T12:32Z (kv v2; 2714/2724/2719 bytes) — expires ~2026-12-19T12:32Z.**
- Vault root token: 2026-12-18 premature revoke (Day 6) superseded — **Option-2 root (minted 2026-12-18, works from `~/vault-init.txt`) is live until Part F close-out**, then revoked. Admin recovery flow worked as designed (generate-root; HCSEC-2026-08 note): needs `enable_unauthenticated_access = ["generate-root"]` in `vault.hcl` (present, line 17) **+ restart to load** + 3/5 unseal shares (**only** in `~/vault-init.txt` / `~/vault-init.bak`, chmod 600).
- Kind API on HTTPS+self-signed CA, kubeconfigs embed CA (`--embed-certs` at creation).
- App: FastAPI `python-order-service`, port 8080, UID 10001, **`/health` exists** (verified in source 2026-12-18).
- Day-5 image digest baseline: `sha256:fca2ee7c…`; **Day-6 pipeline #66 rebuilt `main` → current pull-verified digest `sha256:0b40ccddd0af0f0c08ec52bc9974f7fa6ddce24e781fd827f2c6c58808a7c345` (pinned in `base/deployment.yaml`)** — promotion arc promotes THIS digest.
- `python3 -c yaml` host check; `docker`, `kubectl`, `kind`, `kustomize` NOT assumed — `kubectl apply -k` (kubectl embeds kustomize ≥1.14) is the in-lab build path; kind nodes ship `crictl`.
- Runner: untagged, docker executor, max in-flight ~2; don't co-schedule heavy jobs with deploys.

## Ports & contexts
| env | kind API | kube context | smoke target (in-cluster) | NodePorts (lab) |
|---|---|---|---|---|
| dev | 6443 | `kind-dev` | `svc/order-service:80` → 8080 | 31081 |
| stage | 6444 | `kind-stage` | same | 31082 |
| prod | 6445 | `kind-prod` | same | 31083 |

Deploy jobs use env-scoped variables (non-secret only, e.g. `DEPLOY_NAMESPACE=dev`, optional `SMOKE_URL`) — never kubeconfigs/tokens.

---

## Part 0 — Probes (READ-ONLY; me paste outputs)
```bash
kind get clusters; kubectl config get-contexts
kubectl --context kind-dev get nodes -o wide; kubectl --context kind-stage get nodes -o wide; kubectl --context kind-prod get nodes -o wide
for c in kind-dev kind-stage kind-prod; do echo "== $c"; kubectl --context $c get ns | grep -E '^(dev|stage|prod|ci|security|argocd)'; done
docker compose ps --format 'table {{.Name}}\t{{.Status}}' | head -10
docker exec -e VAULT_ADDR=http://127.0.0.1:8300 vault vault status | grep -E 'Initialized|Sealed'
ls -l ~/vault-init.txt ~/vault-init.bak    # 600 both; 19 lines
cat lab/vault/config/vault.hcl             # expect line: enable_unauthenticated_access = ["generate-root"]
kubectl --context kind-dev -n ci get sa gitlab-deployer
```
**GATE — PASS (2026-12-18):** all 9 nodes Ready (v1.31.4); namespaces `ci dev stage prod security argocd` Active ×3; compose healthy (gitlab+runner+sonarqube+vault); Vault Initialized=true Sealed=false; `vault.hcl` flag present; `gitlab-deployer` SA present in `ci`; ports 6443/6444/6445 + NodePorts 31081–31083 listening; kind nodes on 172.18.x bridge (<kind-gateway> IPv4 gateway). Share-driven unseal NOT needed (already unsealed).

---

## Part A — Vault admin recovery + kubeconfigs re-create (24h TTL)
```bash
# A1. ensure the generate-root flag is ACTIVE in the running process
#     (it is, if Vault restarted after hcl edit; else: docker restart vault && unseal ×3)
docker exec -e VAULT_ADDR=http://127.0.0.1:8300 vault vault operator generate-root -init
#   → note Nonce + OTP (28 chars)
docker exec -it -e VAULT_ADDR=http://127.0.0.1:8300 vault vault operator generate-root -nonce=<NONCE>  # ×3, unseal keys at hidden prompts
docker exec -e VAULT_ADDR=http://127.0.0.1:8300 vault vault operator generate-root -decode=<ENCODED> -otp=<OTP>
#   → Token: hvs.... . Update scratch copy ONLY: sed 's/^Initial Root Token:.*/Initial Root Token: <new>/' ~/vault-init.txt (vi)
# A2. fresh TokenRequest kubeconfigs (24h) ×3   (same TokenRequest flow as Day 6 Part C)
# A3. kv put secret/ci/kubeconfig/<env> ×3 ; kv list ; byte counts
# A4. verify a read (no secrets printed): kv get -field=kubeconfig secret/ci/kubeconfig/dev | head -1
```
**GATE — PASS (2026-12-18):** generate-root Option 2 (fresh `-init` after empty-`-nonce` attempt `f340816e-…` discarded at 1/3); new root verified via `vault secrets list`; `~/vault-init.txt` line replaced. `kv list secret/ci/kubeconfig` → `dev prod stage`; per-env `kv get -field=kubeconfig | wc -c` → **2714 / 2724 / 2719** (kv v2, 2026-12-18T12:32Z); `/tmp/kc-*.yaml` gone. Earlier same-day `kv put` with stale root → 403 invalid token (expected).
Reminder: these kubeconfigs expire in 24h — Day-8+ needs the same dance (or move to JWT-verified SA token exchange — backlog).

---

## Part B — Manifests: digest-pinned workload set (Kustomize)
Create `lab/day-2/apps/python-order-service/k8s/`:
```
base/
  deployment.yaml     # Deployment order-service; image: gitlab:3050/devsecops-platform/project-alpha/python-order-service
                      # securityContext (10001, RO rootfs, drop ALL, no automount SA, no priv-esc) — mirror k8s/hardened.yaml
                      # probes: readiness+liveness GET /health; resources ~ Day 5 fixture; revisionHistoryLimit: 3
  service.yaml        # Service order-service ClusterIP, port 80 -> 8080, name: http
  network-policy.yaml # default-deny (reuse existing) — single-service app, no peer traffic required
  kustomization.yaml  # resources: [deployment.yaml, service.yaml, network-policy.yaml]
overlays/
  dev/kustomization.yaml    # namespace dev (namespace only)
  stage/kustomization.yaml  # namespace stage
  prod/kustomization.yaml   # namespace prod
# DESIGN (revised 2026-12-18): the digest pin lives ONCE in base/deployment.yaml
# (`image: ...@sha256:<full digest of last-known-good main build>`) — identical image in all envs;
# promotion = one-line digest bump commit; Day-10 ArgoCD renders the same tree.
# CI deploy jobs override at apply time: `kubectl set image … @$KANIKO_DIGEST` + rollout status —
# recorded in the job log (git pin = fallback/reference, CI digest = promoted; Day-10 replaces both with digest-bump PRs).
```
Verify locally (host has kubectl kustomize ≥1.14 via `kubectl apply -k --dry-run=client`):
```bash
kubectl kustomize lab/day-2/apps/python-order-service/k8s/overlays/dev | head
```
**HTTP-mirror reachability (the Day-7 risk) — EXECUTED 2026-12-18, outcome:**
The raw test pulled `gitlab:3050/...@sha256:0b40ccdd…` and failed at three successive gates, each fixed and re-tested:
1. `dial tcp: lookup gitlab on <kind-gateway>:53: no such host` (HTTPS default endpoint) → containerd **1.7.24** ignores `/etc/containerd/certs.d` without `config_path`; instead extended the node config.toml (Day-1/2 local-registry pattern, containerd v1.7 mirrors table): appended
   `[plugins.'io.containerd.grpc.v1.cri'.registry.mirrors.'gitlab:3050']  endpoint = ['http://<kind-gateway>:3050']`
   on **all 9 nodes** (`config.toml.bak-day7` backup on each; verified via `containerd config dump | grep gitlab:3050` x9; `systemctl restart containerd` x9 — running pods unaffected).
   Note: kind net is dual-stack — gateway = **<kind-gateway>** (IPv4); a templated `hosts.toml` attempt concatenated both IPAM gateways and was discarded unused.
2. `lookup gitlab on <kind-gateway>:53: no such host` **for the token realm** (`http://gitlab:3000/jwt/auth`, `service=container_registry`) → added **`<kind-gateway> gitlab` to /etc/hosts on all 9 nodes** (node-local; re-apply after any node container re-create/restart).
3. `anonymous token: 403 Forbidden` (GitLab CE private registry) → created **project deploy token** `day7-registry-pull` (scope `read_registry`, no expiry; values never in workspace/chat), stored in Vault KV **`secret/ci/registry`** (v1, 2026-12-18T13:51Z); materialized as `registry-credentials` dockerconfigjson secret in **dev/stage/prod namespaces** (`--docker-server=gitlab:3050`); `base/deployment.yaml` pod spec references `imagePullSecrets: [registry-credentials]`. Vault policies `ci-deploy-dev|stage|prod` extended with `secret/data/ci/registry` read.
**GATE — PASS:** `pull-ok` printed on **kind-dev**, **kind-stage**, **kind-prod** (logs of `digest-pull-test` echo pods, pulled through `registry-credentials`).

---

## Part C — Consumer pipeline promotion DAG (`.gitlab-ci.yml`)
Chain (built on current file — deploy lane already exists):
```
gitleaks_gate(.pre) → kaniko_build (+KANIKO_DIGEST dotenv) → trivy_image (hard gate) → kubescape_scan → python-test → sonar_scan
  → deploy_dev (auto, on main) → deploy_stage (manual) → deploy_prod (manual)
```
**Consumer `.gitlab-ci.yml` — AS BUILT 2026-12-18, as-landed 2026-12-19** (sha256 `08ae7536…`, 223 lines, YAML-validated; landed on intranet GitLab via glpat clone+push `~/gitlab-sync/python-order-service` → MR !1, merged into `main` (`ab8ddf2a`) — shared host remains GitHub pull-only; GitLab landing uses a separate ephemeral clone, never the host journal clone; no sandbox route to intranet GitLab):
- `.deploy-base` (consumer-level for now) + `deploy_dev` (auto, default branch) → `deploy_stage` (manual, needs deploy_dev) → `deploy_prod` (manual, needs deploy_stage); manual rollback jobs `rollback_dev|stage|prod` (`kubectl rollout undo` + rollout status, `allow_failure: true`); Day-6 `deploy-dev-handshake` kept.
- Job image: `alpine/k8s:1.31.4` — Docker Hub **200** / mirror.gcr.io **404** (verified 2026-12-18). **No vault CLI in image** → JWT login + KV reads via busybox `wget` + `tr -d '\n'` + sed with optional-space tolerance; `umask 077`, `trap rm -f $KUBECONFIG EXIT`.
  Extraction **offline-tested against Vault-style pretty JSON** (token ✔; kubeconfig → YAML-valid ✔); live delimiter shape confirmed from real `kv get -format=json` (`…dev\n"}, "metadata"` family — `"    },    "metadata"`).
- Per env step order: Vault JWT login (role `ci-gitlab-<env>`, aud `http://vault:8300`) → **registry-credentials ensured idempotently** (`kubectl create secret docker-registry … --dry-run=client | kubectl apply -f -`; creds from Vault `secret/ci/registry`, read_registry deploy token — no static secrets in GitLab) → `kubectl apply -k k8s/overlays/$DEPLOY_NAMESPACE` → `kubectl set image deploy/order-service app=…@${KANIKO_DIGEST}` → `rollout status --timeout=180s` → smoke `wget http://127.0.0.1:18080/health` via port-forward (20×3s) → on failure **`rollout undo` + exit 1** (auto-rollback → RED pipeline, previous ReplicaSet serves).
- `KANIKO_DIGEST` via dotenv from `kaniko_build` job (verified in `templates/kaniko-push.yml` 2026-12-18); template job names verified: `python-test`, `kaniko_build`, `trivy_image`, `kubescape_scan`, `sonar_scan`, `gitleaks_gate`.
- `environment: { name: dev|stage|prod }` — **NO url** (no public endpoint; smoke is port-forward only; NodePorts 31081-3 have no Service behind them — do NOT publish fake URLs); `resource_group: <env>` on deploy+rollback jobs (serializes); `rules: default branch only`; stage/prod `when: manual` + `allow_failure: false`.
- `kubeconfig` has current-context = env (embedded CA) → **no `--context` flags**; contents never printed; file removed by trap; nothing lands in artifacts.
- **kubeconfig TTL 24h** — initially minted 2026-12-18T12:32Z (expired); **re-created 2026-12-19T05:32Z** (kind exports → Vault KV, verify=0 ×3, 200/200/200 TLS) with 24h TokenRequests, embedded per-cluster CA — valid until **2026-12-20T05:32Z**. Any re-run after that needs the same loop (see errata 2026-12-19 #1–#3).

**GATE:** default-branch pipeline green through `deploy_dev`; `deploy_stage` manual click → green; `deploy_prod` manual click → green; environment history shows 3 deployments w/ same digest.

**OUTCOME (2026-12-19):** ✅ GATE PASSED end-to-end.
- Consumer `.gitlab-ci.yml` landed via **MR !1** (`day7-promotion-dag` → `main`; protected main rejected direct push — branch + 1-click merge route). MR pipeline #69 = full gates, **no deploy jobs** (rules: main-only). Merge → `main` @ `ab8ddf2a` → pipeline built D1-promote `03f3871b…` (kaniko artifact `03f3871b…`).
- `deploy_dev` (auto) GREEN @ 2026-12-19T05:23Z; `deploy_stage` (manual Play) GREEN @ 05:33Z; `deploy_prod` (manual Play) GREEN @ 05:34Z — **same digest `03f3871b…` promoted to all three**; verified via `kubectl get deploy order-service -o jsonpath='{.spec.template.spec.containers[0].image}'` on kind-{dev,stage,prod} (identical).
- Runner cold-pull `alpine/k8s:1.31.4` (Docker Hub) OK; full DAG green: `gitleaks_gate → kaniko_build → trivy_image (hard gate, PASS) → kubescape_scan → python-test → sonar_scan → deploy_*`.
- All deploy jobs self-revoked their Vault token (`auth/token/revoke-self`) after deploy.
- See Part E: full break-it drill executed against this lane; after revert, all three envs re-promoted to `1d783e11…c743966` (D2).

---

## Part D — Auditability & serialization
- GitLab: 3 environments × deployment history (who/when/digest); audit events (Maintainer+).
- Vault audit: `secret/data/ci/kubeconfig/<env>` read entries per deploy job; correlate pipeline IDs.
- `resource_group: stage/prod` protect runs; document cancel-in-progress semantics.
- Manual buttons ≠ approval control (CE): call out in doc; prod safety = protected main + least-privilege roles + `"Pipelines must succeed"` MR rule.

**OUTCOME (2026-12-19):** ✅ Vault audit correlation delivered WITHOUT any job re-run (file audit device was **already enabled** at `/vault/logs/audit.log` — predates the promotion; assistant-created `/vault/data/audit/` removed). Extracted time/op/path (no tokens/HMACs) — promotion reads correlate cleanly:

| Time (UTC) | login phase | path | event |
|---|---|---|---|
| 2026-12-19T04:52:49 | read | `secret/data/ci/kubeconfig/dev` | deploy_dev #1 fail (server `0.0.0.0` → runner `connection refused`) — RED |
| 05:09:48–49 / 05:11:54–56 | update | `secret/data/ci/kubeconfig/{dev,stage,prod}` | re-store #1/#2 (wrong-CA bug → kind-exports fix; see errata #2/#3) |
| 05:12:31–32 | read | registry + kubeconfig/dev | deploy_dev retry fail — RBAC `secrets get` Forbidden on `registry-credentials` |
| **05:23:20** | read | registry + kubeconfig/dev | **deploy_dev GREEN** |
| 05:25:20 | read | registry + kubeconfig/stage | deploy_stage fail — `x509: certificate signed by unknown authority` (stage CA mismatch) |
| 05:27:26 | read | kubeconfig ×3 | assistant CA diagnostics (`kv get` sha compare) |
| 05:32:25–27 | update | kubeconfig ×3 | re-store #3 — per-cluster CAs from `kind get kubeconfig --name <env>`; all verify=0 / HTTP 200 |
| **05:33:15** | read | registry + kubeconfig/stage | **deploy_stage GREEN** |
| **05:34:36** | read | registry + kubeconfig/prod | **deploy_prod GREEN** |
| 06:10–06:12 | read | kubeconfig/dev ×N | Part E break-it drill (deploy_dev RED → auto rollout undo) |

- Deploy jobs self-revoked their Vault JWT after each deploy (`auth/token/revoke-self`); token TTL 900s bound to protected `main`.
- **Serialization:** deploy/rollback jobs carry `resource_group: <env>` → one concurrent deploy job per environment; default mode cancels superseded in-progress runs in favor of the newest (cancel-in-progress). Rollback jobs share the same group (never fight an in-flight rollout).
- **CE honesty:** GitLab CE has **no environment approvals** (Premium-only). Manual Play buttons are workflow gates, **not** an approval boundary. Prod safety = protected `main` + MR rule `"Pipelines must succeed"` + trivy hard gate + least-privilege deployer SA (scoped per this file's errata #5) + full audit trail. Stated plainly: a Maintainer could bypass by triggering prod job variants only through normal main-protected flow; there is no second approver concept at CE.
- Environments (Operations → Environments) show per-env deployment history (dev RED/rollback sequence visible; stage/prod green promotions visible); digest equality confirmed via kubectl jsonpath (`03f3871b` pre-drill, `1d783e11` post-drill) — UI export not separately committed to this file (redaction overhead vs value); audit.log + pipeline logs are the authoritative evidence here.

---

## Part E — Break-it (RED → auto-rollback)
1. E-B1: `deploy_dev` with a digest that doesn't exist in registry (e.g. `sha256:0000…`) → deploy red → image pull fails → rollout status timeout → **auto nothing** (deploy failed before smoke) → rollback must still fire via smoke/health guard if it gets that far — document what actually happens.
2. E-B2: digest exists but app broken (bad env/CMD) → /health fails → smoke retries red → `rollout undo` → pipeline RED; previous ReplicaSet serves again → verify `/health` 200 → gitlab env history shows the failed deploy + rollback.
3. E-B3 (optional): manually click `deploy_prod` on a **stale** pipeline whose digest was GC-checked — lesson: verify digest in job log vs registry (`crane digest gitlab:3050/...:main-latest --plain-http` or API).
**Capture verbatim outputs.**

**OUTCOME (2026-12-19):** ✅ E-B2 executed end-to-end (Option 2, full pipeline drill; E-B1 deferred to backlog — same failure class as readiness-block noted below).
- Break commit on branch `day7-break-it` (app/main.py): `/health` returns **503 only for busybox `Wget` User-Agent**; kube-probe UA → 200. Deterministic — readiness passes, rollout completes, smoke (wget) fails.
  - Why not 503-for-everyone: readiness probe hits the same endpoint → pods never Ready → rolling update stalls → `rollout status --timeout=180s` fails → job RED **before** smoke → rollback guard never fires (documented design constraint; probes-first decision interacts with smoke guard).
- MR #2 (`day7-break-it` → `main`) → main pipeline @ `a13280b8` → kaniko D1 `2cd3e125…c9fb` → **trivy hard gate PASS** (same base image/deps) → deploy_dev AUTO:
  - readiness 200 → `deployment "order-service" successfully rolled out` at 2026-12-19T06:11:05Z;
  - smoke: first wget `connection refused` (port-forward race — benign, retry-covered) → **503 × 18** (~60 s) → **`SMOKE FAILED → auto rollout undo`** at 06:12:05Z → `deployment.apps/order-service rolled back` → rollout OK 06:12:26Z (previous ReplicaSet = `03f3871b` image) → `rolled back; investigate before re-promoting` → **exit 1 → RED pipeline**.
  - Vault audit: dev kubeconfig read count 36 at drill time (all promotion/fail/diagnostic reads logged, correlates).
  - Post-undo host check: `/health` → **200** (wget UA irrelevant on rolled-back good app); `kubectl rollout history` shows revisions 2/4/5 (limit 3).
- **Environments** showed the failed deployment `2cd3e125…` + rollback to `03f3871b…` (retained in env history).
- **Revert** (`day7-break-it-revert`, exact inverse of break patch) → MR #3 → merge → rebuild → main pipeline GREEN, D2 `1d783e11…c743966` → deploy_dev AUTO GREEN → **deploy_stage / deploy_prod Play** → final state **dev=stage=prod @ `1d783e11…c743966`** (kaniko not bit-reproducible; D2 semantically identical to pre-break good image).
- Auto-rollback wire (`wget loop → SMOKE=0 → kubectl rollout undo → rollout status → exit 1`) **fires end-to-end with zero human intervention**; only after explicit investigation would a re-promote be correct — consistent with the `rolled back; investigate` message and the manual Play gates on stage/prod.
- **Not executed:** E-B1 (bogus digest) — would take deploy path to rollout-status timeout (RED, **no auto-undo** by CI design); E-B3 (stale-pipeline digest check). Both left as documented backlog; the pipeline RED/undo machinery is now proven once for real.

---

## Part F — Evidence + close-out
- Fill this file's Execution Record (verbatim + errata); README Day-7 row flip; compose/docs sweep (kind mirror note, ports already documented).
- Vault root revoke (generate-root minted token from Part A) + note `~/vault-init.bak` disposition decision (keep vs delete — separate gate).
- Commit + push (go).
- **Day-8 pointer: ZAP against live dev/stage endpoint; Day-9 pointer: OPA/Kubescape operator prod admission; Day-10: ArgoCD pull replaces `set image` with digest-bump PRs — overlays already structured for it.**

**CLOSE-OUT (2026-12-19):**
- [x] Parts 0/A/B/C/D/E evidence folded into this file (Part C/D/E outcome blocks; errata 2026-12-19 #1–15).
- [x] README Day-7 row flipped to Lab ✅ with execution summary; RBAC README row updated (scoped Day-7 grants).
- [x] Promotion proof: dev(auto)/stage/prod(manual) all on `1d783e11…c743966` (post-revert); rollback proof (Part E) captured verbatim in job log; audit correlation table in Part D.
- [x] Digest discipline maintained throughout (no tag ever deployed; base pin + `KANIKO_DIGEST` dotenv + `set image @<digest>`).
- [x] **Vault root revoke — EXECUTED 2026-12-19 (user confirmed "done" post-`revoke -self`; verification reported REVOKED).** The exposed Option-2 root is dead; future Vault admin work would need a fresh generate-root ceremony (by design).
- [ ] GitHub PAT rotation (user action — see errata #8); glpat revoke (user action — see errata #8).
- [ ] `~/vault-init.bak` disposition decision (keep vs delete) — user call, not bundled here.
- [ ] Registry cleanup: D1 `2cd3e125…` (Part E broken build) remains in `gitlab:3050` — optional delete; D2 `1d783e11…` is the current good digest; keep 03f3871b as the last-known-good for a while.
- [ ] Journal commit + push of this close-out docs pass — awaits explicit go.

## Redaction attestation (standing)
No host IPs/hostnames/PATs/tokens/kubeconfig contents in this file or commits. Placeholders only (`<HOST_IP>`). Full digest `sha256:0b40ccdd…` is recorded intentionally (non-secret promoted artifact); Day-5/6 baseline `fca2ee7c…` kept as history. `seccompProfile` untouched (DAY5-LAB-002 open by decision).
---

## Execution errata (2026-12-18)
- Empty `-nonce=` to `generate-root` prints the current attempt and consumes a hidden key (not an error) → Progress 1/3; fixed via Option 2 (`-cancel` + fresh `-init`); lesson: always pass an explicit nonce.
- In-container Vault CLI needs `VAULT_ADDR=http://127.0.0.1:8300` (published 3200 → container 8300); CLI default https 127.0.0.1:8200 refused. Same gap existed in the Day-6 kubeconfig loop (connection refused x3 on 2026-12-18).
- A 403 invalid-token after the Option-2 decode meant the new root never landed in `~/vault-init.txt`; verify via secrets list BEFORE any KV write. Root now works from the file (kv put success at 12:32Z).
- Kind node config was extended from the pre-provisioned `<kind-gateway>:3050` mirror pattern; `/etc/hosts` entries + node-local config are **re-created on node re-create** — if clusters are ever re-made, repeat: mirror append + restart containerd + add `<kind-gateway> gitlab` to /etc/hosts per node, then re-issue `registry-credentials` per namespace.

- JWT roles `ci-gitlab-stage` / `ci-gitlab-prod` created 2026-12-18 (exact clone of `ci-gitlab-dev`: bound sub main/protected/ref_type=branch, policy `ci-deploy-stage|prod`, TTL 900). First attempt failed `unsupported path` — shell single-quote bug (`ci-gitlab-'$ENV'` → literal `$ENV` in request path). Verified via `vault read -format=json`.
- Vault ACL policies `ci-deploy-dev|stage|prod` extended 2026-12-18 with `secret/data/ci/registry` (read) — verified on prod (`policy read ci-deploy-prod` shows it); same loop wrote dev/stage.
- Registry credentials flow proven end-to-end: deploy token `day7-registry-pull` (read_registry, no expiry) → Vault KV `secret/ci/registry` (v1, 2026-12-18T13:51Z) → `registry-credentials` dockerconfigjson in dev/stage/prod namespaces → digest pull verified `pull-ok` on all three clusters.
- `alpine/k8s:1.31.4` pull-tested? No — image pin verified via registry API (Hub 200); runner must pull it on first deploy job — if Hub unreachable from compose net, fallback = mirror into `gitlab:3050/alpine/k8s:1.31.4` (documented fallback, not yet needed).
- Journal (GitHub) pushes this session: `3ff48db` (runbook), `c19bcfe` (Part A+B). Transient PAT used; **the PAT was also pasted in chat → rotate/revoke advisable**. Nothing force-pushed; origin/main == c19bcfe (host clone parked at fcae87f + 3 dirty files — canonical copy is this workspace; `.runner_system_id` never commit; `config.toml` untouched).
- Host-side `git pull --ff-only` aborts: git refuses to overwrite local `.gitlab-ci.yml`/`Dockerfile` (byte-identical to incoming) + `docker-compose.yml` (3 stale Day-1 comment lines). Decision: leave host clone as-is; do not stash/checkout on host.
- Consumer `.gitlab-ci.yml` = `08ae7536…` — NOT yet on GitLab (Web IDE commit pending user action); byte-identity check to run after UI lands it.

## Execution errata (2026-12-19)
1. **Kubeconfig server `https://0.0.0.0:6443`** (Day-6 flow) — runner-side `dial tcp 0.0.0.0:6443: connection refused` (0.0.0.0 inside the runner container = runner itself); host-side probe also failed (`other :6443 → 000 verify=1`). **Fix:** re-created kubeconfigs with the local interface whose IP is in the apiserver cert SANs (`GOOD_IP` boolean scan; 127.0.0.1/localhost also SAN-valid for host view). Never put `0.0.0.0` in a kubeconfig server URL (it is not routable from containers); if SAN coverage is impossible, skip-TLS is the documented fallback — declined here (full TLS restored).
2. **Per-cluster kind PKI** — every kind cluster has its OWN CA. Assistant extraction bug: `kubectl config view --raw -o jsonpath='{.clusters[0]…}'` returns the FIRST cluster entry for every context → Vault got dev's CA staged into all three KV paths → stage/prod jobs failed `x509: certificate signed by unknown authority` (job log fingerprint). **Fix:** CA/server resolved from `kind get kubeconfig --name <env>` exports (single-cluster, deterministic; SHA compare dev/stage/prod → distinct: CAs confirmed). **Rule going forward: never `.clusters[0]` — context-resolve or use kind exports.**
3. Merged `~/.kube/config` shows `current-context: kind-prod` — host operations that rely on implicit current-context (e.g. bare `kubectl get ns`) hit prod; always pass `--context kind-<env>` explicitly; assistant context-blind queries produced the "all three CAs identical" red herring (in addition to #2).
4. **Host file-store layout corrected:** Vault KV `secret/ci/kubeconfig/<env>` v-latest = exports-based configs above (verify=0, HTTP 200/200/200 at 05:32Z). Tokens are 24h TokenRequests (expire 2026-12-20T05:32Z). Prior versions remain in KV history (old CAs) — harmless, retained.
5. **RBAC gaps vs Day-7 rollout (the Day-6 Role was too tight for GitOps apply):** added, per env, in `lab/day-6/rbac-{dev,stage,prod}.yaml` (journal commit `fe2a4d1`, pushed to GitHub 2026-12-19): `secrets` `resourceNames=[registry-credentials]` `get,patch,update` (no list/watch/create, no other secrets); `networkpolicies` `create` (unscoped — RBAC cannot scope create) + `default-deny` `get,update,patch`; `pods/portforward` `create`. Nothing else widened; still no delete / no escalate-bind-impersonate / no `*`. Exposed live by `deploy_dev` job failing `secrets "registry-credentials" is forbidden` — host `kubectl auth can-i --list` confirmed; pipeline then green.
6. **Kind cert SANs fixed at creation** (`setup-kind-3.sh`: creation-time `HOST_IP`, localhost, 127.0.0.1, `gitlab`) — `hostname -I` first token today is NOT in SANs → TLS verify failures. Kubeconfig servers must use a SAN-listed address (found via boolean probe; never printed to chat).
7. **GitLab landing route changed** from Web-IDE to `git clone` + rsync + push with ephemeral glpat (`~/gitlab-sync/python-order-service`) → branch `day7-promotion-dag` → **MR !1** (protected main rejects direct push with 403). MR pipeline ran gates only (deploy jobs are main-only by design; no environment changes from MR). GitHub journal clone on the shared host remains **pull-only**, as standing rule.
8. **Security disclosures this session:**
   - GitHub PAT (`github_pat_…` prefix) pasted in chat **3×** (Part C push, fe2a4d1 push, day-7 work context) — user advised rotate/revoke after fe2a4d1 push; rotation outstanding.
   - **Vault root token (Option-2 root minted 2026-12-18) printed in assistant output** — redaction missed the `id` field of `vault token lookup`. User explicitly accepted risk window **until Part F; root revoked at this close-out**.
   - glpat (GitLab write_repository) — used for pushes; revoke advised (one-time pipeline landing now complete).
9. **file audit device was ALREADY ENABLED** at `/vault/logs/audit.log` (predates Day-7 promotion). Assistant assumption that it was disabled (and mkdir of `/vault/data/audit/`) was wrong; dir removed; audit needs no enable step. Promotion reads ARE correlated in Part D.
10. **`commonLabels` kustomize warning** (`labels` preferred) in deploy log — cosmetic; base overlay unchanged by decision (Day-10 ArgoCD renders same tree; revisit then).
11. Smoke-loop first attempt **race**: `wget: can't connect to remote host (127.0.0.1)` immediately after port-forward spawn (sub-second window) — retry loop absorbs it; observed in Part E drill; benign, keep.
12. **Auto-rollback fired end-to-end** in Part E (SMOKE=0 → `kubectl rollout undo` → RED). Design constraint confirmed: readiness-gate failures never reach smoke (rollout-status timeout instead) — auto-undo is intentionally wired ONLY to the smoke path; documented for future operators.
13. **Runner note:** advisory `request_concurrency=1` warning on docker-runner — left untouched (live host config; skip-worktree guard). Do NOT "fix" ad hoc.
14. Journal builds: RBAC scope commit `fe2a4d1` (2026-12-19, pushed with transient credential helper; never persisted); Part C as-built `a23ea9a` (2026-12-19). Tree clean vs origin/main.
15. **Host kubeconfig hygiene:** merged `~/.kube/config` not repaired (host user's file); all automation this session used `--context kind-<env>` explicitly. Recommend host user prunes/re-merge (`kind export kubeconfig --name <env>`) at leisure.
