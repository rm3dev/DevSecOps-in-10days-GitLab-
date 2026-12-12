#!/usr/bin/env bash
# Day 2 Lab — scaffold & push apps to the intranet GitLab.
# Runs from INSIDE the devsecops clone without dirtying it:
# each app is copied to a scratch dir, git-inited THERE, then pushed.
# Requires: GITLAB_PAT in env (Personal Access Token, scope: write_repository).
set -euo pipefail

GITLAB_URL="${GITLAB_URL:-http://gitlab:3000}"
APPS_DIR="$(cd "$(dirname "$0")/apps" && pwd)"
WORK="$(mktemp -d /tmp/day2-lab.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

: "${GITLAB_PAT:?set GITLAB_PAT first (export GITLAB_PAT=glpat-...)}"

push_app() {
  local name="$1" path="$2"
  local jobroot="$WORK/$name"
  echo; echo "=== $path"
  cp -a "$APPS_DIR/$name" "$jobroot"
  cd "$jobroot"
  git init -b main -q
  git add -A
  git -c user.email=lab@intranet -c user.name="Day2 Lab" commit -qm "feat: initial $name skeleton + CI (Day 2 Lab)"
  # one-shot authenticated push; keeps original scheme (http for intranet lab)
  local scheme="${GITLAB_URL%%://*}" host="${GITLAB_URL#*://}"
  git push "${scheme}://oauth2:${GITLAB_PAT}@${host}/${path}.git" main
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
echo "  $GITLAB_URL/DevSecOps-Platform/project-beta/python-auth-service/-/pipelines"
echo "  $GITLAB_URL/DevSecOps-Platform/project-alpha/go-inventory-service/-/pipelines"
echo "(scratch dir auto-cleaned: $WORK)"
