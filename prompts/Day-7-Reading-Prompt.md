# 📝 Prompt Used — Day 7 Reading

> Saved for reference. For the Day 7 commute guide: Build Once, Promote Anywhere — digest-pinned image promotion across Dev → Stage → Prod on GitLab CE, with multi-env gates.
> Written after Days 1–6 are DONE in the hands-on lab: 4 services live on intranet GitLab CE (pipelines green, Day-5 build/scan done — Kaniko digest captured as `reports/image-digest.txt` + `KANIKO_DIGEST` dotenv), central templates at v1.3.0, SonarQube/Gitleaks gates live, Day-6 Vault server-mode migration + JWT handshake + kind RBAC lab assumed complete.
> Server reality: **shared Ubuntu server `<lab-host>` — 62 GB RAM, 16 cores** (NOT 16 GB — earlier guides' budget math is stale; 3 kind clusters ARE feasible). Port note: GitLab **:3000**, SSH **:3001**, Registry **:3050**, SonarQube **:3100**, Vault **:3200**; kind API ports **:6443 (dev) / :6444 (stage) / :6445 (prod)**.
> Known stale bits to call out (errata, don't copy): `lab/scripts/setup-kind.sh` still shows **`gitlab:5050`** mirror (wrong — registry is **3050**) and a stale single cluster; it must be rewritten before Day-7 lab (3 clusters, distinct ports, `apiServerAddress: 0.0.0.0`, `containerdConfigPatches` HTTP mirror for `gitlab:3050` — verify exact key for current kind).

---

Act as a Senior DevSecOps Architect. Write a comprehensive, deep-dive study guide for my 2–3 hour commute. I've completed Day 1 (Git internals, GitLab Omnibus 19.x, Runner executors, Docker networking), Day 2 (CI/CD core, groups/subgroups, `needs`, artifacts, dotenv), Day 3 (`include`/`extends`/`!reference`, DAG, central templates repo with semver pin), Day 4 (Gitleaks hard gate + SonarQube CE gates; report-only → hard-gate rollout), Day 5 (Kaniko daemonless builds, `--digest-file`, Trivy image scan (12 HIGH → fixed via base bump + dep upgrade), Kubescape NSA scan + exceptions, templates at v1.2.x→v1.3.0), Day 6 (Vault dev→server mode, Shamir unseal, KV v2, policies, GitLab→Vault JWT/OIDC handshake with `id_tokens`, K8s RBAC with per-cluster `gitlab-deployer` SA, kubeconfigs stored in Vault KV `secret/data/ci/kubeconfig/<env>`, TokenRequest tokens). Don't re-explain those — only reference where needed. Focus on internal architecture, workflows, ASCII diagrams, configuration examples, and real-world production pitfalls.

Language: Hinglish + technical English, easily understandable. Use tables for comparisons.

**Accuracy guardrails (important — do not violate):**
- Pin every image/tool to a specific version; never `:latest`. kind/kindest `v1.31.4`, kind CLI verify current stable; `crane`/`skopeo` — verify exact subcommands and flags on current docs (`crane copy`, `skopeo copy --src-creds --dest-creds`). If unsure, write "verify on docs".
- GitLab CE tier honesty: **environment-level approval rules / protected environments are Premium** — CE gates are **manual jobs + protected refs + "Pipelines must succeed"**. Never claim CE has one-click environment approvals. Verify what CE 19.x supports on docs.
- Registry is plain **HTTP** (`gitlab:3050`) — retag/promote tooling (crane|skopeo) needs insecure/plain-HTTP flags for the registry or it fails with HTTP-vs-HTTPS errors; verify exact flags (e.g. `--insecure`, `--src-registry-plain-http`, or daemon-side mirror config) on current docs. Kaniko day-5 already proved HTTP registry handling on this stack (`--insecure` family).
- `CI_JOB_TOKEN`/`gitlab-ci-token` auth works only within your own project/group instance scope; cross-project promotions need the allowlist or a deploy token/PAT as documented — prefer staying within built-in registry + same group.
- Digest immutability: tags are mutable, digests aren't — say this plainly everywhere; digest is the ONLY thing stage/prod may accept.
- kind cluster API server on HTTP? NO — kind API is HTTPS with self-signed CA; kubeconfig must embed the CA (`--embed-certs`). HTTP registry ≠ HTTP API — don't conflate.
- Resource reality: 62 GB / 16 cores server — 3 kind clusters (1 control-plane node each) coexist fine next to GitLab+SonarQube+Vault. State this; the stale "16 GB" budget in older guides is wrong — call it out as errata.
- If a feature/version/tier detail can't be verified, write "verify on docs" instead of guessing.

Context (do NOT contradict these — they are my final decisions):
- Self-hosted GitLab CE (Omnibus 19.x, tuned), intranet-only; ports as in the header block; `/etc/hosts` maps `gitlab` → server
- Runner: Docker executor on `devsecops-net`; job containers resolve `gitlab` via Docker DNS; extra_hosts pins `gitlab:host-gateway`
- Registry **HTTP** at `gitlab:3050`; image path rule: `gitlab:3050/<namespace>/<project>/<image>` (built-in registry requires namespace/project prefix — day-5 verified); kaniko-cache repo also lives there
- **Build Once, Promote Anywhere** (trunk-based, single `main`): dev-build once → the SAME digest goes dev → stage → prod; never rebuild per environment; stage/prod = digest reference (or retag of the same digest)
- 3 kind clusters (dev/stage/prod), 1 control-plane node each (lab reality; 2 workers only if a real workload needs it); namespaces dev/stage/prod + security + argocd; API ports 6443/6444/6445; `apiServerAddress: 0.0.0.0`
- Vault holds per-cluster kubeconfigs (`secret/data/ci/kubeconfig/{dev,stage,prod}`), reachable by CI only via Day-6 JWT handshake (`id_tokens: aud: https://vault.internal` → `auth/jwt/login` role `ci-gitlab` → 15-min Vault token → KV read)
- Apps: python-order-service (FastAPI, port 8080, UID 10001, image digest captured in Day 5 — digest is the Day-7 input), java-payment-service, go-inventory-service; only python-order-service is wired for promotion today
- Phase 1 (this week) = kubectl + scoped RBAC (push model); Phase 2 (Day 10) = ArgoCD (pull) — Day 7 runs fully inside Phase 1
- Zero static secrets in GitLab: promotion jobs use the same Vault handshake; kubeconfigs never touch artifacts/logs/CI variables
- Deploy jobs must never run on MR pipelines; default-branch + tags only
- **Day-6 Lab dependency:** if kind clusters/RBAC/Vault migration are not actually executed yet, the guide must state that prerequisite explicitly and stay valid both ways

Cover these 3 topics in detail:

### 1. Promotion Model & Registry Mechanics (Build Once, Promote Anywhere)
- **Digest vs tag, formally:** tag = mutable pointer, digest = content hash (`sha256:`); why CI must hand off `KANIKO_DIGEST` via **dotenv artifact** (`reports/image-digest.txt`); Build-Once invariants (same base, same lockfile, same commit SHA → identical digest) and the exceptions (timestamps/random in builds, `apt` unpinned — why reproducibility still drifts)
- **Retag vs pin — the two valid promotion styles:** (a) deploy manifests reference `image@sha256:<digest>` everywhere (cleanest — no registry writes at promotion time), (b) registry-side retag with **crane/skopeo** (no layer pull/push — registry-internal copy): verify exact commands (`crane copy <src>@<digest> <dst>:<tag>` or `skopeo copy --all --src-creds … --dest-creds …`); trade-off table; my stack dev=`:<sha>` digest-pin everywhere, stage/prod retag optional convenience
- **HTTP registry + crane/skopeo reality:** TLS vs plain-HTTP endpoints, flag families (`--insecure` class), `CI_JOB_TOKEN` vs deploy token decision matrix, cross-project allowlist when the image lives elsewhere; verify on docs; no static creds in variables
- **Registry path & cleanup discipline:** `gitlab:3050/<ns>/<project>/<image>` for promoted tags; `kaniko-cache` excluded from promotion; CE project-level cleanup policies (keep last N tags / pattern `kaniko-cache-*`); registry storage math on the shared server
- **Supply-chain continuity across environments:** the image that entered prod is the one that passed Trivy/Kubescape — digest proves it; sign-the-digest story (Cosign = post-Day-10 backlog, say so, don't bolt it on); attestation adjacency
- **Immutability enforcement options:** protected tag patterns, who may push `stage-vX`/`prod-vX` tags, and why the "promote" button must not be executable by people who didn't build the image

### 2. Multi-Environment CI/CD Gates in GitLab CE — Dev → Stage → Prod
- **The canonical DAG for my apps:** `gitleaks_gate (.pre) → build (kaniko) → trivy_image (test) → kubescape_scan (test) → deploy_dev (auto) → deploy_stage (manual) → deploy_prod (manual)` — `needs:` wiring with dotenv handoff (`KANIKO_DIGEST`), no implicit ordering without `needs`, why deploy jobs come after ALL gates
- **`environment:` keyword deep dive:** `name` (dynamic per branch?), static `dev`/`stage`/`prod`, `url:` (http://<server>:<port>/ — optional in kind lab), `action: start|prepare|stop`, deployment history UI, parallel environments folder view; verify exact keys on CE docs
- **Manual gates as CE's approval model:** `when: manual` on `deploy_stage`/`deploy_prod`, `allow_failure: false` (manual job failure = pipeline red), `when: manual` is NOT a security boundary (anyone with role Maintainer can click) — honest callout: real separation needs protected environments (Premium) → CE answer = protected `main` + "Pipelines must succeed" + least-privilege GitLab roles + audit events
- **`resource_group` for deploy serialization:** `resource_group: prod` prevents two deploys racing (cancel-in-progress semantics), why you want this the moment two MRs promote in parallel; unprotected resource groups vs protected
- **Environment-scoped CI/CD variables (non-secret only):** e.g. `DEPLOY_NAMESPACE=dev`, `KUBE_CONTEXT` name, `SMOKE_URL` — scoped `environment: dev`; NEVER kubeconfigs/tokens here (Vault only); masked vs protected variables + when each applies
- **Tag-driven vs branch-driven promotion:** trunk-based single `main` → one pipeline carries image to stage/prod via manual clicks; protected tags `v*` for prod releases (Day-1 protected-tags recall); pre-release checklist before prod deploy
- **Rollback strategy:** instant redeploy of previous digest via "re-run job" on the older pipeline (history IS the runbook) vs dedicated `deploy_prod_rollback` manual job taking an explicit digest variable (`KUBE_IMAGE_DIGEST` override) — implement both, document both
- **Smoke tests & auto-rollback:** post-deploy `curl -fsS http://<svc>/health` (python-order-service has `/health`? verify; else `/`), retry with backoff, on failure → `kubectl rollout undo`/re-apply previous manifest + pipeline RED — the gate that matters when prod breaks at 3 a.m.
- **Auditability:** GitLab audit events + environment deployment history (who clicked deploy, which digest, which MR) + Vault audit log (which job read which kubeconfig) — the compliance story; retention settings on CE
- **Failure modes in the wild:** dotenv not consumed (image tag drift), manual job clicked on stale pipeline (digest mismatch — verify digest printed in job log), registry 3050 auth storm, `resource_group` deadlock from a cancelled job, "skipped" stage/prod jobs pollute environment history, rollback to digest that no longer exists (registry cleanup policy too aggressive — GC deleted the promoted image)

### 3. Same Digest → Three kind Clusters: Deploy Jobs, Manifests & Isolation (Phase 1)
- **Per-env deploy job template** (templates repo candidate or consumer-level for now — decide & justify): shared `.deploy-base` with `image: alpine/k8s:1.31.4`-style kubectl image (verify on Docker Hub; `alpine/k8s` verified existing), `environment:` + `resource_group`, Vault handshake preamble (id_token → KV `secret/data/ci/kubeconfig/<env>` → `chmod 600`), `kubectl set image` or `kubectl apply -f deploy.yaml` with digest interpolation from `KANIKO_DIGEST`
- **Manifest strategy:** plain `Deployment.yaml` with `${KANIKO_DIGEST}` templated by CI (envsubst) vs Kustomize overlays (`k8s/base/` + `k8s/overlays/{dev,stage,prod}/`) — trade-off table; for 3 envs + ArgoCD later, Kustomize wins, but apply **digest per env via overlay** (stage/prod pins, dev tracks); ConfigMap/Secret separation: config in k8s, secrets via Vault (app reads at runtime — Day 9/10 adjacency; do NOT inline secrets in manifests)
- **RBAC wiring recap (Day 6):** same `gitlab-deployer` SA per cluster; kubeconfig contexts `dev|stage|prod`; job uses `--context dev`; kubeconfig file destroyed in job end (`rm -f`, artifact exclusions); namespace scoping per env; `kubectl auth can-i create deployments` pre-flight
- **kind realities on <lab-host>:** 3 clusters on 6443/6444/6445, `apiServerAddress: 0.0.0.0` so job containers reach via `host-gateway`; containerd HTTP mirror for `gitlab:3050` (fix the stale setup-kind.sh — call it out as errata #1); `kindest/node:v1.31.4` verified exists; single-node control plane per cluster; kube config embed-certs; resource math: ~1.5–2 GB per cluster +1 GB headroom — fine on 62 GB; do NOT co-locate heavy jobs during deploy (Runner max_builds=2, global limit)
- **ImagePullSecrets — NOT needed** (containerd mirror) — call this out again; the mirror config is per-node, sandbox-to-sandbox consistent
- **Smoke test stage per env** (curl + assert + rollout status `kubectl rollout status --timeout=120s`); on dev, verbose health output; on prod, minimal + masked; failed smoke → red → auto-rollback per Section 2
- **Isolation & blast radius:** stage/prod kubeconfig leak grants ONE cluster access (not three) — repeat the union-of-permissions/no-deny-rule point; prod cluster admission hardening = Day 9 (OPA/Kubescape operator) pointer; NetworkPolicy pointer
- **Phase 1 → Phase 2 bridge (one paragraph):** Day 10 ArgoCD pull replaces `kubectl set image` with Git-driven sync; promotion becomes a PR to the `deploy/` repo bumping the digest; RBAC subjects swap (CI SA → ArgoCD SA); the digest-everything wiring you build today is exactly what ArgoCD consumes — say it once, don't expand
- **Observability adjacency:** pod logs/events retention (kind, ephemeral), Vault audit (which kubeconfig read when), GitLab environment history — the three screens you open during a 3 a.m. incident; ZAP on live dev/stage endpoint = Day 8 pointer

End the guide with:
- ASCII diagrams (promotion flow: build once → dev auto → stage/prod manual with digest handoff; deploy DAG; three clusters isolation map)
- Key Takeaways / Interview Questions at the end of EACH topic
- A "Top 5 Interview Gotchas for Day 7" section (e.g. tag-mutability trap; `resource_group` race; retag without digest pin; rollback when registry GC'd the digest; manual job ≠ approval control in CE)
- A 30–45 minute lab exercise: (1) bump template or consumer .gitlab-ci.yml with the promotion DAG (`deploy_dev` auto, `deploy_stage`/`deploy_prod` manual, dotenv handoff verified in job log), (2) fix `lab/scripts/setup-kind.sh` (3 clusters, `gitlab:3050` mirror, ports, 1 node each), create clusters + namespaces + deployer SA from Day-6 lab, (3) store the three per-env kubeconfigs in Vault KV, (4) run a pipeline: dev auto-deploys python-order-service by digest → smoke test green → stage manual click → verify → prod manual click → verify, (5) Break-It drill: push deliberately-broken tag/digest → smoke test fails → observe auto-rollback + red pipeline → restore via re-run of previous digest, (6) verify the deployment history on the three GitLab environments + Vault audit shows the kubeconfig reads

---

*Saved on 2026-12-14*
