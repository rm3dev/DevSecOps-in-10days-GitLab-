# 🎧 DevSecOps Deep-Dive Study Guide — DAY 10
### GitOps Model & ArgoCD Architecture • Promotion Flow as Git Commits + Digest Contract • Admission/Falco/ZAP Continuity & the Operational Model

> **Assumed done (Days 1-9, referenced by NAME only — content NOT re-explained):** Day 2 (apps/tests/artifacts), Day 3 (central templates v1.3.0, thin consumers), Day 4 (Gitleaks hard gate, SonarQube CE gate), Day 5 (Kaniko, Trivy digest scan, Kubescape CLI gate, DAY5-LAB-002 seccomp residual — closed Day 9), Day 6 (Vault server mode, `id_tokens`→Vault JWT, per-cluster `gitlab-deployer`, TokenRequest kubeconfigs), Day 7 (Build Once/Promote Anywhere — digest `sha256:fca2ee7c…` style dotenv handoff, dev auto → stage/prod manual, `resource_group`), Day 8 (ZAP digest-tied DAST, non-prod only, NodePorts 31081/31082/31083), Day 9 (Falco modern-eBPF preference + kind-node visibility limits, Kubescape Operator vs CLI, admission **disabled/Ignore — NOT enforce**, `ci-runtime-reader` SA pattern, digest identity contract).

> **Day-10 goal in one line:** Phase 1 push (`kubectl set image` from CI) → **Phase 2 pull (ArgoCD syncs from Git)**. Promotion = **Git commit/PR bumping the image digest**. Prove the chain survives: *what got Trivy/ZAP-scanned is what ArgoCD syncs and what Falco watches.*

> **Pins / verification status (write-time: 2026-12-16 — VERIFY AT LAB TIME):**
> - **Argo CD:** v3.6.6 (verify latest stable on `github.com/argoproj/argo-cd/releases` + `endoflife.date/argo-cd`)
> - **Helm chart (community, `argoproj/argo-helm`):** chart **10.20.12**, appVersion **v3.6.6** (verify on `https://argoproj.github.io/argo-helm/index.yaml` — **do NOT trust ArtifactHub cached pages, they can be badly stale**; raw `Chart.yaml` and index both checked 2026-12-16)
> - **kind node:** `kindest/node:v1.31.4` (unless lab host deliberately refreshed — verify)
> - **kind CLI:** verify installed version; no floating install
> - **Kustomize:** pin internal toolbox version; verify `kustomize version`
> - **Registry path:** `<gitlab-host>:3050` / `gitlab:3050` as used Days 5-7 — verify mirror path at lab time, not from memory
> - **Helm schema trap:** Argo CD v3.6.6 ships **Helm 4.3.3** which **refuses external schema `$ref` resolution (not “may” — will fail render)** — charts whose `values.schema.json` uses external `$ref` will fail. **Lab prefers plain manifests + Kustomize**; `spec.source.helm.skipSchemaValidation: true` is a **deliberate escape hatch, not a default** — verify semantics on docs before use (it disables all schema validation).

> **“verify on docs” legend:** jahan bhi ye marker hai — flag, CRD field, chart value, CLI subcommand write-time pe 100% verified nahi tha. **Guess nahi kiya — lab time pe confirm karo.** Host names deliberately out of this document; placeholders only. **No secrets, tokens, PATs, kubeconfigs, or credential values anywhere — placeholders only.** Committed evidence must redact raw IPs/hostnames.

---

## 📑 Table of Contents

- [Pre-Flight / CE Honesty](#preflight)
- [Topic 1 — GitOps Model & ArgoCD Architecture](#topic-1)
- [Topic 2 — Promotion Flow as Git Commits + Digest Contract](#topic-2)
- [Topic 3 — Admission/Falco/ZAP Continuity + Day-10 Operational Model](#topic-3)
- [Top 5 Interview Gotchas for Day 10](#gotchas)
- [Lab (30-45 min): Dev-First Cutover, Digest Bump, Break-It, Evidence](#lab)
- [Commute Tip + Closing Mental Model](#closing)

---

<a id="preflight"></a>
# PRE-FLIGHT / CE HONESTY

**Ye section skip nahi karna — Day 10 ka tone yahin set hota hai:**

| Honest point | Implication |
|---|---|
| **GitLab CE me native ArgoCD management plane NAHI hai** — “click to enable GitOps” toggle exist nahi karta | ArgoCD **self-managed software** hai — hum install, upgrade, RBAC, upgrade-cadence sab khud own karte hain (Day 9 Falco/Kubescape self-management pattern ka continuation) |
| **Phase 1 kubectl push stepping stone tha, end-state nahi** | Day 7 flow ne cluster/CI coupling sikhaayi; Phase 2 me wo coupling khatam hoti hai — CI ka role “manifests ka writer” se “deploy-repo me digest bumper” ban jaata hai |
| **Day-10 Day-6/7/8/9 ke decisions REOPEN nahi karta** | Vault re-init nahi hoga, digest promotion mechanics same, ZAP policy same, Day-9 admission (disabled/Ignore) same. **Sirf ACTOR badalta hai jo manifests apply karta hai** — digest identity contract untouched |
| **Runtime stack plan honesty** | Plan (`docs/DevSecOps-Project-Discussion.md`): Kubescape Operator + Falco eventually **3 clusters** me; Day-9 decision **dev-first, expand only with triage cadence**. Day-10 same honesty: **ArgoCD dev-first install**; stage/prod expansion explicitly DESCRIBED, silently executed nahi |
| **kubectl ka death nahi hai** | Break-glass, read-only RBAC, smoke/canary checks — kubectl zinda rahega (gotcha-adjacent honesty: “GitOps eliminates kubectl forever” **false promise hai**) |
| **Committed evidence honesty** | `lab/day-10/Day-10-Lab.md` me raw IPs, hostnames, tokens, kubeconfigs, passwords **kabhi commit nahi** — placeholders/redaction only |

---

<a id="topic-1"></a>
# TOPIC 1: GitOps Model & ArgoCD Architecture

---

## 1.1 Push vs Pull — Why Phase 1 Was Necessary, Why Phase 2 Sucks Less

```
PHASE 1 — PUSH (Day 7)                      PHASE 2 — PULL (Day 10)
───────────────────────                     ───────────────────────
CI job ──kubectl──▶ API server              Git (desired state) ──▶ ARGOCD ──▶ API server
                                             (continuous reconcile loop)

• Cluster credentials CI ke paas            • Cluster credentials SIRF ArgoCD ke paas
  (Vault se kubeconfig har job me)           (CI ke paas deploy kubeconfig NAHI)
• Drift = invisible (CI ne ek baar          • Drift = continuously visible
  apply kiya, aage koi nahi dekhta)           (OutOfSync states)
• Deploy history = CI job logs              • Deploy history = GIT LOG (audit-grade)
• Rollback = re-run old pipeline            • Rollback = git revert (declarative)
• Emergency changes = CI ke through         • Emergency = break-glass kubectl
  hi (ya manual kubectl — drift!)             + ArgoCD us drift ko DIKHA dega

★ WHY PHASE 1 NECESSARY THA: Day 7 me cluster/CI coupling live dekhi —
  kubeconfig fetch, kubectl apply, smoke. Bina push model ka hands-on
  experience ke pull model ka RBAC/debug mental model nahi banta
  (Day 7 bridge paragraph me yahi promise kiya tha).
★ WHY PHASE 2 SUCKS LESS: credentials blast radius chhota, drift
  visible, deploy = Git commit (reviewable, revertable, auditable),
  CI-(cluster) network coupling zero (in-cluster destination pattern).
★ HONESTY: pull model "solves" nahi karta — failure modes SHIFT hote
  hain (repo-server auth, sync loops, hook failures — 1.3).
```

## 1.2 Core ArgoCD Objects — Precise Anatomy

```
┌────────────────── ARGOCD NAMESPACE (argocd) ─────────────────────────┐
│                                                                      │
│  ┌─────────────┐   repo fetch/auth    ┌──────────────────────┐      │
│  │ API SERVER  │◀────────────────────▶│ REPO-SERVER          │      │
│  │ (UI/API/CLI)│                      │ (git clone, helm/    │      │
│  └──────┬──────┘                      │  kustomize render)   │      │
│         │                             └──────────────────────┘      │
│         ▼ manifest diff/reconcile                                    │
│  ┌───────────────────────────┐        ┌───────────────────────┐     │
│  │ APPLICATION-CONTROLLER    │◀──────▶│ REDIS (cache)         │     │
│  │ (desired vs live, sync    │        └───────────────────────┘     │
│  │  engine)                  │        ┌───────────────────────┐     │
│  └────────────┬──────────────┘        │ APPLICATIONSET-       │     │
│               │                       │ CONTROLLER (optional) │     │
│               ▼                       └───────────────────────┘     │
│     destination API (in-cluster default: https://kubernetes.default.svc) │
└──────────────────────────────────────────────────────────────────────┘
```

| Object | Kya hai | Key fields (verify on docs for exact schema) |
|---|---|---|
| **`AppProject`** | Constraint template — kaun KAHAN kya sync kar sakta hai | `sourceRepos`, `destinations`, `clusterResourceWhitelist`, `namespaceResourceWhitelist` / `namespaceResourceBlacklist` — ★ least-privilege ka ArgoCD-native layer |
| **`Application`** | Ek desired-state pointer | `source` (repo/path/revision), `destination` (server + namespace), `syncPolicy` (`automated` with `selfHeal`/`prune`, ya manual) |
| **Repo credentials** | K8s Secret / `argocd repo add` | **NEVER commit to Git** — Day 6 secret-placement DNA ka direct extension |
| **ApplicationSet** | Applications ka generator (multi-cluster/multi-env fan-out) | **Mention-only aaj — required nahi.** 3 apps × 3 envs abhi manual Applications se manageable; ApplicationSet ki complexity jab scale maange tab. Default chart installs applicationset-controller unless disabled — capacity note |
| **notifications-controller / dex** | Notifications / SSO | Optional; default chart may install both — enable only with documented config (verify on docs); lab can run bootstrap admin |

**AppProject semantics trap — verify on docs:** empty `sourceRepos` denies all repos, empty `destinations` denies all destinations, empty `clusterResourceWhitelist` denies all cluster-scoped kinds — but empty `namespaceResourceWhitelist` **allows all** namespaced kinds. Day-10 lab: list namespace kinds explicitly (`ConfigMap`, `Service`, `Deployment`), add/remove deliberately.

**Helm-schema trap echo (guardrail):** agar koi chart ka `values.schema.json` external `$ref` use karta hai, v3.6.6 (Helm 4.3.3) use **refuse** karega. Lab me plain manifests + Kustomize. `skipSchemaValidation: true` sirf deliberate escape hatch — verify semantics on docs before use.

---

## 1.3 Sync Mechanics — Desired vs Live, Waves, Hooks, the Three Dangerous Flags

```
DESIRED STATE (Git: kustomize render)        LIVE STATE (cluster)
        │                                            │
        └────────────▶ DIFF (application-controller) ◀────────────┘
                              │
        Status: OutOfSync / Synced        Health: Healthy / Degraded / Progressing
        (spec matches Git?)               (workload actually chal raha hai?)
        ★ Do ALAG concepts hain — Synced-but-Degraded possible hai!
```

| Concept | Kya karta hai | Concrete example + warning |
|---|---|---|
| **Sync waves** (`argocd.argoproj.io/sync-wave` annotation) | Resources ka ordered sync (wave -1, wave 0, wave 1…) | Wave -1: Namespace/ConfigMap; Wave 0: Deployment. ★ Warning: galat wave = dependency race (Deployment pehle chala, ConfigMap/Secret baad me) |
| **Resource hooks** (PreSync/Sync/PostSync/SyncFail) | Sync lifecycle me jobs chalana (e.g. DB migration PreSync, smoke PostSync) | PostSync hook me smoke job = “sync complete only if smoke passes”. Hook **spec Git me reviewed** hota hai (good), lekin hook scripts log-hygiene follow karein (**env values print mat karo**, Day 4 DNA) |
| **`prune`** | Git me deleted resource → **cluster se DELETE** | ★ **Prune = delete operation with blast radius.** Koi resource Git se hat gaya (accidental commit) = cluster se bhi gaya. Prod pe blind enable KABHI nahi (2.5, Top-5 gotcha) |
| **`selfHeal`** | Koi manual kubectl change → **automatically Git-state pe revert** | ★ Trade-off: break-glass ke baad selfHeal us state ko **revert** kar dega — break-glass flow me pehle Git update, phir selfHeal khush. HPA replicas drift ke saath fight karta hai — replicas Git se drop ya `ignoreDifferences` se scope karo |
| **`ignoreDifferences`** | Specific fields ka diff me ignore (e.g. HPA-managed replicas) | Example: HPA replicas count ko ignore — warna HPA vs Git constant war. ★ Warning: badi ignore list = drift blindness |

**Sync policy honesty (guardrail):** **dev = `automated` acceptable** (throwaway env, fast feedback). **Stage/prod = manual sync ya automated-After-PR-merge — but “unguarded automated” NAHI.** GitLab environments (Day 7) + PR review hi approval chain hai; ArgoCD automated sync unhe bypass kar sakta hai agar Git pe direct push allowed ho — isliye branch protection + PR-only stage/prod paths (2.4).

**Rollback caveat — verify on docs:** `argocd app rollback` **cannot be performed against an application with automated sync enabled**. For dev auto-sync apps: **Git revert**.

---

## 1.4 Cluster Topology Decision Matrix — No Hand-Waving

```
OPTION A — MANAGEMENT/CONTROL CLUSTER PATTERN        OPTION B — PER-CLUSTER ARGOCD
─────────────────────────────────────────────        ──────────────────────────────
   ┌──────────────┐                                    ┌─────────┐  ┌─────────┐  ┌─────────┐
   │ ArgoCD       │ (registered clusters,              │ ArgoCD  │  │ ArgoCD  │  │ ArgoCD  │
   │ (ek instance)│  cross-cluster creds)              │ in dev  │  │ in stage│  │ in prod │
   └──────┬───────┘                                    └────┬────┘  └────┬────┘  └────┬────┘
          │ manages                                        │self        │            │
   ┌──────┼──────────────┐                                 │sync        │            │
   ▼      ▼              ▼                                 ▼            ▼            ▼
  dev    stage          prod                             (har cluster apna
                                                          overlay path khud sync karta hai)
```

| Trade-off | Option A (management cluster) | Option B (per-cluster) |
|---|---|---|
| **API reachability** | Management cluster ko saare destination API servers reachable hone chahiye | Sirf apna API server (in-cluster destination — zero cross-cluster network coupling) |
| **Credentials distribution** | Ek jagah saare clusters ke creds (registered clusters) — **concentration risk** | Har cluster sirf apna (repo creds only) — blast radius per-cluster |
| **Blast radius** | Management instance down/sa compromised = teeno envs at risk | Ek ArgoCD down = ek env ka sync ruk gaya |
| **Rollback** | Ek UI se teeno (convenient + dangerous) | Per-cluster isolation |
| **Operational simplicity (kind lab)** | Extra control cluster + cross-cluster registration overhead | **Sabse simple — lab ke liye yehi** |
| **Prod realism** | ★ Enterprise standard (single pane, central policy) | Multi-team org me sprawl |

**Lab pick: OPTION B (per-cluster ArgoCD, dev-first — sirf dev cluster me aaj install).** Justification: (1) kind lab me cross-cluster credential registration pure overhead hai; (2) blast radius per-cluster already Day-9 isolation se aligned; (3) dev-first rollout Day-9 triage-cadence honesty ka pattern repeat karta hai. **Option A honestly presented** — production migration (3 clusters ek ArgoCD se, registered clusters + tight AppProjects) is the natural end-state — but wo scaling decision hai, aaj ka lab nahi.

**Per-cluster destination ten default hai:** local in-cluster ArgoCD for dev/stage/prod uses `https://kubernetes.default.svc` — no external kubeconfig, no cluster registration, no remote credential distribution.

---

## 1.5 RBAC — The Actor Swap

```
PHASE 1 (Day 7):                     PHASE 2 (Day 10):

CI job (gitlab-deployer SA)          ARGOCD (apna SA per destination)
  kubeconfig → kubectl apply           repo-server renders → controller applies
        │                                    │
  Vault se kubeconfig                  ArgoCD stores cluster creds ITSELF
  (har job me Vault handshake)         (in-cluster destination: no kubeconfig needed;
        │                                external clusters: one-time registration)
CI = deploy actor                    CI = NO LONGER deploy actor
                                     CI keeps: read-only smoke/canary rights
                                     ONLY (Day 9 ci-runtime-reader pattern
                                     ke saath consistent)
```

| Rule | Detail |
|---|---|
| **ArgoCD SA ≠ `gitlab-deployer` ≠ `ci-runtime-reader`** | Naya actor = naya narrowly-scoped permission set. Three SAs, three purposes — koi sharing nahi (blast-radius separation, Day 6 DNA) |
| **ArgoCD permissions** | In-cluster destination: ArgoCD controller’s in-cluster SA (often with broad default chart ClusterRoles — **verify chart 10.20.12 defaults; pare/pin down scope deliberately**). External-cluster pattern: narrow per-project credential per destination (exact binding shape verify on docs) |
| **`gitlab-deployer` retirement** | Cutover complete hone ke baad uska `kubectl apply` job **remove** — SA phir bhi read-only/smoke ke liye re-scope ho sakta hai (ya retire fully — decision document karo). **Dead credentials zinda chhodna = attack surface** |
| **Vault angle** | Kubeconfigs **Git me KABHI nahi** (Day 6 decision stands). In-cluster pattern me cluster creds distribute nahi hote at all; external pattern me ArgoCD apne secrets khud store karta hai — bootstrap material Vault se one-time registration ke liye use karo, **phir scratch material remove** karo (document the bootstrap step, then clean) |
| **CLI login ≠ RBAC** | `argocd login` (authn) sirf UI/API identity hai — **cluster-level deploy authorization app-level RBAC/policies se aati hai** (AppProject constraints + controller permissions + admission). Dono conflate mat karo (gotcha) |
| **Helm chart default breadth** | Chart 10.20.12 default `createClusterRoles: true` — broad ClusterRoles render hote hain unless disabled/scoped. Lab okay; prod scope/review mandatory (verify on docs) |

---

### ✅ Topic 1 — Key Takeaways

- Pull model: credentials blast radius chhota, drift continuously visible, deploy history = Git log. Phase 1 hands-on ke bina Phase 2 ka RBAC/debug mental model nahi banta — aur “solves” nahi karta, **failure modes shift** karte hain.
- ArgoCD = API server + repo-server + application-controller (+ default chart components: applicationset-controller, notifications-controller, dex — disable unused). `AppProject` = constraints (sourceRepos/destinations/whitelists), `Application` = desired-state pointer.
- **Synced ≠ Healthy** — do alag status dimensions. Waves/hooks/flags: **prune = delete operation** (prod pe blind enable never), **selfHeal = emergency-change reverter (HPA conflict — scope replicas)**, `ignoreDifferences` = drift blindness risk.
- Hooks secrets Git me nahi leak hote (spec reviewable hai) — lekin hook scripts log-hygiene follow karte hain.
- Topology: **lab = per-cluster ArgoCD (dev-first)** — simplicity + blast radius; management-cluster pattern = production end-state, honestly presented.
- RBAC: ArgoCD apna SA; `gitlab-deployer` ka deploy role retire; kubeconfigs Git me nahi; **login ≠ authorization**; chart default broad ClusterRoles — scope them.

### ❓ Topic 1 — Interview Questions

1. Push vs pull model — Day-7 flow me kya exactly badla? “GitOps solves everything” kyu false claim hai?
2. `AppProject` vs `Application` — least-privilege kahan enforce hota hai? Empty `namespaceResourceWhitelist` ka semantics?
3. Synced aur Healthy me farak? Ek resource Synced-but-Degraded ho sakta hai — example?
4. Prune ka blast radius kya hai? Kaunsa scenario prune ke saath data-loss ban jaata hai?
5. SelfHeal vs emergency break-glass change vs HPA — conflict kaise handle hota hai?
6. Sync waves aur resource hooks ka production use-case? Hooks me secrets leak kyu nahi hote (aur kya phir bhi dhyan rakhna chahiye)?
7. Per-cluster vs management-cluster ArgoCD — trade-offs aur tumhara lab pick ka justification?
8. `gitlab-deployer` cutover ke baad ka kya hota hai? CLI login vs RBAC ka farak?

---

<a id="topic-2"></a>
# TOPIC 2: Promotion Flow as Git Commits + Digest Contract

---

## 2.1 End-to-End Phase-2 Flow (the full picture)

```
git tag/merge
    │
    ▼
CI (templates v1.3.0): gitleaks → kaniko build → DIGEST sha256:X (dotenv)
    │
    ▼
Trivy/Kubescape-CLI on digest X  (Day 5 — SAME pipeline, SAME digest)
    │
    ▼
DEV: digest bump commit to deploy repo (kustomize edit set image)
    → ArgoCD (dev, automated sync) → admission chain (Day 9) → pods live
    → smoke + ZAP (digest-tied, Day 8) + runtime canary (Day 9)
    │
    ▼
STAGE: PR bumping digest → HUMAN review/merge (branch protection)
    → ArgoCD sync stage (manual/automated-after-merge — explicit choice)
    → smoke
    │
    ▼
PROD: PR bumping digest → HUMAN review/merge → ArgoCD sync prod
    → SMOKE ONLY (Day 8 placement policy stands — no active DAST)
```

**The digest contract (Day 7/8/9 converged):** CI ne jo digest banaya, Trivy ne usi ko scan kiya, ZAP ne usi deployed digest ko attack kiya, Falco usi ko watch kar raha hai — **aur ab ArgoCD bhi USI digest ko sync karta hai.** Git me jo digest commit hua, wahi registry ka immutable sha256 hai — **“what got scanned is what’s synced is what’s running, and it’s watched.”**

## 2.2 Deploy Repo Strategy — Choose One, Justify It

| | **A: Single app repo** (`k8s/base` + `k8s/overlays/{dev,stage,prod}`) | **B: Separate `*-deploy` repo** ★ recommended |
|---|---|---|
| Structure | App code + manifests ek saath | Sirf manifests — app repo build produce karta hai, deploy repo consume karta hai |
| Promotion audit | App commits + bump commits mixed (noisy) | **Deploy repo ka Git log = poora promotion history, clean** |
| Blast radius | App repo compromise = manifests bhi at risk | **Compartmentalized** — build repo aur deploy repo ki attack surfaces alag |
| Developer friction | Kam (sab ek jagah) | Thoda zyada (do repos) |
| ArgoCD repo access | App repo me deploy rights broad | Deploy repo minimal rights — tight `AppProject.sourceRepos` |
| CI wiring | Same repo, path-based | CI → deploy repo cross-repo commit (needs scoped token — **verify GitLab CE cross-repo commit/job-token pattern on docs; no PAT/static secret in CI** — Day 6 DNA; job-token is CE-friendly where supported, deploy-token/scoped options verify) |

**Recommendation: B (separate deploy repo)** — promotion audit clean, CI kubectl actor replace hota hai Git-actor se, aur app-repo compromise ka deploy-path reach kam hota hai. **Day-7 se comparison:** wahan CI `kubectl set image` chalata tha (direct cluster write, kubeconfig per job); yahan CI **kustomize edit + Git commit** karta hai (cluster write ArgoCD karta hai) — kubeconfig CI me hai hi nahi.

```yaml
# THE CI JOB THAT CHANGES (before/after — Day 7 → Day 10):

# BEFORE (Day 7):
#   script:
#     - vault-fetch-kubeconfig.sh dev
#     - ./ci/deploy.sh dev "$KANIKO_DIGEST"          # kubectl apply/set image
#     - rm -f kc-dev.yaml

# AFTER (Day 10):
bump_dev_digest:
  stage: deploy
  needs: [{job: kaniko_build, artifacts: true}]      # dotenv KANIKO_DIGEST
  image: alpine/k8s:1.31.4                            # ★ pinned (verify tag — kustomize bhi chahiye
                                                      #   ya dedicated kustomize image — verify)
  script:
    - git clone "<deploy-repo-url>" deploy-repo       # URL placeholder — creds CI-secret se (no PAT echo, ever)
    - cd deploy-repo
    - cd apps/python-order-service/overlays/dev       # exact path = your deploy repo layout (verify)
    - kustomize edit set image \
        python-order-service=<gitlab-host>:3050/<group>/<project>/python-order-service@${KANIKO_DIGEST}
        # ★ EXACT SYNTAX installed kustomize version ke docs pe verify karo
        #   (if tag@digest parse ambiguous: edit `digest:` field directly — see 2.3)
    - git diff --stat                                  # evidence: sirf digest change hua?
    - git commit -am "dev: bump python-order-service to ${KANIKO_DIGEST}"
    - git push                                         # dev = direct push (branch protection dev-main on, CI bot scoped)
    - echo "digest=${KANIKO_DIGEST}"                   # job log me digest — Day 7 staleness detector echo
```

## 2.3 Kustomize Specifics — Digest Override Rules

```yaml
# overlays/dev/kustomization.yaml — images transformer:
images:
  - name: python-order-service
    newName: <gitlab-host>:3050/<group>/<project>/python-order-service
    digest: sha256:fca2ee7c…           # ★ digest field — sha256: prefix INCLUDED, "@" NOT included
```

**The rules (digest identity contract — Day 1/7 echo, plainly):**

- **`latest` KABHI nahi** — mutable pointer, digest-chain todta hai.
- **“Retag same digest” ArgoCD flow me karna hi nahi** — registry-side retag ki zaroorat hi khatam (Day 7 optional convenience bhi ab redundant; digest hi reference hai).
- **Mutable tag bump nahi** — `main-latest` type tag = “kya chal raha hai” unanswerable.
- `kustomize edit set image name=…@sha256:…` exact syntax **installed kustomize version ke docs pe verify** — flag/subcommand versions drift karte hain (known parse ambiguity for `tag@digest` forms; fallback: edit `images:` `digest:` field directly and `kustomize build` to verify).
- **Stage/prod overlays = digest PIN; dev overlay bhi digest** (Day 7 pattern: dev “tracks” tag tha — Phase 2 me dev bhi digest, kyunki digest hi dotenv se aa raha hai — consistency wins).
- Always prove render: `kustomize build . | grep image:` → must show `@sha256:<digest>`.

## 2.4 Git UX — Branch/PR Discipline

| Env | Git flow | Sync policy |
|---|---|---|
| **dev** | CI **direct commit/push** to deploy repo main (ya `deploy/dev` branch) | ArgoCD `automated` sync — fast feedback, throwaway env |
| **stage** | **PR → human review → merge** (branch protection; CI bot ka PR, Maintainer merge) | Manual sync **ya** automated-after-merge — **be explicit which one**; automated-after-merge acceptable KYUNKI merge = human approval already (Day 7 environments + PR = approval chain) — branch protection must block direct push |
| **prod** | PR → review → merge (protected tags `v*` Day 1 recall for release records) | **Manual sync** (safest) ya automated-after-merge with strict branch protection — **never unguarded automated** |

- Branch protection **same rules as before** (Day 2/7 pattern) — ArgoCD Git ka **consumer** hai, branch-protection ka replacement nahi.
- **Digests must match the scanned artifact:** PR review checklist me “kya ye digest wahi hai jispe Trivy/ZAP chali?” — job log digest (2.2 echo) + pipeline link = verification. (Aaj manual check; post-Day-10 backlog: merge-gate CI check jo PR ke digest ko scanned-pipeline ke digest se cross-match kare.)

## 2.5 Drift & Rollback — Do Raste, Kab Kaunsa Safe

```
DRIFT = cluster state ≠ Git state → ArgoCD: OutOfSync (selfHeal off ho to visible,
        on ho to auto-reverted — but break-glass ke waqt selfHeal tumhara dushman ho sakta hai)

ROLLBACK RASTE:

RASTA 1 — GIT REVERT (primary):                 RASTA 2 — argocd app rollback:
  git revert <digest-bump-commit>                argocd app rollback <app> --id <history-id>
  → Git history me kaise pahuncha                → deployment history se direct revert
  → reviewable, auditable, deterministic         → FAST — but:
  → ArgoCD sync (auto/manual)                       1. Git me wapas mark karna HOGA
  ★ Safe default — kyonki Git hi source              warna next sync phir wahi
    of truth hai                                     naya digest deploy kar dega —
                                                     drift ping-pong!
                                                 2. automated sync enabled ho to
                                                    rollback AVAILABLE NAHI —
                                                    verify on docs; Git revert
                                                    hi rollback path hai
```

| Decision | Rasta |
|---|---|
| Normal rollback (bad digest deploy hua) | **Git revert** — source-of-truth clean rehta hai |
| Emergency (API/UI down, Git flow slow; manual-sync app) | `argocd app rollback` **turant** — **LEKIN turant Git me revert-commit push karo** warna state flip-flop karega. Automated-sync app: **Git revert only** |
| **Prune prod pe** | **Never blind enable.** Prune = delete; ek resource Git se hata = cluster se bhi. Enforce-list discipline (Day 9) jaisi hi: audit history ke baad, sirf well-understood resources pe |
| **SelfHeal prod pe** | Trade-off documented: drift auto-revert (security+) vs emergency manual change auto-reverted (ops-). Prod me selfHeal OFF + drift monitoring = deliberate reconciliation. HPA interplay always |

---

### ✅ Topic 2 — Key Takeaways

- Phase-2 flow: digest bump commit → ArgoCD sync → same admission/smoke/ZAP/runtime chain. **“What got scanned is what’s synced is what’s running, and it’s watched.”**
- Deploy repo **separate** recommended — clean promotion audit, compartmentalized blast radius; CI ka naya role = `kustomize edit set image` + Git commit (kubeconfig CI me nahi).
- Kustomize `images: digest:` override; **`latest`/retag/mutable-tag — teeno banned**; `edit set image` syntax verify on docs.
- Git UX: dev = direct push + automated sync; stage/prod = PR + merge + (manual ya automated-after-merge) — **unguarded automated kabhi nahi**.
- Rollback: **Git revert primary** (source of truth), `argocd app rollback` emergency (lekin Git me revert-commit zaroori; automated-sync app pe unavailable — verify on docs); **prune prod pe blind never**; selfHeal trade-off + HPA documented.

### ❓ Topic 2 — Interview Questions

1. Day-7 push flow vs Day-10 pull flow — exact CI job diff kya hai?
2. Deploy repo strategy A vs B — tumne B kyu pick kiya? Audit angle?
3. Kustomize digest override ka syntax aur teen banned patterns (latest/retag/mutable tag)?
4. Stage/prod me automated sync kab acceptable hai? “Unguarded automated” ka risk?
5. PR review me digest ka scanned-artifact match kaise verify karte ho? Iska automation backlog kya hai?
6. Rollback ke do raste — kab kaunsa? `argocd app rollback` ke baad Git me kyu revert-commit zaroori hai? Automated-sync app pe rollback kyun unavailable hai?
7. Prune ka blast radius — kaunsa real-world incident ban sakta hai? Mitigation?

---

<a id="topic-3"></a>
# TOPIC 3: Admission/Falco/ZAP Continuity + Day-10 Operational Model

---

## 3.1 The Three Continuity Claims (Day-9 contract survives cutover)

```
1. ADMISSION (Day 9): ArgoCD sync API server ke THROUGH jaata hai —
   SAME admission chain as kubectl. Day-9 admission policy (audit/Ignore)
   before-sync applies automatically. ★ Ye Day-9 ka free payoff tha — ab prove hota hai.

2. FALCO (Day 9): pods/syscalls watch karta hai, pipelines nahi —
   cutover irrelevant to Falco. Falco ka koi config change nahi.

3. ZAP (Day 8): deployed DIGEST se tied (dev/stage, non-prod) —
   deploy ka ACTOR badla, digest nahi — ZAP contract intact.
   Prod = smoke only, STANDS.
```

**Proof framing (interview):** “Actor kubectl se ArgoCD hua, lekin admission chain, Falco lens, aur ZAP target — teeno deployment-path-independent hain. Isliye cutover security-posture ko nahi chhoota — sirf apply-path badalta hai.”

## 3.2 Post-Cutover Verification Checklist (run this after every cutover-ish change)

```bash
# 1. App state — Synced AND Healthy (do dimensions, 1.3):
argocd app get <app-name>
# 2. Smoke (Day 8 NodePorts — pinned):
curl -fsS http://<node-host-or-ip>:31081/health     # dev
# (stage: 31082, prod: 31083 — jab wo cutover ho) — committed evidence me placeholder only
# 3. Runtime canary (Day 9 pattern — cheap log line):
kubectl -n falco get ds falco -o jsonpath='{.status.numberReady}'
kubectl -n kubescape get pods --field-selector=status.phase=Running --no-headers | wc -l
# 4. Optional evidence: ZAP report artifact (Day 8) isi pipeline/digest se attach
```

| Check | Pass condition |
|---|---|
| `argocd app get` | `Synced` **aur** `Healthy` (Synced-but-Degraded = real problem — 1.3) |
| Smoke | Green on the mapped NodePort (31081 dev) |
| Runtime canary | Falco DS ready count ≥ 1 (per cluster), operator pods Running |
| Evidence | Pipeline # + digest + artifact links (Day 8 chain format) — committed doc me redacted |

## 3.3 Day-10 Operational Model — App-of-Apps, Exposure, SSO, Notifications

| Area | Honest position |
|---|---|
| **App-of-apps pattern** | Ek “root” Application jo doosre Applications manage karta hai — **mention-only; abhi required nahi** (3-6 Applications manually manageable; pattern jab fan-out bade ho tab) |
| **Default chart footprint** | Chart 10.20.12 default installs applicationset-controller, notifications-controller, dex unless disabled — verify values; disable what you don’t need; capacity check |
| **UI/CLI exposure** | **Publicly expose KABHI nahi.** Lab = intranet port-forward (`kubectl port-forward -n argocd svc/argocd-server`) or intranet NodePort if explicitly needed. TLS/auth honest limitations: default self-signed + local admin — **intranet-only lab tak theek, production me TLS + real auth zaroori** (verify ingress/TLS patterns on docs) |
| **Bootstrap admin** | Initial admin password chart-managed secret se retrieve hota hai (name printed in chart NOTES.txt — verify on install; commonly `argocd-initial-admin-secret`). **Retrieve into shell variable; never print; never screenshot; never evidence-doc.** Local admin lab ke liye; **SSO via GitLab OIDC possible** (verify on docs) — production migration ka item, lab me local admin + immediate password change/disable kaafi |
| **Notifications/webhooks** | Sync-fail/degraded → CI ya chat (Mattermost/Slack) — **optional, don’t hand-wave**: ArgoCD notifications controller config se hota hai (triggers/templates — verify on docs). Default notifications-controller may be running unused — disable or configure deliberately. Lab me skip; backlog note likho |
| **Upgrades** | ArgoCD self-managed hai — pin rakhna (v3.6.6) + upgrade cadence tumhari zimmedari (CE honesty, pre-flight echo). CRD/chart upgrade semantics verify on docs (CRDs keep-on-uninstall semantics — verify) |

---

### ✅ Topic 3 — Key Takeaways

- **Teen continuity claims:** admission chain same (before-sync policy applies), Falco unaffected (pods watch), ZAP contract intact (digest-tied). Cutover = actor swap, posture same.
- Post-cutover checklist: **Synced + Healthy (dono!)** → smoke NodePort → runtime canary line → ZAP evidence attach (redacted).
- Operational model: app-of-apps = mention-only; default chart footprint = disable unused optional components; UI intranet-only; bootstrap admin lab pattern (secret values evidence me kabhi nahi); SSO via GitLab OIDC = production item (verify on docs); notifications = optional backlog; upgrades = self-managed reality.
- Day-10 runtime-stack expansion bhi dev-first honesty follow karta hai (pre-flight echo).

### ❓ Topic 3 — Interview Questions

1. “Cutover se security posture nahi badla” — teen continuity claims ke saath prove karo.
2. ArgoCD sync admission chain se kaise guzarta hai? Day-9 admission decision isse kaise protect hota hai?
3. Post-cutover checklist ke 4 items — Synced-but-Degraded case me kya karte ho?
4. ArgoCD UI ko expose karne ke honest limitations kya hain? Bootstrap admin ka lab pattern?
5. Notifications controller ka role kya hai? Kab enable karoge aur kaise (verify-on-docs items)?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 10

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **Tag-mutability in GitOps** | “ArgoCD sync bhi mutable tag follow karega har reconcile pe — `latest`/mutable tag = non-deterministic deploys; **digest-only** (`@sha256:`) hi GitOps me deterministic hai — retag ki zaroorat bhi khatam.” |
| **2** | **`resource_group`-era race vs sync races** | “Day-7 me `resource_group` serialize karta tha; Phase 2 me race = Git me do bump commits ka order — branch protection + PR review hi serialization hai, ArgoCD apne aap race nahi rokta (prune/selfHeal misconfig se aur bhi kharab).” |
| **3** | **Rollback ping-pong** | “`argocd app rollback` ke baad Git me revert-commit KARNA HI HOGA — warna automated sync wahi naya digest phir deploy kar dega aur state flip-flop karega; **automated sync app pe `argocd app rollback` available hi nahi hai** (verify on docs) — Git revert hi rollback hai.” |
| **4** | **Manual job ≠ approval control (Day-7 echo, ArgoCD edition)** | “ArgoCD automated sync Git ke PEECHE chhupta hai — agar branch protection loose hai to automated sync = koi bhi pusher deploy karta hai; stage/prod pe PR + merge + explicit sync policy hi CE-compatible approval chain hai (Day-7 manual-jobs honesty ka GitOps avatar).” |
| **5** | **Prune-on-prod + selfHeal vs break-glass** | “Prune = delete operation (blind enable never, prod pe especially); selfHeal emergency manual change ko auto-revert karta hai — break-glass flow me pehle Git update, phir selfHeal khush. HPA replicas ke saath selfHeal fight karta hai — replicas Git se drop ya ignoreDifferences scope karo.” |

---

<a id="lab"></a>
# 🧪 Lab (30-45 min): Dev-First Cutover, Digest Bump, Break-It, Evidence

**Evidence rule: `lab/day-10/Day-10-Lab.md` — commands, outputs, decisions, dates. NO secrets, NO kubeconfigs, NO tokens, NO raw IPs/hostnames — redacted placeholders only.**

### Step 1 — Preflight (4 min)

```bash
kubectl config current-context            # dev cluster context (Day 6/7)
kubectl get nodes                          # kindest/node v1.31.4 (redact raw IPs/hostnames in evidence)
curl -fsS http://<node-host-or-ip>:31081/health    # dev smoke endpoint live (Day 8)
# digest exists in registry — exact flags verify on docs; plain-HTTP registry needs explicit insecure flag:
#   crane digest <gitlab-host>:3050/<group>/<project>/python-order-service:<tag>
#   crane manifest <gitlab-host>:3050/<group>/<project>/python-order-service@sha256:<digest> >/dev/null && echo digest-ok
kubectl -n falco get ds falco              # Falco running
kubectl -n kubescape get pods              # operator running
```

### Step 2 — Install pinned ArgoCD chart (8 min)

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
helm show chart argo/argo-cd --version 10.20.12
helm show values argo/argo-cd --version 10.20.12 > lab/day-10/argocd-values-reference.yaml
helm install argocd argo/argo-cd --version 10.20.12 -n argocd --create-namespace \
  --wait --timeout 5m
  # ★ values keys verify on docs; default chart installs appset/notifications/dex unless disabled
  # (chart 10.20.12 / appVersion v3.6.6 — VERIFY at lab time; Helm 4.3.3 external-$ref
  #  trap: chart fail ho to plain-manifests+Kustomize path — guardrail echo)
kubectl -n argocd get pods                 # API server, repo-server, application-controller, Redis (+ defaults) Running
```

### Step 3 — Bootstrap admin (never print secrets) (4 min)

```bash
# password retrieve — retrieve into shell variable ONLY (no echo, no screenshot, no evidence):
# kubectl -n argocd get secret argocd-initial-admin-secret \
#   -o jsonpath='{.data.password}' | base64 -d > /tmp/argocd-pw   (secret name verify on chart NOTES.txt)
argocd login 127.0.0.1:8080 --username admin --password "$(cat /tmp/argocd-pw)" --insecure   # localhost lab-only; verify exact flag
rm -f /tmp/argocd-pw
# ★ password change/disable after lab (3.3) — document the ACTION, not the VALUE
```

### Step 4 — AppProject (tight constraints) (4 min)

```yaml
# app-project-dev.yaml (fields verify on docs — schema guess nahi):
apiVersion: argoproj.io/v1alpha1
kind: AppProject
metadata: { name: dev-apps, namespace: argocd }
spec:
  sourceRepos: ["<deploy-repo-url-placeholder>"]          # sirf deploy repo
  destinations:
    - { server: https://kubernetes.default.svc, namespace: dev }   # in-cluster destination
  clusterResourceWhitelist: []                             # empty = deny all cluster-scoped (good)
  namespaceResourceWhitelist:                              # empty would ALLOW ALL — list explicitly
    - { group: "", kind: ConfigMap }
    - { group: "", kind: Service }
    - { group: apps, kind: Deployment }
  # add Secret/Role/Job ONLY if app actually needs them — deliberately
```

### Step 5 — Application (python-order-service dev overlay) (5 min)

```yaml
# app-python-order-dev.yaml (fields verify on docs):
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: { name: python-order-dev, namespace: argocd }
spec:
  project: dev-apps
  source:
    repoURL: "<deploy-repo-url-placeholder>"
    targetRevision: main
    path: apps/python-order-service/overlays/dev   # exact path = deploy repo layout (verify)
  destination:
    server: https://kubernetes.default.svc
    namespace: dev
  syncPolicy:
    automated: { prune: false, selfHeal: true }    # dev-only automated; prune ABHI NAHI
```

### Step 6 — Sync + verify (5 min)

```bash
argocd app sync python-order-dev
argocd app wait python-order-dev --health --timeout 180
argocd app get python-order-dev             # Synced + Healthy (dono!)
curl -fsS http://<node-host-or-ip>:31081/health   # smoke green
kubectl -n falco get ds falco -o jsonpath='{.status.numberReady}'
```

### Step 7 — Digest bump simulation (7 min)

```bash
# deploy repo me:
cd apps/python-order-service/overlays/dev
kustomize edit set image \
  python-order-service=<gitlab-host>:3050/<group>/<project>/python-order-service@sha256:<NEW-DIGEST>
  # ★ syntax verify on installed kustomize docs (if tag@digest parse ambiguous: edit `images: digest:` field directly)
kustomize build . | grep image:              # must show repo@sha256:<NEW-DIGEST>
git diff --stat                              # evidence: sirf digest change
git commit -am "dev: bump to sha256:<NEW-DIGEST>" && git push
watch argocd app get python-order-dev        # auto-sync observe → Synced/Healthy
curl -fsS http://<node-host-or-ip>:31081/health   # smoke re-verify
```

### Step 8 — Break-It (7 min)

```bash
# OutOfSync/bad manual apply (selfHeal ON hai — observe auto-revert):
kubectl -n dev set image deployment/python-order-service \
  python-order-service=<gitlab-host>:3050/<group>/<project>/python-order-service:main-latest
#   ★ mutable tag use kiya DELIBERATELY bad-state banane ke liye — observe:
argocd app get python-order-dev               # OutOfSync → selfHeal revert → Synced (1.3 demo!)
# BAD digest commit (e.g. nonexistent digest) → sync fails → Degraded observe:
#   → git revert the bad commit → sync (or wait) → Healthy. Evidence dono states ke outputs paste karo (redacted).
```

### Step 9 — Stage path walkthrough (3 min, config-only)

- `overlays/stage` + Application (manual syncPolicy, **NO auto prune**, project `stage-apps`) likho — **sync execute optional** (stage cluster cutover aaj nahi); walkthrough doc me steps record karo. **Unguarded automated stage sync — explicitly NOT done (guardrail).**

### Step 10 — Hold/revert decision (3 min)

- Decision doc me likho: dev me ArgoCD rahega (automated), stage/prod cutover **next sprint item** (triage cadence + PR discipline pehle); `gitlab-deployer` deploy-role **retirement pending** jab tak prod cutover nahi (1.5 — dead-cred cleanup checklist). Emergency-disable/uninstall command note karo (`helm uninstall argocd -n argocd` — CRDs/cleanup semantics verify on docs).

### Step 11 — Evidence checklist (Day-10-Lab.md)

| Item | Captured? |
|---|---|
| Preflight outputs (context redacted, nodes, digest-vs-tag match, Day-9 state) | ☐ |
| Install output + pinned versions (verify-dated) | ☐ |
| AppProject/Application YAMLs (placeholders, no secrets) | ☐ |
| Synced + Healthy output + smoke curl | ☐ |
| Digest bump `git diff --stat` + auto-sync observation | ☐ |
| Break-It: OutOfSync/selfHeal revert + bad-digest Degraded + revert-Healthy | ☐ |
| Stage walkthrough (config-only) + hold/revert decision | ☐ |
| **No secrets/kubeconfigs/tokens/raw IPs/hostnames anywhere** — double-check | ☐ |

**Lab se seekhne wali 3 cheezein:** (1) digest bump = promotion (Git commit hi deploy action hai — kubectl actor gaya); (2) selfHeal + OutOfSync ka real behaviour (drift visible, auto-revert, break-glass trade-off + HPA interplay); (3) digest identity contract ka end-to-end proof — same digest scanned, synced, smoke-hua, watched.

---

<a id="closing"></a>
# 🎧 Commute Tip + Closing Mental Model

**Commute tip:** Pehla pass — push-vs-pull + ArgoCD architecture + topology matrix; doosra pass — promotion flow + kustomize digest rules + rollback raste; teesra pass — teen continuity claims + post-cutover checklist; last 15 min — Top 5 Gotchas + lab walkthrough (especially selfHeal/break-it mental simulation).

**Closing mental model (one line):**

> **“Day 10 replaces kubectl with a loop: Git desired-state → ArgoCD sync → admission gate → runtime watch — same digest, same evidence, different actor.”**

**Sprint close note (honest):** Ye 10-day sprint ka aakhri reading hai — lekin **Day-10 lab execution ke bina auto-close nahi hota; reading ≠ execution evidence.** `Day-10-Lab.md` complete karo, phir backlog: stage/prod cutover, management-cluster ArgoCD (Option A), SSO/OIDC, notifications, digest-scan cross-match merge gate, Cosign signing (Day-7 backlog), runtime-stack stage/prod expansion (Day-9 cadence). Sprint done = pipelines, promotion, DAST, runtime, ab GitOps — **ek hi digest identity contract ke saath.** 🎉
