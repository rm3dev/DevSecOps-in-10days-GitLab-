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
- Vault root token **revoked** (2026-12-18). Admin recovery = generate-root flow: needs `enable_unauthenticated_access = ["generate-root"]` in `vault.hcl` (present, line 17) **+ restart to load** + 3/5 unseal shares (**only** in `~/vault-init.txt` / `~/vault-init.bak`, chmod 600).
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
**GATE:** clusters/nodes Ready; ns present; Vault Sealed=false (unseal via 3 shares if not — from `vault-init.bak`); init files present.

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
`.deploy-base` (consumer-level for now — promote to central templates later) — key mechanics to implement exactly:
- `image: mirror.gcr.io/alpine/k8s:1.31.4` (verify `docker manifest inspect` at write time; else `alpine/k8s:1.31.4` on Hub; else mirror into `gitlab:3050` — runner has done all three before)
- `id_tokens: { VAULT_ID_TOKEN: { aud: "http://vault:8300" } }` + `variables: { VAULT_ADDR, VAULT_ROLE: ci-gitlab-dev, DEPLOY_NAMESPACE }`
- `rules: default branch only`; `needs: [kaniko_build, trivy_image, python-test]` (dotenv handoff!) + `deploy_dev` needed by stage/prod (stage needs dev done; prod needs stage)
- `environment: { name: <env>, url: http://<HOST_IP>:<nodeport> }` ; `resource_group: <env>` (serializes deploys; protect `prod`)
- `before_script:` same handshake as Day-6 (umask 077; VAULT_TOKEN via `vault write -field=token auth/jwt/login`); read kubeconfig to `$CI_PROJECT_DIR/kubeconfig`; `chmod 600`; **explicit trap-like cleanup at end of script** (`rm -f`) — no artifact may contain it
- script:
  ```bash
  set -eu
  export KUBECONFIG=$CI_PROJECT_DIR/kubeconfig
  kubectl --context <env> -n <ns> set image deploy/order-service \
    app="gitlab:3050/devsecops-platform/project-alpha/python-order-service@${KANIKO_DIGEST}"
  kubectl --context <env> -n <ns> rollout status deploy/order-service --timeout=180s
  kubectl --context <env> -n <ns> auth can-i create deployments -n <ns>   # sanity (expect yes)
  ```
- Smoke (separate job or same): port-forward + retry/backoff:
  ```bash
  kubectl --context <env> -n <ns> port-forward svc/order-service 18080:80 & PF=$!; sleep 2
  curl -fsS --retry 10 --retry-delay 2 --retry-connrefused http://127.0.0.1:18080/health
  kill $PF
  ```
- **Auto-rollback:** on smoke failure → `kubectl --context <env> -n <ns> rollout undo deploy/order-service` → exit 1 (RED, rollback recorded in job log).
- Manual rollback job `deploy_<env>_rollback` (template of `.deploy-base`, `when: manual`): takes `KUBE_IMAGE_DIGEST` predefined/manual variable → `kubectl set image … @$KUBE_IMAGE_DIGEST` → rollout status. (History-redeploy = re-run old pipeline; documented.)
- Print in job log (traceability, no secrets): `echo "promoting digest: $KANIKO_DIGEST"`.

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
No host IPs/hostnames/PATs/tokens/kubeconfig contents in this file or commits. Placeholders only (`<HOST_IP>`). Digest `sha256:fca2ee7c…` untouched. `seccompProfile` untouched (DAY5-LAB-002 open by decision).
---

## Execution errata (2026-12-18)
- Empty `-nonce=` to `generate-root` prints the current attempt and consumes a hidden key (not an error) → Progress 1/3; fixed via Option 2 (`-cancel` + fresh `-init`); lesson: always pass an explicit nonce.
- In-container Vault CLI needs `VAULT_ADDR=http://127.0.0.1:8300` (published 3200 → container 8300); CLI default https 127.0.0.1:8200 refused. Same gap existed in the Day-6 kubeconfig loop (connection refused x3 on 2026-12-18).
- A 403 invalid-token after the Option-2 decode meant the new root never landed in `~/vault-init.txt`; verify via secrets list BEFORE any KV write. Root now works from the file (kv put success at 12:32Z).
- Kind node config was extended from the pre-provisioned `<kind-gateway>:3050` mirror pattern; `/etc/hosts` entries + node-local config are **re-created on node re-create** — if clusters are ever re-made, repeat: mirror append + restart containerd + add `<kind-gateway> gitlab` to /etc/hosts per node, then re-issue `registry-credentials` per namespace.
