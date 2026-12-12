# 📝 Prompt Used — Day 3 Reading

> Saved for reference. For the Day 3 commute guide: modular pipelines (`include`/`extends`/`!reference`), DAG orchestration, central CI templates repo.
>
> **Known stale bits in this prompt (corrected in the saved guides):**
> - `.hidden`/dot-prefixed jobs described with `.template: true` — **not a real keyword**; dot-prefix is the only hidden mechanism.
> - "Components & catalog (GitLab 16.x+)" — **GA is GitLab 17.0** (May 2024); self-managed catalog is empty & org-scoped.
> - Includes limit "~100" (implied) — default is **150** (15.10+; 100 on 14.9–15.9; self-managed 16.0+ admin setting).
> - `extends` depth "~10" (implied) — max **11** levels, docs advise ≤3; nested `!reference` cap is **10** (scripts only).
> Fixes applied in `reading/Day-3-Reading.md` (v1, errata) and `reading/Day-3-Reading-v2.md`.

---

Act as a Senior DevSecOps Architect. Write a comprehensive, deep-dive study guide for my 2–3 hour commute. I've completed Day 1 (Git internals, GitLab Omnibus, Runner executors, Docker networking) and Day 2 (CI/CD core, groups/subgroups, first real pipelines, artifacts vs cache, variable precedence), so skip those — only reference them where needed. Focus on internal architecture, workflows, ASCII diagrams, configuration examples, and real-world production pitfalls.

Language: Hinglish + technical English, easily understandable. Use tables for comparisons.

Context (do NOT contradict these — they are my final decisions):
- Self-hosted GitLab CE (16GB VM, tuned) + built-in Container Registry
- GitLab Runner with Docker executor on custom network `devsecops-net`
- Trunk-Based Development, "Build Once, Promote Anywhere"
- Kaniko + multi-stage Dockerfiles + `--cache` for builds (dependency-first layering)
- Central shared pipeline template strategy: `platform/ci-templates` project, `include: project:` consumers
- 3 kind clusters planned (dev/stage/prod), Vault JWT/OIDC later, Kubescape + Gitleaks + SonarQube + Trivy + ZAP + Falco in the 360° stack
- Apps: Python (FastAPI) + Java (Spring Boot, Maven)
- GitLab CE reality: advanced MR approval rules = Premium; CE relies on protected branches + "Pipelines must succeed" + manual jobs

Cover these 3 topics in detail:

### 1. Modular & Reusable Pipelines — `include` / `extends` / `!reference` in Depth
- **Template inheritance vs `include` composition:** `extends` job inheritance internally (deep merge semantics — arrays `rules`, `script`, `tags` handling, `.hidden`/dot-prefixed template jobs `.template: true`), `extends` ordering with multiple parents, and why double inheritance surprises people
- **YAML anchors vs `extends` vs `!reference`:** when each is appropriate; `!reference [job, key]` for injecting fragments (e.g. `!reference [.build-base, script]`); what gets merged vs replaced (arrays replaced, not appended — with exact rules)
- **`include` governance patterns for a platform team:** `include: project:` with `ref:` tags vs branches — why `ref: main` on shared templates is a group-wide blast radius, change management, pinning to semver template releases, template versioning strategy
- **Components & catalog (GitLab 16.x+):** what `include: component:` / CI/CD Catalog is, how it differs from `include: project:`, and whether CE instances can use it
- **Merge semantics deep-dive:** top-level `after_script`/`before_script`/`variables` from includes vs main file; `default:` vs job-level override; how `rules` in parent template interacts with child `rules` (replacement, not append) — with 3 concrete before/after YAML examples

### 2. Pipeline Orchestration & Speed — `needs`, DAG, Child Pipelines, `parallel`
- **`needs:` and DAG mechanics:** stage ordering bypass, how jobs are scheduled by dependency graph not stage order, `needs: []`, cross-stage artifact fetch, `needs:` with `parallel:`, cyclic dependency errors
- **DAG vs stages — when pipelines are "stage-parallel but serially gated":** designing a lint→test→build→scan→deploy DAG for our stack; the `needs:optional: true` behavior
- **Child/parent pipelines (`trigger:`):** multi-project pipeline trigger tools vs `project:` child files; `strategy: depend`, artifact passing from child to parent, CI_PIPELINE_SOURCE=parent_pipeline, trigger tokens
- **`parallel` matrix:** `parallel:matrix` for multi-Python/Java-version test fan-out, limitations, interaction with cache keys
- **`workflow:rules` inheritance & `include` order trap:** inherited `workflow:rules` from a template vs child override — why child's workflow wins or merges unexpectedly; explicit anti-patterns
- **Security scanning stage placement:** where Gitleaks/Trivy/Kubescape jobs fit in the DAG (fail-fast pre-build vs post-build), orchestrating `allow_failure: true` correctly for report-only scans vs hard gates

### 3. Designing the Central CI Templates Repo (the real platform pattern)
- **Repo anatomy:** `templates/build-python.yml`, `build-maven.yml`, `kaniko-push.yml`, `gitleaks.yml`, `sonarqube.yml`, `trivy.yml`, `deploy.yml` — directory layout, `.gitlab-ci.yml` for the templates repo itself (testing the templates), CODEOWNERS for templates repo
- **Testing templates before rollout:** template linting, `include` fixture repos, `ci/lint` API against test projects, semantic release of the template repo (v1.0.0 tags), staged rollout strategy to consumers
- **Consumer ergonomics:** a thin consumer `.gitlab-ci.yml` example that includes everything (~20 lines), required variables contract (`SONAR_PROJECT_KEY`, `APP_NAME`, `DEPLOY_NAMESPACE`), sensible defaults, `variables:` overrides the consumer must provide
- **Versioning & migration:** pushing a v2 template — how to migrate 10 consumer projects without breaking their pipelines (tag pin + MR campaign), backwards-compatible template evolution rules (never rename required jobs, only add)
- **Anti-patterns to avoid:** one mega-template file, templates requiring >10 variables, secrets in templates, templates that `include: remote` external files at pipeline-creation time (air-gap trap), `ref: main` for shared templates

End the guide with:
- ASCII diagrams where valuable
- "Key Takeaways / Interview Questions" at the end of EACH topic
- A final "Top 5 Interview Gotchas for Day 3" section
- A 30-minute lab exercise using `ci/lint` + pipeline simulation

---

*Saved on 2026-12-09*
