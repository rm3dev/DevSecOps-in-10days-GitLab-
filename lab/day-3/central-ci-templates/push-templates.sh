#!/usr/bin/env bash
# Day 3 Lab — idempotent push of central-ci-templates to the intranet GitLab.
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
cp -a "$HERE/central-ci-templates/." .
git add -A
git diff --cached --quiet && echo "no changes" || git -c user.email=lab@intranet -c user.name="Day3 Lab" commit -qm "feat: central CI templates v1 (python/maven/go) + contract + sanity pipeline"
git push "$url" main
echo "pushed. Pipelines: $GITLAB_URL/DevSecOps-Platform/central-ci-templates/-/pipelines"
