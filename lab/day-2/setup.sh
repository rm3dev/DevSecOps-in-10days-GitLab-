#!/usr/bin/env bash
# Day 2 Lab — scaffold & push apps to the intranet GitLab. Idempotent.
# Flow per app: clone target repo (works on first run too — empty repo clones fine),
# wipe working tree, overlay the current app source, commit, push. No force, no PAT in config.
# Requires: GITLAB_PAT in env (Personal Access Token, scope: write_repository).
set -euo pipefail

GITLAB_URL="${GITLAB_URL:-http://gitlab:3000}"
APPS_DIR="$(cd "$(dirname "$0")/apps" && pwd)"
WORK="$(mktemp -d /tmp/day2-lab.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

: "${GITLAB_PAT:?set GITLAB_PAT first (export GITLAB_PAT=glpat-...)}"
scheme="${GITLAB_URL%%://*}"; host="${GITLAB_URL#*://}"
auth_url() { echo "${scheme}://oauth2:${GITLAB_PAT}@${host}/$1.git"; }

push_app() {
  local name="$1" path="$2"
  local jobroot="$WORK/$name"
  echo; echo "=== $path"
  git clone --quiet "$(auth_url "$path")" "$jobroot" || { echo "CLONE FAILED — does the project exist (blank, empty)?"; return 1; }
  cd "$jobroot"
  git checkout -B main --quiet
  # wipe working tree (keep .git), overlay fresh source
  find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  cp -a "$APPS_DIR/$name/." .
  git add -A
  if git diff --cached --quiet; then
    echo "no changes — skipping commit"
  else
    git -c user.email=lab@intranet -c user.name="Day2 Lab" commit -qm "feat: initial $name skeleton + CI (Day 2 Lab)"
  fi
  # push from here (no credentials persisted in remote URL: use one-shot)
  git push "$(auth_url "$path")" main
  cd - >/dev/null
}

push_app python-order-service "DevSecOps-Platform/project-alpha/python-order-service"
push_app python-auth-service  "DevSecOps-Platform/project-beta/python-auth-service"
push_app java-payment-service "DevSecOps-Platform/project-alpha/java-payment-service"
push_app go-inventory-service "DevSecOps-Platform/project-alpha/go-inventory-service"

echo
echo "All apps pushed. Watch pipelines:"
echo "  $GITLAB_URL/DevSecOps-Platform/project-alpha/python-order-service/-/pipelines"
echo "  $GITLAB_URL/DevSecOps-Platform/project-alpha/java-payment-service/-/pipelines"
echo "  $GITLAB_URL/DevSecOps-Platform/project-alpha/go-inventory-service/-/pipelines"
echo "  $GITLAB_URL/DevSecOps-Platform/project-beta/python-auth-service/-/pipelines"
echo "(scratch dir auto-cleaned: $WORK)"
