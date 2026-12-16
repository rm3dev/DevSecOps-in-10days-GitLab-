# DevSecOps Project — Complete Discussion & Decisions Log

> **Goal:** Learn DevSecOps deeply by building an enterprise-grade, centralized GitLab CI/CD pipeline — a 10-day hands-on sprint (weekends included).

---

## 1. Learner Profile & Schedule

- **Skills:** Basic-to-intermediate Linux, Docker, Kubernetes, HashiCorp Vault; basic Git
- **Time:** 2–3 hrs/day travel (theory/reading) + 3–5 hrs/day practice (8–10 hrs on weekends)
- **Target:** 10 days (weekends give buffer for debugging/heavy setups)

---

## 2. Finalized Infrastructure (Docker Compose on VM)

All services run self-hosted on a single VM via `docker-compose`, resource-optimized for 16 GB RAM:

| Service | Details |
|---------|---------|
| **GitLab CE** | Self-hosted + built-in Container Registry enabled |
| **GitLab Runner** | Docker executor, connected to custom Docker network |
| **SonarQube + PostgreSQL** | SAST & quality gates |
| **HashiCorp Vault** | Dev mode on Day 1 → server mode on Day 6 (JWT/OIDC) |
| **Kubernetes** | 3 separate `kind` clusters (see Section 3) |

### Resource Optimizations (so nothing fails on 16 GB)
- **GitLab:** Puma workers = 2, Sidekiq concurrency = 5, Prometheus disabled → saves ~2–3 GB
- **SonarQube:** Java heap capped at 512 MB (ES + Web) → saves ~1 GB
- **Vault:** Dev mode (lightweight) initially
- **Runner:** Concurrency limited to 1–2 jobs
- **All services:** Hard `mem_limit` in docker-compose
- **VM:** 4–8 GB swap as safety buffer
- **Estimated total:** ~11 GB → comfortable headroom ✅

---

## 3. Kubernetes Architecture — 3 Separate Clusters (Option B)

| Cluster | Nodes | API Port | Purpose |
|---------|-------|----------|---------|
| **dev** | 1 control-plane + 2 workers | :6443 | Auto-deploy, ZAP scans |
| **stage** | 1 control-plane + 2 workers | :6444 | Manual gate, pre-prod checks |
| **prod** | 1 control-plane + 2 workers | :6445 | Manual gate, protected |

- **9 nodes total** ≈ 3 GB RAM
- **RBAC per cluster** — each pipeline can only touch its own cluster (stronger isolation than namespaces)
- **3 kubeconfigs** (one per cluster) → stored in Vault (Day 6)
- **Registry mirror** configured for all 3 clusters (kind → GitLab registry on host)
- **Kubescape Operator + Falco + ArgoCD** installed in all 3 clusters (Day 9–10)

---

## 4. GitLab Repository Structure

```text
🏢 Root-Group (DevSecOps-Platform)
 ├── 📁 central-ci-templates (Repo — shared modular pipeline templates)
 ├── 📁 project-alpha (Subgroup)
 │    ├── 📦 python-order-service (Python FastAPI + pytest + k8s manifests)
 │    └── 📦 java-payment-service (Java Spring Boot + Maven + k8s manifests)
 └── 📁 project-beta (Subgroup)
      └── 📦 python-auth-service
```

- Microservice `.gitlab-ci.yml` files stay thin (10–20 lines) using `include:project` → central templates
- Advanced CI features: `include`, `extends`, `!reference`, `rules`, `changes`, artifacts, caching, DAG (`needs:`)

---

## 5. Branching & Image Promotion (Trunk-Based)

**"Build Once, Deploy Anywhere"** — single `main` branch, short-lived feature branches.

1. **Feature Branch / MR:** Gitleaks → unit tests → SonarQube → Trivy (SCA) → Kubescape (YAML scan). No build/deploy.
2. **`main` branch:**
   - **Dev:** Build image once → Trivy scan → push to `/dev` registry → auto-deploy to dev cluster → Kubescape live scan → OWASP ZAP DAST
   - **Stage (manual gate):** Re-tag verified image to `/stage` registry → deploy to stage cluster
   - **Prod (manual gate):** Re-tag verified image to `/prod` registry → deploy to prod cluster
- **Registry format:** `registry.<domain>/<group>/<project>/<service>/<env>:<tag>`

---

## 6. Build Strategy — FINAL DECISION ✅

**Multi-stage Dockerfile + Kaniko + `--cache` layer caching**

- **Multi-stage Dockerfile:** Build stage (Maven/Pip) + clean runtime stage (no build tools in final image)
- **Kaniko:** Rootless, daemonless, no privileged mode — most secure option (chosen over Docker Socket ❌ and DinD ⚠️)
- **Layer caching:** `--cache=true --cache-repo=gitlab:5050/kaniko-cache` → dependency layers stored in registry, shared across all runners (better than volumes)
- **Golden rule:** `COPY pom.xml` / `requirements.txt` + dependency install **before** `COPY src` → maximum cache hits

### Why not the other methods?
- **Docker Socket:** ❌ Job gets root access to host daemon — security risk
- **DinD:** ⚠️ Needs privileged mode, slower, networking headaches
- **Build outside Docker:** Faster at scale, but multi-stage is the industry-standard pattern and best for learning

---

## 7. 360° DevSecOps Stack (Code → Runtime)

| # | Phase | Tool | Purpose |
|---|-------|------|---------|
| 1 | Secrets | **HashiCorp Vault** | Dynamic secrets via OIDC/JWT — zero static secrets in GitLab |
| 2 | Pre-build | **Gitleaks** | Secret detection in Git history |
| 3 | SAST | **SonarQube** | Code quality, bugs, vulnerabilities + Quality Gate |
| 4 | SCA & Image | **Trivy** | Dependency + Docker image CVE scanning |
| 5 | IaC & K8s | **Kubescape** | Pre-deploy YAML scan + in-cluster operator (dual mode) |
| 6 | Access | **K8s RBAC** | Least-privilege per cluster |
| 7 | DAST | **OWASP ZAP** | Live API/web attack simulation post-deploy |
| 8 | Runtime | **Falco** | Real-time intrusion detection in pods |
| 9 | GitOps | **ArgoCD** | Pull-based sync (Phase 2) |

---

## 8. Deployment Evolution

- **Phase 1:** Push-based — `kubectl` + `kubeconfig` with namespace/cluster-scoped K8s RBAC (ServiceAccounts, Roles, RoleBindings)
- **Phase 2:** Pull-based GitOps — ArgoCD syncs manifests automatically

---

## 9. 10-Day Roadmap

| Day | 🚌 Travel Reading (2–3 hrs) | 💻 Hands-On Lab (3–5 hrs) |
|-----|------------------------------|----------------------------|
| **1** | Git for CI/CD + GitLab/Runner internals + Docker networking traps | Docker Compose infra (GitLab, Runner, SonarQube, Vault) + 3 kind clusters + Git MR workflow |
| **2** | GitLab CI core (stages, jobs, variables, artifacts, caching) | Groups/Subgroups + Python & Java apps + first pipelines |
| **3** | Modular pipelines (`include`, `extends`, `rules`, `needs`) | Central CI templates repo + connect apps |
| **4** | Shift-left security (Gitleaks, SonarQube gates) | Integrate Gitleaks + SonarQube, test failures |
| **5** | Container security (Kaniko, Trivy, Kubescape YAML) | Multi-stage builds + Trivy + Kubescape scans |
| **6** | Zero-trust (Vault JWT/OIDC) + K8s RBAC | kind clusters, RBAC kubeconfigs, Vault JWT integration |
| **7** | Image promotion & multi-env gates | Dev → Stage → Prod promotion pipeline |
| **8** | DAST (OWASP ZAP) | ZAP scans against live dev/stage services |
| **9** | Runtime security (Falco, eBPF, Kubescape Operator) | Install in all clusters + simulate attacks |
| **10** | GitOps (ArgoCD) | Migrate all clusters from kubectl to ArgoCD |

---

## 10. Interaction Rules

- Keep responses **concise and structured** (no walls of text)
- **"Day X Reading"** → deep, offline-friendly study guide (architecture, ASCII diagrams, pitfalls)
- **"Day X Lab"** → exact step-by-step commands, configs, verification steps + "Break It to Learn It" exercise
- **Error pasted** → root-cause diagnosis + exact fix
- **Discuss first, build later** — no files/code until explicitly asked

---

## 11. Key Decisions Log

| # | Decision | Choice |
|---|----------|--------|
| 1 | Registry | GitLab built-in (zero extra setup, native `CI_JOB_TOKEN`) |
| 2 | Secrets | HashiCorp Vault with JWT/OIDC (no static secrets) |
| 3 | Branching | Trunk-based (Example B) — build once, promote everywhere |
| 4 | K8s layout | **3 separate clusters** (dev/stage/prod), 3 nodes each (3+3+3) |
| 5 | Deployment | Phase 1: kubectl + RBAC → Phase 2: ArgoCD |
| 6 | Image builds | **Multi-stage Dockerfile + Kaniko + `--cache`** (final) |
| 7 | Languages | Python + Java (Maven) |
| 8 | Timeline | 10-day target, weekends as buffer |
| 9 | NodePort (kind host mapping for smoke/DAST) | **31081 dev / 31082 stage / 31083 prod** (decided 2026-12-15). Matches the Day-7 Lab plan authored against `:31081`; retires 30080 (Day-8 reading body — kept verbatim, errata flags it). One kind-cluster recreate sets all three `extraPortMappings` entries upfront — avoids a second recreate for stage/prod. 3000=GitLab, 3050=registry, 3100=SonarQube, 3200=Vault stay reserved for the Compose stack |
| 10 | Vault image for Day-6 Lab + Compose refresh | **`hashicorp/vault:2.2.2`** (decided 2026-12-15; Hub verified 2026-12-15 — `2.2.2` built 2026-11-12 = current `2.2`/`latest`; `1.20.3` stale, built 2025-08-28 → NOT for new lab). If runner-side Hub pull fails: **mirror `2.2.2` into intranet `:3050`** (`docker pull hashicorp/vault:2.2.2 && docker tag …/2.2.2 <gw>:3050/hashicorp/vault:2.2.2 && docker push …`) — never "fall back" to 1.x. `compose refresh pending Day-6 Lab start: `lab/docker-compose.yml` currently pins **`hashicorp/vault:latest`** (verified 2026-12-15) — change to `:2.2.2` there, `docker compose pull vault && docker compose up -d vault`, then `vault version` must report 2.2.2 |

---

*Last updated: 2026-12-15*
