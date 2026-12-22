# Day 5 Lab — Kaniko + Trivy + Kubescape (Container Supply Chain)

**Goal:** daemonless image builds (Kaniko) + vulnerability scan (Trivy) + manifest
pre-deploy security (Kubescape) as central templates in `central-ci-templates`, wired into the
consumer apps; observe a real finding triage and a gate flip. Executed on <lab-host> (intranet
GitLab CE) — steps run server-side by you; I verify + fix + push templates from the workspace.

**Final state (fill as we go):**

- **Templates:** central-ci-templates `python/maven/go` + `kaniko-push` + `trivy` + `kubescape` + `gitleaks` + `sonarqube`, SemVer tags v1.0.0 → v1.1.0 (Day 4 gates) → v1.2.3 (kubescape v4.0.21) → **v1.3.0** (kubescape_scan optional `KUBESCAPE_EXCEPTIONS`). Tags live on intranet (verified `git ls-remote`: v1.2.3 = a87a5e1…, v1.3.0 = 38a8684…) + github main `99b51a3`.
- **Kaniko daemonless builds** of python-order-service on <lab-host> runner; **digest captured** — #56 job 190: `sha256:fca2ee7c…` — CURRENT Day-7 input; #53 job 166: `sha256:940d115c…` (superseded).
- **Trivy image scan:** findings triaged (Part C: base bump via `apt-get upgrade -y` + fastapi 0.168.0/starlette 1.10.0 + full vendored transitive set). Consumer-level **hard gate** (`allow_failure: false`) proven RED (part-E, intranet squash `227c0eb0`, 9 HIGH deb13u5) → restored → GREEN (#56, job 194, 0 findings, gate binding). Template stays report-only.
- **Kubescape NSA scan:** v3.0.0→v4.0.21 (v1.2.3/v1.3.0). Exception mechanism demo (#53 job 171: C-0057 suppressed w/ ticket DAY5-LAB-001, 60.00%) → hardening round (commit 51b0704 → intranet `9a6aa27b`: non-root UID 10001, RO rootfs, drop ALL, no priv-esc, `automountServiceAccountToken: false`, limits, default-deny NetworkPolicy) → **95.00%, 19/20, zero Highs**, no exceptions. Residual: Linux hardening (Medium) — accepted, ticket DAY5-LAB-002, Day-9 revisit.
- **Day-7 inputs:** final digest (job 190 vs 940d115c…) + trivy green + kubescape residual note.

## Verified pins (2026-12-13, live registry checks)

| Image | Status | Use |
|---|---|---|
| `gcr.io/kaniko-project/executor:v1.23.2` | ✅ manifest 200 (latest release = v1.24.0) | kaniko-push template |
| `aquasec/trivy:0.58.1` | ✅ Docker Hub tag 200 | trivy_image template |
| `aquasecurity/trivy:0.55.0` (v2 guide) | ❌ **404 — dead tag** | do NOT pin |
| `quay.io/kubescape/kubescape:v3.0.0` | ✅ quay.io tag exists (latest v4.0.21, CLI surface changed) | kubescape_scan template |
| Docker Hub `kubescape/kubescape` (both tags) | ❌ 404 | do NOT use |
| `ghcr.io/aquasecurity/trivy-db` (DB pull) | ⚠️ reachability UNKNOWN (egress-filtered; Docker Hub + Maven OK, pypi blocked) | Part 0 probe decides |
| `quay.io` reachability | ⚠️ UNKNOWN | Part 0 probe decides; fallback = mirror into `gitlab:3050` (crane/skopeo copy) |
| `kindest/node:v1.31.4` | ✅ (Day 6) | not in scope today |

**Scope discipline (your standing rules):** Cosign/SBOM = post-Day-10 backlog.
Day-5 = build + scan + gate only, NO deploy (kind = Day 6/7). Apps: python-order-service,
python-auth-service (FastAPI, UID 10001, port 8080, vendored wheels), java-payment-service
(Maven, temurin-17), go-inventory-service (Go stdlib, no go.sum). Use repo Dockerfiles, not
the guides' illustrative ones.

## Part 0 — Probes (5–10 min) ← YOU RUN THESE

Run on <lab-host> (Runner host can `docker pull`; jobs pull inside containers too):

```bash
# 1. Kaniko image pullable?
docker pull gcr.io/kaniko-project/executor:v1.23.2

# 2. Trivy image pullable?
docker pull aquasec/trivy:0.58.1

# 3. Trivy DB host reachable? (small metadata probe — not the full DB)
docker pull ghcr.io/aquasecurity/trivy:0.58.1 2>&1 | tail -1 || true
curl -s -m 10 -o /dev/null -w "ghcr.io: %{http_code}\n" https://ghcr.io/v2/

# 4. Kubescape image pullable from quay.io?
docker pull quay.io/kubescape/kubescape:v3.0.0
curl -s -m 10 -o /dev/null -w "quay.io: %{http_code}\n" https://quay.io/v2/

# 5. Runner config — confirm executor=docker, untagged, network devsecops-net
grep -E "executor|network_mode|^\[\[runners" /etc/gitlab-runner/config.toml
```

Paste results. Decision gates:
- ghcr.io reachable → `trivy image` with default DB works.
- ghcr.io blocked → mirror `trivy-db` into `gitlab:3050/devsecops-platform/platform-misc/trivy-db` (if tooling available) or use `--skip-db-update` with a pre-loaded cache dir; else Trivy runs but scan is stale/limited — document it; Trivy image still gates on binary exit code only if DB present.
- quay.io blocked → mirror kubescape via `crane copy`/`skopeo copy` from a connected machine into `gitlab:3050`, or fall back to `trivy config` (IaC misconfig checks) as the manifest scanner and mark Kubescape as blocked-with-reason.

## Part A — `kaniko-push.yml` template (central-ci-templates) — ME, workspace

Hidden `.kaniko-base` + runnable `kaniko_build` + `kaniko_dry_run` jobs:
- stage `build`, `needs: []` (template must not reference consumer job names)
- image `gcr.io/kaniko-project/executor:v1.23.2` (debug variant NOT needed)
- auth via `gitlab-ci-token` + `CI_JOB_TOKEN` (never PAT) written to `/kaniko/.docker/config.json`
- `--destination=$CI_REGISTRY_IMAGE:${CI_COMMIT_REF_SLUG}-latest,$CI_REGISTRY_IMAGE:${CI_COMMIT_SHA}`
- `--cache=true --cache-repo=$CI_REGISTRY_IMAGE/kaniko-cache` (HTTP registry: verify
  kaniko flag for insecure/plain-HTTP registry on your pinned docs — ERRATA, do not guess)
- `--digest-file /kaniko/digest.txt` then `cp` into `$CI_PROJECT_DIR/image-digest.txt`,
  artifact `reports/image-digest.txt` + **register as dotenv artifact** (`image-digest.env`)
  for Day 7 promotion
- images pushed `gitlab:3050/DevSecOps-Platform/<project>` (builtin registry path rule)

Then push as **v1.2.0** (MINOR, additive) via Day-3 `push-templates.sh` pattern (works off
the workspace copy, clone-overlay-push; needs `GITLAB_PAT` env — do NOT paste it in chat).

## Part B — Consumer rollout (4 apps NOT in scope — pick python-order-service first)

- `.gitlab-ci.yml`: bump `ref: v1.2.0`, `include: templates/kaniko-push.yml`, set
  variables (none needed — `$CI_REGISTRY_IMAGE` is built-in).
- Push → pipeline: **first build slow** (~10+ min cold cache for Java; Python/Go faster) →
  verify image + `kaniko-cache` repo in registry UI → **second run cache HIT** (note times).
- Open `reports/image-digest.txt` artifact → note the digest (feeds Day 7).

## Part C — `trivy.yml` template + real triage

- Image: `aquasec/trivy:0.58.1`. Job `trivy_image`, stage `build` (after kaniko) or `test`?
  Decision: **`build` stage, `needs: ["kaniko_build"]`** — but template must not hard-depend;
  so default `needs: []`, consumers override as needed. Default scan target = image built in
  THIS job? No — template reads `$KANIKO_IMAGE` env (consumer sets it, e.g.
  `$CI_REGISTRY_IMAGE:$CI_COMMIT_SHA`) — documented in contract.
- `--severity HIGH,CRITICAL --exit-code 1 --ignore-unfixed` (flag semantics per pinned
  docs — verify), `allow_failure: true` report-only on first contact.
- **HTTP registry scan:** plain-HTTP `gitlab:3050` needs the insecure/plain-HTTP flag family
  (exact flag verify on trivy docs — ERRATA) AND `TRIVY_USERNAME/PASSWORD` env → as job vars
  `CI_JOB_TOKEN`/`gitlab-ci-token` does NOT authenticate Trivy pulls — pass explicit
  `TRIVY_USERNAME=gitlab-ci-token` `TRIVY_PASSWORD=$CI_JOB_TOKEN` + `--insecure` (or
  equivalent — verify). For INTERNAL scanning prefer scanning the **digest by full HTTP URL**.
- Expect real HIGH/CRITICAL (Debian OS packages). Triage: fixable → bump base tag + rescan;
  unfixable → `.trivyignore` entry **with reason + expiry + ticket**; never silent-ignore.
- Wire `trivy fs` (MR pipelines) + `trivy config` (IaC) as optional includes — not blocking today.

## Part D — `kubescape.yml` template + deliberately bad Pod

`lab/day-5/k8s/intentionally-bad.yaml`:

```yaml
apiVersion: v1
kind: Pod
metadata: { name: intentionally-bad }
spec:
  containers:
    - name: bad
      image: gitlab:3050/devsecops-platform/project-alpha/python-order-service:main-latest  # mutable tag — test only
      securityContext: { privileged: true }   # ★ deliberately bad
```

- Image: `quay.io/kubescape/kubescape:v3.0.0` (probe result decides; else mirror).
- `kubescape_scan` job, `allow_failure: true`, `--framework NSA --framework MITRE` (flag names
  verify on pinned v3 docs — `--framework` singular per guide), scan local `$CI_PROJECT_DIR/k8s/*.yaml`
  + repo `k8s/`.
- Observe finding → add **exception with expiry + ticket ref** (format verify on v3 docs) →
  re-scan → clean. Bonus: hardened pod (`privileged: false`, `allowPrivilegeEscalation: false`,
  `runAsNonRoot: true`, `runAsUser: 10001`) → score improves.


## Pipeline #53 — job 171 evidence (paste 2026-12-14, commit `26a7c9fb`)

Kubescape v4.0.21 (`kubescape_4.0.21_linux_amd64`), exceptions **loaded** (KUBESCAPE_EXCEPTIONS → `k8s/kubescape-exceptions.json`, C-0057 disable, ticket `DAY5-LAB-001`, expires 2026-12-31):

```
Framework scanned: NSA
Controls 20 │ Passed 12 │ Failed 8 │ Action Required 0

Failed resources by severity:
  Critical 0 │ High 2 │ Medium 5 │ Low 1

  High   │ Ensure CPU limits are set           │ 1/1 │ 0%
  High   │ Ensure memory limits are set        │ 1/1 │ 0%
  Medium │ Non-root containers                 │ 1/1 │ 0%
  Medium │ Allow privilege escalation           │ 1/1 │ 0%
  Medium │ Ingress and Egress blocked          │ 1/1 │ 0%
  Medium │ Automatic mapping of service account │ 1/1 │ 0%
  Medium │ Linux hardening                     │ 1/1 │ 0%
  Low    │ Immutable container filesystem      │ 1/1 │ 0%
  Resource Summary                                        │ 60.00%
```

**Privileged container (C-0057) is GONE from the failed table** — the v1.3.0 exception mechanism works end-to-end on intranet (job succeeded). Remaining failures are the honest residual of the intentionally-bad Pod; the hardening round will clear them and let us DELETE the exception file.

## Day-7 handoff — FINAL image digest (updated 2026-12-15)

Pipeline #56 (intranet, commit `830c4989`, current main), job 190 `kaniko_build` artifact `reports/image-digest.txt`:

```
sha256:fca2ee7cdd962bd2f55957abe979f86d440e27b39dd9ce284d0463ce98c37447
```

**This is the digest Day-7 (Dev→Stage→Prod promotion) should promote** — built from the current
main (apt-get upgrade restored, Part C fixes, trivy hard gate green on this exact artifact).

Earlier reference digests:
- `sha256:940d115c…` — #53 job 166 (apt-get upgrade present), superseded
- `sha256:add0b06c…` — STALE, pre-Part-C, never use

Note the drift: the Dockerfile was byte-identical between #53's era and #56, yet the digest
differs → the mutable base tag `mirror.gcr.io/library/python:3.12-slim` moved (and/or layer
nondeterminism). Live proof of why **digest-pinning, not tags, is the promotion contract** —
carry this into Day 7.

## Intranet templates sync (verified 2026-12-14)

`git ls-remote --tags http://gitlab:3000/DevSecOps-Platform/central-ci-templates.git`:

```
a87a5e1c58b8ecc74d22acd1d18cd9ed3a072fcf        refs/tags/v1.2.3
38a8684b3dd796f90f1fa79129650b5bb66884d0        refs/tags/v1.3.0
```

v1.3.0 tag IS live on intranet — #53's "Loaded exceptions" log confirms the `include: ref: v1.3.0` resolved server-side. No re-squash required for the current consumer state (`26a7c9fb`).


## Hardening round — evidence (2026-12-15, intranet squash commit `9a6aa27b`)

Kubescape v4.0.21, **no exceptions file** (deleted), scan paths `$CI_PROJECT_DIR/k8s` (hardened.yaml + network-policy.yaml):

```
Framework scanned: NSA
Controls 20 │ Passed 19 │ Failed 1 │ Action Required 0

Failed resources by severity:
  Critical 0 │ High 0 │ Medium 1 │ Low 0

  Medium │ Linux hardening │ 1/1 │ 0%

  Resource Summary │ 2 resources │ 95.00%
```

**Trajectory: 55.00% (baseline) → 60.00% (C-0057 exception demo) → 95.00% (hardened, no exceptions).**
All High controls cleared (CPU/memory limits), Privileged container gone by construction,
SA-token mapping resolved (`automountServiceAccountToken: false`), Ingress/Egress blocked
resolved by `network-policy.yaml`. Sole residual: **Linux hardening (Medium)** — control wants seccomp/AppArmor-adjacent
hardening (likely `seccompProfile: RuntimeDefault` at pod securityContext).

**DECISION (user, 2026-12-15): accepted residual — NOT fixed this round.**
Reason: shared <lab-host> server; do not tighten runtime-hardening semantics on a workload
that shares the host with GitLab/SonarQube/Vault, and Day 9 is the designated hardening
day (Kubescape Operator / admission control) anyway. Logged for Day 9, not waived silently.
TICKET: DAY5-LAB-002 (expires with Day-9 scope review; revisit then).

## Part E — Gate flip proof (the demo that matters)

1. Set `allow_failure: false` on `trivy_image` in python-order-service (or a throwaway
   branch MR). Ensure a real CRITICAL is present (it will be — Debian base).
2. Protected `main` + "Pipelines must succeed" → MR merge blocked → show red pipeline.
3. Fix (base bump) or documented exception → green → restore `allow_failure: true` default in
   template (consumer keeps `false` only for the demo).
4. Release templates **v1.2.0** tag + roll all 4 consumers minimally (or at least
   python-order-service + note others pending).


## Part E — RED proof evidence (2026-12-15, intranet squash commit `227c0eb0`)

Consumer `trivy_image: allow_failure: false` (template default stays true) + `apt-get upgrade -y` temporarily removed from runtime stage (`48b7377`).
Trivy 0.58.1, `--exit-code 1 --severity $TRIVY_SEVERITY --ignore-unfixed --insecure`, image scanned:
`gitlab:3050/devsecops-platform/project-alpha/python-order-service:227c0eb02c5127c827c7d75ba3dc0b7da5ed4be2` (debian 13.8)

```
Total: 9 (HIGH: 9, CRITICAL: 0)

libc-bin / libc6           CVE-2026-136270   2.41-12+deb13u5 → 2.41-12+deb13u6
libssl3t64 / openssl /
  openssl-provider-legacy  CVE-2026-107494   3.5.9-1~deb13u1 → 3.5.10-1~deb13u1
libssl3t64 / openssl /
  openssl-provider-legacy  CVE-2026-124709   3.5.9-1~deb13u1 → 3.5.10-1~deb13u1
libzstd1                   CVE-2026-124851   1.5.7+dfsg-1 → 1.5.7+dfsg-1+deb13u1
```

**Job failed: exit code 1 → pipeline RED. Gate flip proven:** identical image content with the template default (`allow_failure: true`) passes; with consumer override it blocks. Restore (`apt-get upgrade -y` back) follows in the next run → expect 0 findings → green.

## Break-It (optional, Day-4 pattern)
Introduce one CRITICAL via base-image downgrade in a feature branch → observe Trivy gate
block → revert. Only if time permits; not required for lab closure.

## Lab close-out checklist

- [x] Probes done + results logged (ghcr/quay/kaniko/trivy/tags) — 2026-12-13/14
- [x] Templates released in central-ci-templates, sanity green (actual releases: v1.2.3 → **v1.3.0**, tags verified on intranet 2026-12-15; v1.2.0 superseded)
- [x] python-order-service: image pushed, **digest captured** — #56 job 190 `sha256:fca2ee7c…` (Day 7 input; #53 job 166 `940d115c…` superseded)
- [x] Trivy scan ran, findings triaged (fixed via Part C: base `apt-get upgrade` + fastapi 0.168.0/starlette 1.10.0 vendored; 0 findings in pipeline #53, job 170)
- [x] Kubescape scan ran, exception flow exercised (pipeline #53, job 171 — 2026-12-14)
- [x] Gate flip RED → green demo noted (Part E: RED on squash `227c0eb0` (9 HIGH deb13u5, exit 1) → restore → GREEN on #56; consumer hard gate kept)
- [x] README: Day-5 Lab ✅ + this file final state filled + committed + pushed
- [ ] GitHub PAT revoke pending (sprint end)

## DAY5-LAB-002 close-out — 2026-12-19 (Day-9, Part 4)

**Fix applied + verified live; manifest-scan flip = pending CI evidence.**

- Fix: `seccompProfile: {type: RuntimeDefault}` at pod `securityContext` — `lab/day-2/apps/python-order-service/k8s/hardened.yaml`.
- Hardening details learned the hard way: pod spec immutable → delete+apply; `main-latest` tag does not exist (ErrImagePull); registry is private — anonymous pulls 403; live deploys use `imagePullSecrets: [registry-credentials]` + digest pins. hardened.yaml updated to digest `504e6095…` (live dev) + pull secret.
- Deployed in kind-dev `dev` ns: pod `hardened` Running; `seccompProfile` verified via jsonpath (`{"seccompProfile":{"type":"RuntimeDefault"}}` ✓).
- Falco re-detection verified WITH the fix (2026-12-19T13:28:04Z): "A shell was spawned in a container with an attached terminal", user_uid=10001, container a9d62fbdbabd — RuntimeDefault does not blunt detection.
- Live Kubescape Operator (1.42.0) re-scan: compliance-score **73 → 74** (13:29:35Z) — supporting signal only; operator scores the live cluster, not the manifest.
- Authoritative control flip evidence = intranet CI `kubescape_scan` (report-only) — **PIPELINE #89 (commit day9-seccomp-base merge): NSA 20/20 controls PASSED; Linux hardening 0/5 failed → 100%; Resource Summary 11 objects, 0 failed, 100.00%.**
- Journey: #88 (base gap) 96.00% (Linux hardening 4/5 @ 20%) → added seccompProfile RuntimeDefault to `k8s/base/deployment.yaml` (journal `ecfb091` → day9-seccomp-base MR merge) → #89 100.00%.
TICKET: DAY5-LAB-002 → **CLOSED 2026-12-19 (fix applied + CI-verified at 100.00%, pipeline #89).**
