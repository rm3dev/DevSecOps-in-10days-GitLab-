# Pipeline Contract — central-ci-templates

> Templates repo = product. Consumers pin `ref:` (see below). Semver, protected main, CODEOWNERS.

## Consumer contract (what your repo must provide)
- `stages: [build, test]` in your main `.gitlab-ci.yml` (templates do NOT declare stages — include-merge would replace yours).
- Layout: `app/ tests/ requirements.txt vendor/` (python) · `pom.xml` (maven) · `go.mod main.go` (go).
- Vendor wheels committed — job containers cannot reach pypi.org. Never add network installs.

## Job names (API — rename = MAJOR bump)
`python-build` · `python-test` · `maven-build` · `maven-test` · `go-build` · `go-test`
Day 5 (v1.2.0): `kaniko_build` · `kaniko_dry_run` · `trivy_image` · `kubescape_scan`

## Pinning policy
- Consumers: `ref: <tag>` in production-adjacent work; `ref: main` is fine in this lab.
- Current release: **v1.3.0** (v1.1.0 = Day 4 gates; v1.2.0 = Day 5 additive; v1.2.1 = kaniko debug image fix; v1.2.2 = kubescape via debian+GitHub binary — shell-less quay image crashed Runner jobs; v1.2.3 = kubescape v4.0.21 — v3.0.0 bundled C-0057 rule pre-dated the privileged=true fix (privileged pod passed 100%); kaniko_dry_run HTTP-registry flag fix; v1.2.3 = kubescape v4.0.21; v1.3.0 = kubescape_scan optional KUBESCAPE_EXCEPTIONS file support, additive).
- Day 5 jobs: `kaniko_build` (default-branch/tag push; MR = manual dry-run `kaniko_dry_run`), `trivy_image` (test stage, after build by stage order, `TRIVY_IMAGE` overridable, report-only default), `kubescape_scan` (NSA framework on `k8s/` dir). Digest handoff = `KANIKO_DIGEST` dotenv variable + `image-digest.txt` artifact.

## Versioning (semver)
- MAJOR: job rename, `stages:` contract change, template removal, behavior flip.
- MINOR: new additive template file / new optional job.
- PATCH: wording/log fixes, internal-only moves (e.g. cache key tweak).

## Hidden jobs (`.` prefix)
`.python-base` / `.maven-base` / `.go-base` are NOT jobs — anchors for `extends` only.

## No `workflow:` in templates
`workflow:` is consumer-owned (merge order: consumer main file wins anyway — but never ship it in a template).

## Blast radius
One bad template edit → every consumer pipeline. Changes flow: branch → MR → (later: fixtures + review) → tag.
