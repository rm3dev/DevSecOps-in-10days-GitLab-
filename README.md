# 🗂️ DevSecOps — Project Workspace

> Master folder for the 10-day DevSecOps sprint. Everything for the project lives here.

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
| `reading/Day-9-Reading-v2.md` | Day 9 **audio-style v2** rewrite (companion to v1) — runtime security model (timeline, Falco arch/drivers/anatomy, kind visibility map), rule classes + triage flow, policy tiering + Day-10 bridge, gotchas, 30–45 min lab incl. DAY5-LAB-002 seccomp close-out. Corrections applied 2026-12-16 while saving (verified live): host-name-free (<lab-host> removed), pins re-checked (chart 9.2.2 / app 0.45.2 / driver-loader 0.45.2 / falcoctl 0.14.3 / falcosidekick 2.35.1 disabled-by-default), kubescape-operator chart 1.42.0 keys verified (`capabilities.admissionController: enable|disable`, stock `failurePolicy: Ignore` — no `mode: audit`, no Helm-level `namespaceSelector`; `excludeControls` is global — namespace scoping via `includeNamespaces`/`namespaceFilters`/SecurityException CRDs), DAY9 `/etc` write handling is EROFS-honest (readOnlyRootFilesystem fixture), Day-9 CI canary keeps least-privilege SA pattern, |
| `reading/Day-10-Reading-v2.md` | Day 10 **audio-style v2** rewrite (companion to v1) — same digest contract, deeper Hinglish commute narrative: push→pull actor swap, ArgoCD anatomy/topology, Kustomize digest override (`images:` `digest:` field; `edit set image` syntax verify-on-docs), separate deploy repo, PR discipline for stage/prod, rollback do-raste (Git revert primary; `argocd app rollback` unavailable/constrained on automated-sync apps), prune/selfHeal/HPA discipline, teen continuity claims (admission/Falco/ZAP), per-cluster ArgoCD dev-first lab, evidence redaction rules. Corrected 2026-12-16 against live checks: argo-cd v3.6.6 / argo-helm 10.20.12 appVersion v3.6.6; Helm 4.3.3 external `$ref` refusal; AppProject namespace whitelist semantics (empty = allow-all) + cluster whitelist semantics (empty = deny-all); in-cluster destination `https://kubernetes.default.svc`; default chart footprint (applicationset/notifications/dex) flagged. |
| `reading/Day-10-Reading.md` | Day 10 deep dive — ArgoCD GitOps cutover: GitLab CE has no native ArgoCD plane (self-managed); pull model vs push; Core objects (`AppProject`, `Application`, repo credentials, optional ApplicationSet); sync mechanics (`Synced/OutOfSync`, prune/selfHeal/ignoreDifferences, HPA replica trap, automated-sync rollback caveat); per-cluster ArgoCD dev-first recommended for kind lab; separate deploy repo with Kustomize `images:` `digest:` override; promotion = commit/PR bump, not CI kubectl; Falco/ZAP/admission continuity unchanged; pins verified 2026-12-16 (argo-cd v3.6.6; argo-helm chart 10.20.12 appVersion v3.6.6; Helm schema `$ref` refusal; AppProject whitelist/blacklist semantics; kustomize digest field). |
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
| `lab/day-2/apps/python-order-service` | FastAPI orders microservice (pytest) + `.gitlab-ci.yml` + multi-stage Dockerfile |
| `lab/day-2/apps/java-payment-service` | Spring Boot payments service (Maven) + `.gitlab-ci.yml` + multi-stage Dockerfile |
| `lab/day-2/apps/go-inventory-service` | Go stdlib inventory microservice + CI (zero downloads, `FROM scratch` Dockerfile) |
| `lab/day-2/apps/python-auth-service` | FastAPI auth microservice (pytest) + `.gitlab-ci.yml` + Dockerfile |
| `lab/day-2/setup.sh` | Init + push all apps to intranet GitLab (PAT via env, never stored; idempotent) |
| `lab/day-3/central-ci-templates/` | Central CI templates repo (python/maven/go + PIPELINE_CONTRACT.md + sanity CI) |
| `lab/day-3/push-templates.sh` | Idempotent push of central-ci-templates to intranet GitLab |
| `lab/day-3/Day-3-Lab.md` | Day 3 Lab runbook — central templates + semver pin + Break-It exercises |
| `lab/day-6/rbac-{dev,stage,prod}.yaml` | Day 6 RBAC manifests applied to `dev|stage|prod` kind clusters 2026-12-17 (Role `gitlab-deployer-<env>` + RoleBinding for `ci:gitlab-deployer`; no secrets/delete/`*`) |
| `lab/day-6/Day-6-Lab.md` | Day 6 Lab runbook — Vault dev→server (2.2.2, Shamir 5/3, revoke root), kind ×3 on 6443/6444/6445 with NodePort 31081/31082/31083 (D9) + `gitlab:3050` containerd mirror, per-cluster `gitlab-deployer` RBAC, TokenRequest kubeconfigs → Vault KV, GitLab CE `id_tokens` → Vault JWT (`jwt_validation_pubkeys`, intranet HTTP) — execution gated: Part 0 probes → re-init go → host-side run, outputs pasted per part — 6a executed 2026-12-17, 6b executed 2026-12-17/18 (record in this file) |
| `lab/day-6/jwk2pem.py` | Stdlib-only JWK→PEM converter for the GitLab signing key (verified byte-identical vs openssl on 2026-12-16) |
| `lab/scripts/setup-kind-3.sh` | Creates dev/stage/prod kind clusters (idempotent, 1 CP + 2 workers each = 3+3+3, pinned `kindest/node:v1.31.4`, API 6443/6444/6445, NodePorts 31081/31082/31083, certSANs=HOST_IP/localhost/gitlab, registry mirror `<HOST_IP>:3050`). Supersedes stale `setup-kind.sh` (single cluster, mirror :5050) |
| `lab/docker-compose.yml` | GitLab CE, Runner, SonarQube, Vault (resource-optimized) |
| `lab/config/gitlab.rb` | GitLab Omnibus config (memory-tuned) |
| `lab/config/runner/config.toml` | Runner Docker executor + network fix |
| `lab/scripts/setup-kind.sh` | Creates 3 kind clusters (dev/stage/prod) — **stale: still single cluster, extend before Kind-dependent labs** |
| `lab/scripts/build-reading-html.py` | Regenerates `reading/*.html` from the markdown sources (mobile/offline reading) |

## 🗓️ Progress

| Day | Reading | Lab |
|-----|---------|-----|
| Day 1 — Git, GitLab, Runner, Networking | ✅ Done | ✅ Done (shared Ubuntu server, 3000-range intranet ports: GitLab :3000, SSH :3001, Registry :3050, SonarQube :3100, Vault :3200; registry push verified) |
| Day 2 — CI core, Groups/Subgroups, first pipelines | ✅ Done | ✅ Done (intranet GitLab: group DevSecOps-Platform + project-alpha/beta; 4 services live — Python vendored offline (egress-blocked), Java Maven, Go stdlib; all pipelines green, JUnit reports in Tests tab, jar/binary artifacts verified) |
| Day 3 — Modular pipelines, central CI templates | ✅ Done | ✅ Done (central-ci-templates repo: python/maven/go templates + PIPELINE_CONTRACT.md + sanity CI; 4 apps as thin `include:project` consumers pinned to v1.0.0 tag; idempotent push scripts; Break-It Part D done 2026-12-12 — D1 external CI/CD config replaces repo config (`ee745be`), D2 stages-missing `#25`, D3 broken include `#27`) |
| Day 4 — Shift-left: Gitleaks + SonarQube | ✅ Done | ✅ Done (templates v1.1.0 in central-ci-templates: gitleaks_gate hard gate + sonar_scan report-only; 4 apps wired with masked SONAR_TOKEN; Break-It: gate FAILED → job exit 3 with SONAR_QUALITYGATE_WAIT=true; v1.1.0 tag) |
| Day 5 — Kaniko, Trivy, Kubescape | ✅ Done | ✅ Done (python-order-service on intranet: kaniko digest capture; trivy 0 findings + consumer hard gate (RED proof 227c0eb0 → GREEN #56); kubescape NSA 95% w/o exceptions; templates v1.3.0; DAY5-LAB-002 residual → Day 9) |
| Day 6 — Vault JWT/OIDC + K8s RBAC | ✅ Done (v1+v2) | ✅ 6a executed 2026-12-17 (Part 0 green; kind ×3, 1 CP + 2 workers each, pinned `kindest/node:v1.31.4` after v1.37.0 recreate-errata; RBAC `can-i` yes/no/no/no ×3; 6a evidence in `lab/day-6/Day-6-Lab.md`). **6b executed 2026-12-17/18** — Vault server-mode re-init (Shamir 5/3, raft), audit file device, kubeconfigs→KV `secret/ci/kubeconfig/<env>` (byte counts 2722/2732/2727), `jwks_url` JWT auth (HCSEC-2026-08 errata), strict role `ci-gitlab-dev` (bound sub + ref/ref_type/ref_protected, aud `http://vault:8300`), **pipeline #66 green incl. `deploy-dev-handshake` (job 260)**, E1/E2/E4 break-it proofs, consumer Trivy hard gate caught+fixed CVE-2026-150246 (DSA-6714-1); root revoke + close-out pending final go; 6b evidence + errata in `lab/day-6/Day-6-Lab.md` |
| Day 7 — Dev → Stage → Prod promotion | ✅ | ⏳ |
| Day 8 — OWASP ZAP (DAST) | ✅ | ⏳ |
| Day 9 — Falco + Kubescape Operator | ✅ Done (v1 + v2 saved 2026-12-16; errata applied) | ⏳ |
| Day 10 — ArgoCD GitOps | ✅ Done (v1 + v2 saved 2026-12-16; errata applied) | ⏳ |

---

*Last updated: 2026-12-16*