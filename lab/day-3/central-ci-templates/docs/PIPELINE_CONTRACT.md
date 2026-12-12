# Pipeline Contract — central-ci-templates

> Templates repo = product. Consumers pin `ref:` (see below). Semver, protected main, CODEOWNERS.

## Consumer contract (what your repo must provide)
- `stages: [build, test]` in your main `.gitlab-ci.yml` (templates do NOT declare stages — include-merge would replace yours).
- Layout: `app/ tests/ requirements.txt vendor/` (python) · `pom.xml` (maven) · `go.mod main.go` (go).
- Vendor wheels committed — job containers cannot reach pypi.org. Never add network installs.

## Job names (API — rename = MAJOR bump)
`python-build` · `python-test` · `maven-build` · `maven-test` · `go-build` · `go-test`

## Pinning policy
- Consumers: `ref: <tag>` in production-adjacent work; `ref: main` is fine in this lab.
- Current release: **v1.0.0** (after you tag it — Day 3 Lab Part C).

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
