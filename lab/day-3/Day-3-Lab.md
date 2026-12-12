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

1. **Replace vs `!reference`:** in python-order-service's CI add a job extending nothing:
   declare `extends: python-test` won't help (includes are jobs, extends across files does NOT work) —
   instead **add** to the app's YAML:
   ```yaml
   python-test:
     !reference [python-test, script]   # ❌ invalid — same-file tag only
   ```
   (Expect creation error — includes are file-level, extends/!reference are job-level.) Then instead:
   ```yaml
   stages: [build, test]
   custom-check:
     stage: test
     image: alpine:3.19
     script:
       - echo "consumer-owned job coexisting with template jobs"
   ```
   → pipeline has consumer job + template jobs. That's the intended override layer.
2. **Stages collision:** remove `stages:` from the app YAML → refresh **Validate** → template jobs fail with stage-not-defined.
   Restore. (Lesson: stages are consumer-owned by design.)
3. **Rename contract breach:** in central-ci-templates, branch `rename-job`: rename `python-test` → `python-tests`, open MR,
   merge, consumers on `ref: main` go red. Revert the MR. (With `ref: v1.0.0` consumers, nothing breaks — this is why you pin.)
   ⚠️ Only do this on `main` if you're sure; prefer merging to a `v1.1.0-testing` branch instead of main.
4. **Broken include:** point one app's `file:` at `/templates/nope.yml` → pipeline *creation* fails with
   "could not be found" (never reaches pending). Revert after seeing the error page.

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
- [ ] at least 2 Break-It exercises attempted

## Cleanup / notes

- Push script is idempotent (clone–overlay–commit–push, no force) — re-run anytime after editing templates.
- Templates repo has its own tiny CI (shell-only, zero network) — it will keep working offline forever.
- `!reference` across project include copies only the *job's keys* in same file — cross-file composition
  = `extends` (job-level, same pipeline) + `include` (file-level). Remember the layer rule.
