# 📝 Prompt Used — Day 4 Reading

> Saved for reference. For the Day 4 commute guide: shift-left security — Gitleaks + SonarQube.
> Adapted from the Day 3 prompt style. Accuracy guardrails included (lesson from Day 2/3 errata).

---

Act as a Senior DevSecOps Architect. Write a comprehensive, deep-dive study guide for my 2–3 hour commute. I've completed Day 1 (Git internals, GitLab Omnibus, Runner executors, Docker networking), Day 2 (CI/CD core, groups/subgroups, first real pipelines, artifacts vs cache, variable precedence) and Day 3 (`include`/`extends`/`!reference`, DAG orchestration, central `platform/ci-templates` repo), so skip the basics — only reference them where needed. Focus on internal architecture, workflows, ASCII diagrams, configuration examples, and real-world production pitfalls.

Language: Hinglish + technical English, easily understandable. Use tables for comparisons.

**Accuracy guardrails (important — do not violate):**
- Do NOT invent statistics, breach counts, CVE numbers, or report names.
- Pin every tool image to a specific version (e.g. `zricethresearch/gitleaks:v8.18.4`) — never `:latest`.
- If a feature name/version/tier detail can't be verified, write "verify on docs" instead of guessing.
- Distinguish clearly: **SonarQube Community Edition (CE) — free** vs **Developer/Enterprise Edition** (branch analysis, MR decoration, taint analysis = paid). CE reality must drive the design (no native MR decoration; gate via pipeline).

Context (do NOT contradict these — they are my final decisions):
- Self-hosted GitLab CE (16GB VM, tuned) + built-in Container Registry
- SonarQube Community + PostgreSQL already in docker-compose (heap capped 512MB each, ports 9000, network `devsecops-net`, admin/admin first login)
- GitLab Runner with Docker executor on `devsecops-net`
- Trunk-Based Development, "Build Once, Promote Anywhere"
- Kaniko + multi-stage Dockerfiles + `--cache` for builds
- Central shared pipeline templates: `platform/ci-templates` (`include: project:` + semver tag pinning); Day 3 staged `templates/gitleaks.yml` + `templates/sonarqube.yml` — Day 4 fills those templates with real content
- Scanner rollout policy (Day 3): Gitleaks = hard gate from day 1 (`needs: []`, stage `.pre`); Trivy/SonarQube = `allow_failure: true` (report-only) → baseline → hard gate later
- 3 kind clusters planned (dev/stage/prod), Vault JWT/OIDC later, full 360° stack
- Apps: Python (FastAPI, pytest + pytest-cov) and Java (Spring Boot, Maven + Jacoco)
- GitLab CE reality: advanced MR approval rules = Premium; CE relies on protected branches + "Pipelines must succeed" + manual jobs
- Day 4 Lab preview: integrate Gitleaks + SonarQube into the apps, test real failures

Cover these 3 topics in detail:

### 1. Gitleaks — Secret Detection Deep Dive
- **How Gitleaks actually works:** Go binary, regex + Shannon-entropy heuristics, walks full git history (`git log`/rev-list semantics), commit blame attribution; difference between working-tree scan (`--no-git`) and history scan; what `--log-opts` scopes a scan to a commit range
- **Configuration (`.gitleaks.toml`):** built-in default rules vs custom rules (regex + keywords + entropy threshold), `[allowlist]` (paths, regexes, commits, stopwords), `useDefault = true` via `[extend]`, per-repo config vs org config
- **CI job design (production-grade):** `needs: []` + stage `.pre`, `allow_failure: false` (hard gate), `gitleaks detect --source . --report-path gitleaks.json --redact -v`, exit codes (0 clean / non-zero on findings), `artifacts: when: always` + `reports:` exposure, masked CI output, redaction importance (don't leak the found secret into CI logs!)
- **False positives at scale:** allowlist strategy vs rule suppression vs baseline-path for legacy repos; the difference between "ignore" and "fix"; review checklist for a real finding
- **The found-a-secret playbook (order matters!):** 1) rotate/revoke the credential FIRST (before history rewrite), 2) audit usage, 3) purge history (git filter-repo / BFG), 4) force-push + team coordination, 5) post-mortem; why "just delete the line" is useless (history retains it)
- **Template artifact:** the exact content of `platform/ci-templates/templates/gitleaks.yml` (dot-hidden reusable job + `gitleaks_gate` ready-to-run job, `tags: [docker]`, pinned image, sensible defaults) — Day 3 contract compliant

### 2. SonarQube — SAST Deep Dive (CE Edition)
- **Architecture:** CI scanner (SonarScanner CLI / Maven plugin) → SonarQube server → PostgreSQL; what Elasticsearch does (search indexing, 512MB heap on our VM) and why RAM pressure shows up first during analysis queueing
- **What it analyzes:** bugs, vulnerabilities, code smells, security hotspots (Human-vs-code review flow), coverage, duplications — per-language (Java vs Python)
- **Quality Profile vs Quality Gate:** profile = WHICH rules run (per language; "Sonar way" default), gate = PASS/FAIL CONDITIONS on metrics; conditions on *new code* (clean-as-you-code) vs overall code; example gates for our stack (new_coverage ≥ 80%, new_duplicated_lines_density ≤ 3%, ratings A)
- **CE Edition limitations (design driver!):** no branch analysis, no MR decoration/comments, no taint analysis; Community analyzes the main branch only; implications for trunk-based flow (analyze `main`, gate the pipeline, no PR comments) — and the workaround pattern (quality gate status via `sonar.qualitygate.wait=true`, failing the CI job)
- **Analysis setup for BOTH apps:**
  - Java: `sonar:sonar` Maven goal + Jacoco (`jacoco.xml` → `sonar.coverage.jacoco.xmlReportPaths`)
  - Python: `pytest --cov --cov-report=xml` + `sonar.python.coverage.reportPaths`
  - `sonar-project.properties` per app; `SONAR_PROJECT_KEY` variable contract (Day 3); **project-scoped tokens** (never admin token) in masked + protected CI/CD variables
- **Scanner in CI (Docker executor):** `sonarsource/sonar-scanner-cli` pinned version, `needs:` on unit-test jobs (coverage artifacts!), `SONAR_HOST_URL=http://sonarqube:9000`, Full issue triage via web UI (hotspots need human review — explain why)
- **16GB VM realities:** 512MB ES/Web heap, PostgreSQL sizing, background task queue, analysis timeout tuning, what breaks when SonarQube OOM-kills (es.log, web.log)

### 3. Gates, Rollout & Template Integration (the production pattern)
- **Report-only → baseline → hard gate** rollout for SonarQube (mirror of Trivy policy from Day 3); when to flip `allow_failure`; quality-gate-wait pattern vs report-only
- **Noise management:** legacy debt strategy ("new code only" gates), false positives/hotspots triage workflow, weekly gate review, measuring "signal" (new vulnerabilities) not "vanity metrics" (total smell count)
- **Template integration (Day 3 follow-through):** final content of `templates/sonarqube.yml` (dot-hidden `.sonar-base` + ready-to-run `sonar_scan`), required variables contract, defaults (`SONAR_HOST_URL`, scanner image pin), `needs: [{job: unit_tests, artifacts: true}]`
- **Gitleaks + SonarQube in the DAG (Day 3 recall):** Gitleaks `needs: []` fail-fast `.pre`; SonarQube `needs: [unit_tests]` mid-DAG; both feed merge-blocking via CE's "Pipelines must succeed" — the CE-native gate mechanism
- **Anti-patterns:** quality gate = hard block from day 1 (team revolts); sonar admin token in CI; scanning generated/build dirs (binaries, .m2, node_modules — use `sonar.exclusions`); 0% coverage shown because reportPath wrong; CE expected to comment on MRs; secrets pasted into CI logs (redact!); running Gitleaks only on MR diff (misses history)

End the guide with:
- ASCII diagrams where valuable (pipeline placement, SonarQube architecture, found-secret incident flow)
- "Key Takeaways / Interview Questions" at the end of EACH topic
- A final "Top 5 Interview Gotchas for Day 4" section
- A 30–45 minute lab exercise: plant a fake AWS-style key, watch Gitleaks fail the build, remediate (allowlist vs rotation), then wire SonarQube analysis for ONE app (Java or Python) and deliberately break the quality gate — then restore

---

*Saved on 2026-12-09*
