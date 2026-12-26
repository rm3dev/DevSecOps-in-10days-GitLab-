# DevSecOps in 10 Days — Hands-On GitOps-First Lab on Intranet GitLab CE

![Days](https://img.shields.io/badge/days-10%2F10%20done-brightgreen) ![CI](https://img.shields.io/badge/CI-GitLab%20CE%20FOSS%2019.6.3-informational) ![GitOps](https://img.shields.io/badge/CD-ArgoCD%20v3.6.6-blueviolet) ![License](https://img.shields.io/badge/license-MIT-lightgrey)

> **A 10-day, fully hands-on DevSecOps curriculum + working lab built on a shared intranet Ubuntu server: self-hosted GitLab CE FOSS, kind clusters (dev/stage/prod), Vault JWT/OIDC, SonarQube, Kubescape/Trivy/Kaniko, Falco, OWASP ZAP, and a final ArgoCD GitOps cutover for dev.**
>
> Every lab was **executed, not just written** — each day lands real pipelines, real clusters, and real evidence (with honest gaps and errata documented rather than hidden).

---

## What this repository is (and isn't)

**It is**

- A day-by-day **lab journal + infrastructure scaffold** for an end-to-end DevSecOps pipeline on premises: code → CI → scan gates → digest-pinned image → registry → promotion DAG → Kubernetes dev/stage/prod → GitOps CD.
- Reproducible runbooks (`lab/day-N/Day-N-Lab.md`), a living decision log (`docs/DevSecOps-Project-Discussion.md`), commute-friendly study guides (`reading/`), and generator prompts (`prompts/`).
- An honest record of **what broke and how it was fixed** — errata sections, break-it drills, failed pipelines (#25/#27/#56/#88/#89), and reserved lab exception IDs (`DAYxx-LAByyy-NNN`).

**It isn't**

- A production reference architecture as-is. Several decisions are deliberately **lab-scoped** (HTTP intranet git, single shared host, `admin:admin` falcosidekick pending rotation, report-only DAST, per-env manual gates without SLA/rollback automation at scale). See **Known debt** below.
- A place for secrets. No PATs/passwords/kubeconfigs appear in this repo — and must never be added.

## 🛠️ Technologies used

**CI/CD & GitOps**

- GitLab CE FOSS (self-hosted, intranet) — source control + CI + container registry
- GitLab CI (`include:project` central templates, tag-pinned) · GitLab Runner (docker executor)
- ArgoCD **v3.6.6** (chart 10.20.12) — GitOps pull-model CD for dev (digest-pinned desired state, self-heal)
- Kustomize (base + dev/stage/prod overlays) · Helm

**Container & registry**

- Docker (intranet compose stack: GitLab, Runner, SonarQube, Vault)
- GitLab Container Registry (intranet, push verified) · Kaniko (daemonless image builds in CI)
- kind (Kubernetes-in-Docker) × 3 clusters — `kind-dev`, `kind-stage`, `kind-prod` (`kindest/node:v1.31.4`)

**Security tooling**

- **OWASP ZAP** — DAST (`zap_api_scan_dev`, dev-only, report-only)
- **Falco** 0.45.2 — runtime threat detection (modern_ebpf driver, eBPF syscall visibility) + Falcosidekick(+UI, server-local)
- **Kubescape** — Kubernetes posture: CLI (Day 5) + Operator **1.42.0** scan-only (Day 9); NSA 20/20 → 100.00%
- **SonarQube** — SAST + quality gate (report-only + Gitleaks hard gate)
- **Gitleaks** — secret detection hard gate · **Trivy** — image CVE gate (consumer-side, RED→GREEN proven)
- Vault (server mode) — secrets management, JWT/OIDC auth for CI → deploy, KV v2
- Default-deny NetworkPolicies · least-privilege RBAC (scoped grants) · seccomp RuntimeDefault · UID 10001 · read-only rootfs

**Applications & languages**

- Python / FastAPI — `python-order-service` (live) · `python-auth-service`
- Java / Spring Boot / Maven — `java-payment-service`
- Go (stdlib, `FROM scratch`) — `go-inventory-service`

**Testing & quality**

- pytest (Python services) · Maven/JUnit (Java, Tests tab) · `/health` smoke tests (NodePort dev :31081)
- Merge-request approval flows · protected `main` · digest-provenance pins everywhere

**Observability (lab-grade)**

- Pipeline evidence, smoke checks, Kubescape scan results, Falco event logs, break-it drills — evidence lives in `lab/day-N/`

## Architecture (as built)

```
                    ┌──────────────────────────── intranet (3000-range ports) ───────────────────────────┐
                    │                                                                                     │
 git push ─────────►│  GitLab CE FOSS 19.6.3 (:3000, SSH :3001)                                          │
                    │    ├─ groups: DevSecOps-Platform / project-alpha (python-order, java-payment,       │
                    │    │                        go-inventory) · project-beta (python-auth)              │
                    │    ├─ central-ci-templates repo (tag-pinned include consumers, v1.3.0+)            │
                    │    ├─ deploy-manifests repo (GitOps desired state, private)                        │
                    │    ├─ container registry (:3050) · SonarQube (:3100) · Vault (:3200/:8300 via host) │
                    │    └─ CI runners (docker executor)                                                 │
                    └───────────────┬──────────────────────────────┬─────────────────────────────────────┘
                                    │ OIDC JWT (aud)               │  push digest-pinned images
                                    ▼                              ▼
                    Vault server mode (Shamir 5/3, raft,      Registry intranet :3050
                    KV v2 secret/ci/*, file audit)                  ▲
                    roles: ci-gitlab-dev (bound sub)                │ kaniko builds (no docker daemon)
                                    │                                  pulls for all 3 clusters
                                    ▼
        kind-dev (6443) ── kind-stage (6444) ── kind-prod (6445)   [kindest/node:v1.31.4, 1 CP + 2 workers each]
        ├── default-deny NetworkPolicies; dev ingress open only (ZAP + smoke via NodePort 3108x)
        ├── per-env RBAC: Role gitlab-deployer-<env> (least-privilege; scoped Day-7 grants)
        ├── Seccomp RuntimeDefault everywhere; UID 10001; read-only FS; dropped caps
        ├── dev: ArgoCD (v3.6.6) pull-model CD — AppProject dev-apps (exact-3 whitelist),
        │       python-order-dev auto-sync (prune:false, selfHeal:true), digest via deploy-manifests
        ├── Falco 0.45.2 (modern_ebpf, namespace falco) · Kubescape Operator 1.42.0 (scan-only)
        └── smoke: http://127.0.0.1:31081/health (dev)
```

## Tech stack & pins (verified live, not aspirational)

| Layer | Choice | Pin |
|---|---|---|
| Git platform | GitLab CE FOSS (self-managed, intranet) | 19.6.3 |
| CI | GitLab CI (`include:project` + components-ready) | tag-pinned `central-ci-templates` |
| CD | ArgoCD (dev-first; stage/prod = promotion DAG, push-model) | chart 10.20.12 · appVersion v3.6.6 |
| Registry | GitLab Container Registry | :3050 |
| Code quality | Gitleaks + SonarQube (report-only + hard Gitleaks gate) | sonar-scanner 5.0.1.3006 |
| Image build | Kaniko (daemonless) | kaniko executor (in-cluster GitLab jobs) |
| Image scan | Trivy (consumer hard gate, RED proven) | aquasecurity/trivy |
| K8s posture | Kubescape (Day-5 CLI + Day-9 Operator scan-only) | NSA 20/20 → 100.00% (pipeline #89) |
| Runtime | Falco (modern_ebpf) + Falcosidekick/UI (server-local) | 0.45.2 |
| DAST | OWASP ZAP API scan (dev only, report-only) | zaproxy/zaproxy:2.15.0 |
| Secrets/identity | Vault server mode — Shamir 5/3, raft, JWT auth (`jwt_validation_pubkeys`), KV v2 | 1.20.3 / 2.2.2 tags both exist |
| Clusters | kind ×3 (dev/stage/prod) | kindest/node:v1.31.4 |
| Manifests | Kustomize base+overlays, digest-pinned images | kustomize |
| JWK→PEM | stdlib-only converter (Day-6, byte-identical vs openssl) | `lab/day-6/jwk2pem.py` |

## 📁 Structure

```
devsecops/
├── docs/        # Project discussion & decision logs
├── reading/     # Daily deep-dive study guides (commute reading)
├── prompts/     # Prompts used to generate study guides (for reuse)
└── lab/         # Hands-on infrastructure (Docker Compose + kind)
```

## 📄 Contents

| Path | Description |
|------|-------------|
| `reading/*.html` | Mobile-friendly, self-contained HTML versions of every guide (offline-ready for commute reading) — regenerate via `lab/scripts/build-reading-html.py` |
| `docs/DevSecOps-Project-Discussion.md` | Master decision log — architecture, 10-day roadmap, key decisions |
| `reading/Day-1-Reading.md` | Day 1 deep dive — original version |
| `reading/Day-1-Reading-v2.md` | Day 1 deep dive — **upgraded** (+ cheat sheet, merged results pipelines, squash merge, protected tags, runner hardening, debug toolkit) |
| `reading/Day-2-Reading.md` | Day 2 deep dive — original (citation-safe) |
| `reading/Day-2-Reading-v2.md` | Day 2 deep dive — **upgraded** (DB object model, `.pre`/`.post`, complete Maven/Pip/Kaniko jobs, CE-vs-Premium map, promotion table; errors corrected) |
| `reading/Day-3-Reading.md` | Day 3 deep dive — reusable CI (`include`/`extends`/`!reference`), DAG orchestration, central templates repo (errata-corrected v1) |
| `reading/Day-3-Reading-v2.md` | Day 3 deep dive — **upgraded** (tighter interview-focused rewrite; verified vs GitLab docs: hidden=dot-prefix only, 150 includes, extends ≤11, catalog GA 17.0; companion to v1) |
| `reading/Day-4-Reading.md` | Day 4 deep dive — Gitleaks hard gates + SonarQube CE quality gates (errata applied: scanner-cli pin 5.0.1.3006, CJK glitch fix, CE hotspot semantics corrected) |
| `reading/Day-4-Reading-v2.md` | Day 4 deep dive — **upgraded** audio-style rewrite (companion to v1; errata: `GIT_DEPTH: "0"` restored, conditional config fallback, `sonar.token`, `.gitleaksignore` fingerprint format corrected) |
| `prompts/Day-1-Reading-Prompt.md` | Prompt that generated the Day 1 guide |
| `prompts/Day-2-Reading-Prompt.md` | Prompt for the Day 2 guide |
| `prompts/Day-3-Reading-Prompt.md` | Prompt for the Day 3 guide (with known-stale-bits errata noted) |
| `prompts/Day-4-Reading-Prompt.md` | Prompt for the Day 4 guide (shift-left: Gitleaks + SonarQube; accuracy guardrails) |
| `prompts/Day-5-Reading-Prompt.md` | Prompt for the Day 5 guide (Kaniko + Trivy + Kubescape; stack reality: Go app, 3000-range ports, egress filtering) |
| `prompts/Day-6-Reading-Prompt.md` | Prompt for the Day 6 guide
| `reading/Day-8-Reading-v2.md` | Day 8 **audio-style rewrite** (companion to v1). Body verbatim; errata appended 2026-12-15 (verified): juice-shop 18.0.0 404 → use **v20.5.0**; ghcr image is `zaproxy/zaproxy:2.15.0` (200), NOT `zaproxy/zap-stable` (403); exit codes 0/1/2/3 documented (2=WARN!) — §3.2 table wrong; zap job needs kaniko_build artifacts for dotenv; id_tokens omit (not `[]`); NodePort 30080 vs 31081 unresolved — pick one |
| `reading/Day-8-Reading.md` | Day 8 deep dive — DAST/OWASP ZAP in a digest-tied CE-honest promotion flow (ZAP as plain pinned CI job; baseline → API scan for FastAPI; report-only → flip pattern; evidence chain; 3 a.m. runbook). Body verbatim; errata appended 2026-12-15 (verified): zap-baseline `-l` ≠ log flag (it's alert level — use tee), exit codes 0/1/2/3 documented, ghcr zaproxy/zaproxy:2.15.0 verified exists (zap-stable latest 2.17.1), alert url/param live under instances[], zap_dev needs kaniko_build for dotenv, NodePort 30080 vs 31081 inconsistency, CSP breaks /docs |
| `reading/Day-7-Reading-v2.md` | Day 7 **audio-style rewrite** (companion to v1) — Build Once/Promote Anywhere: digest-pin + dotenv, CE manual gates honest callout, resource_group, rollback (history re-run vs explicit digest job), 3 kind clusters Phase-1 deploy jobs, Vault kubeconfig handshake. Body verbatim; errata appended 2026-12-15: crane v0.20.2 → 404 (use v0.22.1 / v0.20.3, both verified), skopeo v1.16.1 verified exists, vault tag 1.20.3 vs 2.2.2 ambiguity noted |
| `reading/Day-7-Reading.md` | Day 7 guide — Build Once/Promote Anywhere: digest-pinned promotion, GitLab CE multi-env gates (manual + resource_group), 3 kind clusters on :6443/:6444/:6445; errata: crane pinned v0.22.1 (v0.20.2/v0.20.6 404), setup-kind.sh :5050→:3050 + single→3 clusters, 16 GB→62 GB/16 cores |
| `reading/Day-9-Reading-v2.md` | Day 9 **audio-style v2** rewrite (companion to v1) — runtime security model (timeline, Falco arch/drivers/anatomy, kind visibility map), rule classes + triage flow, policy tiering + Day-10 bridge, gotchas, 30–45 min lab incl. DAY5-LAB-002 seccomp close-out. Corrections applied 2026-12-16 while saving (verified live): host-name-free, pins re-checked (chart 9.2.2 / app 0.45.2 / driver-loader 0.45.2 / falcoctl 0.14.3 / falcosidekick 2.35.1 disabled-by-default), kubescape-operator chart 1.42.0 keys verified (`capabilities.admissionController: enable|disable`, stock `failurePolicy: Ignore` — no `mode: audit`, no Helm-level `namespaceSelector`; `excludeControls` is global — namespace scoping via `includeNamespaces`/`namespaceFilters`/SecurityException CRDs), DAY9 `/etc` write handling is EROFS-honest (readOnlyRootFilesystem fixture), Day-9 CI canary keeps least-privilege SA pattern, |
| `reading/Day-10-Reading-v2.md` | Day 10 **audio-style v2** rewrite (companion to v1) — same digest contract, deeper Hinglish commute narrative: push→pull actor swap, ArgoCD anatomy/topology, Kustomize digest override (`images:` `digest:` field; `edit set image` syntax verify-on-docs), separate deploy repo, PR discipline for stage/prod, rollback do-raste (Git revert primary; `argocd app rollback` unavailable/constrained on automated-sync apps), prune/selfHeal/HPA discipline, teen continuity claims (admission/Falco/ZAP), per-cluster ArgoCD dev-first lab, evidence redaction rules. Corrected 2026-12-16 against live checks: argo-cd v3.6.6 / argo-helm 10.20.12 appVersion v3.6.6; Helm 4.3.3 external `$ref` refusal; AppProject namespace whitelist semantics (empty = allow-all) + cluster whitelist semantics (empty = deny-all); in-cluster destination `https://kubernetes.default.svc`; default chart footprint (applicationset/notifications/dex) flagged. |
| `reading/Day-10-Reading.md` | Day 10 deep dive — ArgoCD GitOps cutover: GitLab CE has no native ArgoCD plane (self-managed); pull model vs push; Core objects (`AppProject`, `Application`, repo credentials, optional ApplicationSet); sync mechanics (`Synced/OutOfSync`, prune/selfHeal/ignoreDifferences, HPA replica trap, automated-sync rollback caveat); per-cluster ArgoCD dev-first recommended for kind lab; separate deploy repo with Kustomize `images:` `digest:` override; promotion = commit/PR bump, not CI kubectl; Falco/ZAP/admission continuity unchanged; pins verified 2026-12-16 (argo-cd v3.6.6; argo-helm chart 10.20.12 appVersion v3.6.6; Helm schema `$ref` refusal; AppProject whitelist/blacklist semantics; kustomize digest field). |
| `reading/Day-11-Reading.md` | Day 11 deep dive — metrics & observability: Prometheus architecture & data model, kube-prometheus-stack anatomy (Prometheus/Alertmanager/Grafana/kube-state-metrics/node-exporter/operators/CRs), ServiceMonitor vs rule selectors + NilUsesHelmValues semantics, `release: kps` ruleSelector match, PrometheusRule CR vs rulefmt, Alertmanager silences/inhibition, PromQL staleness & `absent()` semantics, external_labels vs query labels, down-injection drill design. Saved 2026-12-25 (900f496, 1694 lines) |
| `reading/Day-11-Reading-v2.md` | Day 11 **audio-style v2** rewrite (companion to v1) — verified against chart 96.10.0 at write time; companion HTMLs `Day-11-Reading.html` / `Day-11-Reading-v2.html` for offline reading. Saved 2026-12-26 (9322fec) |
| `reading/Day-9-Reading.md` | Day 9 deep dive — runtime security: Falco (modern eBPF driver preference, rules/macros/exceptions, kind-node visibility limits), Kubescape Operator vs Day-5 CLI (CRDs/storage/CronJobs/admission webhook honesty), Falcosidekick disabled, DAY5-LAB-002 seccompProfile close-out, host-side CI runtime-reader pattern. Pins verified 2026-12-16: falco chart 9.2.2 / app 0.45.2 / falcoctl 0.14.3 / driver-loader 0.45.2 / falcosidekick 2.35.1 (all HTTP 200); kubescape-operator chart 1.42.0 (CRD install-once caveat); quay.io reachable; falco chart index matches appVersion 0.45.2. Errata fixed during save: CI job had `tags: [docker, devsecops-net]` (runner is untagged) — removed; `VAULT_ADDR`/`aud` corrected to `http://vault:8200`; Part-4 write test reworded for `readOnlyRootFilesystem: true` (EROFS-safe); Kubescape admission keys corrected to chart `capabilities.admissionController` with stock `failurePolicy: Ignore` (`mode: audit` does not exist); `excludeControls` documented as global, namespace scoping via `includeNamespaces`/SecurityException CRDs; missing checks added (Helm indexes verified). |
| `prompts/Day-9-Reading-Prompt.md` | Prompt for the Day 9 guide — runtime security (Falco rules/eBPF, Kubescape Operator vs Day-5 CLI, admission-webhook failurePolicy, DAY5-LAB-002 seccompProfile close-out). Pins to verify at write time: falco chart 9.2.2 / falco 0.45.2 / kubescape-operator 1.42.0; quay.io egress unknown; kind-on-host eBPF caveats; Falcosidekick disabled by default; host-name-free (post 2026-12-16 rule) |
| `prompts/Day-8-Reading-Prompt.md` | Prompt for the Day 8 guide (OWASP ZAP DAST: SAST/SCA/DAST triangulation, baseline vs api-scan vs full-scan, CE-tier honesty — GitLab DAST is Ultimate, run ZAP as plain pinned job, after deploy_dev/smoke, never on MRs, never active-scan prod; juice-shop Break-It option) |
| `prompts/Day-7-Reading-Prompt.md` | Prompt for the Day 7 guide (Build Once/Promote Anywhere: digest-pinned promotion, GitLab CE multi-env gates, 3 kind clusters on :6443/:6444/:6445; server reality 62 GB/16 cores; setup-kind.sh errata flagged) (Vault server mode + JWT/OIDC + K8s RBAC; errata: Vault dev→server, intranet HTTP JWKS caveat, registry mirror :3050) |
| `reading/Day-5-Reading.md` | Day 5 deep dive — container supply chain: Kaniko, Trivy, Kubescape (v1; errata 2026-12-12) |
| `reading/Day-5-Reading-v2.md` | Day 5 deep dive — **upgraded** audio-style rewrite (companion to v1; errata 2026-12-12: repo-Dockerfile mismatch, Trivy image-name drift (aquasec vs aquasecurity), HTTP-registry `--insecure` for Trivy, quay.io egress unknown) |
| `reading/Day-6-Reading.md` | Day 6 deep dive — Vault dev→server mode (Shamir/raft/KV-v2/policies), GitLab→Vault zero-trust JWT handshake (`jwt_validation_pubkeys` for HTTP issuer; `secrets: vault` NOT a CE feature), K8s RBAC least-privilege deployer (per-cluster SA, TokenRequest tokens, kubeconfig→Vault KV). Pins verified vs registries 2026-12-13 (vault:2.2.2, kind v0.33.0); `kubectl 1.37.4` exact patch unverified; CE has no native Vault integration |
| `reading/Day-6-Reading-v2.md` | Day 6 **audio-style rewrite** (companion to v1). Errata 2026-12-13: **`bitnami/kubectl:1.31.4` → 404** (Bitnami restructure) — use `alpine/k8s:1.31.4` (verified) for the Lab job; v1/v2 pin sets differ (vault 1.20.3 vs 2.2.2 — both tags exist; `kindest/node:v1.31.4` exists; v2 guide Body kept verbatim); v2 is stronger on narrative/lab flow, v1 has fuller command coverage |
| `lab/README.md` | Day 1 Lab — step-by-step infra setup guide (intranet 3000-range ports) |
| `lab/day-2/Day-2-Lab.md` | Day 2 Lab — groups/subgroups + first real pipelines runbook |
| `lab/day-2/apps/python-order-service` | FastAPI orders microservice (pytest) + `.gitlab-ci.yml` (Day-7 promotion DAG: `deploy_dev` auto → `deploy_stage`/`deploy_prod` manual, manual `rollback_*`, `resource_group` per env, Vault JWT kubeconfig handshake) + `k8s/` Kustomize tree (digest-pinned base, UID 10001, probes, default-deny Netpol, namespace overlays) |
| `lab/day-2/apps/java-payment-service` | Spring Boot payments service (Maven) + `.gitlab-ci.yml` + multi-stage Dockerfile |
| `lab/day-2/apps/go-inventory-service` | Go stdlib inventory microservice + CI (zero downloads, `FROM scratch` Dockerfile) |
| `lab/day-2/apps/python-auth-service` | FastAPI auth microservice (pytest) + `.gitlab-ci.yml` + Dockerfile |
| `lab/day-2/setup.sh` | Init + push all apps to intranet GitLab (PAT via env, never stored; idempotent) |
| `lab/day-3/central-ci-templates/` | Central CI templates repo (python/maven/go + PIPELINE_CONTRACT.md + sanity CI) |
| `lab/day-3/push-templates.sh` | Idempotent push of central-ci-templates to intranet GitLab |
| `lab/day-3/Day-3-Lab.md` | Day 3 Lab runbook — central templates + semver pin + Break-It exercises |
| `lab/day-6/rbac-{dev,stage,prod}.yaml` | RBAC manifests applied to `dev|stage|prod` kind clusters 2026-12-17 (Role `gitlab-deployer-<env>` + RoleBinding for `ci:gitlab-deployer`); **2026-12-19 Day-7 scope extension (commit `fe2a4d1`)**: `registry-credentials` `get/patch/update`, `default-deny` + `allow-zap-ingress` NetworkPolicy `get/update/patch` (two named policies only) + unscoped `create`, `pods/portforward` `create` — no other secrets, no list/watch, no delete/escalate/`*` |
| `lab/day-6/Day-6-Lab.md` | Day 6 Lab runbook — Vault dev→server (2.2.2, Shamir 5/3, revoke root), kind ×3 on 6443/6444/6445 with NodePort 31081/31082/31083 (D9) + `gitlab:3050` containerd mirror, per-cluster `gitlab-deployer` RBAC, TokenRequest kubeconfigs → Vault KV, GitLab CE `id_tokens` → Vault JWT (`jwt_validation_pubkeys`, intranet HTTP) — execution gated: Part 0 probes → re-init go → host-side run, outputs pasted per part — 6a executed 2026-12-17, 6b executed 2026-12-17/18 (record in this file) |
| `lab/day-7/Day-7-Lab.md` | Day 7 Lab runbook — **Build Once, Promote Anywhere**: digest-pinned Kustomize tree → `set image @$KANIKO_DIGEST`; consumer `.gitlab-ci.yml` DAG (MR !1; `deploy_dev` auto on main → `deploy_stage`/`deploy_prod` manual); JWT kubeconfig handshake via busybox wget (no vault CLI in runner image); per-cluster kind CAs exposed the `.clusters[0]` extraction bug (fixed via `kind get kubeconfig`); RBAC scoped Day-7 grants (`fe2a4d1`); **Part E break-it drill**: Wget-UA-gated `/health` 503 → smoke RED → CI auto `rollout undo` → RED job; after revert all envs re-promoted — executed 2026-12-18/19 |
| `lab/day-6/jwk2pem.py` | Stdlib-only JWK→PEM converter for the GitLab signing key (verified byte-identical vs openssl on 2026-12-16) |
| `lab/scripts/setup-kind-3.sh` | Creates dev/stage/prod kind clusters (idempotent, 1 CP + 2 workers each = 3+3+3, pinned `kindest/node:v1.31.4`, API 6443/6444/6445, NodePorts 31081/31082/31083, certSANs=HOST_IP/localhost/gitlab, registry mirror `<HOST_IP>:3050`). Supersedes stale `setup-kind.sh` (single cluster, mirror :5050) |
| `lab/docker-compose.yml` | GitLab CE, Runner, SonarQube, Vault (resource-optimized) |
| `lab/config/gitlab.rb` | GitLab Omnibus config (memory-tuned) |
| `lab/config/runner/config.toml` | Runner Docker executor + network fix |
| `lab/scripts/setup-kind.sh` | Creates 3 kind clusters (dev/stage/prod) — **stale: still single cluster, extend before Kind-dependent labs** |
| `lab/scripts/build-reading-html.py` | Regenerates `reading/*.html` from the markdown sources (mobile/offline reading) |
| `lab/day-11/values-kind-dev.yaml` | Day-11 lean install values for chart `prometheus-community/kube-prometheus-stack` **96.10.0** (render-reviewed before install; `--namespace monitoring`) — retention 48h / 2GB, scrape 30s, `cluster: kind-dev` external label, explicit `serviceMonitorSelector: {}` with NilUsesHelmValues off, PrometheusRule `ruleSelector` needs `release: kps` (verified render locks). Committed 2026-12-26 (`3a3a3ba`) |
| `lab/day-11/day11-rules.yaml` | Day-11 rules CR — recording rule `service:http_requests:rate5m` + alert **TargetDown** (`up == 0`, `for: 5m`, severity warning, runbook placeholder); carries `release: kps` (mandatory for operator ruleSelector); promtool-validated via rulefmt extraction from the CR (`SUCCESS: 2 rules found`). **Untracked until Day-11 close-out commit** |
| `lab/day-11/Day-11-Lab.md` | Day 11 Lab journal — preflight → render → install REVISION 1 → 22/22 targets UP → rule load → **TargetDown drill end-to-end** (Service targetPort 9999 injection → pending → firing 06:55:05Z → UI silence `a5f1e166…` + amtool twin `b42e720e…` (both expired post-restore) → restore → `up`=1 → rule inactive); `absent()` absent-target gap documented + **deferred**; telemetry memo NOTE-ONLY; errata (30s scrape, `release: kps`, external_labels hop-only) |

## 🗓️ Progress

| Day | Reading | Lab |
|-----|---------|-----|
| Day 1 — Git, GitLab, Runner, Networking | ✅ Done | ✅ Done (shared Ubuntu server, 3000-range intranet ports: GitLab :3000, SSH :3001, Registry :3050, SonarQube :3100, Vault :3200; registry push verified) |
| Day 2 — CI core, Groups/Subgroups, first pipelines | ✅ Done | ✅ Done (intranet GitLab: group DevSecOps-Platform + project-alpha/beta; 4 services live — Python vendored offline (egress-blocked), Java Maven, Go stdlib; all pipelines green, JUnit reports in Tests tab, jar/binary artifacts verified) |
| Day 3 — Modular pipelines, central CI templates | ✅ Done | ✅ Done (central-ci-templates repo: python/maven/go templates + PIPELINE_CONTRACT.md + sanity CI; 4 apps as thin `include:project` consumers pinned to v1.0.0 tag; idempotent push scripts; Break-It Part D done 2026-12-12 — D1 external CI/CD config replaces repo config (`36c6ee3`), D2 stages-missing `#25`, D3 broken include `#27`) |
| Day 4 — Shift-left: Gitleaks + SonarQube | ✅ Done | ✅ Done (templates v1.1.0 in central-ci-templates: gitleaks_gate hard gate + sonar_scan report-only; 4 apps wired with masked SONAR_TOKEN; Break-It: gate FAILED → job exit 3 with SONAR_QUALITYGATE_WAIT=true; v1.1.0 tag) |
| Day 5 — Kaniko, Trivy, Kubescape | ✅ Done | ✅ Done (python-order-service on intranet: kaniko digest capture; trivy 0 findings + consumer hard gate (RED proof 227c0eb0 → GREEN #56); kubescape NSA 95% w/o exceptions; templates v1.3.0; DAY5-LAB-002 → **closed Day-9** (pipeline #89, NSA 20/20, 100.00%)) |
| Day 6 — Vault JWT/OIDC + K8s RBAC | ✅ Done (v1+v2) | ✅ 6a executed 2026-12-17 (Part 0 green; kind ×3, 1 CP + 2 workers each, pinned `kindest/node:v1.31.4` after v1.37.0 recreate-errata; RBAC `can-i` yes/no/no/no ×3; 6a evidence in `lab/day-6/Day-6-Lab.md`). **6b executed 2026-12-17/18** — Vault server-mode re-init (Shamir 5/3, raft), audit file device, kubeconfigs→KV `secret/ci/kubeconfig/<env>` (byte counts 2722/2732/2727), `jwks_url` JWT auth (HCSEC-2026-08 errata), strict role `ci-gitlab-dev` (bound sub + ref/ref_type/ref_protected, aud `http://vault:8300`), **pipeline #66 green incl. `deploy-dev-handshake` (job 260)**, E1/E2/E4 break-it proofs, consumer Trivy hard gate caught+fixed CVE-2026-150246 (DSA-6714-1); root revoke + close-out pending final go; 6b evidence + errata in `lab/day-6/Day-6-Lab.md` |
| Day 7 — Dev → Stage → Prod promotion | ✅ | ✅ Done (2026-12-18/19) — promotion DAG landed via MR !1 (protected main → branch + 1-click merge); dev(auto)→stage/prod(manual) all on `03f3871b`; **Part E RED + CI auto `rollout undo` drill** (wget-UA-gated `/health` 503); after revert, all envs @ `1d783e11`; Vault audit correlation (file audit pre-enabled); RBAC Day-7 scoped grants (`fe2a4d1`); kubeconfig per-cluster-CA fix; errata in `lab/day-7/Day-7-Lab.md`; close-out push pending go |
| Day 8 — OWASP ZAP (DAST) | ✅ | ✅ Done (2026-12-19) — `zap_api_scan_dev` GREEN on dev (report-only, `-I`; artifacts `zap-api-report.html` + `zap-warnings.md`, `when: always`); RBAC scoped `allow-zap-ingress` grant; `/zap/wrk` wrapper fix + kustomize `resources:` vs `patches:` fix; 5 app findings triaged → `DAY8-LAB-001/002/003` (zero Highs); juice-shop break-it baseline **0H/8W/59P** (passive-only, WARNs → `DAY8-LAB-004`); gate flip documented + **deferred** (report-only kept); errata in `lab/day-8/Day-8-Lab.md` |
| Day 9 — Falco + Kubescape Operator | ✅ Done (v1 + v2 saved 2026-12-16; errata applied) | ✅ Done (2026-12-19) — Falco 0.45.2 on kind-dev (`modern_ebpf`; TTY shell-spawn detected, non-TTY silent by design); Kubescape Operator 1.42.0 scan-only (admission HELD off; webhook absent; 2/3 node-agent); live scan 73→74; **DAY5-LAB-002 closed** — base+hardened seccomp RuntimeDefault; CI `kubescape_scan` 95→96→**100.00%** (pipeline #88→#89, Linux hardening 100%); Falcosidekick+UI enabled (server-local; remote UI deferred by shared-host policy); evidence + status page in `lab/day-9/` |
| Day 10 — ArgoCD GitOps | ✅ Done (v1 + v2 saved 2026-12-16; errata applied) | ✅ Done (2026-12-20) — lean argo-cd 10.20.12 (appVersion v3.6.6; dex/notifications off; applicationSet inert-no-toggle); `dev-apps` AppProject exact-3 whitelist; `python-order-dev` Synced/Healthy; deploy repo `DevSecOps-Platform/deploy-manifests` (private); deploy token read-only; **automated sync proven** (digest bump 54dd27d7→0b40ccdd→restore 54dd27d7, no human action); **selfHeal proven** (out-of-band scale 3→1 auto-reverted); git DNS via static Service+Endpoints in `argocd` ns; admin secret deleted post-login; smoke 200 at all checkpoints; evidence + status page in `lab/day-10/` |
| Day 11 — Metrics & Observability | ✅ Done (v1 + v2 saved 2026-12-25/26; errata applied) | ✅ Done (2026-12-26) — lean kube-prometheus-stack `kps` **96.10.0** on kind-dev (REVISION 1, all ClusterIP, Grafana :80); **22/22 targets UP**; PrometheusRule loaded via `release: kps` ruleSelector (render-verified pre-install); promtool `SUCCESS: 2 rules found` (CR→rulefmt extraction); **TargetDown drill**: Service targetPort→9999 injection → pending → **firing 06:55:05Z** (~5m49s; first 06:46:13Z window killed pre-dampener — lesson logged) → UI silence + amtool twin (both created, both expired post-restore; final query empty) → restore → `up`=1 → rule `inactive`; **first external-labels-on-wire proof** (`cluster="kind-dev"` visible in AM affected-alert list only, not in PromQL); scale-to-0 kills the `up` series entirely (`absent()` required — **deferred 2026-12-26**); errata: scrape 30s (plan-wins), kindnet enforces no NetworkPolicy, `promtool check rules` rejects CRs; evidence in `lab/day-11/Day-11-Lab.md` |

---

*Last updated: 2026-12-26*
---

## How to use this repository

1. **Read in order, Day 1 → Day 11** — each day is self-contained but builds on the previous. `lab/README.md` walks the infra setup (intranet ports, compose stack).
2. **Each lab doc is a runbook**: preflight → execute → verify → evidence. Commands are written for the shared Ubuntu host; paste-back outputs are evidence (metadata only — never secrets).
3. **Evidence lives next to the lab** (`lab/day-N/Day-N-Lab.md` + `day-N-status.html` self-contained pages). The journal is the source of truth — not chat memory.
4. **Study guides** in `reading/` are commute-friendly; `reading/*.html` are offline/mobile versions (`python lab/scripts/build-reading-html.py`).

## Working principles (how this repo stays honest)

- **No claim without evidence.** "Synced/Healthy", "gate green", "100%" — only with pipeline numbers / kubectl output / smokes attached. Scan-flip claims require scan output.
- **Errata culture.** Docs are corrected visibly, not silently — every day carries an Errata section with verified pins.
- **Named lab exceptions.** Suppressions carry `DAYxx-LAByyy-NNN` IDs with justification (e.g. ZAP findings `DAY8-LAB-001..004`); never `bare-ignore`.
- **Default-deny everywhere.** NetworkPolicies, RBAC least-privilege, stage/prod ClusterIP-only, ingress open only on dev overlay.
- **Shared-host hygiene.** No new host listening ports, no host-side forwarders, no cluster recreates without need; UI access via laptop `kubectl port-forward` only.
- **Push discipline.** Every journal push is explicit, reviewed, and pull-only on the journal clone; deploy-repo pushes are themselves the GitOps drill.

## Security & redaction policy (this repo and derived docs)

- Never committed: PATs, tokens, passwords, kubeconfigs, Vault root tokens, raw IPs/hostnames of internal services (`<intranet-gitlab>`-style placeholders instead).
- Digests and pipeline IDs **are** committed (provenance).
- Vault-held secrets are referenced by **path only** (`secret/ci/kubeconfig/<env>`), never by value.
- If you find anything secret-like in this history: treat it as leaked → revoke, rotate, rewrite; do not "just delete the file".
- Current exposure: a GitHub fine-grained PAT was pasted in-chat multiple times — **revocation is pending and mandatory** (see Known debt).

## Known debt / open items (as of 2026-12-20)

- **GitHub PAT revoke — pending** (chat exposure ×15).
- **Vault kubeconfigs expired 2026-12-20T05:32Z** — Day-6 Part A re-init overdue; CI unaffected (OIDC), manual kubectl fine.
- **Day-6 root token revoke + close-out** — pending final go.
- **falcosidekick UI `admin:admin`** — rotation pending (ClusterIP-only, lab-only).
- **ArgoCD ApplicationSet controller inert** (no chart toggle in 10.20.12) — accepted, documented; prune still OFF.
- **CI → deploy-manifests digest automation** — not yet wired; bumps are manual sed commits (not done in Day-11; carried forward, Day-12+).
- **Break-It "bad digest → Degraded → revert PR"** variant — unrun (optional Day-12+).
- **CoreDNS `hosts` stanza** (`gitlab → gateway`) left in place but redundant — actual fix is static Service+Endpoints in `argocd` ns (documented in Day-10 errata).
- **vault/istio etc. image tags** — some guide pins carry dual-tag notes (documented in errata).

## Roadmap / next (Day-12+ candidates)

- Central `central-ci-templates` → **v1.4.0 CI/CD component** (`spec:inputs` typed params + release pipeline + catalog publish; blast-radius rings).
- **CI-driven deploy-manifests digest bump** (MR/commit automation) — closes the GitOps loop end-to-end.
- Stage/prod GitOps cutover (protected main, PR-required, sync approvals) — decision gated.
- Kubescape `continuousScan: enable` evaluation (admission stays off until triage cadence exists).
- **TargetAbsent** `absent(up{job="kube-state-metrics"})` rule — absent-target class discovered in Day-11 drill (scale-to-0 → no `up` series → TargetDown un-firable); deferred from Day-11 (2026-12-26).
- **Alertmanager receiver wiring/audit** — Day-11 drill terminated at AM UI; no webhook/ticket receiver audited.

## Related status pages

- `lab/day-9/day-9-status.html` · `lab/day-10/day-10-status.html` — self-contained dark-mode visual evidence summaries (open directly in a browser).

---

## License

MIT — see [LICENSE](LICENSE). Copyright (c) 2026 rm3dev.

> All labs run on owned/shared infrastructure for learning purposes. Intranet addresses are placeholders by policy; apply production-grade hardening (TLS, SSO, RBAC audit, secrets rotation) before reusing any of this outside the lab.
