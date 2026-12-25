# 📝 Prompt Used — Day 10 Reading

> Saved for reference. For the Day 10 commute guide: **ArgoCD GitOps cutover — Phase-2 pull-based promotion; digest bump in a deploy (GitOps) repo replaces `kubectl set image` from CI.** Write-time pins verified 2026-12-16: argo-cd v3.6.6 (Helm 4.3.3 `$ref` refusal), argo-helm chart 10.20.12 / appVersion v3.6.6, per-cluster ArgoCD dev-first, Kustomize `images:` `digest:` override, AppProject whitelist semantics, separate deploy repo as recommended pattern.
> **Note:** this prompt was used on 2026-12-16 (Day-10 reading save, commit `3d2bbc6`) but never landed in the repo; the body below is recovered **verbatim** from the owner's paste on 2026-12-25. Trailing copy-artifact (`*_`) dropped. No content altered.
> Host-hygiene applies to anything derived from it: host-name-free output, placeholders only, no secrets/PATs/kubeconfigs.

---

You are a senior principal DevSecOps architect mentoring a 10-day DevSecOps sprint. Write DAY 10 READING as a deep, offline-friendly study guide. Style like the prior readings: commute-reading, ASCII diagrams, Hinglish where natural, concrete commands, honest limits. Do not copy Day 1–9 prose; reference them by name only. Do not invent rule IDs, CRD markers, chart values, flags, image tags, or release notes. If write-time verification is required, mark “verify on docs”. Keep host names out of the document. Never include secrets, tokens, PATs, kubeconfigs, or credential values — use placeholders only.

Context — Day 1–9 done/assumed, referenced only by name:

Day 2: 4 apps, JS/TS? no — Python/Java/Go, tests, artifacts
Day 3: central templates v1.3.0, thin consumers
Day 4: Gitleaks hard gate, SonarQube CE quality gate
Day 5: Kaniko builds, Trivy digest scan, Kubescape CLI gate, templates v1.3.0, DAY5-LAB-002 seccomp residual
Day 6: Vault server mode 2.2.2, Shamir unseal, KV v2, GitLab id_tokens → Vault JWT, per-cluster gitlab-deployer, TokenRequest kubeconfigs
Day 7: Build Once / Promote Anywhere — digest sha256:fca2ee7c… (never rebuilt), dotenv KANIKO_DIGEST, dev auto → stage/prod manual GitLab environments, resource_group
Day 8: ZAP digest-tied DAST, non-prod only, NodePort 31081/31082/31083
Day 9: Falco (modern eBPF preference, kind-node visibility limits), Kubescape Operator vs CLI, admission starts disabled/Ignore — not enforce; DAY5-LAB-002 seccomp close-out; ci-runtime-reader SA pattern; digest identity contract.

Day 10 goal:

Move from Phase 1 push-based deploy (kubectl set image from CI) to Phase 2 pull-based GitOps using ArgoCD.
Promotion becomes a Git commit/PR bumping the image digest, not a pipeline kubectl.
Prove ArgoCD does NOT break the digest chain: what got Trivy/ZAP-scanned is what ArgoCD syncs and what Falco watches.

Pins / verification rules — verify at write time, do not trust from memory:

Argo CD itself: verify latest stable from github.com/argoproj/argo-cd/releases and endoflife.date/argo-cd. As of last check 2026-12-16: v3.6.6.
Helm chart (community, argoproj/argo-helm): verify https://argoproj.github.io/argo-helm/index.yaml. As of last check: chart 10.20.12, appVersion v3.6.6, created 2026-12-14. Do NOT blindly copy artifacthub; its cached page can be badly stale.
If any Helm source/chart with external $ref in values.schema.json is used, note Argo CD v3.6.6 ships Helm 4.3.3 which refuses external schema $ref resolution; our lab should prefer plain manifests + Kustomize and avoid this trap unless a chart truly requires it. spec.source.helm.skipSchemaValidation: true is a deliberate escape hatch, not a default — verify semantics on docs before using.
Kubernetes API: kindest/node:v1.31.4 unless the lab host was deliberately refreshed — verify.
kind: verify installed CLI; do not floating-install.
GitLab registry: <gitlab-host>:3050/gitlab:3050 as used in prior days — verify mirror path, not from memory.
HTTP vs HTTPS intranet GitLab: ArgoCD repo connectivity must be handled honestly (lab-only insecure/plain-HTTP options ONLY in a throwaway lab with explicit docs verification; never recommend disabling TLS verification as a production pattern).

Must include, structured as a guide with TOCs, ASCII diagrams, key takeaways, interview questions:

PRE-FLIGHT / CE HONESTY

GitLab CE has no native ArgoCD management plane and no native “click to enable GitOps”; ArgoCD is self-managed software.
Phase 1 kubectl push was a stepping stone, not the end-state.
Day-10 does NOT reopen Day-6 Vault re-init, Day-7 digest promotion, Day-8 ZAP policy, or Day-9 admission decisions. It changes the actor that applies manifests, not the digest identity contract.
Kubescape Operator + Falco plan per docs/DevSecOps-Project-Discussion.md says installed in all 3 clusters eventually; Day-9 decision was dev-first, expand only with triage cadence. Keep that honesty: Day-10 may install ArgoCD for dev-first and describe stage/prod expansion explicitly.

TOPIC 1 — GitOps model & ArgoCD architecture

Pull model vs push model: why Phase 1 was necessary and why Phase 2 sucks less.
Core ArgoCD objects — be precise and mark verify-on-docs where needed:
Namespace argocd
API Server, repo-server, application-controller, applicationset-controller, Redis
AppProject (sourceRepos, destinations, clusterResourceWhitelist/namespaceResourceWhitelist)
Application (source repo/path/revision, destination, syncPolicy automated/selfHeal/prune, automated vs manual)
Repo credentials as Kubernetes Secret / argocd repo add — never commit to Git
Optional ApplicationSet — mention but do NOT make it required
Sync mechanics:
desired vs live state, OutOfSync/Synced, Healthy/Degraded/Progressing
sync waves, resource hooks, pruning vs self-heal vs ignoreDifferences — explain each with a concrete example and a warning
hook phases and why hooks do not leak secrets
automated sync for dev is acceptable; stage/prod should stay manual/PR-driven, NOT unguarded automated
Cluster topology decision matrix — do NOT hand-wave this:
Option A: management/control cluster pattern (one ArgoCD manages dev/stage/prod via registered clusters)
Option B: per-cluster ArgoCD (each cluster syncs itself from its own overlay path; simplest for kind lab, no cross-cluster API/network coupling)
Discuss trade-offs for kind-on-host: API reachability, credentials distribution, blast radius, rollback, operational simplicity. Pick ONE recommended lab pattern and justify; present the other honestly.
RBAC:
ArgoCD SA is NOT gitlab-deployer and NOT ci-runtime-reader
ArgoCD needs its own narrowly-scoped permissions per destination (ideally per AppProject/destination), separate from CI SA
gitlab-deployer loses its kubectl apply job once ArgoCD cutover completes; CI keeps read-only smoke/runtime-canary rights only
Vault angle: ArgoCD stores cluster credentials itself; do not put kubeconfigs in Git; if Vault holds bootstrap credentials, document the cluster-registration step as one-time bootstrap, then remove scratch material

TOPIC 2 — Promotion flow as Git commits + digest contract

End-to-end Phase-2 flow:
git tag/merge → CI builds → Kaniko digest sha256:X
→ Trivy/Kubescape on digest X → dev deploy via Git bump → smoke/ZAP/runtime verify
→ stage PR bump digest → human merge → ArgoCD sync stage → smoke
→ prod PR bump digest → human merge → ArgoCD sync prod → smoke only
Deploy repo strategy — choose one and justify:
Single app repo with k8s/base + k8s/overlays/{dev,stage,prod} — simpler, noisier
Separate *-deploy repo — recommended for clean promotion audit and less blast radius
Compare with Day-7’s templated kubectl set image flow; show the exact CI job that changes (it’s no longer kubectl set image; it becomes “kustomize edit set image + commit/push or PR bump”)
Kustomize specifics:
kustomization.yaml images: digest override
kustomize edit set image name=...@sha256:<digest> — verify exact syntax on installed kustomize/docs
Do not use latest; do not “retag same digest”; do not bump to a mutable tag
Git UX:
dev: CI direct commit/push to main (or deploy/dev branch) auto-sync
stage/prod: PR to deploy repo → human review → merge → ArgoCD sync (manual or automated-after-merge; be explicit)
branch protection still applies; digests must match the scanned artifact
Drift & rollback:
drift = cluster state ≠ Git; ArgoCD OutOfSync
rollback = revert the digest bump commit / argocd app rollback — explain both and when each is safe
pruning: never enable blindly on prod; prune is a delete operation with blast radius
self-heal: enables automatic revert; trade-off with emergency manual change

TOPIC 3 — Admission/Falco/ZAP continuity + Day-10 operational model

ArgoCD sync goes through the SAME API server admission chain as kubectl — Day-9 admission policy still applies before-sync.
Falco conversation does NOT change: watches pods/syscalls, not pipelines; cutover irrelevant to Falco.
ZAP conversation does NOT change: tied to deployed digest in dev/stage; NOT active prod.
Post-cutover verification checklist:
argocd app get Synced + Healthy
smoke job green against NodePort 31081/31082/31083
runtime canary log line present (Falco/operator pods healthy)
optional evidence: ZAP report attached to the same pipeline/digest
Day-10 operational model:
app-of-apps pattern — mention only if useful; do not require it
ArgoCD UI/CLI exposure: do not expose publicly; lab uses intranet NodePort/port-forward; TLS/auth honest limitations
SSO via GitLab OIDC possible — verify on docs; lab can use local bootstrap admin only, then disable/change password
notifications/webhook back to CI or Mattermost/Slack — optional, do not hand-wave

LAB REQUIREMENTS (30–45 min)
Must be dev-first, reproducible, and honest:

Preflight: Day-9 state green; correct kubectl context; digest exists in registry
Install pinned ArgoCD chart (verify exact values keys; app disabled-by-default options NOT needed)
Reset/retrieve bootstrap admin password — never print secret values in final evidence docs; use argocd CLI patterns with placeholders
Create AppProject with tight sourceRepos/destinations
Create Application for python-order-service dev overlay pointing at deploy repo path
argocd app sync → verify Synced/Healthy → smoke curl
Digest bump simulation: kustomize edit set image old→new digest → Git commit → observe auto-sync
Break-it: apply an OutOfSync/bad manifest → observe degraded state → revert commit → sync → healthy
Stage path walkthrough: same app, overlays/stage, manual sync, NO auto prune
Hold/revert: uninstall/cleanup decision documented
Evidence: lab/day-10/Day-10-Lab.md with commands, outputs, decisions, dates — NO secrets, NO kubeconfigs, NO tokens

Accuracy guardrails

Do not invent Application CRD schema; mark uncertain fields verify-on-docs.
Do not promise “GitOps eliminates kubectl forever”; kubectl still used for break-glass and read-only RBAC.
Do not conflate ArgoCD CLI login state with RBAC authorization.
Do not recommend --insecure-skip-tls-verify as normal pattern; lab-only caveat only if unavoidable and documented.
Do NOT silently flip stage/prod to automated sync; manual/PR + environment approvals stay.
Do NOT enable automated prune on prod by default.
Keep “verify on docs” markers for anything not write-time verified.
Pin everything: chart version, appVersion, namespace, image tags, NodePorts, paths.
Host-name-free output. No PAT echoed. No kubeconfig committed.

Deliverable shape

Title + assumed-done callout + pins + “verify on docs” legend
Table of contents
Topic 1 / 2 / 3 sections with diagrams, takeaways, interview questions
Top 5 Gotchas table
30–45 min Lab with exact commands and evidence checklist
Commute tip + one-line closing mental model:
“Day 10 replaces kubectl with a loop: Git desired-state → ArgoCD sync → admission gate → runtime watch — same digest, same evidence, different actor.”
Forced “Days 1–9 by name only” rule — no copying their content.
Closing note: Day-10 lab does not auto-close without executing on lab host; reading ≠ execution evidence.

Write the full study guide now. Keep Hinglish voice, keep technical precision, keep honesty markers, keep host-name-free constraint.

---

*Saved on 2026-12-16 (retroactively archived to the repo on 2026-12-25)*
