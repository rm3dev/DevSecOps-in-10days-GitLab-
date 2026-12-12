# 🎧 DevSecOps Deep-Dive Study Guide — DAY 3 (V2)

### Modular Pipelines (`include`/`extends`/`!reference`) • DAG Orchestration & Speed • Central Templates Repo Design

> **V2 (2026-12-09)** — reorganized, interview-focused rewrite; errata applied on save vs the pasted draft:
> (1) nonexistent `.hidden: true` keyword removed (dot-prefix is the *only* hidden mechanism),
> (2) includes limit corrected: **150 default** (15.10+; 100 on 14.9–15.9; self-managed 16.0+ Admin → Settings → CI/CD → "Maximum includes"),
> (3) `extends` depth corrected: **max 11 levels** (docs advise ≤3); nested `!reference` hard cap is **10** (scripts only),
> (4) CI/CD Catalog / components / inputs GA is **GitLab 17.0** (May 2024, GitLab.com + self-managed) — self-managed catalog is **empty & org-scoped**; not "16.x",
> (5) Kaniko component example pinned (`executor:v1.23.2-debug`).
> Companion to `Day-3-Reading.md` (errata-corrected v1, kept).

> **Assumed (Day 1-2 done):** Git internals, Omnibus architecture, Runner/Docker networking, `include` merge precedence (main file last, strongest), variable precedence, artifacts vs cache, groups/subgroups, protected branches CE pattern, `workflow:rules` duplicate-pipeline patterns, Kaniko build job.

> **Your fixed context:** GitLab CE (16GB tuned) + built-in registry • Runner Docker executor on `devsecops-net` • Trunk-Based / Build Once • Kaniko + multi-stage + `--cache` • **Central templates: `platform/ci-templates` via `include: project:`** • kind dev/stage/prod • Vault later • Gitleaks + SonarQube + Trivy + Kubescape + ZAP + Falco • Python (FastAPI) + Java (Spring Boot/Maven) • CE: protected branches + "Pipelines must succeed" + manual jobs.

---

## 📑 Table of Contents

1. [Modular & Reusable Pipelines — `include` / `extends` / `!reference` in Depth](#topic-1)
2. [Pipeline Orchestration & Speed — `needs`, DAG, Child Pipelines, `parallel`](#topic-2)
3. [Designing the Central CI Templates Repo](#topic-3)
4. [Top 5 Interview Gotchas for Day 3](#gotchas)
5. [30-Minute Lab: `ci/lint` + Pipeline Simulation](#lab)

---

<a id="topic-1"></a>
# TOPIC 1: Modular & Reusable Pipelines — `include` / `extends` / `!reference` in Depth

---

## 1.1 The Big Picture: Composition vs Inheritance

```
COMPOSITION (include)          INHERITANCE (extends)         FRAGMENT INJECTION (!reference)
─────────────────────          ─────────────────────         ──────────────────────────────
File-level, poori jobs         Job-level, ek job doosre      Key-level, kisi bhi job ke
ko laata hai                   ko extend karta hai           kisi bhi key ka fragment uthata hai

include:                       maven_build:                  unit_tests:
  - project: platform/           extends: .maven-base         script:
    ci-templates                 script:                        - !reference [.test-base, script]
    file: maven.yml                - mvn package                - echo "extra step"
                                 (child keys REPLACE/DEEP-MERGE
                                  parents)
```

**Gold rule:** `include` = *kaunsi files pipeline me hain* (composition). `extends`/`!reference` = *un files ke andar jobs kaise milte hain* (inheritance/composition at job level). Dono alag layers hain — interview me pehle ye frame karo.

---

## 1.2 `extends` Deep-Dive: Internal Merge Semantics

### Deep merge rules (exact — yaad rakhna)

`extends` ek **recursive hash merge** karta hai:

| Value type in child vs parent | Result |
|---|---|
| **Hash vs Hash** (`variables`, `environment`, `cache` ke andar ke maps) | **Deep merge** — child ke keys parent ke keys ko per-key override karte hain, baaki parent keys **bach jaati hain** |
| **Array vs Array** (`script`, `rules`, `tags`, `before_script`, `image` list forms) | **REPLACE — append NAHI hota.** Child ka array parent ka poora array hata deta hai |
| **Scalar vs anything** | Child ka scalar jeet-ta hai |
| Child me key hai hi nahi | Parent ki value **inherit** hoti hai |
| Parent me key hai hi nahi | Child ki value as-is |

> 🔥 **The #1 extends surprise:** Child ne `script:` likha → parent ka **poora script GAYA**. Log expect karte hain "append" hoga. Nahi hota. Arrays **replace** hote hain. (Fix: `!reference` — Section 1.3.)

### Multiple parents & ordering

```yaml
.build-base:
  image: python:3.12
  before_script: [echo "base before"]
  tags: [docker]

.python-base:
  variables:
    PIP_CACHE_DIR: "$CI_PROJECT_DIR/.cache/pip"
  cache:
    key: [requirements.txt]
    paths: [.cache/pip]

python_build:
  extends: [.build-base, .python-base]   # array of parents
  script: [pip install -r requirements.txt]
```

**Ordering rules:**

1. **Parents ki list me BAAD wala parent PEHLE wale ko override karta hai** (same key conflict pe).
2. **Job ke apne keys hamesha sab parents ko override** karte hain — job > last parent > earlier parent.
3. Parents khud extend kar sakte hain (**multi-level inheritance** — max **11 levels**, docs advise **≤3**; cyclic `extends` → pipeline creation fail with cyclic dependency error).

**Double inheritance surprise:** jab parent-A aur parent-B dono me `rules:` hai aur child dono ko extend karta hai — child ko **sirf parent-B ke rules milte hain** (last parent wins, array replace). Log expect karte hain "dono templates ke rules merge ho gaye". **Kabhi nahi hota.** Rules ka union banana ho to `!reference` se manually compose karo ya dono parents me ek hi rules set rakho.

### `.hidden` / dot-prefixed jobs

```yaml
.maven-base:
  image: maven:3.9-eclipse-temurin-21
  variables:
    MAVEN_OPTS: "-Dmaven.repo.local=$CI_PROJECT_DIR/.m2/repository"
  before_script:
    - mvn --version
  # Dot-prefix = GitLab ise PIPELINE ME ADD NAHI KARTA.
  # Ye sirf ek template/anchor hai — no ci_builds row, no runner pickup.
```

- Dot-prefixed jobs pipeline me **kabhi nahi chalte** — pure reusable definitions.
- **Dot-prefix hi ekmatra hidden mechanism hai** — GitLab CI me koi `hidden:` / `template:` job keyword **nahi** hai. Dot-prefix har GitLab version me universally kaam karta hai; readability hamesha acchi hoti hai.
- **Convention:** templates repo me har reusable job dot-prefix se shuru karo (`.`) — warna consumer ki pipeline me accidental "khaali template job" dikhne lagega.

---

## 1.3 YAML Anchors vs `extends` vs `!reference` — Kab Kaunsa

| Aspect | YAML anchors (`&` / `*`) | `extends` | `!reference [job, key]` |
|---|---|---|---|
| Kya hai | **YAML language feature** — same file me node reuse | **GitLab keyword** — job inheritance + deep merge | **GitLab custom YAML tag** — kisi bhi job ki kisi key ka fragment copy |
| Scope | **Sirf usi file me** (anchors `include:` ki files me travel NAHI karte!) | Cross-file (extends parent include se aa sakta hai) | Cross-file (referenced job include se aa sakta hai) |
| Merge semantics | Literal node copy — koi merge nahi | Deep merge (hash), array replace | Poora fragment as-is inject (array me append jaisa effect mil jaata hai) |
| Readability | Chhoti files me fine | Sabse common, sabse readable | Thoda verbose, but **sirf way hai "append instead of replace" ka** |
| Limitations | include boundaries cross nahi kar sakta; alias har jagah valid nahi (e.g. `include:` ke andar anchors nahi) | Rules/scripts replace ho jaate hain | `include:`, `image:`, `services:` ke andar **use nahi kar sakte**; referenced job must exist (validate ho pipeline-creation pe) |
| Best for | Ek file ke andar chhote repeats | Template inheritance (default choice) | Fragment composition: parent script + extra steps, rules union |

**Decision tree (interview me ye bolo):**

```
Kya same file me repeat hai aur koi merge logic nahi chahiye? ──▶ YAML anchor
Kya ek job doosre job ka "base + overrides" hai?              ──▶ extends
Kya parent ka array (script/rules) RAKHNA hai aur kuch ADD    ──▶ !reference
    karna hai (append jaisa behaviour)?                          (ya extends +
                                                                  full rewrite)
```

### `!reference` exact behaviour

```yaml
# templates/test-base.yml (platform/ci-templates me)
.test-base:
  script:
    - echo "setup venv"
    - pip install -r requirements.txt -r requirements-dev.txt
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'

# consumer billing-api
pytest:
  extends: .test-base                      # inheritance: image, variables inherit
  script:
    - !reference [.test-base, script]      # ★ parent ka poora script array YAHIN paste
    - pytest --junitxml=report.xml tests/  # ★ phir extra steps APPEND ho gaye
  rules:
    - !reference [.test-base, rules]       # parent rules + neeche wala extra rule
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
```

- `!reference` **copy-by-value** hai — inject hua fragment pipeline-creation pe resolve hota hai, live link nahi banta.
- Reference **dot-prefixed job** ko kar sakte ho (common) ya kisi bhi real job ko.
- Nested `!reference` allowed hai — `script`/`before_script`/`after_script` me **10 levels** tak nest ho sakta hai; practical **2–3 levels** rakho warna debugging nightmare.

**Combined pattern (production-grade):** `extends:` for hashes/variables + `!reference` for script/rules arrays = append-where-needed, inherit-where-possible.

---

## 1.4 Merge Semantics Deep-Dive: Top-level Keys, `default:`, aur `rules` Interaction

### Top-level keys (includes vs main file) — Day 2 recall + precision

- `include:` ki files ka content **listed order me** merge hota hai, **main `.gitlab-ci.yml` sabse last** → main file ke top-level keys included content **override** karte hain.
- Include-merge top-level pe **key-level replace** hai (poora top-level block ya template ka ya main ka — main jeet-ta hai, per-key nahi). Lekin **job execution pe** `default:` aur job-level settings ka GitLab ka apna merge rule chalta hai: **job-level har `default:` key ko per-key override karta hai.** To agar template me `default: {image: X, tags: [docker]}` hai aur consumer ka `default: {image: Y}` — consumer ka poora `default:` block template wale ko **replace** karega (include-merge, key-level), matlab template ka **tags bhi gaya**. Isliye templates me `default:` kam se kam use karo, har template job me explicit keys rakho.

### `rules` interaction: parent template vs child job

**Rule (memorize):** `rules` ek **array** hai → child ke `rules` parent ke `rules` ko **poora replace** karte hain. Append kabhi nahi. Iske 3 concrete before/after examples:

---

**Example 1 — The surprise (replacement):**

```yaml
# BEFORE: template
.scan-base:
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
      when: on_success

trivy_scan:
  extends: .scan-base
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'   # sirf main
```

```yaml
# AFTER (effective config) — MR rule GAYA, sirf main rule bacha:
trivy_scan:
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
# Effect: MR pipelines me scan kabhi nahi chalega — consumer ko laga tha dono honge.
```

---

**Example 2 — The fix (rules union via `!reference`):**

```yaml
# AFTER (fixed consumer):
trivy_scan:
  extends: .scan-base
  rules:
    - !reference [.scan-base, rules]       # MR rule wapas aa gaya
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
    - when: never
# Effective: MR me bhi chalega, main pe bhi — true union.
```

---

**Example 3 — `default:` vs job-level override (per-key, unlike include merge):**

```yaml
# Template file me:
default:
  image: python:3.12-slim
  tags: [docker]
  interruptible: true

# Consumer main file:
default:
  image: maven:3.9-eclipse-temurin-21     # consumer ka poora default block
                                          # template ke default ko REPLACE karta hai
maven_build:
  script: [mvn package]
  tags: [docker-big]                       # job-level per-key override — default ke tags ko
                                           # SIRF is job ke liye replace karta hai
```

**Three-layer takeaway:**

| Layer | Merge granularity |
|---|---|
| `include` (file level) | Top-level key **replace** (main file last) |
| `extends` (job level) | **Deep merge**: hashes per-key, arrays replace |
| `default:` → job (execution level) | **Per-key override** — job jo bhi set kare wo default ki us key ko jeet-ta hai |

---

## 1.5 Components & CI/CD Catalog (GA in GitLab 17.0)

### Kya hai?

**CI/CD Catalog** = GitLab ke andar ek "template marketplace" jisme projects apne reusable pipelines ko **components** ke roop me publish karte hain. Component = ek special-structured project jisme `spec:` (inputs) hota hai:

```yaml
# platform/ci-templates/templates/kaniko.yml — component form me
spec:
  inputs:
    dockerfile:
      default: 'Dockerfile'
    cache_repo:
      default: '$CI_REGISTRY_IMAGE/cache'
---
kaniko_build:
  image:
    name: gcr.io/kaniko-project/executor:v1.23.2-debug   # ★ pinned — :latest/:debug kabhi nahi
    entrypoint: [""]
  script:
    - /kaniko/executor --context "$CI_PROJECT_DIR"
        --dockerfile "$[[ inputs.dockerfile ]]"
        --destination "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA"
        --cache=true --cache-repo "$[[ inputs.cache_repo ]]"
```

Consumer side:

```yaml
include:
  - component: $CI_SERVER_FQDN/platform/ci-templates/kaniko@1.2.0
    inputs:
      dockerfile: 'docker/Dockerfile.prod'
```

### `include: component:` vs `include: project:`

| Aspect | `include: project:` | `include: component:` |
|---|---|---|
| Structure | Koi bhi `.yml` file include | Component project (`spec:` + `---` separation, inputs) |
| Parameterization | Manually variables se | **First-class `inputs`** (`$[[ inputs.x ]]`) — validated (type/regex/options/default) |
| Discovery | Docs/README me manual | **Catalog UI** me searchable |
| Version pinning | `ref:` (tag/branch) | `@<version>` (semver component version) |
| Maturity | Universal, sab versions | **GA in GitLab 17.0** (May 2024 — GitLab.com + self-managed; inputs GA 17.0, tier: Free/Premium/Ultimate) |
| Self-managed catalog | N/A | **Empty, org-scoped** — tum khud apne components publish karte ho; gitlab.com ke components ko mirror karke import karna padta hai |
| Tumhare stack ke liye | **Abhi ka stable choice** | Migration target jab tumhari CE instance 17.0+ ho aur components verified hon |

**CE reality check:** catalog/components/inputs **tier-wise Free me bhi available hain (inputs docs)**, lekin **version 17.0+ chahiye** aur **self-managed catalog empty hota hai** — ye gitlab.com jaisa ready-made marketplace nahi, tumhara apna org catalog hai. Purane 16.x instances pe ye stable nahi hai. **Practical strategy:** templates abhi `include: project:` + `ref: tag` pe chalao; file/job structure inputs-friendly rakho (defaults in template `variables:`) taaki 17.x upgrade + catalog publish **mechanical** ho jaaye. Components ko pilot sirf ek consumer pe karke adopt karo.

**Include limits:** ek pipeline me total/nested includes ki default hard limit **150** hai (GitLab 15.10+; 14.9–15.9 me 100 thi). Self-managed 16.0+ me **Admin → Settings → CI/CD → "CI/CD limits" → Maximum includes** se badha sakte ho. Mega-templates me nested chains limit tod sakti hain — chain depth **2–3** se zyada mat rakho.

---

### ✅ Topic 1 — Key Takeaways

- `include` = file composition; `extends` = job inheritance (deep merge); `!reference` = fragment injection (sirf rasta "array append" ka).
- extends: **hashes deep-merge, arrays REPLACE**; multiple parents me **last parent wins**; job apne keys hamesha sab ko override; max **11 levels**, docs advise ≤3; cyclic extends = pipeline creation error.
- Dot-prefix (`.`) hi ekmatra hidden mechanism hai — templates ka standard; koi `hidden:` keyword nahi.
- Anchors include boundaries cross **nahi** karte; `!reference` cross karta hai but `include/image/services` me invalid.
- `rules` parent template me ho ya child me — child ke rules **hamesha replace**, union sirf `!reference` se.
- Three merge layers: include = key-replace (main last), extends = deep-merge, default→job = per-key override.
- Components/catalog = inputs + marketplace, **GA 17.0**; self-managed catalog org-scoped & empty; `include: project:` + tag pin abhi ka stable pattern; pilot after upgrade.

### ❓ Topic 1 — Interview Questions

1. `extends` me child ka `script` parent ke script ke saath merge hota hai ya replace? Exact semantics batao.
2. Multiple `extends` parents me ordering kaise hoti hai? Double inheritance ka surprise kya hai?
3. YAML anchors kyun `include:` se aayi file me kaam nahi karte?
4. `!reference` kya nahi kar sakta (3 restrictions)?
5. Template me `rules` hai, consumer ne apne `rules` likhe — effective rules kya honge? Union kaise banega?
6. `default:` include-merge me kaise behave karta hai vs job-level override?
7. Components vs `include: project:` — inputs kya solve karte hain? CE pe kya use kar sakte ho (version + catalog nuance)?

---

<a id="topic-2"></a>
# TOPIC 2: Pipeline Orchestration & Speed — `needs`, DAG, Child Pipelines, `parallel`

---

## 2.1 `needs:` & DAG Mechanics

### Default model vs DAG model

```
STAGE MODEL (default):                 DAG MODEL (needs:):

stages: build → test → scan → deploy   har job ka apna dependency graph
                                       build ──┬──▶ unit_test ──┬──▶ deploy
Har stage ke SAARE jobs               │        └──▶ sonar ─────┤
finish hone chahiye                    └──▶ trivy ──────────────┘ (image ready hote hi)
next stage start hone se pehle.        jobs jaise hi dependencies poori,
Slow job = sabko block.                start — stage boundaries irrelevant.
```

```yaml
build_image:            # Kaniko (Day 2 job recall)
  stage: build
  script: [...kaniko push...]

unit_tests:
  stage: test
  needs: ["build_image"]          # is job ko build ke ARTIFACTS bhi milte hain (default!)

trivy_scan:
  stage: scan
  needs:
    - job: build_image
      artifacts: false            # ★ image scan ko sirf "build DONE" chahiye, artifact nahi
      # (Kaniko image registry pe push kar deta hai — jar artifact download karne ka
      #  point nahi. Artifacts: false = faster job start, less storage transfer)

deploy_dev:
  stage: deploy
  needs:
    - job: unit_tests
      artifacts: true             # junit report artifact chahiye (default true)
    - job: trivy_scan
      artifacts: false
    - job: sonar_scan
      optional: true              # ★ ye job rules ki wajah se exist na bhi kare to bhi OK
```

### `needs:` semantics — precise table

| Form | Matlab |
|---|---|
| `needs: []` | **Koi dependency nahi** — pipeline start hote hi turant start; artifacts bhi **nahi** milte (empty array = zero artifacts). Fastest path for independent jobs (lint, gitleaks) |
| `needs: ["job_name"]` | Dependency + **poore artifacts** download (default) |
| `needs: [{job: x, artifacts: false}]` | Sirf "x finish ho" condition, artifact transfer skip |
| `needs: [{job: x, artifacts: [path/to/file]}]` | **Selective artifact** download (sirf specific file) — bade artifacts me huge win |
| `needs: [{job: x, optional: true}]` | x rules ki wajah se pipeline me hai hi nahi (skipped/excluded) to bhi job chalega. **Without optional:** "x not in any previous stage" type error → pipeline create hi nahi hota |
| `needs: [{job: x, parallel: [1, 3]}]` | Fan-in: sirf specific matrix indices ke artifacts (2.4 me detail) |

**Hard limits:** per-job `needs:` limit (~50, version-dependent) aur DAG me **cycle** banana = pipeline creation fail with cyclic dependency error (lint API ye bhi pakad leta hai — Day 2 lab me use karenge).

**DAG + stages coexistence:** Stages ab bhi exist karte hain (jobs ko organize karne ke liye), but `needs:` stage boundaries **bypass** karta hai. Ye **allowed** hai ki needs wala job *aage* ke stage me ho — DAG hi scheduling decide karta hai. **Lekin:** agar job me `needs:` hai hi nahi, to default stage-order behavior (sab previous stages finish) apply hota hai — mixed DAG pipelines me yehi inconsistency bugs laata hai. **Team rule banao:** ya to har job me explicit `needs:`, ya kisi me nahi.

---

## 2.2 Designing Lint→Test→Build→Scan→Deploy DAG (tumhare stack ke liye)

```
                                (pipeline start)
        ┌──────────────┬───────────────┬────────────────┐
        ▼              ▼               ▼                ▼
   gitleaks       lint_python      lint_maven      unit_tests_py   unit_tests_mvn
   (needs: [])    (needs: [])      (needs: [])     (needs: [])     (needs: [])
   FAIL-FAST:     ▲ secrets mile to turant red, build bhi nahi shuru hote
   secret gate
        │              │               │                │               │
        └──────────────┴───────┬───────┴────────────────┴───────┬───────┘
                               ▼                                ▼
                        sonar_scan (needs: unit tests —         kaniko_build
                        junit + coverage artifacts)             (needs: [])
                               │                                │  registry pe image
                               │                                ▼
                               │                         trivy_scan
                               │                         (needs: build, artifacts: false)
                               │                                │
                               └───────────┬────────────────────┘
                                           ▼ (sab green + no critical vulns)
                                   kubescape_manifest_scan   ← deploy se PEHLE, configs pe
                                           │
                                           ▼
                                   deploy_dev  (manual prod gate — Day 2 CE pattern)
                                           │
                                           ▼
                                   zap_baseline_scan (needs: deploy_dev, running app ke against)
```

**Fail-fast principle:** gitleaks `needs: []` + stage `.pre` me — push karte hi 10 second me secret gate result. Trivy **post-build** (image ke against hi scan hota hai). Kubescape **pre-deploy** (manifests/kind configs scan). ZAP **post-deploy** (live target chahiye). Falco **CI me nahi** — runtime/cluster-side hai (kind clusters me DaemonSet; CI se iska koi DAG relationship nahi).

### `allow_failure` — report-only vs hard gate (correct orchestration)

```yaml
gitleaks_gate:
  stage: .pre
  needs: []
  script: [gitleaks detect --report-path gitleaks.json --redact]
  allow_failure: false          # ★ HARD GATE — secret mila to pipeline RED, aage kuch nahi

trivy_scan:
  stage: scan
  needs: [{job: build_image, artifacts: false}]
  script: [trivy image --format json --output trivy.json $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA]
  allow_failure: true           # REPORT-ONLY pehle 2 mahine — baselines banao
  artifacts:
    when: always
    reports:
      container_scanning: trivy.json
```

**Policy matrix (DevSecOps rollout ka standard playbook):**

| Scanner | Rollout phase 1 | Phase 2 (baseline ready) | Kabhi bhi gate |
|---|---|---|---|
| Gitleaks | **Hard gate** (day 1) | Hard gate | — |
| Trivy (HIGH/CRITICAL) | `allow_failure: true` | `allow_failure: false` + severity filter | Sab trivy findings pe gate mat karo — **noise kill karta hai trust ko** |
| SonarQube | Report-only (quality gate dashboard) | Quality gate passing condition | Legacy debt pe gate = team pipeline se naraz |
| Kubescape | Report-only | Gate on critical control failures | — |
| ZAP baseline | Report-only | Gate on high findings | Baseline scans me false positives common |

**`allow_failure: true` + exit codes ka nuance:** failed-with-allow-failure job **green dikhta hai** but GitLab "warning" icon deta hai; **uske downstream needs wale jobs phir bhi chalte hain**. Agar chahiye ki downstream manual decide kare, to `when: manual` on downstream ya needs job status use karo.

---

## 2.3 Child/Parent Pipelines (`trigger:`)

### Types

```
1. CHILD (same project):                 2. MULTI-PROJECT (cross project):

staging_pipeline:                        trigger_downstream:
  trigger:                                 trigger:
    include:                                 project: platform/infra-deploy
      - local: 'ci/deploy.yml'               branch: main
    strategy: depend                       # target project ke Settings →
                                           # Pipeline trigger tokens (glptt-...)
```

- **Child pipeline:** same ref ke doosri config file se **poori nayi pipeline** banti hai (apni `ci_pipelines` row, apne stages). Parent ka **bridge job** usse trigger karta hai.
- **`strategy: depend`:** parent **wait** karta hai child finish hone tak; child fail → parent bridge job fail. Bina strategy ke parent fire-and-forget.
- **`CI_PIPELINE_SOURCE = parent_pipeline`** child jobs me set hota hai — child ke `workflow:rules` me ise handle karna zaroori (warna child pipeline khud skip ho jaati hai!):
  ```yaml
  # ci/deploy.yml (child file) ke andar:
  workflow:
    rules:
      - if: '$CI_PIPELINE_SOURCE == "parent_pipeline"'   # ★ warna child kabhi nahi chalega
  ```
- **Trigger tokens:** multi-project triggers ko target project me **token** (`glptt-...`) chahiye — ye CI variable me protected rakho (Day 2 variable precedence recall). Job-token allowlist bhi relevant (Day 2 Topic 2.6).

### Artifact passing child → parent

```yaml
# Parent pipeline me:
deploy_stage:
  stage: deploy
  needs:
    - job: build_image            # same pipeline ka job
    - {job: staging_pipeline, artifacts: true}   # bridge/child se artifacts
  script: [./deploy.sh]
```

Child ke jobs ke artifacts **needs ke through** parent pipeline ke jobs tak aa sakte hain (same-ref hierarchy me GitLab support karta hai). Practical pattern: child me built manifests/image digest report banao, parent deploy job digest use kare (Build Once + digest pinning — Day 2 registry promotion recall).

### Child pipelines ka real use case (tumhare stack)

- **Monorepo / multi-app group:** har app ka apna `ci/pipeline.yml`, root `.gitlab-ci.yml` `rules: changes:` se decide kare kaunse child pipelines trigger hon. Kind clusters deploy jobs ko **child pipeline** me isolate karna bhi common hai — parent me sirf "deploy pipeline ran ok" dikhta hai, complexity chhupi rehti hai.
- **Scheduled nightly full-scan** as child pipeline (ZAP + Kubescape full mode) — daily PR pipeline chhota rehta hai.

---

## 2.4 `parallel:matrix` — Test Fan-Out

```yaml
python_tests:
  stage: test
  image: python:${PYTHON_VERSION}      # matrix variable image me bhi!
  parallel:
    matrix:
      - PYTHON_VERSION: ["3.11", "3.12", "3.13"]
        TEST_SUITE: ["unit", "integration"]
  script:
    - pytest tests/$TEST_SUITE --junitxml=report-$CI_NODE_INDEX.xml
  artifacts:
    when: always
    reports:
      junit: report-*.xml

maven_tests:
  stage: test
  image: maven:3.9-eclipse-temurin-${JAVA_VERSION}
  parallel:
    matrix:
      - JAVA_VERSION: ["17", "21"]
  script:
    - mvn -B test
```

- Har matrix combo = **alag job instance** (alag `ci_builds` row, `CI_NODE_INDEX`/`CI_NODE_TOTAL` env).
- **Limits:** max parallel/matrix combos ki version-specific hard limit hai (config validation pakad legi) — 3×2 = 6 jobs theek, 50 combos = runner `concurrent` saturation (Day 1 `concurrent=4` recall!) — **fan-out ko apni runner capacity se match karo**, warna queue me sab atak jaata hai.
- **Cache interaction (crucial):** matrix jobs **same cache key share** karenge jab tak matrix var key me nahi hai → cache thrash (ek 3.11 ka pip cache 3.13 pe invalid parts...). Fix:

```yaml
  cache:
    key:
      files: [requirements.txt]
      prefix: "$PYTHON_VERSION"        # ★ matrix var cache key me — per-version cache
    paths: [.cache/pip]
```

---

## 2.5 `workflow:rules` Inheritance & Include Order Trap

**Day 2 rule recall:** include merge me **main file last**, top-level keys replace. `workflow:` bhi top-level key hai → **consumer ki `workflow:` template ki `workflow:` ko poora replace karti hai.**

```yaml
# TEMPLATE me (platform/ci-templates/templates/base.yml):
workflow:
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'

# CONSUMER me (billing-api/.gitlab-ci.yml):
include:
  - project: 'platform/ci-templates'
    ref: v1.4.0
    file: '/templates/base.yml'
workflow:                # consumer ne apni workflow likhi (tag pipelines ke liye)
  rules:
    - if: '$CI_COMMIT_TAG =~ /^v/'
```

**Result:** consumer ki pipeline me **template ki workflow GONE** — sirf tag rule bacha. Template jo duplicate-pipeline protection de raha tha, wo silently hat gaya. Ye "kyun mere feature branch pe duplicate pipelines aa gaye" ka classic root cause hai.

**Anti-patterns & fixes:**

| Anti-pattern | Fix |
|---|---|
| Template me `workflow:` define + consumer bhi define | **Templates me `workflow:` kabhi mat rakho** — ye consumer ki responsibility hai. Template sirf jobs de |
| Consumer `workflow:` hata ke template pe rely | Consumer me **explicit workflow** — templates change pe pipeline shape stable rahe |
| Child pipeline file me workflow nahi | Child files me `CI_PIPELINE_SOURCE == "parent_pipeline"` rule **zaroori** (2.3) |
| `workflow` + `rules` ke alag alag patterns har template me | Ek documented standard — repo me `ci/PIPELINE_CONTRACT.md` |

---

### ✅ Topic 2 — Key Takeaways

- `needs:` scheduling ko **stage order se DAG pe** shift karta hai; `needs: []` = instant start + zero artifacts.
- `artifacts: false` (sirf completion condition), selective artifacts (`artifacts: [path]`), `optional: true` (rules-conditional dependencies) — DAG speed toolkit.
- Gitleaks `needs: []` fail-fast gate; Trivy post-build (image), Kubescape pre-deploy (configs), ZAP post-deploy, Falco runtime-only.
- Scanner rollout: pehle `allow_failure: true` (report-only) → baseline → hard gate. Findings noise se trust mar jaata hai.
- Child pipelines: `strategy: depend`, child files me **`parent_pipeline` workflow rule mandatory**, multi-project ke liye `glptt-` trigger tokens + allowlist.
- `parallel:matrix` fan-out ko runner `concurrent` se match karo; **matrix var cache key me daalo** warna thrash.
- `workflow:` consumer file ki **template ki workflow replace** karti hai — templates me workflow kabhi nahi.

### ❓ Topic 2 — Interview Questions

1. `needs: []` aur koi `needs:` na hona — farak kya hai? Artifacts kaise behave karte hain?
2. Ek DAG design karo jisme gitleaks, kaniko, trivy, deploy sab optimally placed hon — kyun aisi placement?
3. `optional: true` kab zaroori hota hai? Bina iske kya error aata hai?
4. Child pipeline ke jobs me `CI_PIPELINE_SOURCE` kya hota hai aur workflow rules me kyu handle karna padta hai?
5. Child se parent artifacts kaise pass karte ho?
6. `parallel:matrix` me cache thrash kaise hota hai, fix kya hai?
7. Scanner ko hard gate kab banate ho aur kab report-only? Rollout strategy batao.
8. Template ki `workflow:rules` consumer me kyun gayab ho jaati hai? Iska production impact kya hoga?

---

<a id="topic-3"></a>
# TOPIC 3: Designing the Central CI Templates Repo (the Real Platform Pattern)

---

## 3.1 Repo Anatomy — `platform/ci-templates`

```
platform/ci-templates/
├── templates/
│   ├── base.yml                ← common default job config (NO workflow! Topic 2.5)
│   ├── build-python.yml        ← .python-build-base (.hidden), pip caching pattern
│   ├── build-maven.yml         ← .maven-build-base (.hidden), ~/.m2 in project dir
│   ├── kaniko-push.yml         ← .kaniko-build (image build + push + digest report)
│   ├── gitleaks.yml            ← gitleaks_gate (needs: [], hard gate)
│   ├── sonarqube.yml           ← sonar_scan (needs: unit tests artifacts)
│   ├── trivy.yml               ← trivy_scan (needs: build, artifacts: false)
│   ├── kubescape.yml           ← kubescape_scan (needs: [], manifests/configs)
│   ├── zap.yml                 ← zap_baseline (needs: deploy, report-only default)
│   └── deploy-kind.yml         ← .deploy-base (k8s manifests apply, digest input)
├── fixtures/                   ← template TESTING ke liye mini projects (3.2)
│   ├── fixture-python/
│   │   ├── .gitlab-ci.yml      ← includes templates, dummy FastAPI app
│   │   └── requirements.txt
│   └── fixture-maven/
│       ├── .gitlab-ci.yml
│       └── pom.xml
├── .gitlab-ci.yml              ← templates repo KHUD ka pipeline (3.2)
├── CODEOWNERS
└── docs/
    └── PIPELINE_CONTRACT.md    ← variables contract, job names, semver policy
```

**Design rules built into this layout:**

- Har template file **ek domain** handle karti hai (build / scan / deploy) — kabhi bhi "mega.yml" nahi (3.5).
- Reusable jobs **dot-prefixed** (`.kaniko-build`) jab consumer ko extends/!reference karna hai; **ready-to-run jobs** (gitleaks_gate) jab template khud job define kare. Dono patterns ko docs me clearly alag rakho.
- **Job names = API contract.** Consumer ke `needs:` templates ke job names pe dependent hain — isliye **job rename = breaking change** (3.4).

### Templates repo ka apna `.gitlab-ci.yml` (dogfooding)

```yaml
# .gitlab-ci.yml (templates repo khud) — templates ko test karta hai
workflow:
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'

default:
  tags: [docker]

lint_templates:
  stage: .pre
  image: python:3.12-slim
  script:
    - pip install yamllint
    - yamllint -d relaxed templates/ fixtures/     # YAML hygiene
    - python3 scripts/check_hidden_prefix.py        # custom: reusable jobs dot-prefixed?
    - python3 scripts/check_no_workflow.py          # custom: kisi template me workflow: nahi

# ★ Fixture jobs: ACTUAL templates include karke ek dummy app pe run karte hain
test_fixture_python:
  trigger:
    include: fixtures/fixture-python/.gitlab-ci.yml   # child pipeline (Topic 2.3)
    strategy: depend                                   # fixture red → templates repo red

test_fixture_maven:
  trigger:
    include: fixtures/fixture-maven/.gitlab-ci.yml
    strategy: depend
```

**Dogfooding logic:** template change → fixture child pipeline chalti hai → templates ka **merge request khud prove** karta hai ki templates kaam kar rahe hain. Yehi "testing templates before rollout" ka core hai.

### CODEOWNERS (templates repo me mandatory)

```
# CODEOWNERS — har template change platform team se review hoga
/templates/            @platform/ci-core
/CODEOWNERS            @platform/ci-core
/docs/                 @platform/ci-core
/fixtures/             @platform/ci-core
```

- Templates repo = **product** hai. Isme koi bhi "chhota sa tweak" bhi 20 projects ki pipelines badal sakta hai (blast radius — 3.4). CODEOWNERS + protected `main` (Day 2 pattern) + **"Pipelines must succeed"** = CE-compliant change control.
- Consumers ka CODEOWNERS alag — app teams apne `.gitlab-ci.yml` ki owners.

---

## 3.2 Testing Templates Before Rollout & Semantic Release

### Testing layers (cheap → expensive)

| Layer | Tool | Kya pakadta hai |
|---|---|---|
| 1. Static lint | `yamllint` + custom checks | YAML syntax, naming conventions, forbidden keys (`workflow:` in templates) |
| 2. **CI Lint API** | `POST /projects/:id/ci/lint` | GitLab keyword validity, include resolution, `needs` DAG validity (Day 2 recall) |
| 3. **Fixture child pipelines** | `trigger: include: fixtures/...` | End-to-end: template actually chalti hai dummy app pe |
| 4. Staged rollout | 1 pilot consumer project | Real app, real registry, real runner — phir group-wide |

**CI Lint API scripted use (pre-merge check):**

```bash
# templates repo ke MR pipeline me — har template file lint hoti hai
for f in templates/*.yml fixtures/*/.gitlab-ci.yml; do
  RESP=$(curl -s --header "PRIVATE-TOKEN: $GITLAB_TOKEN" \
    --data-urlencode "content@${f}" \
    --data-urlencode "include_jobs=false" \
    "https://gitlab.example.com/api/v4/projects/${CI_PROJECT_ID}/ci/lint")
  echo "$RESP" | grep -q '"status":"valid"' || { echo "INVALID: $f"; echo "$RESP"; exit 1; }
done
```

### Semantic release of templates

```
v1.0.0 ──▶ v1.1.0 (new optional template, additive) ──▶ v2.0.0 (breaking: job rename)
   ▲                                                            │
   └── annotated tags (Day 1 recall: tag = pipeline trigger +    │
       immutable pin)                                           ▼
                                                    migration MR campaign (3.4)
```

- **Release = annotated tag** `v1.1.0` + release notes (kya naya, kya deprecated, migration steps).
- Consumer pin: `include: project: platform/ci-templates, ref: v1.1.0, file: ...` — **`ref: main` NEVER** (3.5).
- **Staged rollout:** tag release ke baad pehle 1-2 pilot projects `vNext` pe le aao (ya pilot branch/tag `v2.0.0-rc1`), ek din observe karo, phir group-wide MR campaign.

---

## 3.3 Consumer Ergonomics — The ~20-Line Consumer File

```yaml
# billing-api/.gitlab-ci.yml — poora file, kuch aur nahi chahiye
include:
  - project: 'platform/ci-templates'
    ref: v1.4.0                        # ★ semver pin, NEVER main
    file:
      - '/templates/gitleaks.yml'      # gitleaks_gate (hard gate, needs: [])
      - '/templates/build-python.yml'  # .python-build-base
      - '/templates/kaniko-push.yml'   # .kaniko-build
      - '/templates/trivy.yml'         # trivy_scan
      - '/templates/deploy-kind.yml'   # .deploy-base
  - local: '/ci/pipeline.yml'          # consumer-specific overrides (agar zaroorat)

workflow:
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'

variables:                             # ★ REQUIRED CONTRACT — values app-specific
  APP_NAME: "billing-api"
  DEPLOY_NAMESPACE: "billing-dev"
  SONAR_PROJECT_KEY: "platform_apps_billing-api"    # sirf agar sonar include kiya
  PYTHON_VERSION: "3.12"               # template default override (optional)

python_build:
  extends: .python-build-base

kaniko_build:
  extends: .kaniko-build

deploy_dev:
  extends: .deploy-base
  environment:
    name: dev
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
```

### Variables contract (PIPELINE_CONTRACT.md se)

| Variable | Required? | Default (template me) | Kab override |
|---|---|---|---|
| `APP_NAME` | ✅ always | — | Har app |
| `DEPLOY_NAMESPACE` | ✅ deploy include karne pe | — | Per environment |
| `SONAR_PROJECT_KEY` | Sirf sonar include pe | — | Har app (SonarQube project) |
| `PYTHON_VERSION` / `JAVA_VERSION` | Optional | `3.12` / `21` | Version matrix needs |
| `TRIVY_SEVERITIES` | Optional | `CRITICAL,HIGH` | Phase-1 report-only tuning |
| `KANIKO_CACHE_REPO` | Optional | `$CI_REGISTRY_IMAGE/cache` | Rarely |

**Design principle (templates me defaults hona hi ergonomics hai):**

```yaml
# templates/trivy.yml me:
.trivy-base:
  variables:              # extends deep-merge: consumer isko override kar sakta hai
    TRIVY_SEVERITIES: "CRITICAL,HIGH"   # sensible default — consumer optional override
```

- Template `variables:` me **defaults** rakho (hash deep-merge se consumer override kar sake — Topic 1.2).
- **Secrets kabhi templates me nahi** — secrets sirf group/project CI/CD variables ya (future) Vault (Day 2 secret placement recall). Template repo **bina secrets ke public-within-group** rehna chahiye.

---

## 3.4 Versioning & Migration — v1 → v2 Without Breaking 10 Projects

### The migration playbook

```
1. v2 branch me develop karo → fixture child pipelines green → v2.0.0-rc1 tag
2. Pilot: 1-2 dev projects rc1 pe (unke MRs se real feedback)
3. v2.0.0 annotated tag + CHANGELOG (breaking changes list + copy-paste diffs)
4. MR CAMPAIGN: sab consumers me ek-ek line change:
     ref: v1.4.0  →  ref: v2.0.0
   (gitlab API se bulk MR bana sakte ho — ya simple bash + project-list script)
5. v1.4.0 ko 1 release cycle tak ZINDA rakho (rollback path) → phir deprecate notice
6. Consumers migrate ho jaane ke baad hi v1 tags delete/lock karo (protected tags — Day 1 recall)
```

### Backwards-compatible template evolution rules (API thinking)

| Change | Breaking? | Policy |
|---|---|---|
| **Naya job add karna** | ❌ | Minor version — safe |
| **Naya optional variable (with default)** | ❌ | Minor — safe |
| **Job ka script fix (same behaviour contract)** | ❌ | Patch — safe |
| **Job RENAME** | ✅ | **NEVER silently** — consumers ke `needs:` us naam pe. Naya job add karo, purana deprecated alias rakho 1-2 releases |
| **Required variable add karna** | ✅ | Default ke saath add karo, phir ek release cycle me required banao |
| **Default value change (e.g. TRIVY_SEVERITIES)** | ⚠️ | Minor me ok, CHANGELOG me highlight — consumers ke outputs badal sakte hain |
| **Template file rename/path change** | ✅ | Old path keep + thin re-include file, new path promote |
| **`workflow:` template me add** | ✅ | **Kabhi nahi** — consumer workflow replace ho jaayegi (Topic 2.5) |

**Golden rule:** templates repo ek **library** hai jiska API = job names + variables contract. Semver follow karo, additive evolution, deprecation windows.

---

## 3.5 Anti-Patterns (har ek ka production incident story hota hai)

| Anti-pattern | Kyun fatal | Fix |
|---|---|---|
| **One mega-template file** (500 lines, sab kuch) | Consumer ko sirf gitleaks chahiye tha, poora DAG aaya; merge conflicts; review impossible; cache keys collision | Ek domain = ek file; compose consumers me |
| **Templates requiring >10 variables** | Har consumer copy-paste config — templates ka point hi khatam; onboarding = archaeology | Defaults in templates; contract chhota; inputs/components future me |
| **Secrets in templates** | Template repo = group-wide readable → secret leak; aur git history me hamesha (Day 1 secret recall!) | Secrets sirf CI/CD variables / Vault; templates me sirf **references** (`$VAULT_ADDR`) |
| **`include: remote:`** templates me | Pipeline creation ke waqt **GitLab server** URL fetch karta hai (Day 2 recall) → air-gapped/proxy me poora group red; supply-chain risk | Sab kuch same GitLab instance ke `project:` includes me |
| **`ref: main` on shared templates** | Template push → **instant group-wide blast radius**; ek bad change = 20 projects ki pipelines red; rollback manual | **Semver tag pin** + staged rollout + MR campaign |
| **Template me `workflow:`** | Consumer override silent breakage (Topic 2.5) | Templates me workflow kabhi nahi; contract doc me likho |
| **Template jobs bina dot-prefix** | Consumer pipelines me ghost jobs dikhte hain (empty/skipped), confusion | Dot-prefix for reusable definitions |
| **Unpinned tool images** (`executor:debug`, `:latest`) | Kaniko/Trivy/Gitleaks upgrade silent breakage | Pin exact version; internal mirror prefer karo |

---

### ✅ Topic 3 — Key Takeaways

- Templates repo = **product with an API**: job names + variables contract + semver tags. Har file ek domain, reusable jobs dot-prefixed.
- Testing ladder: yamllint + custom checks → CI Lint API → **fixture child pipelines** (`strategy: depend`) → pilot consumer → group rollout.
- Consumer file ~20 lines: semver-pinned includes + `workflow:rules` + required variables. Defaults templates me, secrets kabhi nahi.
- Migration: vNext tag → pilot → annotated release → **bulk MR campaign** → v1 rollback window. Breaking = rename/required-var/workflow-add — inme se kisi ko bhi silent release mat karo.
- Anti-patterns me sabse common: `ref: main` (blast radius), `remote:` includes (air-gap trap), mega-file, secrets in templates.

### ❓ Topic 3 — Interview Questions

1. Templates repo ki directory structure aur "ek domain ek file" principle justify karo.
2. Templates ko test karne ke 4 layers kya hain? Fixture child pipeline kaise kaam karti hai?
3. Consumer `.gitlab-ci.yml` ka design kya hona chahiye — required variables vs defaults ka boundary kahan?
4. Job rename kyun breaking change hai? Safe migration path kya hai?
5. `ref: main` kyun group-wide incident hai? Blast radius reduce karne ke steps?
6. Templates me `remote:` include kyun nahi karni chahiye (2 alag reasons)?
7. Semver templates me kaise apply hota hai — kya minor me allowed hai jo major nahi?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 3

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **`extends` arrays REPLACE, hashes DEEP-MERGE** | "Script/rules/tags child me likhne pe parent ka poora array replace hota hai; variables me per-key merge. Append chahiye to `!reference` — aur multiple parents me last parent wins." |
| **2** | **Child pipeline ke jobs me `CI_PIPELINE_SOURCE = parent_pipeline`** | "Child config file ki apni `workflow:rules` hoti hai — parent_pipeline rule handle nahi kiya to child pipeline khud skip ho jaati hai, aur lagta hai trigger hi fail hua." |
| **3** | **Consumer `workflow:` template ki `workflow:` replace karti hai** | "Include merge main-file-last hai — consumer workflow template protection ko silently hata deta hai (duplicate pipelines wapas aa jaate hain). Isliye templates me workflow kabhi nahi." |
| **4** | **`needs:` artifacts default ON hain** | "Bina `artifacts: false` ke har needs-edge artifact download karta hai — trivy/image-scan jobs ko sirf completion chahiye hoti hai; selective `artifacts: [path]` se transfer cost cut hota hai." |
| **5** | **Templates me `ref: main` = group-wide blast radius** | "Shared template ka push instant sab consumers ki pipelines badal deta hai — semver tag pin + fixture pipelines + staged rollout + MR campaign = platform team ka change management." |

---

<a id="lab"></a>
# 🧪 30-Minute Lab: `ci/lint` + Pipeline Simulation

**Goal:** Aaj ke concepts haath se feel karo — extend replace vs `!reference`, workflow override, needs DAG validation.

### Part A — Setup (5 min)

1. GitLab pe ek sandbox project banao (`<yourname>/ci-lab`).
2. Is `.gitlab-ci.yml` ko paste karo:

```yaml
workflow:
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'

.base:
  image: alpine:3.19
  before_script: [echo "BASE BEFORE"]
  script:
    - echo "BASE SCRIPT 1"
    - echo "BASE SCRIPT 2"
  variables:
    GREETING: "hello-from-base"
    EXTRA: "base-extra"

job_a:
  extends: .base
  script:
    - echo "CHILD SCRIPT"

job_b:
  extends: .base
  script:
    - !reference [.base, script]
    - echo "CHILD APPENDED"

job_c:
  needs: []                       # DAG bypass demo
  script: [echo "runs instantly"]
```

### Part B — Lint + Simulation (10 min)

3. **Pipeline editor** kholo (Build → Pipeline editor). "Validate" tab pe jaake **simulation** chalao (MR source select karke) — dekho kaunse jobs include hote hain.
4. Lint response me **effective merged config** dekho. Confirm karo:
   - `job_a` ke script me **sirf** "CHILD SCRIPT" (base script replaced!)
   - `job_b` me base ke **dono lines + child line** (reference append)
   - `job_a` ke variables me **dono** `GREETING` aur `EXTRA` (deep merge)
5. Ab `job_a` me `variables: {GREETING: "child-wins"}` add karo → lint → `EXTRA` bhi bacha rahta hai, `GREETING` child ka (deep merge proof).

### Part C — The Workflow Override Trap (7 min)

6. Main file me ek aur `workflow:` block add karo:

```yaml
workflow:
  rules:
    - if: '$CI_COMMIT_TAG'
```

7. Dobara simulate karo — MR source select karke. **Kuch jobs simulate nahi honge** (branch/MR pe workflow sirf tags allow karta hai — template-style rules poore gaye). Yehi Topic 2.5 ka live proof hai. Workflow ko wapas original rules pe lao.

### Part D — DAG Validation (8 min)

8. `job_c` me change karo: `needs: ["job_a", "nonexistent_job"]` → **Validate**. Lint error dekho (needs referencing missing job). Phir `optional: true` add karo:

```yaml
job_c:
  needs:
    - job: job_a
      artifacts: false
    - job: nonexistent_job
      optional: true
  script: [echo "runs instantly"]
```

9. Validate → ab **valid** hai (optional ne bacha liya). Ye production me rules-conditional dependencies ka pattern hai.
10. Bonus: ek cyclic needs banao (`job_a needs: job_c`, `job_c needs: job_a`) → lint cycle error dikhayega. Wapas karo.

**Lab se seekhne wali 3 cheezein:** (1) extends replace vs `!reference` append, (2) variables deep-merge vs workflow top-level replace, (3) lint API DAG + rules validation ka real power — template MRs me ye automated hona chahiye (Topic 3.2).

---

**Commute tip:** Pehla pass — Topic 1 ke merge-semantics tables aur 3 before/after examples; doosra pass — DAG diagram aur security scanner placement; teesra pass — templates repo anatomy + migration playbook; last 15 min — Top 5 Gotchas + lab mental walkthrough. All the best! 🎧
