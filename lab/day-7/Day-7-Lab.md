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
**Consumer `.gitlab-ci.yml` — AS BUILT 2026-12-18** (sha256 `08ae7536…`, 223 lines, YAML-validated; journal uncommitted; live project lands via Web IDE — shared host is pull-only, nothing pushes from it; no sandbox route to intranet GitLab):
- `.deploy-base` (consumer-level for now) + `deploy_dev` (auto, default branch) → `deploy_stage` (manual, needs deploy_dev) → `deploy_prod` (manual, needs deploy_stage); manual rollback jobs `rollback_dev|stage|prod` (`kubectl rollout undo` + rollout status, `allow_failure: true`); Day-6 `deploy-dev-handshake` kept.
- Job image: `alpine/k8s:1.31.4` — Docker Hub **200** / mirror.gcr.io **404** (verified 2026-12-18). **No vault CLI in image** → JWT login + KV reads via busybox `wget` + `tr -d '\n'` + sed with optional-space tolerance; `umask 077`, `trap rm -f $KUBECONFIG EXIT`.
  Extraction **offline-tested against Vault-style pretty JSON** (token ✔; kubeconfig → YAML-valid ✔); live delimiter shape confirmed from real `kv get -format=json` (`…dev\n"}, "metadata"` family — `"    },    "metadata"`).
- Per env step order: Vault JWT login (role `ci-gitlab-<env>`, aud `http://vault:8300`) → **registry-credentials ensured idempotently** (`kubectl create secret docker-registry … --dry-run=client | kubectl apply -f -`; creds from Vault `secret/ci/registry`, read_registry deploy token — no static secrets in GitLab) → `kubectl apply -k k8s/overlays/$DEPLOY_NAMESPACE` → `kubectl set image deploy/order-service app=…@${KANIKO_DIGEST}` → `rollout status --timeout=180s` → smoke `wget http://127.0.0.1:18080/health` via port-forward (20×3s) → on failure **`rollout undo` + exit 1** (auto-rollback → RED pipeline, previous ReplicaSet serves).
- `KANIKO_DIGEST` via dotenv from `kaniko_build` job (verified in `templates/kaniko-push.yml` 2026-12-18); template job names verified: `python-test`, `kaniko_build`, `trivy_image`, `kubescape_scan`, `sonar_scan`, `gitleaks_gate`.
- `environment: { name: dev|stage|prod }` — **NO url** (no public endpoint; smoke is port-forward only; NodePorts 31081-3 have no Service behind them — do NOT publish fake URLs); `resource_group: <env>` on deploy+rollback jobs (serializes); `rules: default branch only`; stage/prod `when: manual` + `allow_failure: false`.
- `kubeconfig` has current-context = env (embedded CA) → **no `--context` flags**; contents never printed; file removed by trap; nothing lands in artifacts.
- **kubeconfig TTL 24h** — pipeline must run before **2026-12-19T12:32Z**, else re-run the Part A loop.

**GATE:** default-branch pipeline green through `deploy_dev`; `deploy_stage` manual click → green; `deploy_prod` manual click → green; environment history shows 3 deployments w/ same digest.

---

## Part D — Auditability & serialization
- GitLab: 3 environments × deployment history (who/when/digest); audit events (Maintainer+).
- Vault audit: `secret/data/ci/kubeconfig/<env>` read entries per deploy job; correlate pipeline IDs.
- `resource_group: stage/prod` protect runs; document cancel-in-progress semantics.
- Manual buttons ≠ approval control (CE): call out in doc; prod safety = protected main + least-privilege roles + `"Pipelines must succeed"` MR rule.

---

## Part E — Break-it (RED → auto-rollback)
1. E-B1: `deploy_dev` with a digest that doesn't exist in registry (e.g. `sha256:0000…`) → deploy red → image pull fails → rollout status timeout → **auto nothing** (deploy failed before smoke) → rollback must still fire via smoke/health guard if it gets that far — document what actually happens.
2. E-B2: digest exists but app broken (bad env/CMD) → /health fails → smoke retries red → `rollout undo` → pipeline RED; previous ReplicaSet serves again → verify `/health` 200 → gitlab env history shows the failed deploy + rollback.
3. E-B3 (optional): manually click `deploy_prod` on a **stale** pipeline whose digest was GC-checked — lesson: verify digest in job log vs registry (`crane digest gitlab:3050/...:main-latest --plain-http` or API).
**Capture verbatim outputs.**

---

## Part F — Evidence + close-out
- Fill this file's Execution Record (verbatim + errata); README Day-7 row flip; compose/docs sweep (kind mirror note, ports already documented).
- Vault root revoke (generate-root minted token from Part A) + note `~/vault-init.bak` disposition decision (keep vs delete — separate gate).
- Commit + push (go).
- **Day-8 pointer: ZAP against live dev/stage endpoint; Day-9 pointer: OPA/Kubescape operator prod admission; Day-10: ArgoCD pull replaces `set image` with digest-bump PRs — overlays already structured for it.**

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
- Journal (GitHub) pushes this session: `526584e` (runbook), `ede7cb6` (Part A+B). Transient PAT used; **the PAT was also pasted in chat → rotate/revoke advisable**. Nothing force-pushed; origin/main == ede7cb6 (host clone parked at 5319f29 + 3 dirty files — canonical copy is this workspace; `.runner_system_id` never commit; `config.toml` untouched).
- Host-side `git pull --ff-only` aborts: git refuses to overwrite local `.gitlab-ci.yml`/`Dockerfile` (byte-identical to incoming) + `docker-compose.yml` (3 stale Day-1 comment lines). Decision: leave host clone as-is; do not stash/checkout on host.
- Consumer `.gitlab-ci.yml` = `08ae7536…` — NOT yet on GitLab (Web IDE commit pending user action); byte-identity check to run after UI lands it.
