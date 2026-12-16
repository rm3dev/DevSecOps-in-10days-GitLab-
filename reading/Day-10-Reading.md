# DAY 10 READING — GitOps Cutover with ArgoCD: Same Digest, Same Evidence, Different Actor

> **Assumed done / reference-only:** Day 1, Day 2, Day 3, Day 4, Day 5, Day 6, Day 7, Day 8, Day 9.  
> This guide does **not** re-teach them. It only names them where the Day-10 contract depends on them.

---

## Pins / Verification Legend

**“verify on docs”** matlab: execution se pehle official docs / release page / chart index / installed binary version check karo. Memory se flag, CRD field, chart value, image tag, ya release note mat likho.

| Item | Pinned lab target / rule | Verification note |
|---|---|---|
| Argo CD | **v3.6.6** as of last check 2026-12-16 | verify `github.com/argoproj/argo-cd/releases` and `endoflife.date/argo-cd` before install |
| Argo CD Helm chart | community chart `argoproj/argo-helm`, chart **10.20.12**, appVersion **v3.6.6**, created 2026-12-14 | verify `https://argoproj.github.io/argo-helm/index.yaml`; do **not** trust stale cached pages (artifacthub can lag badly) |
| Helm schema behaviour | Argo CD v3.6.6 ships Helm 4.3.3; external `$ref` in `values.schema.json` is **refused**, not merely “may” be refused | verify on docs; lab uses plain manifests + Kustomize to avoid this trap |
| `skipSchemaValidation` | `spec.source.helm.skipSchemaValidation: true` is an escape hatch, not default | verify semantics before use; it disables all schema validation, not only remote `$ref`s |
| Kubernetes node image | `kindest/node:v1.31.4` unless lab host deliberately refreshed | verify actual cluster version |
| kind CLI | pinned installed version; no floating install | verify `kind version` |
| Argo CD CLI | pinned client compatible with server v3.6.6 | verify `argocd version --client` / `argocd version` |
| Kustomize CLI | pinned internal toolbox version | verify `kustomize version` |
| Container registry | `<registry-host>:3050` / prior-day registry path | verify mirror path from Day-5/6/7 setup; do not guess |
| Smoke NodePorts | dev/stage/prod = **31081 / 31082 / 31083** | verify actual Service NodePorts from Day-8 |
| Deploy repo | `<deploy-repo-url>` placeholder | private repo auth must be handled as credential boundary; never commit secrets |
| Host names | kept out of this doc | use placeholders in commands/evidence |
| Committed evidence | redact raw IPs, hostnames, tokens, kubeconfigs | `lab/day-10/Day-10-Lab.md` should be commit-safe |

---

## Table of Contents

1. **Pre-flight / CE Honesty**
2. **Topic 1 — GitOps Model & ArgoCD Architecture**
   - Pull vs push
   - Core ArgoCD objects
   - Sync mechanics
   - Cluster topology decision matrix
   - RBAC and credential boundaries
   - Key takeaways / interview questions
3. **Topic 2 — Promotion Flow as Git Commits + Digest Contract**
   - End-to-end Phase-2 flow
   - Deploy repo strategy
   - CI job change: from `kubectl set image` to digest-bump commit
   - Kustomize digest override
   - Git UX per environment
   - Drift, rollback, prune, self-heal
   - Key takeaways / interview questions
4. **Topic 3 — Admission / Falco / ZAP Continuity + Day-10 Operational Model**
   - ArgoCD sync and admission chain
   - Falco continuity
   - ZAP continuity
   - Post-cutover verification checklist
   - Operational model: app-of-apps, UI/CLI, SSO, notifications
   - Key takeaways / interview questions
5. **Top 5 Interview Gotchas for Day 10**
6. **30–45 Minute Lab**
7. **Commute Tip + Closing Mental Model**

---

# PRE-FLIGHT / CE HONESTY

Seedhi baat:

> **GitLab CE has no native ArgoCD management plane.**  
> There is no “click to enable GitOps”.  
> ArgoCD is self-managed software you install, configure, secure, and operate.

Day 7 ka Phase-1 push model — `kubectl set image` from CI — ek stepping stone tha, end-state nahi. Phase 1 ne ye cheezein sikhayi:

- digest handoff
- Vault handshake
- per-cluster RBAC
- smoke tests
- runtime canary
- manual promotion discipline

Day 10 usi discipline ko **Git desired-state** mein convert karta hai.

### Day 10 kya NOT karta hai

Day 10 ye decisions reopen nahi karta:

- Day 6 Vault re-init / Shamir / KV v2 policy model
- Day 7 digest promotion contract
- Day 8 ZAP non-prod policy
- Day 9 Falco visibility limits
- Day 9 Kubescape Operator admission stance: disabled/audit first, enforce later

Day 10 changes the **actor that applies manifests**:

```text
Phase 1: CI job → kubectl → API server
Phase 2: CI commit → ArgoCD → API server
```

But digest identity contract same rahega:

> **What got Trivy/ZAP-scanned is what ArgoCD syncs, and what Falco watches.**

### Runtime security expansion honesty

Day-9 plan ke hisaab se Falco + Kubescape Operator eventually all 3 clusters mein chahiye, lekin Day-9 decision tha: **dev-first**, expand only with triage cadence.

Day 10 bhi wahi honesty follow karega:

```text
ArgoCD: dev-first install
stage/prod: explicit expansion plan, not silent auto-promotion
```

Evidence docs are commit-safe only if redacted: no raw IPs, hostnames, tokens, kubeconfigs, or secret values in `lab/day-10/Day-10-Lab.md`.

---

# TOPIC 1 — GitOps Model & ArgoCD Architecture

## 1.1 Pull model vs push model: Phase 1 necessary, Phase 2 sucks less

### Push model — Phase 1

```text
GitLab CI job
   │
   │ kubectl apply / kubectl set image
   ▼
Kubernetes API server
   │
   ▼
Pods
```

Push model ka faayda:

- simple
- CI ko cluster credential chahiye
- immediate feedback
- Day 6/7 RBAC aur Vault handshake seekhne ke liye achha tha

Push model ka bura:

- cluster credential CI job ke paas aata hai
- desired state cluster mein hota hai, Git mein nahi
- rollback/audit pipeline-centric hota hai
- manual `kubectl` drift easily hide ho sakta hai
- stage/prod promotion ka evidence pipeline clicks pe depend karta hai

### Pull model — Phase 2

```text
Git deploy repo = desired state
        │
        │ ArgoCD polls/watches
        ▼
ArgoCD application-controller
        │
        ▼
Kubernetes API server
        │
        ▼
Pods
```

Pull model ka faayda:

- Git = source of truth
- promotion = commit/PR
- audit = Git history + ArgoCD history
- CI ko destination cluster kubeconfig nahi chahiye (in-cluster ArgoCD pattern)
- stage/prod ko PR-driven banane ka natural path milta hai
- ArgoCD sync bhi API server ke through jaata hai, so admission chain intact rehta hai

Pull model ka bura:

- Ek aur control-plane component: ArgoCD
- ArgoCD khud credentials store karta hai
- sync policy galat ho to prune/self-heal blast radius badh sakta hai
- Helm/Kustomize/repo auth traps hain
- “GitOps = no kubectl” illusion dangerous hai; break-glass kubectl ab bhi chahiye

### Comparison table

| Aspect | Phase 1 push | Phase 2 pull |
|---|---|---|
| Actor | GitLab CI job | ArgoCD controller |
| Desired state | Cluster + CI temp manifest | Git deploy repo |
| Promotion | manual pipeline click | commit/PR digest bump |
| Audit trail | pipeline + Vault audit + env history | Git history + ArgoCD history + pipeline |
| Cluster creds in CI | yes | ideally no for in-cluster ArgoCD |
| Drift detection | weak/manual | native OutOfSync |
| Rollback | re-run old job / explicit digest job | revert Git commit / ArgoCD rollback (with caveats) |
| Risk | CI credential leak | ArgoCD misconfig / prune / self-heal |

Architect line:

> Phase 1 seekhne ke liye theek tha. Phase 2 production-grade auditability ke liye better hai, but sirf tab jab sync policy, RBAC, aur digest contract disciplined ho.

---

## 1.2 Core ArgoCD objects — precise, with verify markers

### Namespace

```text
argocd
```

ArgoCD control plane generally namespace `argocd` mein install hota hai. Verify chart defaults.

### Components

| Component | Role | Day-10 note |
|---|---|---|
| API server | UI/API/CLI backend | authn/authz boundary |
| repo-server | fetches Git/Helm/Kustomize source | network/repo credential boundary |
| application-controller | reconciles desired vs live state | Kubernetes RBAC subject |
| applicationset-controller | generates Applications from templates | optional; default chart may install it — not required for Day-10 flow |
| notifications-controller | notifications/webhooks | optional; default chart may install it — verify before relying on it |
| dex | SSO/federated auth | optional; default chart may install it — lab can use bootstrap admin |
| Redis | caching/queueing | verify chart dependency |

Exact Deployment/StatefulSet names verify after install. Default chart resource cost is not trivial: capacity check before stage/prod expansion.

### `AppProject`

`AppProject` is a tenancy/boundary object.

Important fields — verify exact schema:

| Field | Purpose |
|---|---|
| `sourceRepos` | which Git repos Applications in this project may use |
| `destinations` | which cluster/namespace Applications may target |
| `clusterResourceWhitelist` | cluster-scoped resources allowed |
| `namespaceResourceWhitelist` | namespace-scoped resources allowed |
| `namespaceResourceBlacklist` | namespace-scoped resources forbidden |
| `clusterResourceBlacklist` | cluster-scoped resources forbidden |

Semantics trap — verify on docs for your version: empty `sourceRepos` denies all repos; empty `destinations` denies all destinations; empty `clusterResourceWhitelist` denies all cluster-scoped kinds; but empty `namespaceResourceWhitelist` allows **all** namespaced kinds. For tight control list namespace kinds explicitly; for “allow all except RBAC”, use blacklist deliberately.

Day-10 lab mein `AppProject` ko narrow rakho:

```text
sourceRepos: only deploy repo
destinations: only local cluster + dev namespace
clusterResourceWhitelist: empty unless needed
namespaceResourceWhitelist: only required kinds
```

### `Application`

`Application` = one desired-state sync unit.

Important fields — verify exact schema:

| Field | Purpose |
|---|---|
| `spec.source.repoURL` | deploy repo URL |
| `spec.source.targetRevision` | branch/tag/commit |
| `spec.source.path` | overlay path, e.g. `apps/python-order-service/overlays/dev` |
| `spec.destination.server` | destination cluster API endpoint |
| `spec.destination.namespace` | target namespace |
| `spec.syncPolicy.automated` | auto-sync policy |
| `spec.syncPolicy.automated.prune` | delete resources removed from Git |
| `spec.syncPolicy.automated.selfHeal` | revert live drift |
| `spec.syncPolicy.syncOptions` | optional sync behaviours |

For in-cluster ArgoCD, destination server often:

```text
https://kubernetes.default.svc
```

Verify for your cluster/chart.

### Repo credentials

Private deploy repo credentials must live as Kubernetes Secret / ArgoCD repo configuration, not in Git.

Patterns:

- `argocd repo add` CLI
- declarative repo Secret / repository-credentials pattern

Exact Secret keys / CLI flags verify on docs. If the deploy repo uses a token, never paste it into commit messages, evidence docs, or shell history snapshots.

Rule:

> Never commit repo tokens, PATs, kubeconfigs, or credential values.

### ApplicationSet

Optional. Useful for many apps/envs. Day 10 lab ko required nahi karta. Mention only.

---

## 1.3 Sync mechanics: desired vs live, states, waves, hooks, prune, self-heal

### State model

| State | Meaning |
|---|---|
| `Synced` | live state matches desired Git state |
| `OutOfSync` | live state differs from Git |
| `Healthy` | resource is functioning as expected |
| `Degraded` | resource unhealthy / failing |
| `Progressing` | rollout/update happening |
| `Missing` | resource not found in cluster |

Exact health evaluation per resource kind verify on docs.

### Sync waves

Annotation example — verify exact annotation:

```yaml
metadata:
  annotations:
    argocd.argoproj.io/sync-wave: "-1"
```

Use case:

```text
wave -1: ConfigMap
wave 0: Deployment
wave 1: PostSync smoke Job
```

Warning:

> Sync waves ordering helper hain, readiness substitute nahi. Deployment ready na ho to wave 1 bhi fail ho sakta hai.

### Resource hooks

Hook phases include `PreSync`, `Sync`, `PostSync`, `SyncFail` — verify exact supported phases and hook deletion policy.

Example: PostSync smoke Job.

Warning:

> Hooks do not leak secrets by magic. Agar hook Job ke args/env mein secret daaloge, leak ho sakta hai. Hooks ko existing ServiceAccount / mounted secret pattern se chalao, aur output redact karo.

### Prune vs self-heal vs ignoreDifferences

| Mechanism | What it does | Concrete example | Warning |
|---|---|---|---|
| `prune: true` | Git se hataye gaye resources ko cluster se delete karta hai | `Service` overlay se delete → ArgoCD deletes live Service | prod pe blind prune dangerous |
| `selfHeal: true` | manual live drift ko Git state pe reset karta hai | admin `kubectl scale` karta hai → ArgoCD resets replicas | emergency manual changes revert ho sakte hain; HPA/controllers ke saath fight kar sakta hai |
| `ignoreDifferences` | specified JSONPath differences ko ignore karta hai | HPA-managed replicas, mutating webhook injected fields | overuse se real drift hide ho sakta hai |

Recommended Day-10 stance:

| Env | automated sync | prune | selfHeal |
|---|---:|---:|---:|
| dev | yes | false | allowed only with documented scope; HPA interplay verified |
| stage | no/manual or PR-gated | false | false initially |
| prod | no/manual | false | false initially |

Line:

> Dev auto-sync acceptable hai. Stage/prod unguarded automated sync nahi.

Rollback caveat — verify on docs: **`argocd app rollback` cannot be performed against an application with automated sync enabled.** For dev auto-sync apps, Git revert is the rollback path.

Note on HPA: if a Deployment is HPA-managed, dropping `replicas:` from Git and/or using `ignoreDifferences` for `/spec/replicas` is the normal fix — not "turn off self-heal and hope".

---

## 1.4 Cluster topology decision matrix — no hand-waving

### Option A: management/control cluster pattern

Ek ArgoCD instance dev/stage/prod clusters ko registered clusters ke through manage karta hai.

```text
        ┌──────────────────┐
        │ ArgoCD control   │
        │ cluster          │
        └───────┬──────────┘
                │ registered cluster creds
       ┌────────┼────────┐
       ▼        ▼        ▼
     dev      stage     prod
```

Pros:

- central UI/API
- single AppProject/Application pattern
- cross-env visibility easier
- mature multi-cluster GitOps common pattern

Cons:

- control cluster ko stage/prod API reachability chahiye
- cluster credentials distribution/blast radius centralized
- kind-on-host network mapping complexity badh jaati hai
- rollback of ArgoCD control plane = multi-cluster impact
- Vault/bootstrap credential handling heavier

### Option B: per-cluster ArgoCD

Har cluster apna ArgoCD install karta hai aur apne overlay path ko sync karta hai.

```text
dev cluster   → ArgoCD-dev   → overlays/dev
stage cluster → ArgoCD-stage → overlays/stage
prod cluster  → ArgoCD-prod  → overlays/prod
```

Pros:

- simplest for kind lab
- no cross-cluster API reachability needed
- credentials stay local to cluster
- blast radius isolated
- rollback/uninstall per cluster
- in-cluster ServiceAccount pattern clean

Cons:

- multiple ArgoCD installs
- fragmented UI
- more resource overhead
- policy drift across ArgoCD installs possible

### Recommended lab pattern

**Option B: per-cluster ArgoCD, dev-first.**

Justification:

- kind clusters host pe local containers hain; cross-cluster API reachability aur credential distribution lab mein unnecessary complexity deta hai
- Day-6/7 ka core lesson blast-radius isolation tha; per-cluster ArgoCD usi ko reinforce karta hai
- dev-first expansion Day-9 Falco/Kubescape stance se aligned hai
- stage/prod baad mein same pattern replicate kar sakte hain

Management cluster pattern ko honestly present karo: production mein valid hai, but Day-10 lab ka primary pattern nahi.

---

## 1.5 RBAC and credential boundaries

### ArgoCD SA is not Day-6/Day-9 SAs

Day 6:

```text
gitlab-deployer
```

Day 9:

```text
ci-runtime-reader
```

Day 10:

```text
ArgoCD has its own service accounts / controller identities
```

Exact SA names verify after install. Common pattern: application-controller uses an in-cluster SA.

### Two different RBAC planes

| Plane | Controls |
|---|---|
| ArgoCD RBAC | which ArgoCD users/API tokens can see/sync Applications |
| Kubernetes RBAC | what ArgoCD controller SA can apply to destination cluster |

Conflation trap:

> ArgoCD login success ≠ ArgoCD can apply every resource.  
> ArgoCD permission to sync ≠ Kubernetes API admission allow.

### AppProject as boundary

`AppProject` should restrict:

- source repos
- destination namespaces
- allowed/forbidden resource kinds

This is not a substitute for Kubernetes RBAC, but reduces accidental blast radius.

### CI SA after cutover

Day-7 `gitlab-deployer` kubectl-apply role gradually retire karo:

| Phase | `gitlab-deployer` |
|---|---|
| Day 7 | deploy actor |
| Day 10 cutover | break-glass / read-only / deprecated |
| Post-cutover steady state | CI keeps smoke/runtime-canary read rights only |

Rule:

> Do not keep two permanent deploy actors without a clear incident reason. Actor ambiguity = audit ambiguity.

### Vault and ArgoCD credentials

ArgoCD stores cluster credentials itself if using external clusters. In per-cluster in-cluster pattern, destination is local, so fewer kubeconfigs needed.

If bootstrap credentials are used:

- one-time registration
- store scratch material in Vault if required
- remove scratch material after verification
- never put kubeconfigs in Git

Helm chart note — verify on docs for chart 10.20.12: default `createClusterRoles: true` means chart renders broad `ClusterRole`s unless disabled/scoped deliberately. In lab okay; in production scope by destination + AppProject + RBAC review.

---

## ✅ Topic 1 — Key Takeaways

1. GitOps pull model moves desired state to Git; ArgoCD becomes the apply actor.
2. GitLab CE has no native ArgoCD plane; ArgoCD is self-managed.
3. Core objects: `AppProject`, `Application`, repo credentials, optional `ApplicationSet`.
4. Sync states: `Synced/OutOfSync`, `Healthy/Degraded/Progressing/Missing`.
5. `prune`, `selfHeal`, `ignoreDifferences` are powerful and dangerous; prod defaults conservative.
6. For kind lab, per-cluster ArgoCD dev-first is simplest and lowest blast radius.
7. ArgoCD RBAC and Kubernetes RBAC are separate planes; do not conflate.
8. `gitlab-deployer` should not remain a parallel permanent deploy actor after cutover.

## Topic 1 — Interview Questions

**Q1. GitLab CE pe ArgoCD kaise integrate karoge?**  
As self-managed control plane. GitLab CI builds/updates deploy repo; ArgoCD syncs clusters. No native CE GitOps toggle assumed.

**Q2. Push vs pull deployment ka core difference?**  
Push: CI applies to cluster. Pull: ArgoCD reconciles Git desired state to cluster.

**Q3. `prune` aur `selfHeal` mein difference?**  
`prune` deletes resources removed from Git. `selfHeal` reverts manual live drift back to Git.

**Q4. ArgoCD RBAC aur Kubernetes RBAC same hain?**  
Nahi. ArgoCD RBAC controls ArgoCD users/API. Kubernetes RBAC controls what ArgoCD controller SA can apply.

**Q5. Kind lab mein kaunsa topology recommend karoge?**  
Per-cluster ArgoCD, dev-first. Management cluster valid production pattern hai but cross-cluster credential/network complexity badhata hai.

---

# TOPIC 2 — Promotion Flow as Git Commits + Digest Contract

## 2.1 End-to-end Phase-2 flow

Day 7 ka digest contract Day 10 mein bhi same rahega. Bas apply actor badalta hai.

```text
git tag/merge
   │
   ▼
CI builds
   Kaniko digest sha256:X
   │
   ▼
Artifact gates
   Trivy digest X
   Kubescape CLI manifests
   │
   ▼
Dev promotion
   CI bumps deploy repo dev overlay to digest X
   ArgoCD dev syncs digest X
   smoke / ZAP / runtime watch
   │
   ▼
Stage promotion
   PR bumps stage overlay to digest X
   human review/merge
   ArgoCD stage syncs digest X
   smoke
   │
   ▼
Prod promotion
   PR bumps prod overlay to digest X
   human review/merge
   ArgoCD prod syncs digest X
   smoke only
```

ASCII:

```text
App repo pipeline
────────────────────────────
gitleaks → tests → kaniko(digest X)
             │
             ├── trivy(X)
             ├── kubescape CLI(manifests)
             │
             ▼
      update deploy repo
             │
             ▼
Deploy repo Git
────────────────────────────
apps/python-order-service/overlays/dev
    image: repo@sha256:X
             │
             ▼
ArgoCD dev sync
             │
             ▼
API server admission chain
             │
             ▼
Pod running digest X
             │
             ├── smoke
             ├── ZAP dev/stage only
             └── Falco watch
```

Contract:

> Promotion is not “pipeline clicks cluster”. Promotion is “Git commit changes digest, ArgoCD reconciles”.

---

## 2.2 Deploy repo strategy — choose one and justify

### Option A: single app repo with `k8s/base` + overlays

```text
python-order-service/
├── app code
├── k8s/base
└── k8s/overlays/{dev,stage,prod}
```

Pros:

- simpler repo count
- code and manifests close
- easy for small team

Cons:

- app pipeline aur deploy pipeline coupled ho sakte hain
- deploy repo push permissions app repo write se mix ho jaate hain
- promotion audit less clean
- blast radius bigger: app repo compromise can mutate deploy state directly

### Option B: separate `*-deploy` repo

```text
devsecops-deploy/
├── apps/python-order-service/
│   ├── base
│   └── overlays/dev|stage|prod
├── apps/java-payment-service/
└── apps/go-inventory-service/
```

Pros:

- clean promotion audit
- deploy repo can have different branch protection/review owners
- CI app repo ko deploy repo mein commit/PR push karta hai
- stage/prod PR flow natural
- less blast radius if app repo and deploy repo permissions separated

Cons:

- extra repo
- CI needs deploy repo write credential boundary
- cross-repo traceability discipline needed

### Recommended

**Separate deploy repo.**

Justification:

- Day 7 manual promotion discipline ko Git PR review mein convert karna hai
- deploy repo Git history = promotion ledger
- stage/prod ko human-reviewed digest bumps se gate karna easier hai
- ArgoCD source boundary clean hota: only deploy repo

---

## 2.3 CI job change: from `kubectl set image` to digest-bump commit

Day 7 pattern conceptual:

```yaml
deploy_dev:
  script:
    - kubectl set image deployment/python-order-service \
        python-order-service=<registry-host>:3050/.../python-order-service@${KANIKO_DIGEST}
```

Day 10 pattern conceptual:

```yaml
update_deploy_dev:
  stage: promote
  needs:
    - job: kaniko_build
      artifacts: true
    - job: trivy_image
      artifacts: false
    - job: kubescape_scan
      artifacts: false
  image: <pinned-toolbox-image>
  variables:
    DEPLOY_REPO_URL: "<deploy-repo-url>"
    DEPLOY_BRANCH: "main"
    APP_NAME: python-order-service
    OVERLAY_PATH: apps/python-order-service/overlays/dev
  script:
    - |
      set -eu

      : "${KANIKO_DIGEST:?KANIKO_DIGEST required}"
      : "${DEPLOY_REPO_URL:?DEPLOY_REPO_URL required}"

      git clone "$DEPLOY_REPO_URL" deploy-repo
      cd deploy-repo
      git checkout "$DEPLOY_BRANCH"

      cd "$OVERLAY_PATH"
      kustomize edit set image \
        "$APP_NAME=<registry-host>:3050/<group>/<project>/$APP_NAME@$KANIKO_DIGEST"
      # verify exact kustomize edit syntax for pinned version
      # if tag@digest parse is ambiguous for your kustomize, set `digest:` in kustomization.yaml directly

      cd - >/dev/null
      git diff --exit-code || {
        git commit -am "chore(gitops): bump $APP_NAME dev digest to ${KANIKO_DIGEST:0:19}"
        git push origin "$DEPLOY_BRANCH"
      }
```

Important credential boundary:

- CI ko deploy repo push permission chahiye
- same project/group ho to job-token allowlist pattern verify on docs
- separate repo ho to narrowly scoped write credential / Vault-brokered short-lived token consider karo
- PAT value kabhi commit/print mat karo; token ko URL mein embed mat karo
- rule: **zero static secrets in GitLab variables** agar possible ho; verify GitLab CE docs for job token cross-project push support

Stage/prod jobs similar, but target branch/path different and usually PR creation instead of direct push:

```text
dev: direct commit/push acceptable
stage: PR bump, human merge
prod: PR bump, human merge, stricter review
```

---

## 2.4 Kustomize specifics — digest override

Base deployment should use a stable image name placeholder:

```yaml
containers:
  - name: python-order-service
    image: python-order-service:placeholder
```

Overlay `kustomization.yaml` should transform it to registry + digest.

Conceptual shape — verify exact Kustomize schema:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization

namespace: dev

resources:
  - ../../base

images:
  - name: python-order-service
    newName: <registry-host>:3050/<group>/<project>/python-order-service
    digest: sha256:<digest>
    # digest field includes the sha256: prefix; do not prefix with @
```

CLI pattern — verify parse behaviour on your pinned Kustomize:

```bash
kustomize edit set image \
  python-order-service=<registry-host>:3050/<group>/<project>/python-order-service@sha256:<digest>
```

Rules:

- never `latest`
- never mutable tag as promotion source
- never “retag same digest” as primary contract
- final live image reference must be `repo@sha256:<digest>`
- rendered output verify: `kustomize build . | grep image:` must show `@sha256:`

---

## 2.5 Git UX per environment

| Env | Git flow | ArgoCD sync | Human control |
|---|---|---|---|
| dev | CI direct push to deploy repo main/dev branch | automated | low friction |
| stage | CI opens PR bumping stage overlay | manual or automated-after-merge, but explicit | reviewer approves digest |
| prod | CI opens PR bumping prod overlay | manual sync preferred | release owner approves digest |

Branch protection:

- deploy repo main protected
- stage/prod overlay paths require review
- required checks can include pipeline digest evidence if integrated
- merge commit SHA becomes promotion audit anchor

Digest matching:

```text
PR body / commit message should include:
  app repo pipeline URL
  KANIKO_DIGEST
  Trivy report reference
  ZAP report reference if dev/stage
```

No secrets in commit messages. Digest and pipeline IDs are fine.

---

## 2.6 Drift & rollback

### Drift

```text
Git desired state ≠ cluster live state
```

ArgoCD shows `OutOfSync`.

Sources of drift:

- manual `kubectl edit`
- HPA changing replicas
- mutating webhooks injecting fields
- failed partial sync
- emergency hotfix

### Rollback options

| Method | What it does | When safe |
|---|---|---|
| revert Git commit | restores previous desired state in Git | preferred for auditability |
| `argocd app rollback` | rolls back to previous ArgoCD sync history | urgent only; cannot be performed against an application with automated sync enabled — verify on docs |
| re-run old CI digest bump | creates new commit with old digest | clean if you want Git history to show rollback |

Rule:

> `argocd app rollback` without Git revert creates drift — and with automated sync it may not be available at all. Use it for urgency, then reconcile Git immediately.

### Prune danger

Blind prune prod:

```text
Git mein Service/ConfigMap delete → cluster mein delete
```

Agar Git galat overlay se sync ho raha ho, blast radius bada ho sakta hai.

Prod default:

```yaml
prune: false
```

### Self-heal danger

Self-heal prod emergency change revert kar sakta hai:

```text
admin scales down to stop incident
ArgoCD scales back up
```

Prod default:

```yaml
selfHeal: false
```

Dev mein self-heal acceptable ho sakta hai, but document karo. Agar Deployment HPA-managed hai, `replicas` field ko Git se drop karo ya `ignoreDifferences` se scope karo; "self-heal on" plus HPA-managed replicas flap karta hai.

### ignoreDifferences danger

Use only for known controller-managed fields:

```text
HPA replicas
mutating webhook injections
last-applied annotations if relevant
```

Verify exact JSONPath config on docs.

---

## ✅ Topic 2 — Key Takeaways

1. Day 10 promotion = Git commit/PR bumping digest, not CI kubectl.
2. Separate deploy repo gives cleaner audit and lower blast radius.
3. CI job changes from `kubectl set image` to `kustomize edit set image` + commit/PR.
4. Kustomize `images:` must render final image as `repo@sha256:<digest>` — use `digest:` field, not `newTag: "@sha256:..."`.
5. dev auto-sync acceptable; stage/prod PR-driven/manual sync preferred.
6. Rollback should reconcile Git; `argocd app rollback` alone creates drift — and cannot run against automated-sync apps.
7. Prod prune/self-heal defaults conservative.

## Topic 2 — Interview Questions

**Q1. GitOps mein promotion kaise hoti hai?**  
Image build + scan pipeline digest produce karta hai; CI deploy repo overlay mein digest bump karta hai; ArgoCD sync karta hai.

**Q2. Separate deploy repo kyun?**  
Promotion audit clean, permission boundary better, stage/prod PR flow natural, blast radius reduced.

**Q3. `argocd app rollback` aur Git revert mein difference?**  
App rollback cluster state ko previous sync pe le jaata hai (and is unavailable on automated-sync apps — verify on docs); Git revert desired state ko restore karta hai. Production mein Git revert preferred; app rollback emergency + reconciliation.

**Q4. Prod pe prune kyun default false?**  
Prune delete operation hai; galat Git state se live resources delete ho sakte hain.

**Q5. Digest contract GitOps mein kaise survive karta hai?**  
Deploy repo overlay mein exact `sha256:` reference hota hai; ArgoCD wahi sync karta hai; Falco/ZAP/Trivy evidence usi digest se linked rehta hai.

---

# TOPIC 3 — Admission / Falco / ZAP Continuity + Day-10 Operational Model

## 3.1 ArgoCD sync goes through the same API server admission chain

Important myth:

```text
ArgoCD = special GitOps plane, admission skip kar dega
```

Galat.

ArgoCD application-controller Kubernetes API server se baat karta hai. Validating webhook admission same chain pe apply hota hai.

```text
ArgoCD sync
   │
   ▼
Kubernetes API server
   │
   ▼
ValidatingWebhookConfiguration
   │
   ▼
Kubescape admission-controller / other webhooks
   │
   ├── allow
   └── deny
```

Implication:

- Day-9 admission policy still applies
- If admission webhook is down and `failurePolicy: Fail`, ArgoCD sync can fail
- GitOps does not bypass runtime policy
- ArgoCD can actually make admission denials more visible because sync status shows degraded/failed

Honest line:

> ArgoCD changes who sends the API request. It does not change the API server’s admission chain.

---

## 3.2 Falco conversation does not change

Falco watches pods/syscalls/runtime behavior. It does not care whether pod was created by:

- `kubectl apply`
- ArgoCD sync
- Helm
- Kustomize
- manual YAML

Day-9 contract remains:

```text
same digest running = same Falco watch
```

Cutover irrelevant to Falco.

---

## 3.3 ZAP conversation does not change

Day-8 policy remains:

- ZAP tied to deployed digest
- non-prod only
- dev/stage active/baseline scans
- prod smoke + runtime watch, not active ZAP

ArgoCD sync hone ke baad bhi ZAP job ko target wahi deployed digest hona chahiye.

Trigger contract:

```text
digest deployed to env → smoke → optional ZAP
```

Na ki:

```text
git push → ZAP
```

---

## 3.4 Post-cutover verification checklist

| Check | Command / evidence | Expected |
|---|---|---|
| ArgoCD app synced | `argocd app get <app>` | `Synced` |
| App healthy | `argocd app get <app>` | `Healthy` |
| Live digest matches Git | `kubectl get deploy ... -o jsonpath=...` | `repo@sha256:<digest>` |
| Smoke green | curl verified NodePort endpoint | `/health` 200 |
| Runtime canary | CI/admin read-only runtime check | Falco/operator pods healthy |
| ZAP evidence | pipeline artifact linked to digest | report exists for dev/stage |
| Admission status | webhook config + logs | no unintended blocking |

Commands conceptual:

```bash
argocd app get python-order-service-dev
kubectl get deploy python-order-service -n dev \
  -o jsonpath='{.spec.containers[0].image}'
curl -fsS <dev-smoke-endpoint>/health
```

Verify exact `kubectl` jsonpath and ArgoCD CLI output format.

---

## 3.5 Day-10 operational model

### App-of-apps pattern

Optional pattern:

```text
root Application syncs a directory of child Application manifests
```

Useful when many apps/envs. Day-10 lab ko required nahi karta. Pehle single Application se prove karo.

### ArgoCD UI/CLI exposure

Do not expose ArgoCD publicly.

Lab pattern:

- intranet only
- port-forward for admin/CLI
- NodePort only if explicitly needed and documented
- TLS/auth honest: self-signed/local bootstrap admin is lab-only

### Bootstrap admin password

Chart may create initial admin secret. Verify secret name and behavior for your chart version.

Rules:

- retrieve into shell variable
- never print value
- change password immediately
- disable local admin later if SSO enabled
- no credential values in evidence docs

### SSO via GitLab OIDC

Possible, but verify on docs for ArgoCD v3.6.6. Day-10 lab local bootstrap admin se chal sakta hai. SSO production pattern hai, lab prerequisite nahi.

### Notifications / webhooks

Optional but common:

- ArgoCD notifications to Slack/Mattermost/email/webhook
- CI callback possible
- default chart may install notifications-controller — verify whether you actually use it, or disable it to reduce surface

Do not hand-wave. If used, verify notification controller config and secret handling.

### Resource honesty

ArgoCD adds components:

```text
api-server, repo-server, application-controller, redis
(default chart also installs applicationset-controller, notifications-controller, dex unless disabled)
```

Per-cluster install means per-cluster resource cost. Capacity check before stage/prod expansion.

---

## ✅ Topic 3 — Key Takeaways

1. ArgoCD sync goes through Kubernetes API server and admission webhooks.
2. Falco and ZAP contracts survive cutover unchanged.
3. Post-cutover evidence = ArgoCD sync status + live digest + smoke + runtime canary + scan artifacts.
4. App-of-apps optional; single Application first.
5. ArgoCD UI/CLI exposure must be intranet/lab-controlled; bootstrap admin credentials handled hygienically.
6. SSO/notifications optional, verify docs; default chart ships optional components — disable what you don't need.
7. ArgoCD has resource cost; capacity check before expanding beyond dev.

## Topic 3 — Interview Questions

**Q1. Kya ArgoCD admission webhooks bypass karta hai?**  
Nahi. ArgoCD API server se request bhejta hai; validating webhooks same chain pe apply hote hain.

**Q2. Falco ko GitOps cutover se kya change hota hai?**  
Kuch nahi. Falco pods/syscalls watch karta hai, pipeline actor se independent hai.

**Q3. ZAP trigger kya hona chahiye post-cutover?**  
Deployed digest in non-prod env. Git push nahi.

**Q4. Day-10 verification checklist kya hai?**  
ArgoCD Synced/Healthy, live digest match, smoke green, runtime canary, scan evidence linked to digest.

**Q5. ArgoCD UI publicly expose karoge?**  
Nahi. Intranet/port-forward/lab-only. TLS/auth limitations document karo.

---

# 🎯 Top 5 Interview Gotchas for Day 10

| # | Gotcha | Wrong assumption | Correct answer |
|---|---|---|---|
| 1 | GitLab CE native GitOps trap | “GitLab CE will manage ArgoCD natively” | ArgoCD is self-managed; GitLab CI only builds/updates deploy repo |
| 2 | Helm schema `$ref` trap | “Any Helm chart Application will work” | Argo CD v3.6.6 ships Helm 4.3.3; external schema `$ref` is refused; lab uses Kustomize; `skipSchemaValidation` only documented escape hatch |
| 3 | Prod automated prune/self-heal trap | “GitOps means auto prune + self-heal everywhere” | Prod default manual/PR-driven, prune false, self-heal false initially; rollback on automated-sync apps must go through Git revert |
| 4 | RBAC conflation trap | “ArgoCD login = Kubernetes apply permission” | ArgoCD RBAC and Kubernetes RBAC are separate; AppProject + controller SA both matter |
| 5 | Rollback without Git revert trap | “`argocd app rollback` is enough” | Emergency rollback must be followed by Git reconciliation, else drift persists — and it cannot run on automated-sync apps (verify on docs) |

---

# 🧪 30–45 Minute Lab — Dev-first ArgoCD GitOps Cutover

> **Execution honesty:** Ye lab reading se complete nahi hota. Lab host pe execute karo, evidence capture karo.  
> **Scope:** dev cluster only. Stage/prod walkthrough documentary.  
> **Safety:** no secrets, no kubeconfigs, no PATs, no raw IPs/hostnames in committed evidence. Use placeholders.

---

## Part 0 — Create evidence file

```bash
mkdir -p lab/day-10
touch lab/day-10/Day-10-Lab.md
```

Evidence template:

```markdown
# Day 10 Lab Evidence

Date:
Cluster context: dev
Argo CD server version:
Argo CD chart version:
Kustomize version:
Deploy repo URL:
App name: python-order-service
Digest under test:
Smoke endpoint placeholder (do not commit raw internal IPs/hostnames):
Decisions:
```

---

## Part 1 — Preflight: Day-9 state green, context, digest exists

```bash
kubectl config use-context dev
kubectl get nodes -o wide
```

Do not commit raw node IPs/hostnames from this output; redact in evidence.

Verify Day-9 runtime components healthy:

```bash
kubectl get pods -n falco
kubectl get pods -n kubescape
```

Verify current deployed image/digest:

```bash
kubectl get deploy python-order-service -n dev \
  -o jsonpath='{.spec.containers[0].image}'
```

Expected shape:

```text
<registry-host>:3050/<group>/<project>/python-order-service@sha256:...
```

Verify digest exists in registry using a pinned tool — exact flags verify on docs; plain HTTP registry may need an explicit insecure/plain-HTTP flag:

```bash
# If you only know the tag:
# crane digest <registry-host>:3050/<group>/<project>/python-order-service:<tag>
# Compare output with expected digest.
# If you know the digest:
# crane manifest <registry-host>:3050/<group>/<project>/python-order-service@sha256:<digest> >/dev/null
# For plain HTTP registry: verify insecure/plain-HTTP flag for pinned crane/skopeo — do not guess.
```

Record (redacted):

```text
cluster version:
ArgoCD CLI:
Kustomize:
current digest (or tag + digest match result):
```

---

## Part 2 — Install pinned ArgoCD chart in dev cluster

Add repo:

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
```

Verify chart before install:

```bash
helm show chart argo/argo-cd --version 10.20.12
helm show values argo/argo-cd --version 10.20.12 > lab/day-10/argocd-values-reference.yaml
```

Install with defaults first — simplest for lab, but note default chart installs optional components (applicationset-controller, notifications-controller, dex) unless disabled:

```bash
helm install argocd argo/argo-cd \
  --namespace argocd \
  --create-namespace \
  --version 10.20.12 \
  --wait \
  --timeout 5m
```

If you want a leaner lab, disable unused optional components with verified values keys from `argocd-values-reference.yaml` — do not guess keys.

Verify:

```bash
kubectl get pods -n argocd
kubectl get svc -n argocd
kubectl get deploy -n argocd
kubectl get statefulset -n argocd
```

Check actual images:

```bash
kubectl get pods -n argocd \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].image}{"\n"}{end}'
```

Expected appVersion should align with v3.6.6. Verify.

---

## Part 3 — Bootstrap admin password retrieval without printing secret

Verify secret name exists for chart version (chart prints the exact command in NOTES.txt):

```bash
kubectl get secret -n argocd
```

If initial admin secret exists, retrieve into variable only:

```bash
ARGOCD_ADMIN_PASSWORD="$(
  kubectl -n argocd get secret argocd-initial-admin-secret \
    -o jsonpath='{.data.password}' | base64 -d
)"
```

Do **not** run `echo "$ARGOCD_ADMIN_PASSWORD"`.

Port-forward API server:

```bash
kubectl port-forward -n argocd svc/argocd-server 8080:443 &
PF_PID=$!
sleep 5
```

Login. If TLS validation fails in throwaway lab, use documented CLI insecure flag only for localhost and record as lab-only. Verify exact flag:

```bash
argocd login 127.0.0.1:8080 \
  --username admin \
  --password "$ARGOCD_ADMIN_PASSWORD" \
  --insecure
```

Immediately change password via UI/CLI per docs. Verify exact command. Then:

```bash
unset ARGOCD_ADMIN_PASSWORD
kill "$PF_PID" 2>/dev/null || true
```

Evidence doc should say:

```text
bootstrap password retrieved into shell variable, changed, not printed
```

---

## Part 4 — Create AppProject with tight sourceRepos/destinations

File:

```bash
cat > lab/day-10/appproject-dev.yaml <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata:
  name: devsecops-dev
  namespace: argocd
spec:
  description: Day 10 dev-only GitOps project
  sourceRepos:
    - "<deploy-repo-url>"
  destinations:
    - namespace: dev
      server: https://kubernetes.default.svc
  clusterResourceWhitelist: []
  namespaceResourceWhitelist:
    - group: ""
      kind: ConfigMap
    - group: ""
      kind: Service
    - group: apps
      kind: Deployment
EOF
```

Semantics reminder — verify on docs: empty `clusterResourceWhitelist` denies all cluster-scoped kinds; explicit `namespaceResourceWhitelist` allows only listed namespaced kinds (empty list would allow all namespaced kinds). If your workload also needs `Secret`s/`Role`s/`RoleBinding`s in-namespace, add them explicitly.

Apply:

```bash
kubectl apply -f lab/day-10/appproject-dev.yaml
```

Check:

```bash
kubectl get appproject -n argocd
```

---

## Part 5 — Register deploy repo credential if needed

If deploy repo is private:

- use ArgoCD repo credentials pattern
- store credential as Kubernetes Secret managed by ArgoCD
- never commit credential to Git
- verify exact Secret type/keys on docs

Conceptual CLI:

```bash
argocd repo add <deploy-repo-url>
```

If auth required, use documented credential flags or declarative Secret. Do not paste token values in evidence.

HTTP vs HTTPS honesty:

- if deploy repo is plain HTTP in lab, verify ArgoCD repo connectivity docs
- lab-only plain HTTP/insecure options must be documented
- never recommend as production pattern

---

## Part 6 — Create Application for python-order-service dev overlay

File:

```bash
cat > lab/day-10/app-python-order-service-dev.yaml <<'EOF'
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: python-order-service-dev
  namespace: argocd
spec:
  project: devsecops-dev
  source:
    repoURL: "<deploy-repo-url>"
    targetRevision: main
    path: apps/python-order-service/overlays/dev
  destination:
    server: https://kubernetes.default.svc
    namespace: dev
  syncPolicy:
    automated:
      prune: false
      selfHeal: true
EOF
```

Verify exact path and fields. If Deployment is HPA-managed, drop replicas from Git or add scoped `ignoreDifferences` before enabling selfHeal.

Apply:

```bash
kubectl apply -f lab/day-10/app-python-order-service-dev.yaml
```

Check:

```bash
argocd app get python-order-service-dev
```

Expected initially:

```text
OutOfSync or Synced depending current cluster state
Healthy/Degraded depending deployment
```

---

## Part 7 — Sync and verify healthy + smoke

Force sync:

```bash
argocd app sync python-order-service-dev
```

Wait:

```bash
argocd app wait python-order-service-dev --health --timeout 180
```

Verify:

```bash
argocd app get python-order-service-dev
kubectl get deploy python-order-service -n dev
kubectl get pods -n dev -l app=python-order-service
kubectl get deploy python-order-service -n dev \
  -o jsonpath='{.spec.containers[0].image}'
```

Smoke:

```bash
curl -fsS <dev-smoke-endpoint>/health
```

Where `<dev-smoke-endpoint>` is the verified Day-8 dev NodePort endpoint, e.g. port `31081`. Do not hardcode host name in evidence; use placeholder.

Record (redacted):

```text
sync status:
health status:
live digest (prefix):
smoke result:
```

---

## Part 8 — Digest bump simulation: old digest → new digest

Clone deploy repo:

```bash
git clone <deploy-repo-url> lab/day-10/deploy-repo
cd lab/day-10/deploy-repo
```

Ensure overlay path exists:

```bash
ls -R apps/python-order-service/overlays/dev
```

Set new digest. Verify exact `kustomize edit` syntax on pinned Kustomize; if parse ambiguity appears, edit `kustomization.yaml` `images:` block directly (`digest: sha256:<digest>`, no `@`):

```bash
cd apps/python-order-service/overlays/dev

kustomize edit set image \
  python-order-service=<registry-host>:3050/<group>/<project>/python-order-service@sha256:<new-digest>

kustomize build . | grep image:
```

Commit/push:

```bash
cd ../../../..
git status
git diff
git commit -am "chore(gitops): bump python-order-service dev digest to <short-new-digest>"
git push origin main
```

Observe ArgoCD auto-sync:

```bash
argocd app get python-order-service-dev
argocd app wait python-order-service-dev --health --timeout 180
```

Verify live image:

```bash
kubectl get deploy python-order-service -n dev \
  -o jsonpath='{.spec.containers[0].image}'
```

Smoke again:

```bash
curl -fsS <dev-smoke-endpoint>/health
```

Evidence:

```text
old digest (prefix):
new digest (prefix):
commit SHA:
ArgoCD sync history:
smoke result:
```

---

## Part 9 — Break-it drill: bad digest commit → degraded → revert → healthy

Use a well-formed but nonexistent digest:

```text
sha256:0000000000000000000000000000000000000000000000000000000000000000
```

In deploy repo:

```bash
cd apps/python-order-service/overlays/dev

kustomize edit set image \
  python-order-service=<registry-host>:3050/<group>/<project>/python-order-service@sha256:0000000000000000000000000000000000000000000000000000000000000000

cd ../../../..
git commit -am "test(gitops): deliberately break dev digest for Day 10 drill"
git push origin main
```

Observe:

```bash
argocd app get python-order-service-dev
kubectl get pods -n dev -l app=python-order-service
kubectl describe pod -n dev -l app=python-order-service | tail -50
```

Expected:

```text
ArgoCD may show Progressing/Degraded
pods ImagePullBackOff/ErrImagePull
```

Revert:

```bash
git revert --no-edit HEAD
git push origin main
```

Wait healthy:

```bash
argocd app wait python-order-service-dev --health --timeout 180
curl -fsS <dev-smoke-endpoint>/health
```

Evidence:

```text
bad commit SHA:
degraded status output:
pod failure reason:
revert commit SHA:
final healthy digest (prefix):
```

Important:

> Ye drill dev cluster mein hi karo. Stage/prod mein invalid digest push mat karo.

---

## Part 10 — Manual drift / self-heal observation (optional but useful)

If self-heal is true:

```bash
kubectl scale deploy python-order-service -n dev --replicas=0
kubectl get deploy python-order-service -n dev
sleep 30
kubectl get deploy python-order-service -n dev
argocd app get python-order-service-dev
```

Expected:

```text
ArgoCD may revert replicas to Git desired state
app remains Synced/Healthy
```

If self-heal false:

```text
app may show OutOfSync
```

Record which behavior you observed. Do not leave dev scaled down.

---

## Part 11 — Stage path walkthrough (documentary, not executed unless stage ArgoCD exists)

Day-10 lab dev-first hai. Stage ArgoCD install expand step hai, silent cutover nahi.

Conceptual stage Application:

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: python-order-service-stage
  namespace: argocd
spec:
  project: devsecops-stage
  source:
    repoURL: "<deploy-repo-url>"
    targetRevision: main
    path: apps/python-order-service/overlays/stage
  destination:
    server: https://kubernetes.default.svc
    namespace: stage
  syncPolicy:
    automated:
      prune: false
      selfHeal: false
```

Stage flow:

```text
CI opens PR bumping stage overlay digest
human reviews digest + scan evidence
merge
ArgoCD stage sync manual or controlled automated-after-merge
smoke NodePort 31082
```

Do NOT silently flip stage/prod to automated sync.

---

## Part 12 — Hold / revert decision

Possible decisions:

| Decision | When |
|---|---|
| Keep dev ArgoCD installed | Day-10 success, continue stage expansion later |
| Pause auto-sync | If triage/branch protection not ready |
| Uninstall ArgoCD | If lab cleanup required; delete Applications first if documented |

Pause conceptual:

```bash
argocd app set python-order-service-dev --sync-policy none
```

Verify exact CLI flag.

Cleanup conceptual:

```bash
argocd app delete python-order-service-dev
kubectl delete appproject devsecops-dev -n argocd
helm uninstall argocd -n argocd
kubectl delete namespace argocd
```

Verify cascade/resource deletion behavior on docs. Snapshot evidence before uninstall.

Recommended Day-10 hold:

```text
dev ArgoCD remains installed
stage/prod deferred until:
  - deploy repo branch protection ready
  - CI deploy-repo write credential boundary documented
  - ArgoCD RBAC/AppProject reviewed
  - capacity check done for stage/prod
  - admission/Falco triage cadence exists
```

---

## Part 13 — Evidence checklist

`lab/day-10/Day-10-Lab.md` should contain (redacted):

```markdown
## Preflight
- kubectl context: dev
- cluster version:
- Day-9 pods status:
- current digest (prefix):

## Install
- helm chart version: 10.20.12
- argocd server version: v3.6.6 (verify)
- argocd CLI version:
- kustomize version:
- pods running:

## Bootstrap
- initial admin password retrieved into variable: yes/no
- password changed: yes/no
- no secret values printed: yes/no

## AppProject/Application
- sourceRepos:
- destinations:
- namespaceResourceWhitelist:
- syncPolicy dev:

## Sync/smoke
- app sync status:
- app health status:
- live image digest:
- smoke endpoint result:

## Digest bump
- old digest (prefix):
- new digest (prefix):
- commit SHA:
- auto-sync observed: yes/no

## Break-it
- bad digest commit SHA:
- degraded output snippet:
- revert commit SHA:
- final healthy digest:

## Stage/prod
- stage application YAML drafted: yes/no
- stage auto-sync enabled: no
- prod auto-sync enabled: no

## Decisions
- dev ArgoCD hold:
- stage/prod expansion criteria:
```

No secrets. No kubeconfigs. No tokens. No credential values. No raw IPs/hostnames.

---

# 🚗 Commute Tip

Day 10 ko is tarah samjho:

```text
Phase 1: CI = deployer
Phase 2: Git = desired state, ArgoCD = deployer
```

Lekin digest contract, admission chain, Falco watch, ZAP policy — ye sab actor-independent hain.

Agar koi bole:

> “GitOps se security gates bypass ho jate hain.”

Tum bolo:

> “Nahi. ArgoCD bhi API server se jaata hai. Admission webhook same chain pe hai. Falco pods dekhta hai, pipeline nahi. ZAP deployed digest dekhta hai. GitOps bas promotion ko auditable Git commit banata hai.”

---

# Final Closing Mental Model

> **Day 10 replaces kubectl with a loop: Git desired-state → ArgoCD sync → admission gate → runtime watch — same digest, same evidence, different actor.**

---

## Closing Note

Day-10 reading complete hone ka matlab Day-10 lab complete nahi.  
Lab host pe execute karo, evidence capture karo, decisions document karo.  
Reading ≠ execution evidence.
