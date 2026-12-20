# Day 10 — ArgoCD GitOps Cutover (dev-first), Digest Bump, Break-It, Evidence

**Cluster:** kind-dev only (dev namespace) — stage/prod EXPLICITLY out of scope.
**Pinned (verified):** chart `argo/argo-cd --version 10.20.12` → **appVersion v3.6.6**, `kubeVersion >=1.25.0-0`, PGP-signed (fingerprint 2B8F22F57260EFA67BE1C5824B11F800CD9D2252). Helm 4.3.3 $ref trap did not materialize (clean `--wait` install).

## Locked decisions (2026-12-19, updated 2026-12-20)

1. **Dev-first cutover** — GitOps push-model retired for dev only; stage/prod stay push-model until a separate decision.
2. **Deploy repo SEPARATE from code repo** — `DevSecOps-Platform/deploy-manifests` (private, internal) — CONFIRMED/created 2026-12-20 (UI, empty project, no README). Digest flow: CI builds → digest bump commit in deploy repo → ArgoCD syncs.
3. **UI** — laptop `kubectl port-forward svc/argocd-server 8080:443` → https://localhost:8080 (API-tunnel; no host ports; shared-host policy intact). CLI optional/absent on host — REST + kubectl used.
4. **Chart extras OFF** — `dex.enabled=false`, `notifications.enabled=false`. **ApplicationSet has NO master toggle** in chart 10.20.12 values (top-level `applicationSet:` exposes only name/replicas/pdb/metrics; no `enabled`) → `applicationset-controller` runs (1 inert pod, zero ApplicationSet CRs created/managed). Accepted, documented.
5. **syncPolicy: automated for dev** with `prune: false`, `selfHeal: true`.
6. **Falco/Kubescape untouched.**
7. Evidence redaction: **no raw IPs/hostnames in this journal** — entries use `<intranet-gitlab>` placeholder; real values live only in cluster configs + laptop kubeconfig. Digests kept (not sensitive).
8. DAY10-LAB-001 not needed — no ZAP/suppression introduced (`zap-ingress.yaml` is actually a NetworkPolicy; zero new findings).

## Parts — status

- Step 1 — preflight ✅ (2026-12-20, host): kind-dev context, nodes Ready, dev smoke 200, Falco DS 3/3, Kubescape operator/kubevuln/node-agents/storage Running; `helm repo add argo` OK.
- Step 2 — install ✅ (2026-12-20 ~20:10 IST): `helm install argocd argo/argo-cd --version 10.20.12 -n argocd --create-namespace -f argocd-values.yaml --wait --timeout 8m` → STATUS: deployed, REVISION 1. Pods all 1/1 Running (`application-controller`, `applicationset-controller`, `redis`, `repo-server`, `server`); `dex` + `notifications` absent.
- Step 3 — admin bootstrap ✅: initial password read into var only, length-checked, **never echoed/stored**; UI login by user confirmed; `argocd-initial-admin-secret` **DELETED** after first login (action only; value never printed).
- Step 4 — AppProject `dev-apps` ✅ (tight, exact-3 whitelist — see Errata #3): destination `https://kubernetes.default.svc` namespace `dev`; clusterResourceWhitelist `[]`; namespaceResourceWhitelist: `""`/Service, `apps`/Deployment, `networking.k8s.io`/NetworkPolicy. sourceRepos: deploy repo only.
- Step 5 — Application `python-order-dev` ✅: source = `deploy-manifests` path `apps/python-order-service/overlays/dev`, targetRevision `main`; automated sync (prune:false, selfHeal:true). Repo credential: **deploy token `argocd-deploy` (read_repository ONLY)** stored as ArgoCD secret `repo-deploy-manifests` (never echoed; intranet gitlab is HTTP — basic auth, lab-accepted).
- Step 6 — sync + verify ✅: `Synced/Healthy`; all 4 resources (Deployment, Service, 2× NetworkPolicy) "unchanged"; dev smoke `/health` **200** at every checkpoint.
- Step 7 — digest bump drill ✅ (2026-12-20 ~21:05–21:19 IST): deploy-repo commit bumps base digest `54dd27d7…`→`0b40ccdd…` (commit `7a1d355`) → **ArgoCD automated sync, zero human action** → deployment rolled → Synced/Healthy → smoke 200. Two revert commits followed (`c2343e6` silent push by user; then accidental revert-of-revert `1bf4e1e`), restored to live digest with single commit `59d2175` → Synced/Healthy, smoke 200. (See Errata #5.)
- Step 8 — Break-It ✅ (self-heal proven): `kubectl scale deploy/order-service --replicas=3` out-of-band → annotate hard refresh → **ArgoCD auto-reverted to git value 1** → Synced/Healthy within seconds. ("Misconfig digest → Degraded → revert PR" variant NOT run — optional Day-10+ extension; not claimed.)
- Step 9 — Evidence + close-out (this file; journal commit pending explicit go; README/status rows pending decision).

## Errata (real, in order)

1. **Chart 10.20.12 extras**: `dex:` and `notifications:` top-level keys with `enabled: true` default — verified via `helm show values` and disabled. `applicationSet` has **no `enabled` toggle** (only pdb/metrics) → controller present but inert. Install was clean despite Helm 4.3.3 ($ref trap did not trigger).
2. **NetworkPolicy API group**: whitelist initially used core group `""` for NetworkPolicy → sync REJECTED ("resource networking.k8s.io:NetworkPolicy is not permitted in project dev-apps"). Root-caused: NetworkPolicy lives in `networking.k8s.io`, not core. Also `zap-ingress.yaml` turned out to be a **NetworkPolicy** (`allow-zap-ingress`) — no Ingress/ConfigMap anywhere in the overlay → whitelist trimmed to exact-3.
3. **In-cluster git DNS**: `gitlab:3000` does NOT resolve from pods (CoreDNS NXDOMAIN). First fix attempt: CoreDNS `hosts` stanza `gitlab → <kind-gateway>` — **insufficient**: resolvers use search-list expansion (`gitlab.<ns>.svc.cluster.local`, `gitlab.svc.cluster.local`, `gitlab.cluster.local`) which never matches the bare hosts entry (busybox test proved NXDOMAIN). **Actual fix: static Service + manual Endpoints** in `argocd` namespace (`gitlab` ClusterIP:3000 → kind docker-network gateway:3000 → host `-p 3000` gitlab docker). Resolution + sync green. CoreDNS stanza left in place (redundant, harmless; `kubectl replace` of the backup conflicted on resourceVersion and was abandoned — surgical removal optional). Service/Endpoints must be updated if repo URL host changes.
4. **ArgoCD initial secret**: confirmed exists under chart note (`argocd-initial-admin-secret`); login verified by user; **secret deleted** post-login. Nothing about its value persisted anywhere.
5. **Double-revert incident (process)**: drill revert was pushed silently by user (`c2343e6`) without paste-back; agent then issued `git revert HEAD` assuming not reverted → created `1bf4e1e` (content back to drill state, digest `0b40ccdd…` live again). Restored via one clean commit `59d2175` (sed to `54dd27d7…`) → auto-sync → Synced/Healthy, smoke 200. **Lesson: always `git log --oneline` + `git status -sb` before any revert; never assume push state from silence.** Deploy-repo commits carry default author identity ("Your Name <you@example.com>") — cosmetic; set git identity on host if desired.
6. **Smoke test endpoint**: `http://127.0.0.1:31081/health` = 200 at every Day-10 checkpoint (pre-install, post-install, post-drill, post-restore, post-self-heal).
7. **st/prod untouched**; no host ports opened; no cluster recreate; no Falco/Kubescape changes; ZAP config untouched.

## Deploy repo state (`deploy-manifests`, branch `main`)

`adf94d7` seed (digest-pinned to live `54dd27d7…`; 7 files; seccomp RuntimeDefault; dev overlay NodePort 31081 + allow-zap-ingress) → `7a1d355` drill bump → `c2343e6` revert → `1bf4e1e` revert-of-revert → `59d2175` restore. Seed + drill both pushed to GitHub-style flow (root push over intranet HTTP basic auth, `glpat`-style).

## Evidence log

| Step | Result |
|---|---|
| 1 preflight | ✅ green (2026-12-20; smoke 200; Falco DS 3/3; Kubescape running) |
| 2 install | ✅ deployed, REVISION 1, ~43s rollout after pull; lean (dex/notifications absent) |
| 3 bootstrap | ✅ UI login OK; initial admin secret deleted; no values printed |
| 4 AppProject | ✅ `dev-apps`, exact-3 whitelist, empty cluster whitelist, dev ns only |
| 5 Application | ✅ `python-order-dev`, auto sync (prune false / selfHeal true); deploy token read-only |
| 6 sync | ✅ Synced/Healthy; all resources "unchanged" (zero live diff) |
| 7 digest bump | ✅ push → auto-sync → rollout → 200; restore to 54dd27d7 → 200 |
| 8 break-it | ✅ selfHeal: out-of-band scale 3 → auto-revert to 1, Synced/Healthy |
| 9 close-out | ⏳ journal doc updated; journal commit/push + status.html flip pending go |

## Open items / gaps (honest)

- Vault kubeconfigs **expired 2026-12-20T05:32Z** (Day-6 Part A re-init overdue; CI unaffected; manual kubectl fine).
- **PAT still un-revoked** (~14× over-exposure). Revoke.
- falcosidekick `admin:admin` rotation pending (ClusterIP-only, lab).
- CoreDNS hosts stanza redundant (left, documented) — remove only via surgical edit if desired; not required.
- `applicationset-controller` runs inert (no chart toggle) — accepted for lab.
- Deploy repo: HTTP basic auth intranet-only, read-only deploy token, default git author identity — cosmetic.
- Deploy repo is a **lab seed of live state, NOT a production promotion flow**: CI is not yet wired to bump the digest (today's bump was manual sed/commit). Day-10+ extension: wire CI → deploy-repo digest PR → ArgoCD.
- Break-it "bad digest" variant not run; optional.
- README.md status row + docs/day-9-status.html flip not done — pending user decision + explicit **go** for journal push.
- Journal push pending user go; deploy-repo pushes already happened (drill).
