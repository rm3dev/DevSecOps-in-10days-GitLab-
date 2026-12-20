# Day 10 — ArgoCD GitOps Cutover (dev-first), Digest Bump, Break-It, Evidence

**Cluster:** kind-dev only (dev namespace) — stage/prod EXPLICITLY out of scope.
**Pinned (verify 2026-12-16):** chart `argo/argo-cd --version 10.20.12` (appVersion v3.6.6); Helm 4.3.3 external-$ref trap — if chart renders broken, fallback = plain manifests + Kustomize path.

## Locked decisions (2026-12-19)

1. **Dev-first cutover** — GitOps push-model retired for dev only; stage/prod stay push-model until a separate decision.
2. **Deploy repo SEPARATE from code repo** (GitOps boundary) — CI repo ≠ deploy repo. Name: `DevSecOps-Platform/deploy-manifests` (private, internal) — adjust if user renames. Digest flow: CI builds → MR bumps digest in deploy repo → ArgoCD syncs.
3. **UI** — reachable via LAPTOP `kubectl port-forward svc/argocd-server 8080:443` → https://localhost:8080 (API-tunnel; no host ports, no socat, shared-host policy intact). CLI remains primary; UI optional convenience.
4. **Chart extras OFF** — applicationset / notifications / dex disabled (lean install; fewer pods, smaller RBAC footprint). Values: `argocd-values.yaml` (committed here with the minimal set).
5. **syncPolicy: automated for dev** with `prune: false`, `selfHeal: true` — prune only after a deliberate decision (Day-10+).
6. **Falco/Kubescape running stays untouched** — Day-10 installs ArgoCD alongside, never instead of.
7. Evidence redaction: no raw IPs/hostnames; capture `argocd app get` Synced/Healthy + digest bump + Break-It (out-of-sync drift detection) + rollback drill.
8. ZAP_TARGET/secondary tools untouched. DAY10-LAB-001 reserved for any suppression needed (Day-4/5 discipline).

## Parts

- Step 1 — preflight (context, nodes, dev smoke 200, Falco/Kubescape Running, helm repo add argo)
- Step 2 — install pinned chart (verify 10.20.12 exists; `helm show chart`; lean values; `--wait --timeout 5m`)
- Step 3 — admin bootstrap (password into variable ONLY — never echoed/saved to evidence; change after lab; document ACTION not value)
- Step 4 — AppProject `dev-apps` (sourceRepos = deploy repo only; destinations = in-cluster `https://kubernetes.default.svc`, namespace dev; clusterResourceWhitelist []; namespaceResourceWhitelist explicit: ConfigMap, Service, Deployment — NOTHING else)
- Step 5 — Application `python-order-dev` (source deploy repo `apps/python-order-service/overlays/dev`, targetRevision main; automated sync prune:false selfHeal:true)
- Step 6 — sync + verify: `argocd app get` → Synced + Healthy; `/health` 200; Falco pods still Running
- Step 7 — digest bump drill: new build → deploy-repo digest PR → ArgoCD auto-sync → rollout
- Step 8 — Break-It: drift (manual kubectl edit) → ArgoCD selfHeal reverts → evidence; misconfig (bad digest in deploy repo) → sync fails, app Degraded → revert PR fixes
- Step 9 — Evidence + close-out (status.html update, README row flip, push batch with go)

## Errata (append as we go)

- (pending Step 2) chart 10.20.12 render check (Helm 4.3.3 $ref trap); extras disable key names (verify exact keys: applicationset/notifications/dex in `helm show values` before install); ArgoCD version verify.
- (pending Step 3) secret name for initial admin password (chart NOTES.txt says `argocd-initial-admin-secret` — verify).
- (pending Step 4/5) `destination.server: https://kubernetes.default.svc` vs `https://in-cluster` nuance (verify docs); AppProject whitelist semantics (empty = deny-all cluster / allow-all namespace — namespace whitelist MUST be explicit).
- Port mapping honesty: argocd-server is ClusterIP — lab access via laptop port-forward ONLY; no host ports (shared-host policy).

## Evidence log (fill as we go)

| Step | Result |
|---|---|
| 1 preflight | _pending_ |
| 2 install | _pending_ |
| 3 bootstrap | _pending_ |
| 4 AppProject | _pending_ |
| 5 Application | _pending_ |
| 6 sync | _pending_ |
| 7 digest bump | _pending_ |
| 8 break-it | _pending_ |
| 9 close-out | _pending_ |
