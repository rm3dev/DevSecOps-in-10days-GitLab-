#!/usr/bin/env bash
# Day 4 Lab — idempotent push of central-ci-templates to the intranet GitLab.
# Requires GITLAB_PAT (scope: write_repository). Same clone-overlay-push pattern as Day 2.
set -euo pipefail
GITLAB_URL="${GITLAB_URL:-http://gitlab:3000}"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d /tmp/ci-templates.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
: "${GITLAB_PAT:?set GITLAB_PAT first}"
scheme="${GITLAB_URL%%://*}"; host="${GITLAB_URL#*://}"
url="${scheme}://oauth2:${GITLAB_PAT}@${host}/DevSecOps-Platform/central-ci-templates.git"
git clone --quiet "$url" "$WORK/repo" || { echo "CLONE FAILED — project 'DevSecOps-Platform/central-ci-templates' must exist (blank, empty)"; exit 1; }
cd "$WORK/repo"
git checkout -B main --quiet
find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
cp -a "$HERE/../day-3/central-ci-templates/." .   # templates repo source of truth stays in lab/day-3/
git add -A
git diff --cached --quiet && echo "no changes" || git -c user.email=lab@intranet -c user.name="Day3 Lab" commit -qm "feat: Day 4 — gitleaks_gate (hard gate) + sonar_scan (report-only); additive, consumers adopt v1.1.0"
git push "$url" main
echo "pushed. Pipelines: $GITLAB_URL/DevSecOps-Platform/central-ci-templates/-/pipelines"
