# Day 3 Lab — Central CI Templates (Modular Pipelines in Practice)

> Day 2 made four working pipelines. Day 3 **removes the duplication**: one `central-ci-templates`
> repo, four thin 5-line consumers, `include: project:` + semver.
> ~2–3 hrs. All pushes from the server. Repo paths are fixed:
> `DevSecOps-Platform/central-ci-templates` → templates; apps stay in project-alpha/beta.

## Part 0 — Preflight (2 min)

```bash
docker compose -f ~/DevSecOps-in-10days-GitLab-/lab/docker-compose.yml ps   # gitlab healthy?
cd ~/DevSecOps-in-10days-GitLab- && git pull                                # gets lab/day-3/
cd lab/day-3
export GITLAB_PAT=glpat-...                                                 # same day2-push token
```

## Part A — Push the templates repo (~3 min)

```bash
bash push-templates.sh
```
Expected: `pushed. Pipelines: http://gitlab:3000/DevSecOps-Platform/central-ci-templates/-/pipelines`
1. Open that URL → the **template-sanity** job runs: `ls`, hidden-base grep, `workflow:` absence, header check — all offline shell (alpine). 
2. ✅ green = templates repo is dogfooding itself through CI.

## Part B — Consumers get thin (all 4 apps, ~5 min)

Re-push the Day 2 kit (its CI files are now 5-line includes):

```bash
cd ../day-2 && bash setup.sh && cd ../day-3
```
Then watch the 4 pipelines:
- `python-order-service`, `python-auth-service` → jobs named **`python-build` / `python-test`** (defined in the template, not the app)
- `java-payment-service` → **`maven-build` / `maven-test`**
- `go-inventory-service` → **`go-build` / `go-test`**

All must go green. Note the pipelines are *created fine with zero local job definitions* — include resolution happens server-side.

**Checkpoint (learn the merge):** In one Python app, open **CI/CD → Editor** (or Pipeline editor) → **Validate** →
confirm the merged YAML shows the template jobs + the app's `stages:` (consumer stages win; template defines no stages).

## Part C — Semver pin (tag v1.0.0, ~5 min)

```bash
cd ~/DevSecOps-in-10days-GitLab-/lab/day-3/central-ci-templates
git init -q 2>/dev/null; git tag -a v1.0.0 -m "templates v1.0.0 — python/maven/go" 2>/dev/null || echo "(tag already exists)"
```

Actually push the tag from the **templates clone** (it lives in /tmp). Simpler: do it in the GitLab UI —
templates repo → **Code → Tags → New tag** → `v1.0.0` → **Create**. Then:

In your **devsecops clone** (`git pull` already done on server), edit the 4 apps' `.gitlab-ci.yml`: `ref: main` → `ref: v1.0.0`, commit, push → `cd ../day-2 && bash setup.sh`. Pipelines must stay green.

Learning: consumers now pin an immutable tag — rename a job in a new template version breaks nobody until they bump `ref:`.
(In real life: that tag push also triggers the templates repo pipeline — protected tags, Day 1.)

## Part D — Break It to Learn It (~30 min, pick 2–3)

**Errata (2026-12-12, actual run on <lab-host>):** expected-text below was written from docs;
the real runs corrected two assumptions — see "Observed results" per experiment.

### Experiment D1 — external CI/CD configuration file (replace, not include) — **DONE ✅**
Setup: `experiments/standalone-demo.yml` added to central-ci-templates (commit `36c6ee3`,
self-contained: stage `demo`, job `external_demo`, echoes "EXTERNAL CONFIG ACTIVE...").
Consumer `.gitlab-ci.yml` untouched; consumers pinned to `v1.0.0` unaffected.
UI: python-order-service → Settings → CI/CD → General pipelines → **CI/CD configuration file** =
`experiments/standalone-demo.yml@DevSecOps-Platform/central-ci-templates`.

Observed results:
- Pipeline ran **exactly one job**: `external_demo` (job #40, Passed). Repo `.gitlab-ci.yml`
  fully ignored — external config **replaces**, never composes/merges.
- Junk-comment commit to repo `.gitlab-ci.yml` → pipeline again ran **only** `external_demo`
  (junk never evaluated).
- Clearing the field → normal `python-build` + `python-test` green again (D1 Step 5).
- Gotcha: `@branch` suffix on the external config path reportedly does not resolve — use the
  default branch only.

Lesson: one setting in the UI silently swapped the whole pipeline semantics. Great for
emergency hotfix pipelines, terrible if nobody knows it was set.

### Experiment D2 — stages collision — **DONE ✅ (with errata)**
Original expectation ("remove `stages:` from the app YAML → template jobs fail") was **WRONG**.
Actual observed behavior:
- `stages:` block **completely deleted** → pipeline #23 **PASSED** (python-build #43, python-test #44).
  Reason: with no `stages:` anywhere in the merged config, GitLab applies its **default stages**
  `.pre, build, test, deploy, .post` — `build`/`test` are in that default, so jobs ran fine.
- `stages:` replaced with `- deploy` only → pipeline **#25 FAILED at creation**, 0 jobs:
  > `python-build job: chosen stage build does not exist; available stages are .pre, deploy, .post`
  (GitLab auto-brackets custom stages with `.pre`/`.post`.)
- Revert (restore `- build` / `- test`) → green.

Lesson: error class = **job-to-stage mismatch** found at pipeline *creation*. Stages are
consumer-owned; an include that references a stage the consumer never declared fails the same way.
Errata for old expected text: deleting `stages:` does NOT fail — only a list that *lacks* a
referenced stage fails.

### Experiment D3 — broken include — **DONE ✅**
`file: '/templates/python.yml'` → `file: '/templates/nope.yml'` → pipeline **#27 FAILED at creation**, 0 jobs:
> "Project `devsecops-platform/central-ci-templates` file `templates/nope.yml` does not exist!"
Revert (restore `python.yml`) → green.

Lesson: error class = **include resolution** — pipeline never reaches pending; the runner is
never involved. Error message names the project AND the file path.

### (Not run) Experiment D4 — rename-contract breach via template MR
Rename `python-test` → `python-tests` in central-ci-templates on a throwaway branch + MR; consumers
on `ref: main` go red; revert. Confirms why consumers pin `ref: v1.0.0`. Left as-is this sprint
(template-pinning already proven by tag pinning); safe-to-run anytime.

## Part E — What just changed (5 min talk)

- App CI YAML went from ~30 lines to **5** — duplication lives in ONE repo.
- `vendor/` offline installs, JUnit reports, `.m2` cache — all centralized.
- Semver + protected main + CODEOWNERS = platform team safety (blast radius conscious).
- Day 4 will add `templates/gitleaks.yml` + `templates/sonarqube.yml` to this same repo (no consumer shape changes).

## Success checklist

- [ ] templates pipeline green (`template-sanity`)
- [ ] all 4 consumer pipelines green with **zero local job definitions**
- [ ] consumer YAML = 5–6 lines; merged-config view confirms template jobs injected
- [ ] `v1.0.0` tag created; apps switched to `ref: v1.0.0`; pipelines green
- [x] at least 2 Break-It exercises attempted (D1 external config, D2 missing stage, D3 broken include — all on 2026-12-12)

## Cleanup / notes

- Push script is idempotent (clone–overlay–commit–push, no force) — re-run anytime after editing templates.
- Templates repo has its own tiny CI (shell-only, zero network) — it will keep working offline forever.
- `!reference` across project include copies only the *job's keys* in same file — cross-file composition
  = `extends` (job-level, same pipeline) + `include` (file-level). Remember the layer rule.
