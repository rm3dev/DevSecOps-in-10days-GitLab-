# 🎧 DevSecOps Deep-Dive Study Guide — DAY 7
### Promotion Model & Registry Mechanics • Multi-Environment Gates in GitLab CE • Same Digest → 3 kind Clusters (Phase 1 kubectl Push)

> **Assumed (Day 1-6 done):** Templates repo v1.3.0 (Kaniko `--digest-file`, Trivy/Kubescape scans), Vault server mode + JWT/OIDC handshake (`id_tokens: aud: https://vault.internal` → role `ci-gitlab` → 15-min token), per-cluster `gitlab-deployer` SA, kubeconfigs in Vault KV `secret/data/ci/kubeconfig/{dev,stage,prod}`, dotenv reports (Day 2), protected branches + "Pipelines must succeed" (Day 2/4 CE gate pattern).

> **⚠️ DAY-6 LAB PREREQUISITE (state clearly):** Aaj ka Lab maanta hai ki Day-6 Lab **execute ho chuka hai** — 3 kind clusters (ya至少 dev), `gitlab-deployer` SA/RBAC, Vault server mode + kubeconfigs KV me. **Agar execute NAHI hua:** ye guide phir bhi valid hai — sections 1-2 (promotion model + CE gates) fully standalone hain; Section 3 ke configs aaj-ki-raat lab me ready hote hain aur Lab Part 2-3 wahi Day-6 steps ko complete karta hai. Lab me dono paths ke notes hain.

> **📌 ERRATA — purane guides ka stale data (Day 7 se correct):**
> 1. **Errata #1 (Day 6 setup-kind.sh):** stale script me registry mirror port **5050** likha hai — **galat. Tumhara registry `gitlab:3050` hai.** Corrected config Section 3.4 me.
> 2. **Errata #2 (Day 6 resource budget):** stale "16GB VM, 3 kind clusters tight" framing **purani hai. Tumhara server ab 62 GB / 16 cores hai** — 3 kind clusters (1 control-plane each) GitLab+SonarQube+Vault ke saath comfortably coexist karte hain (Section 3.4 math). Honest numbers aaj se ye hain.
> 3. **Concept errata (HTTP vs HTTPS confusion prevention):** Registry **HTTP** hai (`gitlab:3050`), lekin **kind API server HTTPS hai** (self-signed CA) — kubeconfig me CA embed (`--embed-certs`) karna hi hota hai. **Dono ko conflate mat karo** — registry plain-HTTP flags, API embed-CERTS.

> **Version pins (deploy se pehle current stable VERIFY karo):** `kindest/node:v1.31.4` (verified exists) • kind CLI — verify current stable • `alpine/k8s:1.31.4` (verified exists on Docker Hub) • `gcr.io/go-containerregistry/crane:v0.20.2` — verify • `quay.io/skopeo/stable:v1.16.1` — verify • `hashicorp/vault:1.20.3` (Day 6).

---

## 📑 Table of Contents

1. [Promotion Model & Registry Mechanics (Build Once, Promote Anywhere)](#topic-1)
2. [Multi-Environment CI/CD Gates in GitLab CE — Dev → Stage → Prod](#topic-2)
3. [Same Digest → Three kind Clusters: Deploy Jobs, Manifests & Isolation (Phase 1)](#topic-3)
4. [Top 5 Interview Gotchas for Day 7](#gotchas)
5. [Lab (30-45 min): Promotion DAG → 3 Clusters → Break-It Drill → Audit](#lab)

---

<a id="topic-1"></a>
# TOPIC 1: Promotion Model & Registry Mechanics (Build Once, Promote Anywhere)

---

## 1.1 Digest vs Tag — Formally

| | **Tag** | **Digest** |
|---|---|---|
| Kya hai | **Mutable pointer** (`main-latest`, `v1.2.0`) | **Content hash** (`sha256:abc123…`) |
| Kise point karta hai | Koi bhi manifest — kabhi bhi badal sakta hai | Ek specific manifest, jo us content ke bina change **nahi ho sakta** |
| Mutability | ✅ koi bhi push karke overwrite kar sakta hai | ❌ **immutable** — content change = naya digest |
| Trust | Zero (sirf convention) | **Full** — "ye bytes wahi hain jo build hue the" |
| Deploy target | Kabhi nahi (sirf dev convenience) | **Stage/prod ka ONLY accepted reference** — ye plainly yaad rakho |

**Digest is the ONLY thing stage/prod may accept.** Tag-based promotion me trust chain tag ke mutability pe tiki hoti hai — digest promotion me trust chain **content** pe. Yehi "Build Once, Promote Anywhere" ka technical backbone hai.

### KANIKO_DIGEST handoff via dotenv (Day 2 + Day 5 connect)

Day 5 me Kaniko `--digest-file` se digest capture hota tha. Day 7 me wo digest **cross-job handoff** hota hai — dotenv artifact se (Day 2 reports recall):

```yaml
# kaniko job (templates v1.3.0 me digest-file already hai) — dotenv export add:
kaniko_build:
  script:
    - .../kaniko/executor ... --digest-file /kaniko/digest.txt ...
    - mkdir -p reports
    - echo "KANIKO_DIGEST=$(cat /kaniko/digest.txt | tr -d '\n')" >> reports/image-digest.txt
    - echo "KANIKO_IMAGE=gitlab:3050/$CI_PROJECT_PATH/python-order-service" >> reports/image-digest.txt
  artifacts:
    reports:
      dotenv: reports/image-digest.txt     # ★ dotenv report — downstream jobs me VARIABLES ban jaate hain

# downstream (deploy_dev):
deploy_dev:
  needs:
    - job: kaniko_build
      artifacts: true                       # ★ dotenv bhi isi artifacts transfer me aata hai
  script:
    - echo "Promoting digest: $KANIKO_DIGEST"   # dotenv var inject ho chuka
    # digest job log me PRINT hota hai — stale-pipeline mismatch detect karne ka primary tool (Topic 2.9)
```

**Kyun dotenv?** Artifacts via files bhi ho sakte the, lekin dotenv report GitLab ka **first-class variable mechanism** hai — downstream job me `KANIKO_DIGEST` seedha env var, no file parsing, no path juggling. (`reports:dotenv` CE me supported hai — exact behaviour GitLab 19.x docs me verify karo.)

### Build-Once invariants & exceptions (reproducibility ka honest picture)

| Invariant (dono me same hona chahiye) | Kyun digest pe effect |
|---|---|
| Same base image (pinned, e.g. `python:3.12-slim` digest) | Base layers content = final digest ka hissa |
| Same lockfile (requirements.txt/pom/go.sum pinned) | Dependency content same |
| Same source commit | Application content same |
| Same Dockerfile instructions | Instruction order = layer boundaries |

**Exceptions — reproducibility drift kyun phir bhi hota hai (interview gold):**

- **Timestamps/randomness in build:** `RUN date > build.txt`, Go build info (VCS timestamps), Maven `SNAPSHOT` timestamps — **same input, alag output** → alag digest. (Kaniko `--reproducible` flag timestamps normalize karta hai — **verify on docs** for pinned version.)
- **`apt`/`apk` unpinned installs:** `apt-get install -y curl` = "latest available at build time" — kal aur aaj me layer different. Fix: **base image me pre-installed tools** ya pinned package versions.
- **Floating base tags:** `python:3.12-slim` tag bhi mutable hai — real Build-Once ke liye base ko **digest se pin** karna hota hai (renovate-style tooling = backlog).
- **Conclusion (honest):** Tumhara model **"same digest promoted across envs"** hai — reproducible **rebuilds** guarantee nahi maangta. Digest tumhe cross-env continuity deta hai bina rebuild-identity ke. Ye distinction interview me bolo.

---

## 1.2 Retag vs Pin — Do Valid Promotion Styles

```
STYLE A — DIGEST PIN (no registry writes):         STYLE B — REGISTRY-SIDE RETAG:

k8s manifests me har env:                          crane/skopeo se naya TAG usi digest pe:
  image: gitlab:3050/ns/proj/python-order-service   gitlab:3050/...:main-latest@sha256:abc
          @sha256:abc123...                             ──copy──▶ gitlab:3050/...:prod-v7

  ● No registry writes at promotion time            ● Registry me convenience tag banta hai
  ● Kubelet digest se PULL karta hai                ● Kubelet tag se bhi pull kar sakta hai
    (tag resolve nahi hota — direct)                  (tag mutable — digest pin better)
  ● Cleanest, audit-friendly                        ● Human-friendly UI tags
  ● Rollback = purana digest re-apply               ● Rollback = purana digest re-apply (same!)
```

```bash
# STYLE B — registry-internal copy (NO layer pull/push — sirf manifest copy hota hai!)

# CRANE (Go tool, single static binary):
crane copy \
  gitlab:3050/devsecops-platform/project-alpha/python-order-service@sha256:abc123... \
  gitlab://gitlab:3050/devsecops-platform/project-alpha/python-order-service:stage-v7 \
  --insecure        # ★ HTTP registry — flag family verify on docs (crane: --insecure)
# ★ crane auth: --insecure ke saath creds — crane auth login gitlab:3050 (ya flag — verify)

# SKOPEO (alag binary, containers/image project):
skopeo copy \
  --all \
  --src-tls-verify=false --dest-tls-verify=false \
  --src-creds "gitlab-ci-token:$CI_JOB_TOKEN" \
  --dest-creds "gitlab-ci-token:$CI_JOB_TOKEN" \
  docker://gitlab:3050/ns/proj/python-order-service@sha256:abc123... \
  docker://gitlab:3050/ns/proj/python-order-service:prod-v7
# ★ skopeo flags per-transport + per-side hote hain — EXACT names current docs me verify
```

**Trade-off table:**

| Aspect | A: Digest pin everywhere | B: Retag + tag reference |
|---|---|---|
| Registry writes at promotion | ❌ none | ✅ one manifest copy |
| Rollback | Purana digest re-apply | Purana digest re-apply (tag mutable — digest hi lo) |
| Audit clarity | Digest hi evidence | Tag → digest mapping bhi sambhalna |
| Human readability | Hashes (kharab) | `prod-v7` (accha) |
| **Tumhara decision** | **dev/stage/prod sab me digest-pin** | Retag = **optional convenience layer** (UI browsing) |

### HTTP registry + auth reality

- **TLS vs plain-HTTP:** `gitlab:3050` plain HTTP hai. Crane/skopeo default **HTTPS try** karenge → "server gave HTTP response to HTTPS client" type error. Fix = **tool-side insecure flags** (upar) — daemon-side mirror config CI job containers ke liye option nahi (job me dockerd nahi hai — Kaniko Day 5 ka `--insecure` family isi pattern ka proof tha).
- **Auth decision matrix:**

| Scenario | Auth | Notes |
|---|---|---|
| Same project ke registry operations | `gitlab-ci-token` + `$CI_JOB_TOKEN` | ✅ default, zero static secrets (Day 5 recall) |
| Same group/project-family registry reads | CI_JOB_TOKEN (scope/group pe depend — verify) | ✅ prefer |
| **Cross-project promotion** (image doosre project ka) | CI_JOB_TOKEN **allowlist** (Day 2 Topic 2.6) ya deploy token | ⚠️ PAT = last resort = smell |
| Tumhara recommendation | **Same group ke andar raho** — cross-project edge cases hi avoid | Registry layout isi liye namespace-per-team |

**No static creds in variables** — promotion jobs bhi Vault handshake se hi kubeconfig lete hain; registry ke liye CI_JOB_TOKEN short-lived hai.

---

## 1.3 Registry Path & Cleanup Discipline

```
gitlab:3050/devsecops-platform/project-alpha/python-order-service
                                              ├── <commit-sha>          ← dev auto (build tag)
                                              ├── main-latest           ← convenience (mutable!)
                                              ├── stage-v7, prod-v7     ← promotion retags (optional)
                                              └── kaniko-cache/         ← Day 5 cache repo
                                                  ★ PROMOTION SE EXCLUDED — kabhi
                                                    deploy target nahi, cleanup aggressive
```

- **CE project-level cleanup policies:** pattern-based tag rules (e.g. keep last 10 of `^dev-`, `kaniko-cache-*` aggressive, `prod-v*` **keep forever-ish**). **Aggressive cleanup ka hidden danger:** GC promoted digest ko bhi delete kar sakta hai agar us tag ka refhatam — **rollback to a GC'd digest = the 3 a.m. failure** (Topic 2.9). Policy: **promoted digests wale tags ko cleanup se exempt rakho** (pattern exclusion) — verify CE cleanup policy pattern semantics on docs.
- **Registry storage math (62GB server):** Python service image ~150-300MB, Java ~300-500MB (JRE layers), Go ~10-20MB (scratch). 3 apps × per-commit tags × cleanup N = controllable. Kaniko-cache ko alag repo + aggressive TTL (Day 5 `--cache-ttl=168h`) — ye sabse bada grower hota hai.

---

## 1.4 Supply-Chain Continuity & Immutability Enforcement

**The continuity claim (digest ki power):** "Jo image prod me chala, wahi image hai jispe Trivy ne 12 HIGH dekhe the aur fix hua tha, jispe Kubescape NSA scan pass hua tha" — **digest hi ye proof carry karta hai.** Tag se ye claim nahi ho sakta (tag kal kuch aur point kar sakta hai).

- **Cosign / signing:** digest pe signature (keyless ya key-based) = "ye image humne build kiya thi" ka cryptographic proof. **Post-Day-10 backlog — aaj bolt-on mat karo** (turning complexity before pipeline stability). Attestation (SBOM/scan reports image se attach) usi family ka adjacency hai.
- **Immutability enforcement options (CE me jo possible hai):**

| Control | Kya rok-ta hai | CE reality |
|---|---|---|
| **Protected tag patterns** (`prod-v*`, `v*`) | Kisi bhi developer ka prod tag overwrite | ✅ CE me available (Day 1 recall — maintainers only push/delete) |
| **Who can run promote jobs** | Wrong person ka manual deploy click | CE: **GitLab roles** (Maintainer click kar sakta hai — 2.3 honest callout); role minimal rakho |
| Immutable tags feature | Registry-level tag immutability | GitLab paid-tier feature area — **verify on docs**; CE me digest-pin hi immutability hai |

**"Promote button sirf builder ke liye" principle:** jo image build nahi kar sakta, wo promote bhi na kare — CE me ise achieve karte ho: deploy jobs protected refs pe (ref_protected claim Vault me — Day 6), manual jobs Maintainer-gated, audit events me click recorded.

---

### ✅ Topic 1 — Key Takeaways

- Tag = mutable pointer, digest = immutable content hash. **Stage/prod sirf digest accept karte hain** — plainly.
- `KANIKO_DIGEST` dotenv report se cross-job handoff — job log me digest print = staleness detector.
- Build-Once invariants (base/lockfile/commit/Dockerfile) + drift exceptions (timestamps, unpinned apt, floating tags). Digest promotion ≠ rebuild reproducibility — ye alag concepts hain.
- **Style A (digest pin) tumhara primary**; retag (crane/skopeo, registry-internal copy, no layer transfer) optional convenience. HTTP registry = tool-side insecure flags (verify exact).
- CI_JOB_TOKEN same-project default; cross-project = allowlist/deploy token; PAT = smell.
- Cleanup policies me promoted-digest exemption — **GC'd digest rollback = 3 a.m. incident**.
- Digest = Trivy/Kubescape proof ka carrier; Cosign = post-Day-10 backlog; CE me immutability = protected tags + digest-pin + role discipline.

### ❓ Topic 1 — Interview Questions

1. Digest aur tag me formally kya farak hai? Promotion ke liye kyun digest ONLY hai?
2. dotenv artifact se digest handoff kaise wire karte ho? Bina dotenv ke kya problem hoti?
3. Build-Once invariants aur reproducibility drift ke exceptions — tumhare Dockerfiles me kaunse risks hain?
4. Crane copy vs skopeo copy — HTTP registry pe kaunse flags? Layer transfer hota hai retag me?
5. CI_JOB_TOKEN vs deploy token vs PAT — promotion me decision matrix?
6. Registry cleanup policy jo promoted digest delete kar de — wo incident kaise hota hai?
7. Digest supply-chain proof kaise deta hai? Cosign kab add karoge aur kyu abhi nahi?

---

<a id="topic-2"></a>
# TOPIC 2: Multi-Environment CI/CD Gates in GitLab CE — Dev → Stage → Prod

---

## 2.1 The Canonical DAG (tumhare apps ke liye)

```
                 ┌────────────────────────────────────────────────────┐
                 │  ONE pipeline on main (trunk-based — Day 1 recall) │
                 └────────────────────────────────────────────────────┘

stage .pre    gitleaks_gate ──────────── needs: [] ──── HARD GATE (Day 4)
stage build   kaniko_build ───────────── needs: [] ──── digest + dotenv artifact
stage test    trivy_image ────── needs: [kaniko_build, artifacts:true]  (digest scan — Day 5)
              kubescape_scan ── needs: []                (parallel — Day 5)
              (sonar_scan main-only — Day 4, needs: [unit_tests])
stage deploy  deploy_dev ──────── needs: [kaniko_build, trivy_image, kubescape_scan]
                                 auto chalta hai — SAB GATES green hone ke baad
              deploy_stage ────── needs: [deploy_dev]     ★ when: manual
              deploy_prod ────── needs: [deploy_stage]    ★ when: manual + resource_group
stage verify  smoke_dev / smoke_stage / smoke_prod  (2.8 — per-env, failed smoke = red + rollback)
```

**No implicit ordering without `needs` (Day 3 rule):** deploy jobs me explicit `needs:` list = "ye gates green hone tak ye start hi nahi hoga". Bina needs ke stage-ordering default chalta — subtle, error-prone. **Deploy jobs after ALL gates** kyunki dev-auto bhi "sab kuch pass hone ke baad hi" hona chahiye — warna dev me unscanned image chalega.

```yaml
deploy_dev:
  stage: deploy
  needs:
    - job: kaniko_build
      artifacts: true                     # dotenv → KANIKO_DIGEST
    - job: trivy_image
      artifacts: false
    - job: kubescape_scan
      artifacts: false
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'   # ★ MR pipelines me NEVER (context rule)
```

---

## 2.2 `environment:` Keyword Deep Dive

```yaml
deploy_dev:
  environment:
    name: dev                       # ★ static (dynamic names branch-per-env me — TBD me static hi sahi)
    url: http://gitlab:3000         # optional kind lab me (NodePort/ingress hone pe real URL — Day 8+)
    # action: start                 # default; 'prepare' (setup tasks), 'stop' (teardown jobs)
    kubernetes:                     # NOTE: cluster integration object — CE scope verify on docs
      namespace: dev                # (optional — kind lab me manual kubeconfig hi primary hai)
```

| Key | Role | CE reality |
|---|---|---|
| `name` | Environment identity + **deployment history UI** (View deployments) | ✅ CE me environments/history available |
| `url` | Environment page pe link | Optional — kind lab me NodePort aane tak skip |
| `action: start/prepare/stop` | Lifecycle semantics (stop = env teardown tracking) | ✅ verify exact keys on CE 19.x docs |
| **Protected environments / approval rules** | Env-level approvals | ❌ **Premium** — CE me NAHI (2.3 honest callout) |
| Environment-scoped variables | Var sirf specific env pe | ✅ CE me available (non-secrets only — 2.5) |

**Deployment history = tumhara runbook index:** har environment page pe "kaunsa commit, kaunsa user, kab, kaunsi pipeline" — rollback ka primary UI (2.7).

---

## 2.3 Manual Gates as CE's Approval Model — The Honest Callout

```yaml
deploy_stage:
  stage: deploy
  needs: [{job: deploy_dev, artifacts: false}]
  environment:
    name: stage
  when: manual              # ★ CE ka approval surrogate
  allow_failure: false      # ★ manual job FAIL = pipeline RED (merge-block chain intact)
  resource_group: stage     # (2.4)

deploy_prod:
  stage: deploy
  needs: [{job: deploy_stage, artifacts: false}]
  environment:
    name: prod
  when: manual
  allow_failure: false
  resource_group: prod
```

**Honest security callout (interview me ye bolo):**

| Claim | Reality |
|---|---|
| "`when: manual` ek security boundary hai" | ❌ **NAHI.** Manual job wo click kar sakta hai jiske paas **role Maintainer+** hai — kuch bhi extra verify nahi hota. Ye ek **process gate** hai, **control gate nahi** |
| Real environment separation | **Protected environments + approval rules = Premium** — CE me nahi hai (verify 19.x scope on docs) |
| **CE ka functional answer** | Protected `main` + "Pipelines must succeed" + **least-privilege GitLab roles** (deploy click sirf wahi kare jise chahiye — role matrix) + **audit events** (2.8) + protected tags (Day 1) |
| Defense-in-depth jo CE me hai | Vault `bound_claims` (ref_protected=true — Day 6) = Vault-side gate jo manual click se independent hai |

---

## 2.4 `resource_group` — Deploy Serialization

```yaml
deploy_prod:
  resource_group: prod       # ★ isi group ke do jobs KABHI parallel nahi
```

- **Race prevention:** do pipelines (do MRs merge hue) → dono ke `deploy_prod` same time pe nahi chal sakte — ek chalta hai, doosra **pending** me wait.
- **`cancel-in-progress` semantics:** resource group option se older pending deployment **cancel** ho sakta hai (naya wins) — exact option name/values **verify on CE docs**. Tumhare Phase-1 push model me race = **same namespace pe do deployments overlap** = helm-less k8s me state corruption risk — isliye ye flag Day 7 se hi.
- **Protected vs unprotected resource groups:** protected variant me sirf protected jobs/roles use kar sakte — verify CE availability on docs. (Unprotected abhi kaafi hai; protected = Premium adjacency.)
- **Deadlock pitfall:** cancelled job resource group **release** karta hai normally, lekin stuck/pending states me group block ho sakta hai — debug: environment page + pipeline graph, and stuck job ko manually cancel. (Known operational annoyance — runbook note.)

---

## 2.5 Environment-Scoped CI/CD Variables — Non-Secret Only

```yaml
# CI/CD variables (GitLab UI) — environment scope "dev":
DEPLOY_NAMESPACE: dev          # non-secret config
KUBE_CONTEXT: dev              # kubeconfig context name (Vault se aane wale file me)
SMOKE_URL: http://gitlab:3000  # ya NodePort jab aaye
# scope "stage": DEPLOY_NAMESPACE=stage, KUBE_CONTEXT=stage, SMOKE_URL=...
# scope "prod":  ... prod
```

- **Non-secrets yahan theek hain** — ye routing/config identifiers hain. **Kubeconfigs/tokens YAHAN KABHI NAHI** — Vault only (Day 6 decision; variable DB = at-rest surface).
- **masked vs protected recall (Day 2):** masked = log-hygiene (charset rules), protected = protected-refs-only inject. Env-scoped **non-secret** vars ke liye dono ki zaroorat nahi — plain unprotected-environment-scope theek.

---

## 2.6 Tag-Driven vs Branch-Driven Promotion (TBD me)

```
TUMHARA MODEL (trunk-based):

main pe push ──▶ ONE pipeline ──▶ build-once digest
                    │
                    ├── deploy_dev    AUTO
                    ├── deploy_stage  MANUAL CLICK
                    └── deploy_prod   MANUAL CLICK  ← same pipeline, same digest

RELEASE TAGS (v*): protected tags (Day 1) — prod releases formal karne ke liye
  tag pipeline ──▶ deploy_prod (tag-triggered rules: $CI_COMMIT_TAG =~ /^v/)
  ★ TBD me tags = "release ka record", "naya build" NAHI
```

- **Branch-driven promotion (GitFlow-style, env-per-branch)** tumhara model NAHI hai — TBD me ek pipeline hi carrier hai; tags record-keeping + prod-formality ke liye.
- **Pre-release prod checklist (before clicking deploy_prod):** Trivy/Kubescape/Sonar green is pipeline pe? Digest log me verify hua? Stage smoke pass hua? Changelog/notes ready? Rollback digest pata hai (previous successful prod pipeline)? — ye checklist job description me bhi likh do (UI pe dikhta hai).

---

## 2.7 Rollback Strategy — Dono Implement Karo, Dono Document Karo

```
ROLLBACK RASTE (digest immutability ka payoff):

RASTA 1 — HISTORY RE-RUN (fastest):
  Environment page (deploy_prod) → PURANI successful pipeline → "Re-run deploy_prod" job
  → wo job uski pipeline ke KANIKO_DIGEST use karta hai (dotenv us pipeline ka) →
  wahi purana digest re-apply. ★ "History IS the runbook" — koi naya tool nahi.

RASTA 2 — EXPLICIT ROLLBACK JOB (auditable, deliberate):
deploy_prod_rollback:
  stage: deploy
  when: manual
  environment: { name: prod }
  resource_group: prod                     # ★ normal deploy ke saath serialize!
  script:
    - DIGEST_TO_RESTORE="$KUBE_IMAGE_DIGEST"      # run pe manually diya hua var
    - test -n "$DIGEST_TO_RESTORE" || exit 1      # khali digest = refuse
    - ./deploy.sh "$DIGEST_TO_RESTORE"            # wahi deploy path, explicit digest
```

- **Dono ka farak:** Re-run = speed (1 click, zero typing, koi naya code nahi); Rollback job = **explicit, auditable, deterministic** (digest variable job log me). Prod incident me pehla move Re-run hota hai; post-incident me Rollback job record banata hai.
- **Rollback bhi digest-based hai** — tag-based rollback "wahi tag ab kuch aur point kar raha hai" trap se bachaata hai (1.1).

---

## 2.8 Smoke Tests & Auto-Rollback (the 3 a.m. gate)

```yaml
smoke_prod:
  stage: verify
  needs: [{job: deploy_prod, artifacts: false}]
  environment: { name: prod }
  script:
    - |
      # rollout pehle — pods READY hain kya (timeout ke saath):
      kubectl --kubeconfig kc-prod.yaml -n prod rollout status \
        deployment/python-order-service --timeout=120s || { ./rollback.sh; exit 1; }
      # health probe — python-order-service pe /health endpoint: VERIFY (na ho to /)
      for i in 1 2 3 4 5; do
        curl -fsS --max-time 5 "$SMOKE_URL/health" && break
        echo "attempt $i failed, retrying..."; sleep 5
      done
      curl -fsS "$SMOKE_URL/health" || { ./rollback.sh; exit 1; }
  # prod me output minimal + masked (health body print NAHI — keys/stacktraces leak ho sakte)
  # dev me verbose output theek (debugging environment)
```

**Auto-rollback flow:**

```
deploy_prod (digest abc) → smoke FAILS (health 500 / rollout stuck)
        │
        ▼
rollback.sh: LAST GOOD DIGEST kahan se? (2 options)
   • Job artifact me digest history file (deploy jobs me append: digest + timestamp)
   • Ya kubectl rollout undo (previous ReplicaSet — k8s-native, manifest drift risk!)
        │
        ▼
previous digest re-apply → smoke re-run → green = pipeline GREEN with warning note
                                         fail = pipeline RED (humans pukare)
```

**`kubectl rollout undo` vs digest re-apply:** undo previous ReplicaSet pe jaata hai — **agar manifest template badla ho (k8s config change), undo purani template pe wapas ja sakta hai jo ab valid nahi**. **Digest re-apply (same deploy path) safer hai** — tumhara deploy script deterministic hai. Undo ko "quick fix", digest re-apply ko "the fix" maano.

- **`/health` verify:** python-order-service me `/health` hai ya nahi — **code check karo**; na ho to `/` (ya `/docs` FastAPI me) — Smoke probe app contract hai, gate usi pe.

---

## 2.9 Auditability + Failure Modes in the Wild

**Three audit screens (compliance story):**

| Screen | Kya dikhata hai | Kahan |
|---|---|---|
| GitLab environment deployment history | Who clicked deploy_prod, which pipeline/commit/MR, when | Environment page (CE me available) |
| GitLab audit events | Role changes, variable changes, project events | Admin/Group audit (retention settings — **verify CE scope on docs**) |
| **Vault audit log** | Kis job ne kis waqt kaunsa kubeconfig read kiya (Day 6 — accessor + job_id claim mapping) | `/vault/logs/audit.log` |

**Failure modes (har ek ka production incident hota hai):**

| Failure | Kya hota hai | Detection/Prevention |
|---|---|---|
| **dotenv not consumed** | Deploy job `KANIKO_DIGEST` undefined → script `latest` tag use kar baitha | `test -n "$KANIKO_DIGEST" \|\| exit 1` guard FIRST line me; `needs: artifacts: true` verify |
| **Stale pipeline manual click** | Purani pipeline ka deploy_prod click → purana digest deploy (ya galat) | Job log me digest print (1.1) + environment page pe current digest badge; pre-release checklist |
| **Registry 3050 auth storm** | CI_JOB_TOKEN har job me naya login — registry rate/contention | Registry ko same-group ops; login reuse; monitoring on registry container |
| **`resource_group` deadlock** | Cancelled/stuck job ne group hold kiya | Manual cancel + group inspect; runbook step |
| **"Skipped" stage/prod jobs** | Rules me na-match → job skip → environment history me ghost entries / confusion | Rules explicit rakho; skipped ≠ failed distinction team ko sikhaao |
| **Rollback to GC'd digest** | Cleanup policy ne promoted digest delete kar diya → rollback impossible | **Cleanup exemption for promoted tags** (1.3) + digest existence check rollback script me (`crane manifest` — verify) |

---

### ✅ Topic 2 — Key Takeaways

- Canonical DAG: gitleaks → kaniko → trivy/kubescape → deploy_dev (auto) → deploy_stage/prod (manual) — `needs:` explicit, deploy **after all gates**.
- `environment:` = identity + history UI; protected environments/approvals = **Premium**; CE answer = manual jobs + protected refs + pipelines-must-succeed + roles + audit.
- **`when: manual` security boundary NAHI hai** — honest callout, interview me yehi bolo.
- `resource_group` = deploy serialization (race prevention); deadlock runbook ready rakho.
- Env-scoped variables = non-secrets only (namespace/context/URL); kubeconfigs Vault-only.
- TBD me ek pipeline carrier; protected `v*` tags = release records, naye builds nahi.
- Rollback: history re-run (fast) + explicit digest rollback job (auditable) — **digest-based dono**; smoke test + rollout status + retry-backoff + auto-rollback = the 3 a.m. gate; `rollout undo` vs digest re-apply ka difference.
- Audit = GitLab env history + audit events + Vault audit log. Failure modes me dotenv-guard aur GC'd-digest sabse practical hain.

### ❓ Topic 2 — Interview Questions

1. Tumhare pipeline ka canonical DAG batao — deploy jobs kyun after-all-gates hain?
2. `when: manual` kyun security boundary nahi? CE me approval model kaise implement hota hai?
3. `resource_group` race problem kaise solve karta hai? Deadlock kaise debug karoge?
4. Environment-scoped variables me kya rakh sakte ho, kya nahi — boundary kya hai?
5. Rollback ke do raste — kab kaunsa? `kubectl rollout undo` kyu "quick fix" hai?
6. Smoke test + auto-rollback ka flow batao — prod me 3 baje kya hoga?
7. Auditability ke 3 screens kya hain? "Kaun deploy kiya" CE me kaise trace hota hai?
8. Dotenv not consumed failure se kaise bachte ho? GC'd digest rollback incident kaise prevent?

---

<a id="topic-3"></a>
# TOPIC 3: Same Digest → Three kind Clusters: Deploy Jobs, Manifests & Isolation (Phase 1)

---

## 3.1 Per-Env Deploy Job Template — Consumer-Level Aaj, Template Kal

**Decision (justify karna aana chahiye):** Aaj **consumer-level** `.gitlab-ci.yml` me deploy jobs wire karo (python-order-service only); 3 apps stable ho jaane pe `templates/deploy.yml` (`.deploy-base` + `deploy_dev/stage/prod`) **v1.4.0** me promote karo. Kyun: deploy jobs me Vault handshake + kubeconfig + env-specific rules hote hain — pehle 1 app pe debug karo, phir generalize (Day 3 migration playbook wahi).

```yaml
# python-order-service/.gitlab-ci.yml (promotion section — v1.3.0 templates ke saath)
deploy_dev:
  stage: deploy
  image: alpine/k8s:1.31.4                    # ★ kubectl+coreutils — verify tag on Docker Hub
  needs:
    - job: kaniko_build
      artifacts: true                          # dotenv → KANIKO_DIGEST
    - job: trivy_image
      artifacts: false
    - job: kubescape_scan
      artifacts: false
  id_tokens:
    VAULT_ID_TOKEN:
      aud: https://vault.internal              # Day 6 handshake
  environment:
    name: dev
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
  script:
    - ./ci/vault-fetch-kubeconfig.sh dev       # preamble (neeche) — reusable script
    - kubectl --kubeconfig kc-dev.yaml --context dev auth can-i create deployments -n dev  # pre-flight
    - ./ci/deploy.sh dev "$KANIKO_DIGEST"      # digest-interpolated apply
    - rm -f kc-dev.yaml                        # ★ destroy — artifact exclusion neeche

deploy_stage:
  stage: deploy
  image: alpine/k8s:1.31.4
  needs: [{job: deploy_dev, artifacts: false}, {job: kaniko_build, artifacts: true}]
  id_tokens:
    VAULT_ID_TOKEN:
      aud: https://vault.internal
  environment:
    name: stage
  when: manual                                 # CE gate (2.3)
  allow_failure: false
  resource_group: stage
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
  script:
    - ./ci/vault-fetch-kubeconfig.sh stage
    - ./ci/deploy.sh stage "$KANIKO_DIGEST"    # SAME digest (Build Once!)
    - rm -f kc-stage.yaml

# deploy_prod: same shape, name: prod, resource_group: prod, port 6445 context prod
```

```bash
# ci/vault-fetch-kubeconfig.sh — Vault handshake preamble (Day 6, reused per env)
#!/bin/sh
set -eu
ENV="$1"
export VAULT_ADDR="http://vault:8200"
export VAULT_TOKEN="$(vault write -field=token auth/jwt/login role=ci-gitlab jwt=$VAULT_ID_TOKEN)"
vault kv get -field=file "secret/ci/kubeconfig/$ENV" > "kc-$ENV.yaml"
chmod 600 "kc-$ENV.yaml"
echo "kubeconfig fetched for env=$ENV (token TTL 15m, file 0600)"
# NOTE: kubeconfig KABHI artifact me nahi (artifacts:exclude explicit rakho), log me cat kabhi nahi
```

```bash
# ci/deploy.sh — digest interpolation (envsubst pattern, 3.2 me Kustomize upgrade)
#!/bin/sh
set -eu
ENV="$1"; DIGEST="$2"
test -n "$DIGEST" || { echo "FATAL: empty digest (dotenv not consumed?)"; exit 1; }  # ★ guard (2.9)
export IMAGE_DIGEST="$DIGEST"
envsubst < "k8s/deployment.yaml" | kubectl --kubeconfig "kc-$ENV.yaml" --context "$ENV" \
  -n "$ENV" apply -f -
kubectl --kubeconfig "kc-$ENV.yaml" --context "$ENV" -n "$ENV" rollout status \
  deployment/python-order-service --timeout=120s
```

---

## 3.2 Manifest Strategy — envsubst vs Kustomize

| Aspect | Plain YAML + envsubst | **Kustomize overlays** (recommended) |
|---|---|---|
| Structure | Ek file, CI me sed/envsubst | `k8s/base/` + `k8s/overlays/{dev,stage,prod}/` |
| Digest per env | CI har deploy me inject | **Stage/prod overlays DIGEST PIN** (kustomize edit set image), dev overlay **track tag** (`main-latest`) |
| Config differences (replicas, env) | Script me if/else | Overlay patches — declarative, reviewable |
| **ArgoCD (Day 10) fit** | ❌ Template rendering CI-side | ✅ **ArgoCD Kustomize natively consume karta hai — digest-everything wiring isi me hota hai** |
| Learning curve | Low | Medium (kustomization.yaml semantics) |

**Tumhara call: Kustomize win** — 3 envs + Day 10 ArgoCD ke liye. Day 7 me envsubst se shuru karo (working fast), Kustomize migration v1.4.0/Day 8 me. **Phase-2 bridge:** aaj ka digest-everything (dotenv → overlay → cluster) **exactly wahi cheez hai jo ArgoCD consume karega** — CI push se Git-push-slash-PR-bump me sirf trigger badlega.

```yaml
# k8s/overlays/prod/deployment-patch.yaml — digest pin pattern (STYLE A, Topic 1.2)
apiVersion: apps/v1
kind: Deployment
metadata: { name: python-order-service }
spec:
  template:
    spec:
      containers:
        - name: python-order-service
          # ★ digest-pin: prod sirf immutable reference accept karta hai
          # (retag style bhi possible: image: ...:prod-v7 — but digest = truth)
```

- **ConfigMap/Secret separation:** app config (env vars, feature flags) = ConfigMaps in `k8s/`; **secrets kabhi manifests me nahi** — app runtime me Vault se (K8s auth/agent — Day 9/10 adjacency). Aaj ke deploys me app secrets simple env vars (non-secret) + Vault-pending design note.
- **Day 6 RBAC recap:** same `gitlab-deployer` SA per cluster; `--context dev/stage/prod`; pre-flight `auth can-i create deployments`; kubeconfig `rm -f` + **`artifacts:exclude` explicit** + `cat` kabhi nahi (Day 6 hygiene).

---

## 3.3 kind Realities — Setup, Ports, Mirror, Budget (with ERRATA fixes)

```bash
# lab/scripts/setup-kind.sh — CORRECTED (errata #1 fix: 5050 → 3050)
#!/bin/sh
set -eu
for ENV in dev stage prod; do
  case "$ENV" in dev) PORT=6443;; stage) PORT=6444;; prod) PORT=6445;; esac
  cat > kind-$ENV.yaml <<EOF
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: $ENV
networking:
  apiServerAddress: "0.0.0.0"
  apiServerPort: $PORT
containerdConfigPatches:
- |-
  [plugins."io.containerd.grpc.v1.cri".registry.mirrors."gitlab:3050"]
    endpoint = ["http://gitlab:3050"]      # ★ errata fix: 3050 (5050 NAHI)
nodes:
- role: control-plane                       # 1 node per cluster (lab reality)
EOF
  kind create cluster --config kind-$ENV.yaml --image kindest/node:v1.31.4  # ★ pinned, verified
done
```

**Reality checks (honest, guardrail-compliant):**

| Item | Reality |
|---|---|
| **kind API server protocol** | **HTTPS, self-signed CA** — kubeconfig me `--embed-certs` (Day 6) **zaroori**. **HTTP registry ≠ HTTP API — dono alag** (conflate mat karo) |
| **Resource math (62GB / 16 cores — errata #2 correction)** | kind 1-node cluster ≈ **1.5-2GB RAM** + headroom. 3 clusters ≈ 5-6GB — **GitLab (~3GB) + Sonar (~2GB) + Vault (~0.5GB) ke saath comfortably fit**. Purana "16GB tight" framing obsolete |
| Job containers → API | `apiServerAddress: 0.0.0.0` + job `extra_hosts: gitlab:host-gateway` (Day 1) → API reachable at `https://gitlab:6443/6444/6445` |
| Runner concurrency during deploy | Deploy jobs heavy hote hain (kubectl + image pull on node) — **Runner global `concurrent=2`** rakho, heavy build jobs deploy windows me overlap na karo |
| ImagePullSecrets | **NOT needed** — containerd mirror per-node config `gitlab:3050` ko HTTP endpoint se serve karta hai; anonymous/CI-pushed images pull hote hain. Mirror per-node hai — sandbox-to-sandbox consistent (har kind node same patch) |
| kubeconfig reachability nuance | Kubeconfig `server:` host-reachable address hona chahiye (`https://gitlab:6443`) — kind default `0.0.0.0` se generate hota; job me server address patch karna pad sakta hai (verify behaviour on your setup) |

---

## 3.4 Smoke, Isolation & Observability (Phase-1 wrap)

**Smoke per env (2.8 se):** dev = verbose health output; stage/prod = minimal + masked. `kubectl rollout status --timeout=120s` har deploy ke baad. Failed smoke = red + auto-rollback (2.8 flow).

**Isolation & blast radius (Day 6 union-model echo):**

```
kubeconfig LEAK scenario:
  kc-dev.yaml leak    ──▶ SIRF dev cluster (namespace dev, limited verbs)
  kc-prod.yaml leak   ──▶ SIRF prod cluster — par prod = prod! (isliye TTL'd tokens + Vault)
  ★ 3 clusters = leak ka blast radius EK env. 1 cluster/3-ns me leak = SAB envs. (Day 6 recall)
  ★ RBAC me deny-rule nahi hota — restriction by omission. gitlab-deployer ke Role me
    secrets/escalate/bind KABHI diye hi nahi — union model hi security hai.
```

- **Prod admission hardening** (OPA/Gatekeeper, Kubescape Operator runtime) = **Day 9 pointer** — aaj Phase-1 deploy only.
- **NetworkPolicy** (namespace-level isolation, default-deny) = Day 9 adjacency.

**Observability adjacency — 3 a.m. ke teen screens:**

| Screen | Kahan | Kya dekhoge |
|---|---|---|
| GitLab environment history | Project → Operate → Environments | Kis digest/user/commit ka deploy; rollback baseline |
| **Vault audit log** | `/vault/logs/audit.log` | Kis job ne kaunsa kubeconfig read kiya (accessor + job_id) |
| Pod events/logs | `kubectl logs/events` (kind ephemeral — logs node restart pe gone) | Crash loops, image pull errors, probe failures |

- Pod logs kind me **ephemeral** hain — persistent logging = Day 9+ (Loki adjacency). Aaj ki duniya me: `kubectl logs --previous`, events, aur describe se debug.
- **ZAP live endpoint pe (dev/stage)** = **Day 8 pointer** — smoke URL wahi DAST target banega.

---

### ✅ Topic 3 — Key Takeaways

- Deploy jobs aaj consumer-level (1 app debug first), v1.4.0 me template promote (Day 3 playbook).
- `.deploy-base` shape: pinned k8s image + `environment` + `resource_group` + Vault preamble script + digest guard + pre-flight `can-i` + `rm -f` kubeconfig.
- **Kustomize overlays win** (digest pin stage/prod, dev tracks tag) — ArgoCD Day 10 isi wiring ko consume karta hai. Secrets kabhi manifests me nahi.
- kind: 3 clusters 6443/6444/6445, `0.0.0.0`, mirror **3050 (errata fix)**, `kindest/node:v1.31.4` pinned, embed-certs (API HTTPS — registry HTTP se conflate mat karo), **62GB pe 3×1-node comfortably fit (errata #2)**, ImagePullSecrets NOT needed (mirror).
- Isolation: leak = one cluster; union-model/no-deny repeat; prod hardening Day 9.
- 3 a.m. screens: GitLab env history + Vault audit + kubectl events (ephemeral kind note). ZAP = Day 8.

### ❓ Topic 3 — Interview Questions

1. Deploy template abhi consumer-level kyun, kab promote karoge — decision framework?
2. Deploy job ka security preamble walk-through (Vault → kubeconfig → pre-flight → destroy)?
3. envsubst vs Kustomize — 3 envs + ArgoCD ke liye kaun aur kyun?
4. Digest pin dev me track, stage/prod me pin — kyu ye split?
5. kind mirror config kya karta hai? ImagePullSecrets kyu nahi chahiye?
6. kind API HTTPS vs registry HTTP — kubeconfig me kaunsa concern kahan?
7. Kubeconfig leak ka blast radius 3-cluster design me kya hai? Union model se kaise connected?
8. 3 a.m. incident me kaunse 3 screens khologe, kis order me?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 7

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **Tag-mutability trap** | "Tags mutable pointers hain — `prod-v7` bhi overwrite ho sakta hai; stage/prod sirf `@sha256:` digest accept karte hain, tags sirf convenience/UI layer." |
| **2** | **`resource_group` race/deadlock** | "Do parallel promotions same namespace pe race karte — resource_group serialize karta hai; lekin cancelled/stuck job group hold kar sakta hai — runbook: inspect + manual cancel." |
| **3** | **Retag without digest pin** | "Retag convenience hai, deploy reference nahi — `prod-v7` ko k8s me daal diya to kal wahi tag naya digest point karega; digest pin + retag dono, but truth = digest." |
| **4** | **Rollback when registry GC'd the digest** | "Cleanup policy promoted-digest tags ko delete kar sakti hai — rollback impossible; exemption pattern + `crane manifest` existence check rollback script me." |
| **5** | **Manual job ≠ approval control in CE** | "`when: manual` koi bhi Maintainer click kar sakta hai — process gate hai, security nahi; real approvals = Premium protected environments; CE ka answer = protected refs + pipelines-must-succeed + least-privilege roles + audit + Vault ref_protected claim." |

---

<a id="lab"></a>
# 🧪 Lab (30-45 min): Promotion DAG → 3 Clusters → Break-It Drill → Audit

> **Prerequisite check (2 min):** `kind get clusters` — dev/stage/prod dikhe? `vault status` — unsealed? `kubectl --kubeconfig <kc> auth can-i` Day-6 se pass? **Agar koi NO hai → Part B pehle complete karo (Day-6 lab steps wahan cover hote hain).** Guide dono paths pe valid hai.

### Part A — Promotion DAG wiring (10 min)

1. `python-order-service/.gitlab-ci.yml` me dotenv handoff verify: `kaniko_build` me `reports/image-digest.txt` (1.1) + `artifacts:reports:dotenv`.
2. `deploy_dev` (auto), `deploy_stage` + `deploy_prod` (manual, `allow_failure: false`, `resource_group`) add karo (3.1) — Vault preamble script + deploy script banao.
3. Push to main → pipeline graph me DAG dekho: **deploy jobs gates ke baad, stage/prod manual-locked**.
4. Deploy job log me `KANIKO_DIGEST=sha256:...` line **verify** karo (dotenv consumed).

### Part B — kind clusters + RBAC (Day-6 lab path, agar pending) (10 min)

5. `setup-kind.sh` fix karo (3.3 — **errata: mirror `gitlab:3050`**, ports 6443/6444/6445, 1 node each) → `kind create cluster` × 3.
6. Namespaces (`dev/stage/prod`) + `gitlab-deployer` SA/Role/RoleBinding har cluster me (Day 6 YAML).
7. **62GB budget verify:** `docker stats` — 3 clusters ≈ 5-6GB, sab comfortable (errata #2 reality).

### Part C — Vault KV me 3 kubeconfigs (5 min)

8. Har cluster ka kubeconfig generate (Day 6 commands, `--embed-certs`) → server address host-reachable patch karo (`https://gitlab:<port>`) → `vault kv put secret/ci/kubeconfig/{dev,stage,prod} file=@kc-<env>.yaml`.
9. Verify: `vault kv get -field=file secret/ci/kubeconfig/stage | kubectl --kubeconfig /dev/stdin auth can-i create deployments -n stage` → `yes`.

### Part D — Full promotion run (10 min)

10. Pipeline run: **dev auto-deploy by digest** → `rollout status` green → smoke green.
11. **Stage manual click** → deploy by SAME digest (log verify) → smoke.
12. **Prod manual click** → deploy → smoke → **Environment pages (dev/stage/prod) pe history dekho** — same digest, different timestamps, tumhara user.

### Part E — Break-It drill (8 min)

13. Deliberately broken deployment push karo (e.g. bad image entry ya liveness probe fail hoga) → **dev auto-deploy → smoke FAILS → auto-rollback + RED pipeline** observe karo (2.8 flow).
14. **Restore:** previous successful pipeline → `Re-run deploy_dev` (history IS the runbook) → green. (Rollback digest existence check bhi dekho — GC'd digest case.)
15. Bonus: `deploy_prod_rollback` job se explicit digest restore (2.7 Rasta 2) — audit trail compare karo dono raston ki.

### Part F — Audit verification (5 min)

16. **GitLab:** Operate → Environments → teeno envs ki deployment history (user, commit, digest).
17. **Vault:** `grep "secret/ci/kubeconfig" /vault/logs/audit.log | tail` — 3 reads (dev/stage/prod), **token accessor + job_id** (Day 6 claim mapping) — compliance trail complete.

**Lab se seekhne wali 3 cheezein:** (1) digest dotenv handoff ka end-to-end proof (build-once → 3 envs, same sha256); (2) manual gates + rollback ka real behaviour (history re-run vs explicit job); (3) audit = GitLab env history + Vault audit — "who deployed what where" bina kisi static secret ke.

---

**Commute tip:** Pehla pass — digest vs tag + dotenv handoff + retag commands; doosra pass — CE gates honest callout + resource_group + rollback raste; teesra pass — deploy job template + kind erratas + isolation; last 15 min — Top 5 Gotchas + lab walkthrough. Day 8 pointer: ZAP DAST live endpoints pe. All the best! 🎧

---

### 📌 Errata (added 2026-12-15, body verbatim)

- **crane pin in header (`crane:v0.20.2`) is WRONG — that tag does not exist.** Verified today against `gcr.io/v2/go-containerregistry/crane/tags/list`: `v0.22.1` (latest) and `v0.20.3` (closest v0.20.x) both return manifest **200**; `v0.20.2` and `v0.20.6` return **404**. Use `gcr.io/go-containerregistry/crane:v0.22.1` (or v0.20.3) and verify the `--insecure` flag family on current crane docs before relying on it.
- `quay.io/skopeo/stable:v1.16.1` — **EXISTS (verified 2026-12-15)** via quay.io API (v1.16.0, v1.16.1, v1.17.0 all present).
- Guide internally inconsistent: header says `hashicorp/vault:1.20.3`, Day-6 guide pairs used `hashicorp/vault:2.2.2` (both tags exist; keep whatever the Day-6 lab actually ran).
- Note: this v2 guide's Section "3.4" is labeled "Smoke, Isolation & Observability" while Topic-3 intro/errata references point to it as the kind-realities section — the kind-realities content lives in **3.3** in this file (guide numbering drift, cosmetic only).
