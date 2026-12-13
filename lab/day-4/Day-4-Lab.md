# Day 4 Lab — Gitleaks + SonarQube (Shift-Left)

**Goal:** Gitleaks (secret detection — day-1 hard gate) + SonarQube CE (SAST + Quality Gates)
as central templates in central-ci-templates; wire into all 4 consumer apps; observe the gate
fail live. Executed on <lab-host> (intranet GitLab CE) + SonatQube CE.

**Final state (2026-12-12/13):** Day 4 Lab ✅ — templates v1.1.0, consumers on v1.1.0,
all 4 apps green with 4 jobs each (`gitleaks_gate`, build, test, `sonar_scan`).

## What was built

### 1. Central templates (central-ci-templates, tagged v1.1.0)
Pushed via `lab/day-4/push-templates.sh` (overlay pattern, `73a0fcf..cef0632`).
- **`templates/gitleaks.yml`** — hidden `.gitleaks-base` + ready-to-run `gitleaks_gate`
  (stage `.pre`, `needs: []`, `allow_failure: false`, `GIT_DEPTH: 0`,
  `--redact`, JSON report as `when: always` artifact, `.gitleaks.toml` auto-detected if present).
  **Hard gate from day 1** (Day-4 rollout policy).
- **`templates/sonarqube.yml`** — hidden `.sonar-base` + ready-to-run `sonar_scan`
  (stage `test`, `needs: []` Phase-1 default, `allow_failure: true`, `SONAR_QUALITYGATE_WAIT=false`
  default, runs on default branch only). **Report-only by default**; gate flip = consumer one-liner.

**Errata vs reading guide** (verified on <lab-host>):
- Images pinned to versions actually pullable on <lab-host>: `zricethezav/gitleaks:v8.24.3`
  and `sonarsource/sonar-scanner-cli:11.0` (guide had `gitleaks/gitleaks:v8.18.4` and
  `sonar-scanner-cli:5.0.1.3006` — Docker Hub pull confirmed for the pinned ones).
- `tags: [docker]` from guide dropped — **runner is untagged** (`executor=docker`,
  `network_mode=devsecops-net`, no tags in config.toml). Untagged jobs run fine.
- `needs: []` default instead of guide's `needs: unit_tests` — template must not reference a
  job name not every consumer has (pipeline creation error otherwise). Phase-2 coverage wiring
  = consumer-level override (`needs: [{job: python-test, artifacts: true}]` + Cobertura XML).
- Coverage wiring deferred: `vendor/` lacks pytest-cov/coverage wheels and pypi.org egress is
  blocked; needs wheel sideload (laptop) — follow-up task.

### 2. Release + rollout
- Templates repo tagged **v1.1.0** (semver MINOR — additive, existing consumers unaffected).
- 4 consumer apps bumped to `ref: v1.1.0` + includes `gitleaks.yml` + `sonarqube.yml` +
  `SONAR_PROJECT_KEY` variable (e.g. `platform_apps_python-order-service`) in their
  `.gitlab-ci.yml` (commits in devsecops repo).

### 3. SonarQube setup
- First login forced password change (default admin/admin → new password, kept private).
- 4 **local projects** created (New Code Definition = instance default: Previous version):
  `platform_apps_python-order-service`, `platform_apps_python-auth-service`,
  `platform_apps_go-inventory-service`, `platform_apps_java-payment-service`.
- Per-project **Project Analysis Token** ×4 (never admin token; never in repo).
- Per-project GitLab CI/CD variable `SONAR_TOKEN` (**masked + protected**) ×4.
- CE has no MR/PR decoration — gate = exit code 3 from scanner with `sonar.qualitygate.wait=true`.

### 4. Break-It (the "watch it fail" part)
1. Added `SONAR_QUALITYGATE_WAIT=true` as CI/CD variable on python-order-service.
2. Pushed smelly endpoint via Web UI (never reached GitHub): unused import (S1128),
   unused local (S1481), identical subexpressions (S1764) → new issues > 0.
3. `sonar_scan` job **RED**:
   ```
   Waiting for the analysis report to be processed (max 300s)
   ERROR QUALITY GATE STATUS: FAILED - View details on http://sonarqube:9000/dashboard?id=platform_apps_python-order-service
   EXECUTION FAILURE
   Job failed: exit code 3
   ```
4. Pipeline overall **green** (`allow_failure: true` — Phase-2 report-only-tolerated).
   Phase-3 = same but with consumer-level `allow_failure: false` override → pipeline RED.
5. Restore: clean main.py re-push + variable delete → green, gate Passed.

## Observed facts (worth remembering)
- SonarQube "**Ignore duplication and coverage on small changes**" (`sonar.qualitygate.ignoreSmallChanges`)
  — coverage/duplication conditions ignored until ≥ 20 new lines (default ON).
- **Missing metric ⇒ quality gate condition passes.** Only measured conditions can fail —
  that's why the gate passed with zero coverage data until a *measured* condition broke (new issues).
- Gate wait path: scanner waits "analysis report processed (max 300s)" → prints gate status.
- Runner without tags picks up untagged jobs; tagged jobs would pend forever — templates must match runner.
- Docker Hub egress works on <lab-host> for `zricethezav/gitleaks` and `sonarsource/sonar-scanner-cli`.
- `setup.sh` overlay = no GitHub involvement; intranet apps push via <lab-host> git push (allowed),
  GitHub only ever receives pull-requests of docs/templates from the Arena workspace.

## Decisions / rollout policy
- Gitleaks = hard gate from day 1. SonarQube = report-only → baseline → hard gate
  (consumer-controlled one-liner flip; Phase 2 = `SONAR_QUALITYGATE_WAIT=true`, Phase 3 = + `allow_failure: false`).
- Job name = API contract: `gitleaks_gate`, `sonar_scan`. Rename = MAJOR bump.
- Secrets: ONLY as masked+protected GitLab CI/CD variables — never in templates/consumers repo.

## Open follow-ups
- Coverage import (Phase 2 wiring): sideload `coverage` + `pytest-cov` wheels into `vendor/`
  (laptop → copy), add `--cov=app --cov-report=xml:coverage.xml` to python-test, set
  `sonar.python.coverage.reportPaths=coverage.xml` + `sonar.sources=app` + `sonar.tests=tests`,
  consumer needs override `needs: [{job: python-test, artifacts: true}]`.
- Same wiring for Java (jacoco.xml) and Go (coverage.out) — needs template/authoring check.
- Gitleaks rollout on template v1.1.0 already live (all consumers, hard gate).
