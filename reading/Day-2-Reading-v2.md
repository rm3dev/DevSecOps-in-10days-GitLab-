# 🎧 Day 2 Reading v2 — DevSecOps Deep-Dive Study Guide

> **GitLab CI/CD Core • Groups/Subgroups Structure • First Real Pipeline (Maven/Pip)**
>
> Upgraded Day 2 guide. Practical pipeline templates, registry promotion table, CE-vs-Premium mapping.
> Assumes Day 1 v2: Git internals, Omnibus, Runner executors, Docker networking traps, TBD + Kaniko + `devsecops-net` + 3 kind clusters planned.
>
> **Fixes applied (vs original paste):**
> 1. `CI_PIPELINE_SOURCE` table corrected — **tag pipelines have source = `push`** (detect via `$CI_COMMIT_TAG`); bogus `tag` source removed
> 2. Variable precedence corrected — **predefined variables are LOWEST** (overridable by YAML job/global), not above YAML
> 3. `cache: key: files:` — recursive glob `**/pom.xml` flagged as version-dependent (max 2 paths historically); safe alternative documented
> 4. Kaniko flags (`--snapshot-mode`, `--use-new-run`) flagged version-specific — pin executor tag, don't use `:latest`

---

## 📑 Table of Contents

1. [GitLab CI/CD Core — Deep Dive](#topic-1)
2. [Groups, Subgroups & Project Structure for Platform Teams](#topic-2)
3. [Writing Your First Real Pipeline](#topic-3)
4. [Top 5 Interview Gotchas for Day 2](#gotchas)

---

<a id="topic-1"></a>
# TOPIC 1: GitLab CI/CD Core — Deep Dive

## 1.1 Pipeline Anatomy: Stages vs Jobs vs Pipelines (Object Model)

### Hierarchy & object model

```text
PIPELINE (ci_pipelines row)
 ├── SHA, ref, source (push/MR/web/schedule), status
 │
 ├── STAGE 1: .pre (implicit, always exists) ──▶ "prepare"
 ├── STAGE 2: build ──▶ jobs run IN PARALLEL (jab resources mile)
 │     ├── job: maven_build        (ci_builds row)
 │     └── job: pip_build
 ├── STAGE 3: test
 │     └── job: unit_tests         (artifacts from stage 2 available)
 ├── STAGE 4: .post (implicit) ──▶ "cleanup"
 │
 └── DAG shortcut: needs: → stage order IGNORE karke direct edge
```

**Database reality check (Day 1 connection):**

- Har pipeline = ek row in **`ci_pipelines`** (PostgreSQL).
- Har job = ek row in **`ci_builds`** + job metadata tables.
- Pipeline create hote hi GitLab ek **DAG** banata hai stages/jobs ka — `Ci::ProcessPipelineService` (Sidekiq worker: `pipeline_process`) nodes ke statuses process karta hai: jab ek stage ke **saare jobs finish** hue, next stage ke jobs `created` se `pending` me unlock hote hain.
- Isliye "pipeline stuck in created/pending" ke 2 alag reasons hote hain:
  - **created me stuck** → side effect of DAG not processed (Sidekiq backlog, Day 1 recall) ya koi pichla stage ka job abhi chal raha.
  - **pending me stuck** → DAG theek hai, bas **koi runner utha nahi raha** (tags mismatch, `concurrent=1` saturated, runners paused).

### Job states (state machine — interview favourite)

```text
                 (runner claims via long-poll, Day 1 recall)
   created ──────────────▶ pending ──────────▶ running ──▶ success
      │                      │                    │
      │                      │                    ├──▶ failed
      │  (stage unlock       │ (waiting for       ├──▶ canceled
      │   nahi hua abhi)     │  free runner/      └──▶ (retry → new attempt)
      ▼                      │  resource)
   waiting_for_resource ────┘
   (runner concurrency /
    k8s resource limits)

   skipped: rules ne job ko exclude kiya (kabhi chala hi nahi)
   manual:  when: manual → job created but "blocked", click karna padega
```

| State | Matlab | Common cause |
|---|---|---|
| `created` | DAG me queue ho chuka, runner ko offer nahi hua | Pichla stage chal raha / Sidekiq backlog |
| `pending` | Offer ho chuka, runner abhi claim nahi kar paya | No matching runner (tags!), `concurrent` full, `waiting_for_resource` |
| `running` | Job container live, trace streaming (Day 1: PATCH trace API) | — |
| `failed` | Non-zero exit code kisi script line ka | Har line ka exit code checked hota hai |
| `canceled` | Naya pipeline aaya / manually cancel | Duplicate pipeline cleanup, timeout |
| `skipped` | `rules:` ne match nahi kiya | Workflow ya job rules |
| `blocked` | Manual job pe ruka | `when: manual` + `allow_failure` combos |

> ⚠️ **Production pitfall:** `pending` me lambi queue = sabse pehle **tags** check karo. Runner sirf wahi job uthata hai jiske tags uske `config.toml` ke tags se match karein (ya job tags-less ho aur runner `run_untagged=true` ho). Long-poll request me runner apni capability list bhejta hai — GitLab uske against job match karta hai.

---

## 1.2 `.gitlab-ci.yml` Resolution Order & `include` Evaluation

### Jab pipeline trigger hota hai, config kaise banta hai?

```text
Push/MR/Tag event
     │
     ▼
Rails: project ki CI config path kya hai?
     │  (default: .gitlab-ci.yml  →  CI_CONFIG_PATH)
     │  (Settings → CI/CD → General pipelines → CI config path me custom bhi ho sakta
     │   hai: e.g. "ci/pipelines.yml" ya "group-project.gitlab-ci.yml@other-group/repo")
     ▼
Config file ko COMMIT SHA ke against fetch karo (Gitaly se, Day 1 recall)
     │
     ▼
YAML parse + `include:` entries ko fetch karo (order me)
     │
     ▼
Merge: include kiya hua content pehle merge hota hai (listed order me),
       phir MAIN file ka content LAST me merge hota hai
     │   ★ main file ke keys INCLUDED content ko OVERRIDE karte hain ★
     ▼
Full config validate (jobs, stages, keywords)
     │
     ├── invalid → "pipeline could not be created" (koi ci_pipelines row nahi!)
     └── valid   → ci_pipelines row + ci_builds rows → DAG → runners
```

### `include:` types & evaluation order

```yaml
# .gitlab-ci.yml
include:
  - local: '/ci/templates/build.yml'              # 1. same repo, same SHA
  - project: 'platform/ci-templates'              # 2. doosra project (same GitLab)
    file: '/templates/maven.yml'
    ref: main                                     #    ref: branch/tag/SHA
  - template: 'Jobs/Secret-Detection.gitlab-ci.yml'  # 3. GitLab built-in template
  - remote: 'https://raw.githubusercontent.com/org/repo/main/ci.yml'  # 4. URL
```

| Include type | Fetch kahan se | Kab use karo | Gotcha |
|---|---|---|---|
| `local` | Same repo, usi commit SHA se | Project-specific templates | Safe — pipeline reproducible hai |
| `project` | Doosra GitLab project (+`ref`) | **Platform teams ka core pattern** — shared pipeline library | Ye jobs ko doosre project ke runner pe chalane ka auth nahi deta (ye sirf config include hai) |
| `template` | GitLab ke bundled templates | Quick start (SAST, secret-detection) | Version GitLab ke saath change hota hai — pin nahi kar sakte easily |
| `remote` | Koi public URL | Rare, cross-org | **Internet chahiye pipeline creation ke waqt** (runner pe nahi, **GitLab server pe**) — air-gapped CE me yehi classic fail hai |

**Merge precedence rule (interview me exactly ye bolna):** Includes **listed order me process** hote hain, aur `.gitlab-ci.yml` ka apna content **sabse last** merge hota hai → main file **hamesha included content override** karti hai (same key pe). Same include list me baad wala include pehle wale ko override karta hai.

**Platform-team pattern (tumhare stack ke liye recommended):**

```text
group: platform
 └── project: ci-templates          ← sirf templates repo (maven.yml, python.yml, kaniko.yml)
 └── project: billing-api           ← iski .gitlab-ci.yml:
                                       include:
                                         - project: 'platform/ci-templates'
                                           ref: main          # ya tag pin: v1.2.0
                                           file: '/templates/python.yml'
```

> **Pro tip:** `ref: main` use karoge to template ke push se **turant sab pipelines change** ho jaayengi — kabhi kabhi group-wide red pipeline ka root cause yehi hai. Production me **tag pin** (`ref: v1.2.0`) + deliberate upgrade process better hai.

### "Pipeline could not be created" — internally kya hota hai?

Ye message tab aata hai jab `Ci::CreatePipelineService` fail ho jaye **bina pipeline row banaye**. Common internal causes:

| Cause | Symptom | Fix |
|---|---|---|
| YAML syntax error | lint clear bata deta hai | `/ci/lint` |
| `include` fetch fail (remote 404/timeout, project include me permission/missing ref) | Push karte hi red banner; koi pipeline list me nahi | URL/permission/ref check |
| Config me koi job hi nahi (sab `workflow:rules` ne exclude kar diya) | "No stages/jobs took place" — pipeline status `skipped` | `workflow:rules` review |
| Script YAML multiline me tab-indent | Parse error | **Spaces only** — YAML me tabs kabhi nahi |
| Config path galat (CI_CONFIG_PATH custom hai lekin file nahi hai) | "ci_yml not found" type error | Settings → CI/CD path check |

**Important nuance:** Config **push ke commit ke SHA ke against** resolve hota hai — matlab agar template project ke `ref: main` ko point kar rahe ho, to template ka *us waqt ka* content use hota hai, aur next push pe naya content. Local include isse bach jaata hai (same SHA, immutable).

---

## 1.3 Variables & Precedence Hierarchy

### Variable sources — precedence (highest → lowest)

> ⚠️ **UI me set kiya hua CI/CD variable, `.gitlab-ci.yml` ke job-level variable ko OVERRIDE karta hai.** Log expect karte hain ulta — isliye "maine yml me `IMAGE_TAG` set kiya, par pipeline me purani value aa rahi hai" wala bug bahut common hai.

| Priority | Source | Example |
|---|---|---|
| 1 (highest) | **Pipeline trigger variables** (scheduled pipeline vars, manual run variables, trigger job vars) | schedule me `DEPLOY_ENV=perf` |
| 2 | **Project-level CI/CD variable** (protected, protected branch/tag pe) | `KUBECONFIG` (file, protected) |
| 3 | **Group-level CI/CD variable** (protected) | group ka `VAULT_ADDR` |
| 4 | **Instance-level CI/CD variable** (protected, admin area) | self-hosted `INTERNAL_REGISTRY_HOST` |
| 5 | Inherited **unprotected** project/group/instance variables | default `MAVEN_OPTS` |
| 6 | **Deployment variables** (environment integration se — k8s, etc.) | `KUBE_URL`, `KUBECONFIG` from cluster integration |
| 7 | **Job-level variables in `.gitlab-ci.yml`** | `variables: { IMAGE: app:$CI_COMMIT_SHORT_SHA }` |
| 8 | **Global variables in `.gitlab-ci.yml`** | top-level `variables:` block |
| 9 (lowest) | **Predefined variables** (GitLab-injected; overridable by everything above) | `CI_COMMIT_SHA`, `CI_PIPELINE_SOURCE` |

**Rules jo yaad rakhne layak hain:**

- **Same level pe** project > group > instance (closer = stronger).
- **Protected variables** sirf **protected branches/tags** ke pipelines me inject hote hain. Feature branch pe `undefined`/empty milta hai — silent bug factory hai ("prod deploy local main pe chala, MR pipeline me fail — variable hi nahi mila").
- **Inheritance flows down:** instance → group → subgroup → project. Child hamesha apna variable daal ke parent ko override kar sakta hai.
- **Variable expansion time:** GitLab **runtime me** `${VARS}` expand karta hai job script banate waqt. Shell-side literal `$` chahiye to `$$` use karo (e.g. `awk '{print $$1}'` — GitLab pehle ek `$` nigal leta hai).

> ⚠️ **Version caveat:** Exact precedence GitLab version/policies ke saath shift kar sakta hai. Apne self-hosted CE version pe empirical verify karo (debug-vars job — see v1). Predefined = lowest is stable across versions.

### masked vs protected vs file-type

| Feature | Kya karta hai | Constraints | Kab use karo |
|---|---|---|---|
| **Masked** | Job log me value `*****` se chhup jaati hai | Base64-ish chars only (`A-Za-z0-9_-=./+`), ≥8 chars, single line, no whitespace | Tokens, passwords |
| **Protected** | Sirf protected branches/tags pe inject | Branch/tag protection config ke saath tied | **Secrets jo prod tak jaate hain** |
| **Unprotected** | Har pipeline me (feature branches included) | — | Non-sensitive config, tuning flags |
| **File-type** | Value disk pe temp file me likhi jaati hai; variable **file ka PATH** hota hai | Multi-line value ok; mask nahi kar sakte easily | **`KUBECONFIG`, TLS certs, service-account JSON** |

**File-type `KUBECONFIG` pattern (tumhare kind-cluster plan se directly connect):**

```text
Variable: KUBECONFIG  (type: File, protected ✓)

Job start (Day 1 docker executor recall):
Runner build container spawn karta hai
  → har FILE-type variable ek temp file me likhi jaati hai:
    /builds/<ns>/<proj>/<runner-short-token>/tmp/KUBECONFIG_xxxx
  → environment: KUBECONFIG=/builds/.../tmp/KUBECONFIG_xxxx  (PATH of file!)
```

- `kubectl` automatically `KUBECONFIG` env padh leta hai — file copy ki zaroorat nahi.
- **Multi-file:** `KUBECONFIG` me colon-separated paths bhi chalega (k8s merge karta hai) — ek hi variable me dev+stage contexts rakhne ka trick.
- **Pitfall:** file variables **mask nahi ho sakti** (multiline) — kubeconfig file variables log me leak ho sakti hain agar script `cat $KUBECONFIG` kare. Debug me kabhi cat mat karo; aur job artifacts me temp files mat pack karo (`artifacts:exclude`).

**Masked pitfall:** JWT/PKCS values jo `=` se end hoti hain ya special chars rakhti hain — **mask fail ho jaata hai** (validation error ya silently unmasked). Bade secrets (RSA keys) ke liye masked possible nahi → **file-type + protected**, ya better: **Vault reference** (Vault JWT/OIDC — CI variable me sirf short-lived `VAULT_TOKEN`, actual secrets runtime pe vault se pull).

---

## 1.4 Artifacts vs Cache — The Real Difference

### Fundamentally alag systems hain

| Aspect | Artifacts | Cache |
|---|---|---|
| **Purpose** | **Guaranteed delivery** — job output ko next stages/jobs tak pahunchana | **Best-effort optimization** — time bachana (dependencies, builds) |
| **Guarantee** | Job fail ho to bhi available (agar `when: always`) | Miss/corrupt ho to **silently rebuild** hota hai — koi error nahi |
| **Storage/transport** | **GitLab API + Object Storage** (runner job ke end me archive PUT karta hai GitLab ko) | **Runner-level storage** — local dir ya S3/MinIO (`config.toml` `[runners.cache]`) |
| **Kisko milta hai** | Default: **baad ke sab stages ke jobs** (ya `needs:`/`dependencies:` se control) | Sirf wahi jobs jo same **cache key** + **cache paths** declare karte hain |
| **Visibility** | UI me download/browse, MR widgets, reports (junit, sast) | Invisible — sirf runner aur GitLab ko pata |
| **Lifetime** | `artifacts:expire_in` (default admin setting ~30 days) | Jab tak cache eviction/cache key same hai |
| **Fail hone pe** | Missing artifact = dependent job **fail** ho sakta hai | Cache miss = sirf slow, kabhi fail nahi |
| **Size limit** | Max artifact size (admin setting, default ~100MB self-hosted configurable) | Practically no hard limit, but bada cache = slow download |

### Flow diagrams

```text
ARTIFACT FLOW (GitLab-mediated, guaranteed):
┌─────────┐  1. job ends: tar archive   ┌──────────────┐  2. store on      ┌───────────┐
│  JOB A  │──────── PUT /api/v4/jobs/  │  GITLAB      │─────────────────▶│ OBJECT    │
│ (test)  │      <id>/artifacts        │  (Workhorse  │                  │ STORAGE   │
└─────────┘                            │  direct      │                  │ (S3/MinIO)│
                                       │  upload)     │                  └───────────┘
                                       └──────┬───────┘
                                              │ 3. next job start
┌─────────┐  5. download via GitLab API  ┌────▼─────────┐
│  JOB B  │◀─── GET .../artifacts ───────│  RUNNER B    │
│ (deploy)│      (authenticated with     │  fetches     │
└─────────┘       CI_JOB_TOKEN)         │  fresh copy  │
                                        └──────────────┘

CACHE FLOW (Runner-mediated, best-effort):
JOB (build) ── job start pe: cache key se lookup ──▶ [local cache dir / S3 / MinIO]
                    │                                      │
                    │ hit?  → extract into cache paths      │
                    │ miss? → skip silently, job continues  │
                    ▼                                       ▼
             job end pe (policy me push allowed ho):    upload/save archive
```

### Cache keys & policy (proper usage)

```yaml
maven_build:
  stage: build
  image: maven:3.9-eclipse-temurin-21
  variables:
    MAVEN_OPTS: "-Dmaven.repo.local=$CI_PROJECT_DIR/.m2/repository"
  cache:
    key:
      files:
        - pom.xml                 # ★ lock/pom file ke content ka SHA → key banta hai
    paths:
      - .m2/repository
    policy: pull-push             # build job: download + upload dono
  script:
    - mvn -B clean package

maven_test:                        # test job ko sirf chahiye, dene ki zaroorat nahi
  stage: test
  image: maven:3.9-eclipse-temurin-21
  variables:
    MAVEN_OPTS: "-Dmaven.repo.local=$CI_PROJECT_DIR/.m2/repository"
  cache:
    key:
      files:
        - pom.xml
    paths:
      - .m2/repository
    policy: pull                  # ★ sirf download — cache pollution nahi, fast
  script:
    - mvn -B test
```

| Policy | Matlab | Kab |
|---|---|---|
| `pull-push` (default) | Download + upload both | Job jo cache **create/update** bhi karta hai |
| `pull` | Sirf download | Consumer jobs (test, lint) — koi accidental overwrite nahi |
| `push` | Sirf upload | Cache warmer job (e.g. scheduled nightly warm-up) |

**Extra weapons:**

```yaml
cache:
  key: "$CI_COMMIT_REF_SLUG"        # branch-scoped cache (main vs feature alag)
  # ya composite:
  key:
    files: [pom.xml]
    prefix: "$CI_JOB_NAME"
  fallback_keys:                    # ★ GitLab 16+: miss ho to in keys pe fallback
    - "main-deps"
  paths: [.m2/repository]
  when: always                      # ★ upload even on FAILED job (debug caches ke liye)
```

- `when: on_success` (default) → **failed job cache push nahi karta** — usually sahi hi hai.
- `untracked: true` → git-ignored files bhi cache ho jaate hain (build outputs ke liye).

### Cache corruption/miss — kya hota hai? (real-world behaviour)

1. **Miss** → koi error nahi, job aage badhta hai, Maven/pip sab **scratch se download** karta hai. Sirf job **slow** hota hai. Yehi best-effort design hai — CI kabhi cache ke liye fail nahi hota.
2. **Corrupt archive** → extract fail hota hai, runner us cache entry ko skip karta hai, next job phir se scratch. (Kabhi kabhi **stale/corrupt cache ka root cause**: partial upload due to network failure — MinIO/S3 me partial object. Fix: cache clear ya key bump — `key: {files: [pom.xml], prefix: "v2"}`.)
3. **Cache key same but content stale** (e.g. transitive lock alag file me change ho gaya, root `pom.xml` change nahi hua) → **version bump in key** is the escape hatch.
4. **Race condition:** Do jobs same key pe `pull-push` → **last writer wins**. Concurrent MRs me cache thrash hota hai. Isliye heavy **push sirf ek job ko** do (build), baaki consumers `pull` only.

> ⚠️ **Multi-module Maven note:** `cache: key: files:` historically **max 2 paths** leta hai aur recursive globs (`**/pom.xml`) ka support GitLab version pe depend karta hai — apne instance pe verify karo. Safe fallback: root `pom.xml` + job-name `prefix`, ya small explicit list of module poms.

**Production pitfall (Spring Boot specific):** `~/.m2` ko cache path me **project directory ke bahar** rakhoge to runner **cache nahi kar sakega** (paths relative to `$CI_PROJECT_DIR` hone chahiye). Isliye `MAVEN_OPTS=-Dmaven.repo.local=$CI_PROJECT_DIR/.m2/repository` standard hai. Same for pip: `PIP_CACHE_DIR=$CI_PROJECT_DIR/.cache/pip`.

---

### ✅ Topic 1 — Key Takeaways

- Pipeline = `ci_pipelines` row; job = `ci_builds`; DAG process hota hai Sidekiq se — **created me stuck = DAG/Sidekiq issue, pending me stuck = runner-side issue** (tags, concurrent).
- Job states: created → pending → running → success/failed (+ skipped, canceled, blocked, waiting_for_resource).
- `include` order: listed order me merge, **main file last aur sabse strong**; `remote` include **GitLab server** se fetch hota hai (runner se nahi) — air-gapped setup me fail.
- "Pipeline could not be created" = config resolve/parse/include-fail — pipeline row bani hi nahi.
- Variable precedence me **UI variables job variables ko override karte hain** — top real-world gotcha. Protected vars protected refs pe hi milte hain (silent undefined in MR pipelines). Kubeconfig = **file-type variable** (path env me aata hai). Predefined = lowest.
- Artifacts = **guaranteed, GitLab/Object Store mediated, between jobs**; cache = **best-effort, runner-mediated, speed-only**. Cache miss = slow, kabhi fail nahi. Corruption → silent skip. `policy: pull` consumers ke liye.

### ❓ Topic 1 — Interview Questions

1. Ek push ke baad pipeline object creation ka flow kya hai? Sidekiq kahan aata hai?
2. Job `created` vs `pending` — kaise debug karoge dono cases?
3. `include` ki merge precedence explain karo — main file aur included file same key define karein to kaun jeetega?
4. Remote include kyun air-gapped GitLab me fail hota hai?
5. Variable precedence highest se lowest tak batao. Ek scenario do jahan protected variable ki wajah se MR pipeline fail ho.
6. Kubeconfig ko CI me kaise pass karte ho aur file-type variable internally kaise kaam karta hai?
7. Artifact vs cache — technically kahan store hota hai, kya guarantee hai, kab fail hota hai?
8. Cache race condition kya hai aur kaise avoid karoge?

---

<a id="topic-2"></a>
# TOPIC 2: GitLab Groups, Subgroups & Project Structure for Platform Teams

## 2.1 Group → Subgroup → Project Hierarchy & Permissions

### Structure (tumhare stack ke liye recommended skeleton)

```text
gitlab.example.com
└── platform (group)                          ← Owner: platform team leads
    ├── ci-templates (project)                ← shared pipeline library (Topic 1 include)
    └── apps (subgroup)
        ├── billing-api (project)             ← Python FastAPI
        ├── orders-service (project)          ← Java Spring Boot
        └── frontend-web
└── infra (group)
    ├── gitlab-config (project)              ← gitlab.rb, runner config-as-code
    └── kind-clusters (project)              ← cluster manifests, kubeconfigs templates
```

- Max nesting: **20 levels** (practically 2-3 hi rakho).
- Har level pe apna: members, CI/CD variables, runners, registry namespace (`registry/group/subgroup/project`).

### Permission inheritance

| Role | Project pe | Kya kar sakta (CI/CD lens se) |
|---|---|---|
| Guest | read minimal | Issues dekh sakta, no code |
| Reporter | clone, read | Pipelines dekh sakta, reports, artifacts download |
| Developer | push (jab branch allowed ho) | Pipelines run, **non-protected branches pe push**, MR create |
| Maintainer | merge protected, settings | **CI/CD variables set**, runners configure, protected branches manage, registry cleanup policies |
| Owner | group/subgroup manage | Members, group settings, group variables, transfer |

**Inheritance rules:**

- **Members flow down:** group member = har subgroup/project ka member (us role ke saath).
- **Max role wins:** user group me Developer + project me Maintainer → effectively Maintainer.
- **Private group + private project:** `include: project:` wale templates ko fetch karne ke liye bhi requesting project ko **template project me access** chahiye (nahi to pipeline-creation pe include fail — Topic 1 recall).

**Practical rule:** Secret/settings wali cheezein **Maintainers+** ke paas rakho; Developers ko push tak limit. Isi wajah se protected branches me "allowed to merge = Maintainers" standard hai.

---

## 2.2 Runners: Shared vs Group vs Specific (visibility planning)

| Type | Kaun use kare | Kahan set | Tumhare setup me |
|---|---|---|---|
| **Shared (instance)** | Sab projects | Admin area → Runners | Ek hi VM pe 1-2 docker runners — instance-level theek hai chhote platform me |
| **Group** | Us group ke saare projects | Group → Build → Runners | `platform/apps` ke liye ek dedicated group runner (heavier jobs) |
| **Specific (project)** | Sirf ek project | Project → Build → Runners | k8s/kind deploy jobs jo sensitive kubeconfig use karte hain |

**Rules & gotchas:**

- Project me shared runners **enable/disable** toggle hota hai (Settings → CI/CD → Runners → "Enable instance runners for this project").
- **Group runners automatically** group ke har project ke liye available hote hain.
- **Tags gate matching:** runner tags vs job tags mismatch = pending jobs forever (Topic 1 recall). Strategy: **infra-heavy jobs (kind deploy) specific runner** with `tags: [kind, deploy]`, generic jobs shared/group runner.
- Self-hosted single-VM me **instance-level runners** sabse simple hain, lekin sensitive jobs (prod kind kubeconfig) ke liye **separate specific runner** best security practice hai — kyunki runner ka docker socket/Kaniko context shared host hai.

---

## 2.3 CI/CD Variable Inheritance — Where Does a Secret Belong?

```text
INSTANCE (Admin area → CI/CD variables)
   │  e.g. GITLAB_INTERNAL_HOST, INTERNAL_NEXUS_URL
   ▼
GROUP platform
   │  e.g. VAULT_ADDR, DOCKER_TLS_CERTDIR defaults
   ▼
SUBGROUP platform/apps
   │  e.g. shared KUBECONFIG (file, protected) for dev kind cluster
   ▼
PROJECT billing-api
      e.g. project-specific SERVICE_ACCOUNT_JSON (file, protected)
```

**Decision matrix (interview answer ka structure):**

| Secret/Var | Kahan rakho | Kyun |
|---|---|---|
| Infra-wide (registry host, nexus URL) | **Instance** | Har project same value, admin-controlled |
| Team-wide (Vault address, shared cluster configs) | **Group** | Ek jagah rotate, sab subgroup inherit |
| App-specific (per-service DB creds) | **Project** | Blast radius limited to one service |
| Environment-specific (stage kubeconfig, prod token) | **Project + protected** | Sirf protected refs pe inject — feature branches ko prod secret kabhi nahi milega |
| Anything generated at runtime | **Not stored at all** — Vault se pull | Secrets-at-rest zero (aapka Vault JWT/OIDC plan) |

**Environment scope note (GitLab Premium):** Variable ko specific **environment** se bind kar sakte ho. **CE me ye feature nahi hai** — practical replacement:
- Alag **protected branches** + alag variables per env (fragile), **ya**
- Vault se env-specific paths pull karna (`kv/stage/db`, `kv/prod/db`) — **tumhara JWT/OIDC plan isi liye sahi direction hai**: CI me sirf ek short-lived vault token, secrets env ke hisaab se vault se aate hain.

**Mask/protect defaults:** Har variable pe "Protect variable" checkbox laga do by default — unprotected variables feature branches me bhi inject hoti hain aur logs me leak ho sakti hain.

---

## 2.4 Registry Path Mapping & Image Promotion Across Environments

### Path = namespace mirror (Day 1 recall + promotion decision)

```text
GitLab namespace:  platform/apps/billing-api
Registry image:    registry.example.com:5050/platform/apps/billing-api:<tag>
                   └── exact same hierarchy, no extra config
```

### Dev/Stage/Prod promotion: same path different tags vs different paths?

**Option A: Same project path, different tags (recommended for you)**

```text
CI_PIPELINE me (build once):
  registry...:5050/platform/apps/billing-api:<sha-abc123>          ← immutable build tag
  registry...:5050/platform/apps/billing-api:dev-latest            ← convenience ref (dev only)

PROMOTION (dev → stage):  same digest, naya tag:
  crane copy / regctl / skopeo copy:
    src:  .../billing-api:sha-abc123
    dst:  .../billing-api:stage-candidate
PROMOTION (stage → prod):
    dst:  .../billing-api:prod-approved  (+ GitLab environment protection gate)
```

- **Pros:** "Build Once, Promote Anywhere" exactly implement hota hai; digest traceability (audit me digest hi proof hai); no rebuild drift.
- **Kaniko fit:** Kaniko build pe image push karta hai with `--destination $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA`; promotion step **build nahi karta**, sirf **registry-to-registry copy** — daemonless copy bhi possible hai, Kaniko context se independent.

**Option B: Different paths per env (`platform/apps/billing-api-dev`, `-stage`, `-prod`)**

- **Cons:** har env me alag repo = tag drift, cleaning policy alag, aur "same artifact?" prove karna mushkil. **Avoid** unless compliance me repo-level isolation chahiye.

| Aspect | Same path + tags/digest (A) | Different paths per env (B) |
|---|---|---|
| Build Once guarantee | ✅ trivial (digest same) | ❌ copy ke waqt digest same, but repo sprawl |
| Audit trail | Digest + GitLab environment history | Multiple repos, manual mapping |
| Cleanup policy | Ek repo, tag rules | Har repo alag rules |
| Access isolation | Project-level hi | Per-env repo permissions possible |
| Recommended | ✅ **Yes** | Rare (regulatory isolation) |

**Golden rule:** **Tags convenience ke liye, digest trust ke liye.** Deploy configs me **digest** pin karo (`@sha256:...`) — tags mutable hain (koi `prod-approved` overwrite kar sakta hai unless protected tags/rules lagao).

---

## 2.5 Protected Branches & Environments (TBD me `main` protection)

### `main` protection — standard config for TBD

```text
Project → Settings → Repository → Protected branches:
  Branch:            main            (+ wildcard: release/* agar future me)
  Allowed to merge:  Maintainers     (+ MR approval rules)
  Allowed to push and merge:  No one   ← ★ TBD me direct push FULL BLOCK ★
  Allowed to force push:      OFF
  Code owner approval:       ON (agar CODEOWNERS hai)
```

- **"Allowed to push = No one"** — sirf MRs ke through code aata hai. TBD ke liye theek hai kyunki feature branches chhote hote hain aur merge jaldi hota hai.
- **CE reality check:** MR **approval rules** (multiple required approvals, code-owner REQUIRED approvals) **Premium** feature hain. **CE me tumhare paas:**
  - CODEOWNERS file (notifications; stronger enforcement Premium),
  - Protected branches (all tiers),
  - Basic MR approvals — CE me optional approvals aur simple "approvals required" count available hai, lekin **rules/policies/locked approvals Premium** hain,
  - Platform workaround: **protected branch + "Pipelines must succeed" merge check** (Settings → Merge requests → Merge checks) — effectively approval-gate ka CE-compliant replacement.

### Environments & approvals

```yaml
deploy_stage:
  stage: deploy
  environment:
    name: stage
    url: https://stage.billing.internal
  rules:
    - if: '$CI_COMMIT_BRANCH == "main"'     # sirf main → stage auto deploy

deploy_prod:
  stage: deploy
  environment:
    name: production
  when: manual                              # ★ CE me approval = manual job click ★
  rules:
    - if: '$CI_COMMIT_TAG =~ /^v/'          # tag se prod promote (Day 1 pattern)
```

- **Environment history:** GitLab har deployment ka record rakhta hai (kaun, kab, kaunsa commit/SHA) — audit ke liye gold. `environment:action: prepare` jaise variants bhi.
- **Protected environments (Premium):** specific environment me deploy sirf designated roles/users ke liye allowed + approval gates. **CE me replacement:** `when: manual` + protected branch + protected variable combo (deploy job me inject hote variables protected hain — sirf `main`/tags ke pipelines ke paas hain = effective gate).

---

## 2.6 CI/CD Job Token Allowlist (GitLab 16+ behaviour)

### Problem context

`CI_JOB_TOKEN` (Day 1 recall: registry auth, API access) job ke lifetime tak valid hota hai. Purane GitLab me koi bhi project ka CI_JOB_TOKEN **kisi bhi doosre project** ko access kar sakta tha — ek compromised project se **lateral movement** ka rasta.

### 16+ default: RESTRICTED

```text
Project billing-api ka job (CI_JOB_TOKEN)
     │
     ▼  "Another project ka resource chahiye?"
     │
  Is project ne allowlist me other-project ko add kiya?
     ├── YES → access milta hai (limited scopes: registry read, package read, etc.)
     └── NO  → 403: "job token does not have access"
```

**Kahan set:** Project → Settings → CI/CD → **Token Access / Job token permissions** → "Limit access to this project" toggle + inbound allowlist.

**Tumhare stack me concrete implications:**

| Scenario | Kya karna padega |
|---|---|
| `ci-templates` project ka registry/package read karna | Target project ke inbound allowlist me source project add karo |
| Ek pipeline ka job doosre project ka **container image pull** | Target project (jo image host karta hai) ke allowlist me source project add |
| Same project ka image push/pull | Default allowed, allowlist ki zaroorat nahi |
| `include: project:` config include | Ye **CI_JOB_TOKEN se nahi**, project-level **access permission** se chalta hai — alag mechanism, confuse mat karo |

**Interview nuance:** Allowlist **inbound** hai — "kaun mujhe job-token se access kar sakta hai". Direction ulta lena classic mistake hai. GitLab 18+ me ye granular **job token permissions** (per-resource-type) me evolve ho raha hai.

---

### ✅ Topic 2 — Key Takeaways

- Group/subgroup/project = permission + variables + runners + registry namespace ka tree. Members inherit down, max role wins.
- Variable placement: infra-wide → instance, team-wide → group, app-specific → project, env-specific → project + protected (+ environment scope Premium; CE me Vault-based separation better).
- Registry promotion: **same path, naye tags/digest** — Build Once friendly. Deploy configs me **digest pin** karo, tags sirf convenience.
- `main` protection: merge=Maintainers, push=No one, force push off. CE me approval rules limited — **"Pipelines must succeed" + manual prod job + protected variables** = CE-compliant gate.
- Job token allowlist **inbound** hai; cross-project registry/package pulls ke liye allowlist entries chahiye; `include: project:` alag mechanism hai.
- Runner visibility planning: generic jobs → instance/group runner, sensitive (kind/kubeconfig) jobs → specific runner.

### ❓ Topic 2 — Interview Questions

1. Ek naya microservice onboard karte waqt group structure, variables aur runners kaise plan karoge?
2. Registry me dev/stage/prod image promote karne ka best pattern kya hai aur kyun? (Same path + digest/tags)
3. GitLab CE me MR approvals ki limitation kya hai, aur kaise compensate karoge?
4. Protected variable aur environment-scoped variable me farak? CE me environment separation kaise karoge?
5. CI_JOB_TOKEN allowlist kis direction me kaam karta hai? Ek cross-project image pull setup kaise karoge?
6. Shared vs group vs specific runners — security aur cost trade-offs?

---

<a id="topic-3"></a>
# TOPIC 3: Writing Your First Real Pipeline (Hello-World → Maven/Pip)

## 3.1 Minimal Working Pipeline Anatomy

```yaml
# .gitlab-ci.yml — skeletons + real build jobs

########## 1. WORKFLOW: PIPELINE-LEVEL FILTER (pehle evaluate hota hai) ##########
workflow:
  rules:
    # Order matters: pehla match jeetega
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'        # main pe push
    - if: '$CI_COMMIT_TAG =~ /^v/'                          # release tags
    # Baaki (random branches, schedules without match) → POORA PIPELINE SKIP
    # (koi ci_pipelines row bhi nahi banta — Topic 1 recall)

########## 2. DEFAULT: sab jobs ko common settings ##########
default:
  image: python:3.12-slim               # job me image specify na ho to yehi
  before_script:
    - echo "Job $CI_JOB_NAME on $(date)"
  after_script:
    - echo "Job $CI_JOB_NAME finished with status $CI_JOB_STATUS"
  interruptible: true                   # naya commit push → running job cancel (fast feedback)
  retry:
    max: 1
    when: runner_system_failure         # ★ infra flake pe retry, code failure pe nahi
  tags: [docker]                        # default runner tag

########## 3. STAGES ##########
stages:
  - build
  - test
  - scan            # DevSecOps: security stage explicit
  - deploy

########## 4. JOBS ##########
hello:
  stage: build
  script:
    - echo "Hello from $CI_COMMIT_SHORT_SHA on $CI_COMMIT_BRANCH"
    - echo "Pipeline source: $CI_PIPELINE_SOURCE"
```

### Also remember: implicit `.pre` and `.post` stages

GitLab har pipeline me `.pre` (pehle) aur `.post` (last) implicit stages inject karta hai — even agar tum `stages:` me declare na karo. Setup/teardown jobs ke liye perfect (`.pre`: setup env, `.post`: notify/cleanup).

### `rules:` vs legacy `only/except`

| Aspect | `rules:` (modern) | `only/except` (legacy) |
|---|---|---|
| Evaluation | Ordered list, **first match wins**; koi match nahi → job skip | Simple include/exclude filters |
| Expressiveness | `if/changes/exists/when/allow_failure` combos, variables compare | Branch names, regex, refs, limited |
| Multiple conditions | ✅ Rich | ❌ Combine karna pain |
| Pipeline-level | `workflow:rules` (poori pipeline include/exclude) | Nahi tha |
| Future | Active development | Frozen, sirf backward-compat |
| Recommend | **Always** | Purane repos me milta hai |

```yaml
# rules: ka full syntax demo
unit_tests:
  stage: test
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
      changes:                              # MR me sirf src/ ya pom.xml change → chalao
        - "src/**/*"
        - "pom.xml"
      when: on_success
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
      when: on_success
    - when: never                           # baaki sab skip (explicit "else")
```

**Pitfall:** `rules` me `changes:` **push pipelines** me commit diff ke against evaluate hota hai, **MR pipelines** me MR ke saare changes ke against — bade monorepos me "main pe chal raha, MR pe skip" wala confusion isi se hota hai.

---

## 3.2 Pipeline Triggers & `CI_PIPELINE_SOURCE` (Duplicate Pipeline Problem)

### Source values

| `CI_PIPELINE_SOURCE` | Kab set hota hai |
|---|---|
| `push` | Branch **ya tag** pe git push (tag bhi `push` hota hai!) |
| `merge_request_event` | MR create/update/push (MR pipeline) |
| `web` | UI me "Run pipeline" |
| `schedule` | Scheduled pipeline |
| `trigger` | Trigger job (multi-project/child pipeline) / API trigger |
| `pipeline` | Multi-project/child pipeline |
| `parent_pipeline` | Parent-child child pipeline |
| `api` | REST API se trigger |
| `external` | Integrations (GitHub etc.) |

> 📌 **Tag gotcha:** `CI_PIPELINE_SOURCE == "tag"` **kabhi nahi hota**. Tag pipeline = `push` source + `$CI_COMMIT_TAG` set. Tag-specific logic ke liye hamesha `if: '$CI_COMMIT_TAG'` use karo.

### The classic duplicate pipeline problem

MR open karo + us branch pe push karo → GitLab **2 pipelines** bana sakta hai: ek `push` (branch pe) + ek `merge_request_event`. CI minutes waste, duplicated scan/build, confusing MR widget.

**Fix — `workflow:rules` se push + MR dono paths ka explicit control:**

```yaml
workflow:
  rules:
    # ★ Pattern 1: sirf MR pipelines + main + tags (TBD me clean)
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
    - if: '$CI_COMMIT_TAG =~ /^v/'
    - if: '$CI_PIPELINE_SOURCE == "web"'        # manual run allowed
    # NOTE: 'push' on feature branches intentionally EXCLUDED → no duplicates
```

**Ya ulta pattern (push-only, MR me sirf validation):**

```yaml
workflow:
  rules:
    - if: '$CI_PIPELINE_SOURCE == "push" && $CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS'
      when: never        # ★ branch push JABKE MR open hai → skip (duplicate prevention)
    - if: '$CI_PIPELINE_SOURCE == "push"'
    - if: '$CI_PIPELINE_SOURCE == "web"'
    - if: '$CI_PIPELINE_SOURCE == "schedule"'
```

**Interview-ready one-liner:** "Duplicate pipelines ko `workflow:rules` me `CI_PIPELINE_SOURCE` + `CI_OPEN_MERGE_REQUESTS` combo se control karte hain — ya MR-event-only pattern, ya push-with-open-MR-skip pattern."

---

## 3.3 Maven & Pip Jobs: Proper Caching + Test Reports

### Maven (Spring Boot) job — complete example

```yaml
maven_build:
  stage: build
  image: maven:3.9-eclipse-temurin-21
  variables:
    MAVEN_OPTS: "-Dmaven.repo.local=$CI_PROJECT_DIR/.m2/repository -Xmx1g"
    MAVEN_CLI_OPTS: "--batch-mode --errors --no-transfer-progress"
  cache:
    key:
      files:
        - pom.xml
    paths:
      - .m2/repository
    policy: pull-push
  script:
    - mvn $MAVEN_CLI_OPTS -DskipTests package
  artifacts:
    when: on_success
    expire_in: 1 day
    paths:
      - target/*.jar
    reports:
      junit: target/surefire-reports/TEST-*.xml   # ★ MR me test widget
```

**Maven nuances:**

- `--no-transfer-progress` → log spam band, trace clean.
- `MAVEN_OPTS` me repo ko **project dir ke andar** rakhna zaroori (cache paths relative to `$CI_PROJECT_DIR` — Topic 1).
- Multi-module project: `key: files:` me **max 2 paths** officially supported — recursive globs version-dependent hain. Safe fallback: root `pom.xml` + `prefix: ${CI_JOB_NAME}`, ya explicit 2 most-changing poms.
- `TEST-*.xml` surefire reports → GitLab **MR me unit test widget** dikhata hai (kaunsa test fail hua, kaunsa naya) — pipeline review ka sabse useful feature.

### Pip (FastAPI) job — complete example

```yaml
python_test:
  stage: test
  image: python:3.12-slim
  variables:
    PIP_CACHE_DIR: "$CI_PROJECT_DIR/.cache/pip"
  cache:
    key:
      files:
        - requirements.txt        # ★ poetry use karte to poetry.lock
    paths:
      - .cache/pip
    policy: pull-push
  before_script:
    - pip install -r requirements.txt -r requirements-dev.txt
  script:
    - pytest --junitxml=report.xml --cov=app --cov-report=xml tests/
  artifacts:
    when: always                  # ★ test FAIL ho tab bhi report upload (debug ke liye critical)
    expire_in: 1 week
    paths:
      - report.xml
      - coverage.xml
    reports:
      junit: report.xml
```

**Pip nuances:**

- `PIP_CACHE_DIR` **env var** set karna hi kaafi hai — pip automatically use karega. Cache path usi ko point karo.
- `when: always` on test artifacts: **fail hui test ki report hi sabse zaroori hoti hai** — `on_success` (default) pe failed job ki report upload hi nahi hoti aur MR widget blank dikhta hai. Top pitfall hai.
- `requirements-dev.txt` change pe cache key update nahi hogi agar sirf `requirements.txt` file list me hai — `key: files:` me 2 entries (requirements.txt + requirements-dev.txt) officially supported hain.

### Kaniko build job (tumhare stack ka core — multi-stage + cache)

```yaml
kaniko_build:
  stage: build
  image:
    name: gcr.io/kaniko-project/executor:v1.23.0   # ★ version PIN karo, :latest nahi
    entrypoint: [""]
  script:
    - mkdir -p /kaniko/.docker
    - |
      echo "{\"auths\":{\"$CI_REGISTRY\":{\"username\":\"$CI_REGISTRY_USER\",\"password\":\"$CI_REGISTRY_PASSWORD\"}}}" > /kaniko/.docker/config.json
    - |
      /kaniko/executor \
        --context "$CI_PROJECT_DIR" \
        --dockerfile "$CI_PROJECT_DIR/Dockerfile" \
        --destination "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA" \
        --destination "$CI_REGISTRY_IMAGE:main-latest" \
        --cache=true \
        --cache-repo "$CI_REGISTRY_IMAGE/cache" \
        --cache-ttl=168h
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
```

- **`--cache=true --cache-repo`**: intermediate layers registry me alag repo me store hote hain (`.../billing-api/cache`) — next build me cache hits from registry (Kaniko ka local cache nahi hota, registry hi cache hai). **Registry cleanup policy** sochna hoga.
- **Multi-stage fit:** multi-stage Dockerfile (builder me Maven/pytest, final me sirf JRE/python-slim + artifacts). `COPY pom.xml` + `RUN mvn` layering pe dhyan do — dependencies pehle, code baad me → dependency layers cache-friendly.
- ⚠️ **Version flags:** `--snapshot-mode=redo`, `--use-new-run` jaise flags Kaniko version ke saath vary karte hain — apne pinned executor version ke docs check karo; `--cache` core features stable hain.

---

## 3.4 `.gitlab-ci.yml` Validation & Linting

### Tools

```bash
# 1. Web UI: Project → Build → Pipeline editor → "Validate" tab (CI Lint)

# 2. API (scripting me):
curl --header "PRIVATE-TOKEN: <token>" \
     --data "content=$(cat .gitlab-ci.yml)" \
     --data-urlencode "include_jobs=false" \
     "https://gitlab.example.com/api/v4/projects/<id>/ci/lint"
# Response: {status: "valid"/"invalid", errors: [...]}

# 3. Local (offline): gitlab-ci-local ya gitlab-ci-lint CLI wrappers
```

**`/lint` kya check karta hai:** YAML syntax, job/stage keywords validity, includes resolution (GitLab server se), `needs` DAG validity, `rules` syntax. **Kya NAHI check karta hai:** script me shell-level correctness, runner availability, image existence, variable runtime values.

### The classic "locally valid but pipeline fails" cases (interview gold)

| Case | Locally | Pipeline me | Root cause |
|---|---|---|---|
| `$` escaping | `awk '{print $1}'` works | `$1` empty/blank | GitLab `$VAR` ko apne variable me expand karne ki koshish karta hai → `$$1` |
| Remote include | Local lint (net hai) | Server me fail | Air-gapped/proxy GitLab server remote URL fetch nahi kar paya (Topic 1) |
| Template `ref` | Latest template ka content lint me | Older ref content pipeline me | `ref:` pin — lint aur pipeline alag-alag versions dekh rahe |
| Protected variable | Local run me var milta hai | MR pipeline me empty | Protected variable sirf protected refs pe (Topic 1) |
| Tabs in YAML | Editor me dikhta nahi | Parse error | YAML tabs illegal — spaces only |
| Masked variable format | — | Mask validation fail / silently unmasked | Masking charset rules |
| `include` + job override | Include wala job expected | Job doosra behave | Merge precedence: **main file last** (Topic 1) |
| `needs` DAG | — | "needs: job not in any previous stage" | DAG edge invalid stage reference |

**DevSecOps habit:** Pipeline editor me **"Include in pipeline simulation"** (lint ka simulation mode) use karo — ye batata hai ki tumhare rules ke against **kaunse jobs actually chalenge** kis pipeline source pe. Duplicate pipeline debugging me ye sabse fast tool hai.

---

### ✅ Topic 3 — Key Takeaways

- `workflow:rules` **pipeline-level gate** hai (row banti bhi nahi agar match nahi); `default:` sab jobs ko common config; `rules:` pehla-match-wins hai. `.pre`/`.post` implicit stages hamesha exist karte hain.
- Duplicate pipelines: `merge_request_event` + `push` dono ban sakte hain → `workflow:rules` me explicit exclusion (`$CI_OPEN_MERGE_REQUESTS` pattern).
- Maven/pip caching: repo-dir **project ke andar** + `key: files: [pom.xml / requirements.txt]` + `policy: pull` consumers. Multi-module Maven me `key:files` 2-path limit ka khayal rakho.
- Test reports: `artifacts:reports:junit` + **`when: always`** (failed job ki report sabse valuable).
- Kaniko: `--cache=true --cache-repo` → layers registry me cache hote hain; executor tag pin karo; multi-stage layering dependency-first rakho.
- Lint = static config check, **runtime guarantee nahi**. `$` escaping (`$$`), include refs, protected variables — top "locally valid, pipeline fail" causes.

### ❓ Topic 3 — Interview Questions

1. `workflow:rules` aur job-level `rules:` me farak? Pipeline row kab banti hai kab nahi?
2. Duplicate pipelines kaise prevent karte ho? `CI_PIPELINE_SOURCE` values explain karo — including tags.
3. Maven cache `pull` vs `pull-push` policy — consumers me kaunsa aur kyun?
4. Multi-module Maven project me cache key kaise design karoge?
5. Failed test ki report MR me kyun nahi dikh rahi? (`when: always` + `reports:junit`)
6. Kaniko cache kahan store hota hai aur registry cleanup iska impact kya hai?
7. CI lint kya validate karta hai aur kya nahi? 3 "locally valid but fails" cases batao.
8. `interruptible: true` aur `retry: when: runner_system_failure` — CI UX kaise improve karte hain?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 2

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **UI variables override `.gitlab-ci.yml` variables** | "Precedence me pipeline-trigger > project/group/instance UI vars > deployment vars > job-level yml > global yml > predefined — isliye yml me set ki var kaam na kare to pehle UI variables check karo." |
| **2** | **Protected variables feature-branch pipelines me inject nahi hote** | "Protected = sirf protected refs; MR/feature pipeline me variable empty milega — silent failure. Prod secrets + protected branches + manual prod job = CE approval pattern." |
| **3** | **Cache miss never fails, artifact missing fails** | "Cache best-effort runner-level hai (corrupt = silent skip, sirf slow); artifact GitLab/Object Store guaranteed path hai — dependency jobs artifact miss pe fail hote hain." |
| **4** | **`include` merge precedence + remote include fetch location** | "Main file last merge hoti hai (override win), remote include **GitLab server** se fetch hota hai push ke waqt — runner pe nahi — isliye air-gapped me remote include fail hota hai." |
| **5** | **Job token allowlist inbound hota hai** | "Allowlist batata hai kaunse projects **mere** job token se access kar sakte hain — direction ulta lena classic mistake; aur `include: project:` job token se alag, project access se chalta hai." |

### 🧠 Mental Models (Day 1 + Day 2 jodke)

- **Pipeline = database object + DAG** (PostgreSQL rows, Sidekiq-processed) — "stuck" hamesha ya DAG me hai ya runner side.
- **Config = merge chain** — includes pehle, main file last; sab kuch **commit SHA** se resolve hota hai (reproducibility).
- **Variables = layered cake** — upar wali layer jeet-ti hai; protected = ref-scoped, file-type = path-injected, masked = log-scrambled; predefined = sabse neeche.
- **Data movement = do systems** — artifacts (guaranteed, GitLab-mediated) vs cache (best-effort, runner-mediated).
- **Registry promotion = digest story** — tags convenience, digest trust; Kaniko build-once + skopeo/crane promote.
- **Security gates CE me** = protected branches + protected vars + manual prod jobs + pipelines-must-succeed (+ Vault baad me env-scoped secrets ke liye).

---

*Saved on 2026-12-09 as v2. Corrected vs original paste: (1) tag pipeline source = `push`; (2) predefined variables = lowest precedence; (3) `key:files` 2-path limit + version-dependent globs; (4) Kaniko executor tag pinning + version-specific flags.*
