# 📝 Prompt Used — Day 6 Reading

> Saved for reference. For the Day 6 commute guide: zero-trust secrets — HashiCorp Vault (dev → server mode, JWT/OIDC) + Kubernetes RBAC.
> Written after Day 1–5 are DONE in the hands-on lab: 4 green services live on intranet GitLab CE, central `central-ci-templates` v1.1.0 (Kaniko/Trivy/Kubescape pending Day-5 lab), SonarQube gate proven (exit 3), Runner on `devsecops-net` with host-gateway for gitlab.
> Port note: Vault **:3200** (intranet), GitLab **:3000**, Registry **:3050** — prompt must never reference 5050/8080 or raw IPs.

---

Act as a Senior DevSecOps Architect. Write a comprehensive, deep-dive study guide for my 2–3 hour commute. I've completed Day 1 (Git internals, GitLab Omnibus, Runner executors, Docker networking), Day 2 (CI/CD core), Day 3 (`include`/`extends`/`!reference`, DAG, central templates v1.0.0→v1.1.0), Day 4 (Gitleaks hard gate + SonarQube CE quality gates; report-only → gate rollout), Day 5 (Kaniko daemonless builds + Trivy + Kubescape pre-deploy scan). Don't re-explain those — only reference where needed. Focus on internal architecture, workflows, ASCII diagrams, configuration examples, and real-world production pitfalls.

Language: Hinglish + technical English, easily understandable. Use tables for comparisons.

**Accuracy guardrails (important — do not violate):**
- Pin every image/tool to a specific version (e.g. `hashicorp/vault:1.x.y` — verify current stable on docs and pin it). NEVER `:latest`. My compose currently runs `hashicorp/vault:latest` in DEV mode — call that out as an errata, don't copy it.
- Vault internals (listener config keys, storage backends, unseal flow, JWT/OIDC backend keys, KV v2 paths, policy syntax) — verify against CURRENT Vault docs for the pinned version; do not invent `oidc_discovery_url` vs `jwt_validation_pubkeys` semantics. If unsure, write "verify on docs".
- **GitLab ↔ Vault handshake reality:** GitLab CE issues CI/CD `id_tokens` (OIDC JWT). Vault JWT auth validates against GitLab's JWKS. My GitLab is **intranet HTTP** (`http://gitlab:3000`) — standard `https://…/.well-known/jwks.json` discovery assumes TLS. Explain honestly: options are (a) `jwt_validation_pubkeys` with the PEM (works without TLS discovery), (b) `oidc_discovery_ca_pem`, (c) moving GitLab to HTTPS — mark each with exact key names as "verify on docs". Do NOT hand-wave this; it is THE Day-6 trap.
- GitLab CE has **no native Vault UI integration** (that's a paid/agent story) — job talks to Vault via `vault` CLI or raw API with `id_token`. Never claim a toggle exists.
- kind cluster API ports and `apiServerAddress: 0.0.0.0` + `host-gateway` mapping for Runner job containers — verify `kind` config schema on current kind docs; my stale example shows port 5050 for the registry mirror (wrong — registry is **3050**); correct it explicitly.
- Kubernetes SA tokens: `kubectl create token` (TokenRequest API, bounded, audience-scoped) vs legacy Secret-mounted tokens — never recommend legacy tokens. Verify flag names on docs.
- Distinguish CE vs paid everywhere. 3 kind clusters × 3 nodes on a 16GB VM shared with GitLab+SonarQube+Vault is tight — include an honest resource-budget reality check (may reduce to 1 control-plane node per cluster for the lab), and say so.
- If a feature/version/tier detail can't be verified, write "verify on docs" instead of guessing.

Context (do NOT contradict these — they are my final decisions):
- Self-hosted GitLab CE (16GB VM, tuned), intranet-only; ports: GitLab web **3000**, SSH **3001**, Registry **3050**, SonarQube **3100**, Vault **3200**; `/etc/hosts` maps `gitlab` → server. Vault currently in **dev mode** (`dev-root-token`, in-memory, known root token — insecure by design, to be replaced Day 6)
- Runner: Docker executor on `devsecops-net`; job containers resolve `gitlab`/`sonarqube`/`vault` via Docker DNS; extra_hosts pins `gitlab` to host-gateway
- 3 kind clusters planned (dev/stage/prod), namespaces dev/stage/prod + security + argocd; **Day 6** = kubeconfigs + RBAC only — no promotion logic (Day 7), no GitOps (Day 10)
- Deployment evolution: **Phase 1 (this week) = kubectl + scoped RBAC (push); Phase 2 (Day 10) = ArgoCD pull** — write why Phase 1 is a stepping stone, not the final state
- K8s layout decision: **3 separate clusters** (isolation > namespaces), RBAC per cluster, **3 kubeconfigs** stored in Vault (not in Git, not in CI variables)
- Registry mirror needed in kind containerd for `gitlab:3050` images (HTTP endpoint, `insecure`/HTTP mirror config — verify exact containerd config key for current kind)
- Apps: Python FastAPI (UID 10001, port 8080), Java Spring Boot (temurin-17), Go stdlib (FROM scratch). Day 5 builds/scans images; Day 6/7 deploy them via kubectl
- CI/CD auth decision: **zero static secrets in GitLab** — GitLab job `id_token` → Vault JWT auth → short-lived Vault token → read KV v2 → kubectl with scoped kubeconfig. `CI_JOB_TOKEN` is for registry only — do NOT mix concerns

Cover these 3 topics in detail:

### 1. Vault — From Dev Mode to Server Mode (Zero-Trust Foundations)
- **Dev vs Server mode, honestly:** what dev mode actually is (in-memory storage, fixed known root token, no unseal, no audit) and every single thing that breaks the moment real secrets enter it; Shamir unseal key custody model (split, distributed, 3-of-5 style), `vault operator init` walkthrough, root-token revocation after init (the step everyone skips and regrets)
- **Server mode architecture for MY lab:** single node on the same 16GB VM, `file` storage vs integrated raft (why raft even for 1 node — snapshots), `listener tcp tls_disable=true` for intranet HTTP lab vs when TLS becomes mandatory (the moment a second trust boundary appears), `disable_mlock` vs `IPC_LOCK` cap_add trade-off on docker-compose, resource budget alongside GitLab+SonarQube
- **KV v2 deep dive:** mount (`secret/`), path model (`secret/data/<group>/<app>/…`), versioning + soft delete semantics, metadata API (CAS/versions), `kv get -format=json` vs raw API, why KV v2 over generic secrets engine, policy pathing for KV v2 (the `data/` vs `metadata/` prefix trap — everyone hits it)
- **Policies (path-based ACL):** `path "secret/data/apps/*" { capabilities = ["read", "list"] }` anatomy; deny-by-default; policy for `auth/token/lookup-self`; test with `vault policy read` + `vault token capabilities`; naming convention (`apps-readonly`, `ci-deploy`, `admin`)
- **Auth methods overview:** JWT/OIDC (for GitLab CI) vs AppRole (for machines without OIDC) vs Kubernetes auth (for pods — Day 9 adjacency) — decision matrix for MY context; userpass/cert auth explicitly rejected for CI
- **Tokens & lifecycle:** token TTLs, renewable vs non-renewable, orphan/child tokens, `vault token renew`, lease revocation (`vault lease revoke`), token accessor for audit trail without token value; audit device (file audit log) — what it captures, where it lives, its limits on dev-like setups
- **Operational reality:** unseal automation vs manual (auto-unseal needs cloud KMS/HSM — out of scope, say so), DR/backup (`vault operator raft snapshot`), audit log redaction, the 3 a.m. "sealed Vault" runbook one-liner set
- **Migration plan:** dev (`dev-root-token`) → server mode: what actually moves (nothing secret — dev held none), config diff in compose, verification gates (`vault status`, seal test, policy test) — the Day-6 Lab will execute this

### 2. GitLab CI → Vault Zero-Trust Handshake (JWT/OIDC Deep Dive)
- **Why JWT beats static tokens:** threat model — a leaked `VAULT_TOKEN` in a job variable lives forever vs `id_token` lives for job lifetime, audience-bound, single-issuer, cryptographically verifiable; the "no secrets in variables" principle end-to-end
- **GitLab side:** `id_tokens:` block in `.gitlab-ci.yml` (`aud: vault` / custom audience), JWT claims anatomy (`iss`, `aud`, `sub`, `project_path`, `ref`, `ref_protected`, `ref_type`, `job_id`, `user_*` claims) — verify exact claim names on CE docs; which claims to `bound_claims` for least privilege (e.g. `project_path` = `devsecops-platform/project-alpha/python-order-service` + `ref_protected=true`)
- **Vault side:** `auth/jwt` mount, role `ci-gitlab` with `bound_issuer`, `bound_audiences`, `bound_claims`, `claim_mappings`, `ttl`; the JWKS problem on **intranet HTTP** (Section: accuracy guardrails) — PEM pubkey path vs discovery CA path vs HTTPS migration, with exact config keys flagged "verify on docs"
- **The full handshake sequence diagram:** Runner job → `id_token` minted by GitLab (what signs it — GitLab instance key) → Vault validates signature (JWKS/pubkey) + iss + aud + claims → Vault issues short-lived token (e.g. 15 min) with policy `ci-deploy` → job `curl`s KV for kubeconfig → `kubectl --kubeconfig` → done → token expires
- **Failure modes in the wild:** `audience` mismatch (job mints aud X, role bound to aud Y), `ref_protected=false` (pipeline ran on unprotected branch → role denies), clock skew (JWT `exp`/`nbf`), JWKS rotation breaking mid-job, Vault sealed mid-deploy, `bound_claims` typo silently matching nothing (Vault error "claim not found" vs "no match"), HTTP discovery failing with TLS error when `https://` is used against `http://gitlab`
- **Secret hygiene in the job:** `vault kv get -format=json` piped into `mask`, never `echo` secrets, `VAULT_TOKEN` lifetime ≤ job, mask stdout, artifact exclusions (never ship kubeconfig as artifact), `CI_JOB_JWT` deprecated history (do not use)
- **Auditability:** Vault audit log shows `auth.token` per job_id → "which deploy used which secret at what time" — the compliance story CE users usually fake; audit log shipping is Day-6/9 adjacency
- **Policy-as-code:** Vault policy files live in the templates repo? (decide & justify: yes for review, content is non-secret) — same semver/MR discipline as CI templates

### 3. Kubernetes RBAC — Least-Privilege Access per Cluster
- **RBAC primer refresher (fast):** subjects (User vs Group vs ServiceAccount), Role vs ClusterRole (namespace-scoped vs cluster-scoped), RoleBinding vs ClusterRoleBinding, the union-of-permissions model (no deny rules — restrictions are by omission)
- **The deployer ServiceAccount design for MY lab:** per cluster `gitlab-deployer` SA in the target namespace? NO — decision point: one SA per cluster bound in each env namespace vs per-env SAs; recommend per-cluster SA + per-namespace RoleBinding; Roles: verbs (`get,list,watch,create,update,patch,delete`) on `apps/deployments`, `core/pods`, `core/services`, `core/configmaps`, RBAC for ingress; **NOT** `secrets` (get/list) unless unavoidable — call out the blast radius; `delete` decision; forbidden verbs to never grant CI (escalate, bind, impersonate, wildcard `*`)
- **kubeconfig anatomy for automation:** `cluster.certificate-authority-data` + `--embed-certs`, user `client-certificate-data` vs token-based, `contexts` per cluster (`dev`/`stage`/`prod`), file permissions (0600), never commit; generation via `kubectl config set-credentials` + `kubectl config set-context`; single-file-per-cluster layout for Vault KV (`secret/data/ci/kubeconfig/dev` etc.)
- **Token strategy:** `kubectl create token gitlab-deployer --duration=1h --audience=…` (TokenRequest API, bounded, audience-aware) vs kubeconfig-with-long-lived-SA-token (legacy, never) — store short-lived? For CI, the Vault KV stores the kubeconfig WITH a TTL'd token? Reality: kubectl in job regenerates `kubectl create token` needs cluster-admin-ish exec perms — simplest robust: SA token with long TTL in Vault + RBAC scoping it tightly (document trade-off honestly), or exec-plugin pattern; verify on docs what's cleanest for kind
- **Namespace & cluster isolation model:** why 3 clusters > 1 cluster with 3 namespaces (blast radius, kubeconfig leak = whole cluster in Phase 1), namespace labels (`env=dev`), ResourceQuota pointer (admission = Day 9 adjacency), NetworkPolicy pointer (Day 9)
- **RBAC debugging cheat-sheet:** `kubectl auth can-i create deployments --as=system:serviceaccount:<ns>:gitlab-deployer -n dev`, `kubectl get rolebindings -o wide`, `kubectl describe role`, audit annotations, `kubectl auth reconcile`
- **kind-cluster specifics:** 3 clusters with distinct API ports (suggest 6443/6444/6445), `apiServerAddress: 0.0.0.0` for host-reachability, HTTP registry mirror for `gitlab:3050` in containerd (verify `containerdConfigPatches` key), imagePullSecret lesson (mirror avoids per-pod secrets), node count reality check for 16GB VM
- **Phase 1 → Phase 2 bridge:** what changes for ArgoCD (pull, its own SA + RBAC, Vault usage shifts to app secrets only) — one paragraph only; RBAC fundamentals carry over

End the guide with:
- ASCII diagrams where valuable (Vault server architecture single-node; CI→Vault→K8s handshake sequence; RBAC binding diagram per cluster)
- "Key Takeaways / Interview Questions" at the end of EACH topic
- A final "Top 5 Interview Gotchas for Day 6" section
- A 30–45 minute lab exercise: (1) switch Vault dev → server mode (compose change + init/unseal, capture root-token hand-off and seal it away), (2) KV v2 mount + `ci-deploy` policy + 2 test tokens, verify allow/deny, (3) create ONE kind cluster (start 1-node, budget check) + `gitlab-deployer` SA/Role/RoleBinding + scoped kubeconfig → Vault KV, (4) GitLab CI job that does the JWT→Vault→kubectl handshake ending in `kubectl auth can-i`/`--dry-run=server apply` against the dev namespace — and a deliberate deny showing the RBAC boundary, (5) verify audit log captured the handshake

---

*Saved on 2026-12-13*
