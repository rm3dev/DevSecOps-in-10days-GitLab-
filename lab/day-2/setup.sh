#!/usr/bin/env bash
# Day 2 Lab — scaffold & push apps to the intranet GitLab (ideally run ON the server).
# Requires: GITLAB_PAT in env (Personal Access Token, scope: write_repository).
# Usage:   export GITLAB_PAT=glpat-xxxxxxxx
#          bash setup.sh
set -euo pipefail

GITLAB_URL="${GITLAB_URL:-http://gitlab:3000}"
APPS_DIR="$(cd "$(dirname "$0")/apps" && pwd)"

: "${GITLAB_PAT:?set GITLAB_PAT first (export GITLAB_PAT=glpat-...)}"

push_app() {
  local name="$1" path="$2"
  local jobroot="$APPS_DIR/$name"
  echo; echo "=== $path  ($jobroot)"
  rm -rf "$jobroot/.git"
  cd "$jobroot"
  git init -b main -q
  git add -A
  git -c user.email=lab@intranet -c user.name="Day2 Lab" commit -qm "feat: initial $name skeleton + CI (Day 2 Lab)"
  # one-shot authenticated push; PAT never stored in .git/config
  git push "https://oauth2:${GITLAB_PAT}@${GITLAB_URL#http://}/$path.git" main
  cd - >/dev/null
}

push_app python-order-service "DevSecOps-Platform/project-alpha/python-order-service"
push_app python-auth-service  "DevSecOps-Platform/project-beta/python-auth-service"
push_app java-payment-service "DevSecOps-Platform/project-alpha/java-payment-service"

echo
echo "All apps pushed. Watch pipelines:"
echo "  $GITLAB_URL/DevSecOps-Platform/project-alpha/python-order-service/-/pipelines"
echo "  $GITLAB_URL/DevSecOps-Platform/project-alpha/java-payment-service/-/pipelines"
echo "  $GITLAB_URL/DevSecOps-Platform/project-beta/python-auth-service/-/pipelines"
