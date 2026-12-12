# 📝 Prompt Used — Day 5 Reading

> Saved for reference. For the Day 5 commute guide: container/supply-chain security — Kaniko (multi-stage builds + cache), Trivy (SCA + image CVEs), Kubescape (K8s YAML/IaC scan).
> Written after Day 1–3 are DONE in the hands-on lab (not just read): 4 green services live on intranet GitLab (Python vendored-offline, Java/Maven, Go stdlib), central `central-ci-templates` v1.0.0 pinned, Runner proven on shared server with egress filtering.
> Port note: registry is on **:3050** (intranet), not 5050. Kaniko ignores docker daemon config — flags must be explicit.

---

Act as a Senior DevSecOps Architect. Write a comprehensive, deep-dive study guide for my 2–3 hour commute. I've completed Day 1 (Git internals, GitLab Omnibus, Runner executors, Docker networking), Day 2 (CI/CD core, groups/subgroups, first pipelines) and Day 3 (`include`/`extends`/`!reference`, DAG orchestration, central `central-ci-templates` repo — pinned semver), Day 4 (Gitleaks hard gate + SonarQube CE quality gate; report-only → gate rollout). Don't re-explain those — only reference where needed. Focus on internal architecture, workflows, ASCII diagrams, configuration examples, and real-world production pitfalls.

Language: Hinglish + technical English, easily understandable. Use tables for comparisons.

**Accuracy guardrails (important — do not violate):**
- Do NOT invent CVE IDs, vulnerability counts, or breach statistics.
- Pin every tool image to a specific version (e.g. `gcr.io/kaniko-project/executor:v1.23.2-debug` style — writer must verify current stable tag on docs and pin it). NEVER `:latest`.
- Kaniko flags are version-specific: `--snapshot-mode`, `--use-new-run`, `--insecure` / `--insecure-registry` — verify each against the pinned docs; never recommend flags "from memory".
- **Kaniko ignores `/etc/docker/daemon.json`** (`insecure-registries`) — the Docker daemon is not in the build path. Insecure/HTTP registries need Kaniko-side flags (and the destination URL must match). Verify exact flag for the pinned version; do not claim daemon.json suffices.
- Trivy vulnerability DB comes from a separate infra (ghcr.io by default) — on egress-filtered networks it needs explicit mirror config (`TRIVY_DB_REPOSITORY`) or a cached DB; say "verify reachability / mirror" instead of assuming. Do NOT invent the variable name — check current docs.
- Distinguish verified CE/free behavior from paid tiers everywhere (e.g. GitLab CE has no native SARIF display of Kubescape findings).
- **GitLab built-in registry constraint:** repository paths must start with `<namespace>/<project>` (e.g. `gitlab:3050/devsecops-platform/project-alpha/java-payment-service`) — a standalone name like `apps/foo` will be rejected. Verify exact rule for CE built-in registry; write "verify on docs" if unsure.
- If a feature/version/tier detail can't be verified, write "verify on docs" instead of guessing.

Context (do NOT contradict these — they are my final decisions):
- Self-hosted GitLab CE (16GB VM, tuned) + built-in Container Registry, intranet-only, ports: GitLab web **3000**, SSH **3001**, Registry **3050**, SonarQube **3100**, Vault **3200**; `/etc/hosts` maps `gitlab` → server
- Runner: Docker executor on `devsecops-net` (user-defined network, Docker DNS; job containers reach host via `gitlab:host-gateway` extra_hosts)
- Shared server with **egress filtering**: pypi.org blocked from job containers (TLS handshake timeout) — Python deps are **vendored** (`vendor/` wheels, `pip install --no-index --find-links=vendor`); Docker Hub pulls work; Maven Central works; ghcr.io reachability unknown — flag it
- **Build strategy (FINAL): multi-stage Dockerfile + `gcr.io/kaniko-project/executor` + `--cache=true --cache-repo=…`** — daemonless, rootless, NOT docker-socket, NOT DinD
- **Trunk-based**, single `main`; **Build Once, Promote Anywhere** — dev builds once, stage/prod = re-tag of the same digest, never rebuild
- Central templates repo `DevSecOps-Platform/central-ci-templates` v1.0.0 (semver; consumers pin `ref: v1.0.0`); Day 3 reserved `templates/kaniko-push.yml`, `templates/trivy.yml`, `templates/kubescape.yml` — Day 5 fills them
- 3 kind clusters planned (dev/stage/prod) — Day 6/7; NOT in Day 5 scope (Day 5 = build + scan only, no deploy)
- Apps: Python (FastAPI, pytest), Java (Spring Boot, Maven + JUnit), **Go (stdlib, static binary, `FROM scratch` Dockerfile — new addition)**
- Existing app Dockerfiles: Python multi-stage (wheels vendored → build works fully offline); Java Maven-builder multi-stage (build hits Maven Central — reachable); Go `FROM scratch`
- Day 5 Lab preview: wire Kaniko build + Trivy scan for ONE app end-to-end, deliberately fail a gate (HIGH CVE or kubescape threshold), then integrate all three apps
- CI/CD variables: `CI_JOB_TOKEN` exists for in-job registry auth (username `gitlab-ci-token`) — verify exact env-var names on CE docs; prefer them over PATs in jobs
- Kaniko cache: `--cache-repo=gitlab:3050/…/kaniko-cache` (same-registry cache repo, shared across runners) vs layer-content hashing, cache-from Dockerfile `--cache-from` style arguments — verify current flag set

Cover these 3 topics in detail:

### 1. Kaniko — Daemonless Image Builds Deep Dive
- **What Kaniko is and isn't:** Go binary, builds inside Userspace snapshot of the rootfs (no docker daemon), runs as container as **rootless-ish (RUID process despite needing --snapshot-mode variants)**, why it beats docker-socket (host-root RCE) and DinD (privileged mode) — the security argument that won the decision
- **Architecture & flow:** Kaniko executor image structure (executor, warmer for cache), how a Dockerfile is parsed into build "files snapshots", layer detection via content hashing, `--destination` push semantics, provenance/attestation hooks (SLSA-lite) — don't overclaim, mark anything "verify on docs"
- **Multi-stage deep dive with OUR three Dockerfiles:** Python (`pip install --no-index --find-links=vendor` in builder stage — offline build!), Java (Maven Central download in builder — reachable, but slow first build ~10+ min; cache strategy mandatory), Go (`CGO_ENABLED=0 go build` → `FROM scratch`, ~5–15 MB final, statically linked — attack-surface lesson vs distroless debate)
- **Registry auth patterns:** `CI_JOB_TOKEN` + `gitlab-ci-token` (CE built-in registry, zero secrets) vs `DOCKER_AUTH_CONFIG` blob for external registries; credential lifecycle (token scoped to job lifetime), what happens on expired job token; when you must paste a PAT/deploy-token instead (cross-project pushes) and why that's a smell
- **Layer caching done right:** `--cache=true --cache-repo=<registry>/kaniko-cache` mechanics (where cache blobs live, content-addressed, shared across runners), ordering COPY deps → install → COPY src (the 10x difference), `--cache-ttl`, failure modes of cache corruption, when to nuke the cache repo
- **CI job design (production-grade):** ready-to-run template (`kaniko_build`), `needs:` placement in the DAG (after unit tests, before scan), digest capture (`--digest-file`), job artifacts for the digest report (digest pinning for Day 7 promotion), `tags`/runner placement, MR pipelines must NOT push (rules: target branch only)
- **Registry namespace caveat (CE built-in):** push path must match `namespace/project` prefix; multi-image-per-repo layout (`/<service>/<env>`), registry cleanup policy, the `:latest`-vs-digest cardinality trap

### 2. Trivy — Dependency, Filesystem, Config & Image Scanning
- **What Trivy is:** Go binary (aquasecurity), single-shot scanner with multiple modes; where the vulnerability DB comes from (builds from NVD/Debian/Red Hat advisories into a fan-out DB, updated multiple times/day) and the DB delivery problem on filtered networks (verify `TRIVY_DB_REPOSITORY` mirror options — do NOT invent)
- **Scan modes and when to use each:**
  - `fs` — source tree scan (lockfiles: requirements.txt-vendored-wheels case? explain vendoring doesn't hide what's in it — Trivy parses wheels), `image` — built artifact CVEs (OS + language packages), `config` — IaC/misconfig (Dockerfile! k8s yaml, compose), `repo` (remote) — not needed in CI
- **CI job design:** three jobs or one? (`trivy_deps` on `fs` in MR, `trivy_image` on the built image post-kaniko, `trivy_config` on Dockerfile — which run where), `--exit-code 1` semantics, `--severity HIGH,CRITICAL`, `--ignore-unfixed` rationale (reduce noise; trade-off: silent on unpatchable-but-known issues), `--format json`/`table`/`sarif`, artifacts of the report (CE won't render SARIF — parse it only as evidence)
- **The gate policy (Day 3/4 follow-through):** report-only (`allow_failure: true`) → `.trivyignore` baseline → hard gate (`allow_failure: false`) — and **why `--ignore-unfixed` silently becomes the norm** (every green is hollow if everything is allowed)
- **Noise triage workflow:** triaging a real HIGH/CRITICAL: (1) is it reachable (runtime vs test dep vs build dep)?, (2) exploit known-in-wild?, (3) fixed version available? → bump, (4) unreachable/unfixed → `.trivyignore` with **expiry + ticket reference** (never bare ignore), weekly review, count tracked; anchors: CWE/CVE/GHSA links, NOT invented numbers
- **False positives & suppression discipline:** `.trivyignore` format (CVE IDs, one per line, comments), path-level ignores vs global, don't suppress whole package families; a suppression must carry owner + expiry + reason — same policy DNA as Day 4 allowlists

### 3. Kubescape — K8s Manifest (IaC) Security Pre-Deploy
- **What it is:** OSS (ARMO) scanner for Kubernetes manifests/helm/kustomize/dockerfiles against frameworks: **NSA-CISA, MITRE ATT&CK, CIS Kubernetes Benchmarks, SOC2, PCI** (verify current framework list); scans YAML — catches what review misses: privileged containers, hostPath mounts, missing resource limits, emptyDir, `privileged: true`, wildcard RBAC
- **How it works:** parsing manifests (or `helm template` off output) → control matching (e-g automatic controls, ~200 controls), scoring per manifest + overall; severity mapping; `--fail-threshold` exit code semantics (whole-run score vs per-severity) — verify exact flags on docs
- **CI job design for OUR manifests:** where the k8s/ dir will live (Day 6/7 adds `k8s/`); Day 5 job shape: `kubescape scan --fail-threshold <N>` on the manifest dir (or `--exceptions` with ticket refs), `needs:` placement (parallel to builds, `needs: []` — pure repo scan), artifacts of the JSON report, `allow_failure` roll-out mirroring Trivy
- **Findings people actually get wrong:** `allowPrivilegeEscalation: false` vs `privileged: true` confusion; `readOnlyRootFilesystem`; `runAsNonRoot` vs UID 10001 pattern from our Dockerfiles; missing PodDisruptionBudget / NetworkPolicy noise vs signal; `kubescape` vs `conftest`/`opa`/`checkov` positioning (Kubescape = K8s-first, frameworks baked in; OPA/conftest = custom policy engine — when to add that later)
- **Kubescape Operator boundary (do NOT blur):** Day 9 = in-cluster operator watching live pods; Day 5 = pre-deploy YAML scan only — same tool, different phase, different failure modes; write this distinction explicitly
- **Integration into DAG & gates:** template (`kubescape_scan`) with `needs: []`, `allow_failure: true` initially; the "gate on NEW violates, baseline known ones" policy; what to do when a finding is a false positive (control-ID exceptions file — verify exact mechanism on docs)

End the guide with:
- ASCII diagrams where valuable (build→scan→push DAG with Kaniko; Trivy modes decision tree; Kubescape finding→exception flow)
- "Key Takeaways / Interview Questions" at the end of EACH topic
- A final "Top 5 Interview Gotchas for Day 5" section
- A 30–45 minute lab exercise: (1) pick ONE app, build it with Kaniko to `gitlab:3050` and note the digest, (2) Trivy-scan the built image — expect a real HIGH or CRITICAL (Debian base!), triage it honestly (bump base image tag vs ignore-unfixed vs .trivyignore+ticket), (3) write a deliberately-failing k8s YAML (privileged container), watch Kubescape flag it, add an expiring exception with ticket ref, (4) flip `allow_failure` and prove the build now blocks — then restore

---

*Saved on 2026-12-12*
