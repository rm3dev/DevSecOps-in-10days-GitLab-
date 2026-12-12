# 📘 Day 3 Reading — Modular Pipelines, DAG Orchestration & Central CI Templates

> **Reusable CI architecture • Pipeline orchestration • Central template platform** for self-hosted GitLab CE + Kaniko + kind + DevSecOps stack. Citations-free, CE-safe, internally consistent (errata applied).

---

## 📑 Table of Contents

- [TOPIC 1 — Modular & Reusable Pipelines: `include`, `extends`, `!reference`](#topic-1)
- [TOPIC 2 — Pipeline Orchestration & Speed: `needs`, DAG, Child Pipelines, `parallel`](#topic-2)
- [TOPIC 3 — Designing the Central CI Templates Repo](#topic-3)
- [🎯 Top 5 Interview Gotchas for Day 3](#gotchas)
- [🧪 30-Minute Lab Exercise](#lab-exercise)
- [🧠 Day 3 Final Mental Model](#mental-model)

---

**Assumed final decisions (fixed):**

- Self-hosted **GitLab CE**, tuned 16GB VM, built-in Container Registry
- GitLab Runner, Docker executor, custom network `devsecops-net`
- Trunk-Based Development, "Build Once, Promote Anywhere"
- Kaniko + multi-stage Dockerfiles + dependency-first layering + `--cache`
- Central shared templates: `platform/ci-templates`; consumers use `include: project:`
- Apps: Python FastAPI + Java Spring Boot/Maven
- Future: 3 kind clusters: `dev`, `stage`, `prod`
- Security stack: Gitleaks, SonarQube, Trivy, Kubescape, ZAP, Falco
- CE reality: advanced MR approval rules = Premium; CE = protected branches + "Pipelines must succeed" + manual jobs + protected variables

Day 1/Day 2 basics — Git internals, Omnibus, Runner executors, Docker networking, artifacts vs cache, variable precedence — are not repeated. Bas jahan connection banta hai, wahan reference dunga.

---

<a id="topic-1"></a>
# TOPIC 1 — Modular & Reusable Pipelines: `include`, `extends`, `!reference`

## 1.0 GitLab CI config compiler: internally kya hota hai?

Jab tum push karte ho ya MR banate ho, GitLab sirf YAML parse nahi karta. Wo ek **pipeline compilation** process chalata hai.

```text
Raw .gitlab-ci.yml + included files
              │
              ▼
       Include Resolver
   fetch local/project/remote/component files
              │
              ▼
        YAML Parsing
   each file parsed as separate document
              │
              ▼
       Global Merge Phase
 stages, variables, default, workflow, before_script, after_script
              │
              ▼
     extends / !reference Resolution
 hidden templates expanded, fragments injected
              │
              ▼
      Hidden/Template Job Removal
 .hidden jobs not instantiated
              │
              ▼
       Rules + Workflow Evaluation
 which jobs actually enter this pipeline?
              │
              ▼
       Parallel Expansion
 parallel:matrix creates multiple job instances
              │
              ▼
        DAG Validation
 needs graph checked for cycles/missing required jobs
              │
              ▼
     Pipeline + Job Records Created
 Sidekiq/DB layer, then Runner pickup
```

Important architectural point:

> `extends`, `!reference`, `include`, `parallel`, aur `needs` sab **pipeline creation time** pe resolve hote hain.
> Job runtime pe YAML inheritance nahi hoti.
> Isliye debug karte waqt "merged YAML" / pipeline editor / lint API dekhna sabse important skill hai.

---

## 1.1 `include` composition vs `extends` inheritance

Dono reusable pipelines banate hain, lekin unka mental model alag hai.

| Mechanism | Kya karta hai | Best for | Danger |
|---|---|---|---|
| `include:` | Doosre YAML files ko pipeline config mein merge karta hai | Central templates, split monorepo configs, platform standards | Include order aur global keyword conflicts |
| `extends:` | Ek job ki configuration ko dusre job se inherit karta hai | Language/build/deploy base templates | Arrays replace hote hain, append nahi |
| `!reference` | Kisi job ke specific key ko inject karta hai | Script/rules/variables fragments compose karna | Overuse se config hard to read |
| YAML anchors | Pure YAML copy-paste mechanism | Same file mein chhota repetition | Cross-file include ke saath kaam nahi karta, GitLab-aware nahi |

### `include` composition

```yaml
include:
  - project: platform/ci-templates
    ref: v1.4.0
    file:
      - templates/workflow.yml
      - templates/base.yml
      - templates/python.yml
      - templates/kaniko.yml
      - templates/security-gitleaks.yml
      - templates/quality-sonar.yml
      - templates/deploy-kind.yml
```

Yahan consumer ka `.gitlab-ci.yml` sirf composition layer hai. Actual jobs templates mein define hote hain.

Include order matter karta hai:

```text
included files processed in listed order
later included files can override earlier included files
consumer top-level file usually has final authority for conflicting keys
```

Isliye platform team ke liye rule:

> Include order intentional rakho.
> `workflow.yml` first, then base/language/build/security/deploy.
> Consumer overrides last, consumer ke apne jobs ke saath.

---

### `extends` job inheritance

`extends` job-level inheritance hai.

```yaml
.python-base:
  stage: test
  image: python:3.12-slim
  before_script:
    - python -m pip install --upgrade pip
  script:
    - pip install -r requirements.txt
    - pytest -q

python-test:
  extends: .python-base
```

`.python-base` dot-prefixed hai, isliye hidden job hai. Wo directly pipeline mein run nahi hoga. Sirf `python-test` run hoga.

#### Hidden jobs — the portable template primitive

GitLab CE mein reusable jobs ka safest pattern dot-prefixed hidden jobs hain:

```yaml
# Portable hidden template job
.python-base:
  stage: test
  image: python:3.12-slim
  variables:
    PIP_CACHE_DIR: "$CI_PROJECT_DIR/.cache/pip"
  cache:
    key:
      prefix: pip-${CI_JOB_NAME}
      files:
        - requirements.txt
    paths:
      - $CI_PROJECT_DIR/.cache/pip
  script:
    - python -m pip install -r requirements.txt pytest
    - pytest -q

python-test:
  extends: .python-base
```

Explanation:

```text
.python-base = hidden template job
python-test  = visible job jo actual pipeline mein run hoga
```

Job name dot se start hota hai, isliye GitLab usse hidden template job maanta hai. Wo directly pipeline mein instantiate nahi hota. Sirf usse extend karne wala visible job run hoga.

#### Parameterized reuse via CI/CD Component — only if verified

Agar typed inputs aur versioned component-style reuse chahiye, toh CI/CD Components ka model hai:

```yaml
# Component file: spec + jobs
spec:
  inputs:
    python_version:
      type: string
      default: "3.12"
    test_command:
      type: string
      default: "pytest -q"

python-test:
  stage: test
  image: python:$[[ inputs.python_version ]]-slim
  script:
    - python -m pip install -r requirements.txt pytest
    - $[[ inputs.test_command ]]
```

Consumer:

```yaml
include:
  - component: gitlab.example.com/platform/ci-templates/python@1.5.0
    inputs:
      python_version: "3.12"
      test_command: "pytest -q -m 'not slow'"
```

Important caveat:

```text
CE instances pe component support version-dependent ho sakta hai.
Production platform strategy ka primary mechanism abhi bhi:

include: project:
ref: vX.Y.Z
file: templates/....yml

rakhna chahiye.

Components ko pilot karo, day-zero backbone mat banao.
Pehle sandbox project + ci/lint API se verify karo.
```

---

## 1.2 `extends` merge semantics: maps merge, scalars override, arrays replace

Ye sabse important Day 3 concept hai.

GitLab `extends` ka practical merge model:

| Data type | Behavior |
|---|---|
| Scalar values | Child overrides parent |
| Maps/hashes | Deep merge, child keys override parent keys |
| Arrays/lists | Replace, not append |
| `variables:` | Map, merged |
| `script:` | Array, replaced |
| `before_script:` | Array, replaced |
| `after_script:` | Array, replaced |
| `rules:` | Array, replaced |
| `tags:` | Array, replaced |
| `cache.paths:` | Array, replaced |
| `artifacts.paths:` | Array, replaced |
| `parallel.matrix:` | Array, replaced |

### Multiple parents ordering

```yaml
.base:
  image: python:3.12
  tags: [docker]

.test-extras:
  tags: [docker, devsecops-net]
  script:
    - pytest

python-test:
  extends:
    - .base
    - .test-extras
  script:
    - pytest -q
```

Practical rule:

> Job ke apne keys highest precedence rakhte hain.
> Multiple parents mein later parent earlier parent ko override karta hai conflicting scalar/array keys pe.
> Lekin deep merge aur array replacement ko guess mat karo — merged YAML dekho.

Double inheritance surprise tab aata hai jab do parents same array key define karte hain:

```text
parent A tags: [docker, devsecops-net]
parent B tags: [docker]
child extends: [A, B]

resolved tags may become [docker]
not [docker, devsecops-net]
```

Kyunki arrays append nahi hote.

---

## 1.3 YAML anchors vs `extends` vs `!reference`

### Comparison table

| Mechanism | Scope | GitLab-aware? | Merge behavior | Best use | Avoid when |
|---|---|---|---|---|---|
| YAML anchors/aliases | Single YAML document | ❌ No | Pure YAML copy | Small same-file repetition | Cross-template reuse, platform configs |
| `extends` | Job-level | ✅ Yes | Maps merge, arrays replace | Base job templates | You need to append parent script/rules |
| `!reference` | Fragment-level | ✅ Yes | Injects referenced value | Script/rules/variables fragments | Deep hidden inheritance chains |

### YAML anchors example

```yaml
.defaults: &defaults
  image: python:3.12-slim
  tags: [docker, devsecops-net]

python-test:
  <<: *defaults
  script:
    - pytest
```

Problem:

- Anchor sirf same YAML file mein kaam karta hai.
- Included files separate documents hote hain.
- Anchor GitLab merge semantics nahi samajhta.
- Platform templates ke liye fragile hai.

Rule:

> Central CI templates mein YAML anchors ko primary reuse mechanism mat banao.
> `extends` aur `!reference` GitLab-aware hain aur debuggable hain agar merged YAML inspect kiya jaye.

---

### `!reference` for fragment injection

`!reference` kisi job ke specific key ko inject karta hai.

```yaml
.python-install:
  script:
    - python -m pip install --upgrade pip
    - pip install -r requirements.txt

.python-test:
  extends: .python-install
  script:
    - !reference [.python-install, script]
    - pytest -q
```

Yahan intent explicit hai:

```text
run parent install steps
then run pytest
```

`extends` alone se `script` array replace ho jata. `!reference` se tum manually compose kar sakte ho.

#### `!reference` with rules

```yaml
.main-rules:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

deploy-dev:
  rules:
    - !reference [.main-rules, rules]
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
```

But careful:

> `rules` evaluation order matters.
> Pehli matching rule job ke attributes decide karti hai.
> Agar parent rules aur child rules ka order galat hua, job ka behavior change ho sakta hai.

---

## 1.4 `include: project:` governance for platform team

Tumhara decision central template repo use karna hai:

```text
platform/ci-templates
```

Consumers:

```yaml
include:
  - project: platform/ci-templates
    ref: v1.4.0
    file: templates/python.yml
```

### `ref: main` ka group-wide blast radius

Anti-pattern:

```yaml
include:
  - project: platform/ci-templates
    ref: main
    file: templates/python.yml
```

Kya hota hai:

```text
Platform engineer merges template MR to main
       │
       ▼
All consumers' next pipeline creation uses latest main
       │
       ▼
If template has bug, all pipelines break simultaneously
```

Ye group-wide outage ka fastest route hai.

Enterprise rule:

> Shared templates ko branch se include mat karo.
> Semver tag ya commit SHA pin karo.

Recommended:

```yaml
ref: v1.4.0
```

Maximum strictness:

```yaml
ref: 9f2c1a8d3b7e...   # commit SHA
```

But SHA pinning upgrade friction badhata hai. Tag pinning sweet spot hai.

---

### Template versioning strategy

| Version type | Example | Use |
|---|---|---|
| Major | `v2.0.0` | Breaking change: job rename, required variable change, default rules change |
| Minor | `v1.5.0` | Additive: new optional job, new default variable, non-breaking improvement |
| Patch | `v1.4.1` | Bug fix, no contract change |
| RC/canary | `v1.5.0-rc1` | Internal testing before GA |

Platform team policy:

```text
main = development branch
vX.Y.Z tags = consumable releases
consumers pin tags only
template repo CI must pass before tag release
protected tags prevent tag moving
```

Protected tags example:

```text
Tag pattern: v*
Allowed to create: Maintainers
Allowed to update: No one
```

Kyunki agar koi `v1.4.0` tag ko dusre commit pe move kar de, toh consumers silently badal jayenge.

---

### Change management flow

```text
Template MR to main
        │
        ▼
Template repo CI:
  - lint templates
  - run local fixture child pipelines
  - validate required variable contract
        │
        ▼
Merge to main
        │
        ▼
Create annotated tag v1.5.0
        │
        ▼
Canary consumers bump ref to v1.5.0
        │
        ▼
Observe pipelines
        │
        ▼
Bot/manual MR campaign bumps remaining consumers
```

---

## 1.5 CI/CD Components and Catalog: `include: component:`

GitLab 16.x+ mein CI/CD Components aaye. Idea:

> Raw YAML file include karne ke bajaye, versioned, input-parameterized component include karo.

Example:

```yaml
include:
  - component: gitlab.example.com/platform/ci-templates/python@1.5.0
    inputs:
      python_version: "3.12"
      enable_sonar: true
```

Component ke andar (`spec:` block):

```yaml
spec:
  inputs:
    python_version:
      type: string
      default: "3.12"
    enable_sonar:
      type: boolean
      default: false

python-test:
  image: python:$[[ inputs.python_version ]]-slim
  script:
    - pytest
```

### `include: project:` vs `include: component:`

| Aspect | `include: project:` | `include: component:` |
|---|---|---|
| Unit | YAML file(s) in a project ref | Versioned component with spec |
| Parameters | CI variables, no typed schema | Typed inputs, defaults, validation |
| Discovery | Manual project/file path knowledge | CI/CD Catalog UI possible |
| Versioning | Git ref: branch/tag/SHA | Component version |
| Contract | Informal | More formal |
| CE suitability | Fully practical today | Version/tier dependent, pilot first |
| Governance | Tag pin + MR campaign | Component version + inputs |
| Best for your current setup | **Primary strategy** | Future enhancement |

### CE instances can use it?

Nuanced answer:

> Recent GitLab CE versions may support `include: component:` syntax if the feature is available/enabled, but full CI/CD Catalog discovery/publishing/UI features can be tier-limited or not equivalent to GitLab.com.
> Apne self-hosted CE pe sandbox project banao, lint API se verify karo, aur production platform strategy ko `include: project:` pinned tags pe base karo.

Architect recommendation:

```text
Primary: include: project + semver tags
Optional pilot: include: component for new non-critical templates
Do not migrate entire platform to components until CE behavior is proven
```

---

## 1.6 Merge semantics deep dive: global keywords, `default`, `rules`

### Top-level `variables`

Template:

```yaml
variables:
  PYTHON_VERSION: "3.12"
  PIP_CACHE_DIR: "$CI_PROJECT_DIR/.cache/pip"
```

Consumer:

```yaml
variables:
  PYTHON_VERSION: "3.11"
```

Resolved:

```yaml
variables:
  PYTHON_VERSION: "3.11"
  PIP_CACHE_DIR: "$CI_PROJECT_DIR/.cache/pip"
```

Maps merge. Consumer key overrides template key.

But remember Day 2:

> Project UI variable usually YAML variables ko override karta hai.
> Isliye template default aur consumer YAML default dono weak ho sakte hain agar project UI variable set hai.

---

### Top-level `before_script` / `after_script`

Global scripts apply to all jobs unless job defines its own.

Template:

```yaml
before_script:
  - echo "platform standard"
```

Consumer:

```yaml
before_script:
  - echo "consumer specific"
```

Practical rule:

> Global script arrays ko concatenate expect mat karo.
> Final resolved config mein ek `before_script` array hota hai.
> Agar template + consumer dono steps chahiye, job-level `!reference` use karo.

---

### `default:` vs job-level override

`default:` jobs ke liye defaults set karta hai.

```yaml
default:
  image: python:3.12-slim
  tags: [docker, devsecops-net]
  interruptible: true
```

Job:

```yaml
python-test:
  image: python:3.11-slim
  script:
    - pytest
```

Resolved:

```text
image = python:3.11-slim
tags = [docker, devsecops-net]
interruptible = true
```

Job-level key overrides default. Missing keys default se aate hain.

Pitfall:

> `default:` ko platform contract samjho, lekin critical security/network logic sirf `default:` pe mat chhodo.
> Consumer job-level override kar sakta hai.

---

### `rules` parent vs child: replacement, not append

Template:

```yaml
.deploy-base:
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

Consumer:

```yaml
deploy-dev:
  extends: .deploy-base
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
```

Resolved `rules`:

```yaml
rules:
  - if: $CI_PIPELINE_SOURCE == "merge_request_event"
```

Parent rule gone.

Fix:

```yaml
deploy-dev:
  extends: .deploy-base
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

Or:

```yaml
deploy-dev:
  extends: .deploy-base
  rules:
    - !reference [.deploy-base, rules]
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
```

Order matters.

---

## 1.7 Three concrete before/after examples

### Example 1: `script` lost due to array replacement

Broken template:

```yaml
# templates/python.yml
.python-base:
  image: python:3.12-slim
  script:
    - python -m pip install --upgrade pip
    - pip install -r requirements.txt
    - pytest -q
```

Broken consumer:

```yaml
python-test:
  extends: .python-base
  script:
    - pytest -q -m "not slow"
```

Resolved:

```yaml
python-test:
  image: python:3.12-slim
  script:
    - pytest -q -m "not slow"
```

Problem:
- pip install lost
- dependencies not installed
- test fails randomly or uses preinstalled image deps

Fix with explicit composition:

```yaml
.python-install:
  script:
    - python -m pip install --upgrade pip
    - pip install -r requirements.txt

.python-test-base:
  extends: .python-install
  image: python:3.12-slim
  script:
    - pytest -q

python-test:
  extends: .python-test-base
  script:
    - !reference [.python-install, script]
    - pytest -q -m "not slow"
```

Better template design:

```yaml
.python-test:
  image: python:3.12-slim
  before_script:
    - python -m pip install --upgrade pip
    - pip install -r requirements.txt
  script:
    - pytest -q
```

Consumer:

```yaml
python-test:
  extends: .python-test
  script:
    - pytest -q -m "not slow"
```

Ab `before_script` preserved hai, `script` intentionally overridden hai.

Lesson:

> Install steps ko `before_script` mein rakho agar consumer `script` override kare toh setup preserve ho.

---

### Example 2: `rules` replacement blocks main branch deploy

Template:

```yaml
.deploy-main:
  stage: deploy
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - ./deploy.sh
```

Consumer wants MR preview + main deploy:

```yaml
deploy-dev:
  extends: .deploy-main
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
```

Resolved:

```yaml
rules:
  - if: $CI_PIPELINE_SOURCE == "merge_request_event"
```

Main branch deploy silently disappears.

Fix:

```yaml
deploy-dev:
  extends: .deploy-main
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

Lesson:

> `rules` array replace hoti hai. Parent rules inherit expect mat karo.

---

### Example 3: `tags` replacement breaks Runner selection

Template:

```yaml
.runner-base:
  tags:
    - docker
    - devsecops-net
```

Consumer:

```yaml
build:
  extends: .runner-base
  tags:
    - docker
  script:
    - echo build
```

Resolved:

```yaml
tags:
  - docker
```

`devsecops-net` tag lost. Job may not pick correct runner.

Fix:

```yaml
build:
  extends: .runner-base
  tags:
    - docker
    - devsecops-net
  script:
    - echo build
```

Or template should avoid forcing tags if all group runners can execute untagged jobs.

Lesson:

> Runner tags array bhi replace hoti hai. Platform networking/runner selection contract explicit rakho.

---

## ✅ Topic 1 — Key Takeaways / Interview Questions

### Key takeaways

1. `include` composes files. `extends` inherits jobs. `!reference` composes fragments.
2. `extends` maps merge, arrays replace.
3. `script`, `rules`, `tags`, `cache.paths`, `artifacts.paths` arrays append nahi hote.
4. Dot-hidden jobs portable template mechanism hain. Parameterized reuse ke liye CI/CD Components consider kar sakte ho, lekin self-hosted CE pe pehle sandbox + ci/lint se verify karo. Production platform ka primary contract abhi `include: project:` + pinned semver tag hona chahiye.
5. Shared templates ko `ref: main` se include karna group-wide blast radius hai. Semver tags pin karo.
6. Components/Catalog powerful hain, lekin CE pe verify karke use karo. Primary strategy `include: project:` + tags rakho.
7. Merged YAML inspect karna platform engineer ka primary debugging skill hai.

### Interview questions

**Q1. `extends` aur `include` mein difference?**
`include` files ko pipeline config mein merge karta hai. `extends` job-level inheritance karta hai.

**Q2. `extends` arrays ko kaise handle karta hai?**
Replace karta hai, append nahi. `script`, `rules`, `tags` iska example hain.

**Q3. YAML anchors kyun platform templates ke liye bad idea hain?**
Wo GitLab-aware nahi hain, cross-file include ke saath reliably kaam nahi karte, aur merge semantics simulate nahi karte.

**Q4. `!reference` kab use karoge?**
Jab parent job ka sirf kuch fragment chahiye, jaise `script` ya `rules`, aur explicit composition karni ho.

**Q5. `ref: main` shared templates ke liye kyun dangerous hai?**
Template main mein koi bhi change sab consumers ke next pipeline pe instantly affect karta hai. Tag pinning se blast radius controlled hota hai.

**Q6. CE mein CI/CD Components use kar sakte ho?**
Version-dependent. Syntax kuch versions mein available ho sakta hai, lekin full Catalog/tier features verify karo. Production platform ka primary mechanism abhi `include: project:` pinned tags hona chahiye.

---

<a id="topic-2"></a>
# TOPIC 2 — Pipeline Orchestration & Speed: `needs`, DAG, Child Pipelines, `parallel`

## 2.1 Stages vs DAG: "stage-parallel but serially gated"

Default GitLab behavior:

```text
stage 1 jobs run
all stage 1 jobs finish
stage 2 jobs run
all stage 2 jobs finish
stage 3 jobs run
```

Ye simple hai lekin slow ho sakta hai.

Example:

```yaml
stages:
  - lint
  - test
  - build
```

Agar lint mein ek slow job hai, test/build wait karenge, even agar unhe lint ki zaroorat nahi.

`needs` stage barrier ko bypass karta hai aur real dependency graph banata hai.

```text
Stage model:

lint ─────────► test ─────────► build
 all lint       all test       build
 must finish    must finish


DAG model with needs:

gitleaks ──┐
           ├──► test ──► build ──► trivy
lint ──────┘
```

---

## 2.2 `needs:` mechanics

Basic:

```yaml
build:
  stage: build
  needs:
    - test

test:
  stage: test
  script:
    - pytest
```

`build` sirf `test` ke complete hone ka wait karega, poori `test` stage ka nahi.

### `needs: []`

```yaml
gitleaks:
  stage: .pre
  needs: []
  script:
    - gitleaks detect
```

`needs: []` ka matlab job ka koi dependency nahi. Ye stage ordering bypass karke as soon as possible run kar sakta hai.

Use cases:

- secret scanning
- config validation
- manifest lint
- independent static checks

Pitfall:

> `needs: []` ko "stage ignore" samjho, "priority" nahi. Runner concurrency available honi chahiye.

---

### Cross-stage artifact fetch

| Config | Artifact behavior |
|---|---|
| No `needs`, no `dependencies` | Job usually downloads artifacts from previous stages |
| `needs: [job]` | Job downloads artifacts from needed jobs |
| `needs: [{job: x, artifacts: false}]` | Ordering dependency only, artifacts download nahi |
| `dependencies: [job]` | Artifact download control, legacy-style |

Example:

```yaml
test:
  stage: test
  artifacts:
    paths:
      - coverage.xml

build:
  stage: build
  needs:
    - job: test
      artifacts: true
  script:
    - ls coverage.xml
```

Agar build ko test ka artifact nahi chahiye:

```yaml
build:
  needs:
    - job: test
      artifacts: false
```

---

### `needs:` with `parallel:`

Agar needed job parallel matrix hai:

```yaml
test:
  stage: test
  parallel:
    matrix:
      - PYTHON_VERSION: ["3.10", "3.11", "3.12"]
  script:
    - pytest

build:
  stage: build
  needs:
    - test
```

`build` by default all parallel `test` jobs ka wait karega.

Specific matrix variant target karna version-dependent advanced pattern hai. Simple rule:

> Agar tum parallel job ko need karte ho aur specific variant nahi target karte, sab variants complete hone ka wait hoga.

---

### Cyclic dependency errors

```yaml
a:
  needs: [b]

b:
  needs: [a]
```

Pipeline creation fail ho jayega.

Common cycle causes:

- template refactor mein accidental `needs` loop
- child pipeline job parent job ko need karta hai aur vice versa
- parallel matrix job ko same job ke variant se need karna
- `needs` + `extends` inheritance mein hidden parent/child dependency confuse hona

Debug: use pipeline editor / merged YAML / lint API.

---

## 2.3 `needs:optional: true`

Problem:

```yaml
sonar:
  rules:
    - if: $SONAR_ENABLED == "true"

deploy:
  needs:
    - sonar
```

Agar `SONAR_ENABLED != true`, `sonar` job pipeline mein exist nahi karega. `deploy` pipeline creation fail kar sakta hai.

Fix:

```yaml
deploy:
  needs:
    - job: sonar
      optional: true
```

Meaning:

> Agar `sonar` job pipeline mein hai, deploy uska wait karega.
> Agar `sonar` job pipeline mein nahi hai, deploy phir bhi create hoga.

### `needs:optional` vs `allow_failure`

Ye interview favorite hai.

| Mechanism | Solves | Example |
|---|---|---|
| `needs:optional: true` | Needed job pipeline mein exist hi nahi karta | Conditional Sonar job |
| `allow_failure: true` | Job exist karta hai lekin fail ho sakta hai, pipeline continue kare | Report-only Trivy |
| `allow_failure: false` | Job fail hone par downstream blocked | Hard security gate |

| Job present? | Job fails? | `optional: true` effect | `allow_failure: true` effect |
|---|---|---|---|
| No | N/A | Downstream can still be created | Irrelevant |
| Yes | No | Downstream waits for success | Normal |
| Yes | Yes | Downstream blocked if required | Downstream continues |

Rule:

> Missing job ke liye `optional`.
> Noisy/failing job ke liye `allow_failure`.
> Dono confuse mat karo.

---

## 2.4 Designing DAG for your stack

Tumhara stack:

- Python FastAPI
- Java Spring Boot/Maven
- Kaniko image build
- Container Registry
- Gitleaks, SonarQube, Trivy, Kubescape, ZAP, Falco
- kind clusters dev/stage/prod
- Build Once, Promote Anywhere

### Recommended high-level DAG

```text
                         ┌──────────────┐
                         │ contract     │ needs: []
                         │ validation   │
                         └──────┬───────┘
                                │ optional
                    ┌───────────┴───────────┐
                    │                       │
             ┌──────▼──────┐         ┌──────▼──────┐
             │ gitleaks    │         │ lint        │
             │ source      │         │ ruff/checkstyle
             └──────┬──────┘         └──────┬──────┘
                    │                       │
                    └───────────┬───────────┘
                                │
                       ┌────────▼────────┐
                       │ unit tests      │
                       │ pytest / mvn    │
                       │ parallel matrix │
                       └────────┬────────┘
                                │
                    ┌───────────┴───────────┐
                    │                       │
             ┌──────▼──────┐         ┌──────▼──────┐
             │ sonar       │         │ kaniko build│
             │ quality     │         │ image digest│
             └──────┬──────┘         └──────┬──────┘
                    │                       │
                    │                ┌──────▼──────┐
                    │                │ trivy image │
                    │                └──────┬──────┘
                    │                       │
                    └───────────┬───────────┘
                                │
                       ┌────────▼────────┐
                       │ deploy-dev      │
                       │ kind cluster    │
                       └────────┬────────┘
                                │
                       ┌────────▼────────┐
                       │ kubescape/zap   │
                       │ runtime/manifest│
                       └─────────────────┘
```

### Stage/job placement table

| Job | Stage | Needs | Gate type | Reason |
|---|---|---|---|---|
| contract validation | `.pre` | `[]` | hard | Missing required variables fail fast |
| Gitleaks | `.pre` or `security-source` | `[]` | hard/report-only | Source secret scan before expensive build |
| lint | `lint` | optional gitleaks | hard | Fast static checks |
| unit tests | `test` | lint optional | hard | Core correctness |
| SonarQube | `quality` | tests | report-only then hard | Needs coverage/test reports |
| Kaniko build | `build` | tests | hard | Build once image digest |
| Trivy image scan | `scan-image` | build | report-only then hard | Needs final image |
| Kubescape manifest scan | `security-manifest` | `[]` or build | report-only | Kubernetes YAML/Helm scan |
| deploy-dev | `deploy` | build, optional scans | manual/auto | Promote same digest |
| ZAP DAST | `dast` | deploy-dev | report-only | Needs running app |
| Falco rule validation | `test` or `.pre` | `[]` | hard | Static rule syntax |
| Falco runtime | outside CI | N/A | alerting | Runtime, not build gate |

---

## 2.5 Security scanning placement: fail-fast vs post-build

### Gitleaks: pre-build, fail-fast

Gitleaks source/history scan karta hai. Ye image build se pehle hona chahiye.

```yaml
gitleaks:
  stage: .pre
  needs: []
  image: registry.gitlab.example.com/platform/images/security/gitleaks:v8.18.4  # pin exact version; or zricethresearch/gitleaks:v8.18.4
  variables:
    GIT_DEPTH: "0"
  script:
    - gitleaks detect --source . --no-banner --redact --exit-code 1
  allow_failure: false
```

> ⚠️ Security tool images bhi pinned hone chahiye. `latest` use karna template governance ka violation hai — Kaniko ho, Trivy ho, Gitleaks ho, ya Sonar scanner ho. Prefer internal mirror or digest.

Pitfall:

> Shallow clone se Gitleaks purani history miss kar sakta hai.
> Full history scan ke liye `GIT_DEPTH: 0` expensive hai.
> MR pipelines mein diff/staged scan aur scheduled full-history scan ka split consider karo.

Report-only phase:

```yaml
allow_failure: true
```

Hard gate phase:

```yaml
allow_failure: false
```

---

### Trivy: post-build, image scan

Trivy container scan ke liye built image chahiye.

```yaml
trivy-image:
  stage: scan-image
  needs:
    - kaniko-build
  image: aquasec/trivy:<pinned-version>   # pin, not latest
  variables:
    TRIVY_USERNAME: "gitlab-ci-token"
    TRIVY_PASSWORD: "$CI_JOB_TOKEN"
  script:
    - trivy image
      --format gitlab
      --output gl-container-scanning-report.json
      "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA"
  artifacts:
    reports:
      container_scanning: gl-container-scanning-report.json
    expire_in: 7 days
  allow_failure: true
```

Hard gate:

```yaml
allow_failure: false
```

Air-gap/self-hosted pitfall:

> Trivy default vulnerability DB internet se download karta hai.
> Internal mirror ya preloaded DB cache rakho.
> Nahi toh pipeline external network pe fragile ho jata hai.

---

### SonarQube: after tests, before/parallel with build

Sonar ko source, coverage, test reports chahiye.

```yaml
sonarqube-check:
  stage: quality
  needs:
    - job: unit-tests
      artifacts: true
  image: sonarsource/sonar-scanner-cli:<pinned-version>
  variables:
    SONAR_USER_HOME: "${CI_PROJECT_DIR}/.sonar"
    SONAR_HOST_URL: "$SONAR_HOST_URL"
  cache:
    key:
      prefix: sonar-${CI_JOB_NAME}
    paths:
      - .sonar/cache
  script:
    - sonar-scanner -Dsonar.qualitygate.wait=true
  allow_failure: true
```

Maturity model:

```text
Phase 1: allow_failure: true, quality gate visible but non-blocking
Phase 2: critical issues block MR
Phase 3: production promotion block
```

---

### Kubescape: manifest scan, pre-deploy or post-deploy

Kubescape Kubernetes manifests scan kar sakta hai.

```yaml
kubescape-manifest:
  stage: security-manifest
  needs: []
  image: quay.io/kubescape/kubescape:<pinned-version>
  script:
    - kubescape scan framework nsa . --format json --output kubescape-report.json
  artifacts:
    paths:
      - kubescape-report.json
  allow_failure: true
```

Placement:

| Mode | When | Use |
|---|---|---|
| Manifest pre-deploy | CI mein YAML/Helm scan | Shift-left policy |
| Cluster post-deploy | kind/dev cluster pe live scan | Runtime drift |
| Nightly schedule | Full cluster posture | Non-MR blocking |

---

### ZAP: dynamic scan after deploy

ZAP ko running application chahiye.

```yaml
zap-baseline:
  stage: dast
  needs:
    - deploy-dev
  image: ghcr.io/zaproxy/zaproxy:stable   # pin digest in production
  script:
    - zap-baseline.py -t http://app.dev.internal -r zap-report.html
  artifacts:
    paths:
      - zap-report.html
  allow_failure: true
```

Reality:

> ZAP slow aur flaky ho sakta hai.
> Har MR pe full DAST mat chalao.
> Nightly schedule ya stage deploy ke baad chalao.

---

### Falco: CI mein rule validation, runtime mein enforcement

Falco runtime security tool hai. CI mein uska rule syntax validate karna reasonable hai.

```yaml
falco-rule-test:
  stage: test
  needs: []
  image: falcosecurity/falco:<pinned-version>
  script:
    - falco -T -c /etc/falco/falco_rules.yaml -c security/falco/custom_rules.yaml
```

Runtime Falco deployment cluster mein hoga, CI build gate nahi.

---

## 2.6 Child pipelines, parent pipelines, multi-project pipelines

GitLab mein downstream pipelines ke do major patterns hain:

```text
Parent-child pipeline:
  same project, child config file in repo

Multi-project pipeline:
  different project triggered by upstream project
```

### Parent-child pipeline

```yaml
trigger-child:
  stage: plan
  trigger:
    include:
      - local: services/api/.gitlab-ci.yml
    strategy: depend
```

Child pipeline mein:

```yaml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "parent_pipeline"
```

Use case:

- monorepo
- per-service child configs
- platform orchestrator repo

### Multi-project pipeline

```yaml
trigger-app-pipeline:
  stage: orchestrate
  trigger:
    project: platform/apps/fastapi-service
    branch: main
    strategy: depend
```

Downstream pipeline source:

```text
CI_PIPELINE_SOURCE == "pipeline"
```

Use case:

- release orchestrator triggers multiple app pipelines
- platform team coordinates cross-repo rollout

### Trigger tokens

External system se pipeline trigger:

```bash
curl -X POST \
  -F token="$TRIGGER_TOKEN" \
  -F ref="main" \
  https://gitlab.example.com/api/v4/projects/123/trigger/pipeline
```

Downstream source:

```text
CI_PIPELINE_SOURCE == "trigger"
```

Use:

- external CI
- ITSM tools
- manual ops automation

Do not use trigger tokens for internal template composition.

---

### `strategy: depend`

Default trigger job behavior:

```text
trigger job creates downstream pipeline
trigger job succeeds immediately
downstream runs independently
```

`strategy: depend`:

```text
trigger job waits for downstream pipeline
downstream fail = trigger job fail
```

Example:

```yaml
trigger:
  project: platform/apps/fastapi-service
  branch: main
  strategy: depend
```

Production pitfall:

> `strategy: depend` trigger job lamba wait kar sakta hai.
> 16GB VM aur limited Runner concurrency pe ye runner slot occupy kar sakta hai.
> Bahut zyada waiting trigger jobs mat banao.

---

### Artifact passing from child to parent

Advanced aur version-sensitive area.

Modern GitLab mein cross-pipeline `needs` se child/downstream job artifacts parent job mein laane ka pattern exist karta hai, lekin syntax aur availability GitLab version pe depend karti hai.

Conceptual example:

```yaml
consume-child-artifact:
  stage: verify
  needs:
    - job: child-build
      pipeline: child
      artifacts: true
  script:
    - ls dist/
```

Architect recommendation for your CE setup:

> Cross-pipeline artifact dependencies ko primary platform contract mat banao unless tumne sandbox pe verify kar liya.
> Build Once ke liye best handoff mechanism Container Registry digest hai, CI artifacts nahi.
> Test reports ko child pipeline mein retain karo, parent ko sirf pass/fail status chahiye.

Safer handoff patterns:

| Handoff | Mechanism |
|---|---|
| Image | Container Registry digest |
| Package | GitLab Package Registry / Maven/PyPI registry |
| Test report | Child pipeline artifacts, parent only checks status |
| Deployment status | Environment/deployment records |
| Secrets | Vault/JWT/OIDC later, not artifact passing |

---

## 2.7 `parallel:matrix`

Multi-version testing ke liye:

```yaml
test-matrix:
  stage: test
  parallel:
    matrix:
      - PYTHON_VERSION: ["3.10", "3.11", "3.12"]
        TEST_GROUP: ["unit", "integration"]
  image: python:${PYTHON_VERSION}-slim
  script:
    - pip install -r requirements.txt
    - pytest -m $TEST_GROUP
```

Created jobs:

```text
test-matrix [3.10 unit]
test-matrix [3.10 integration]
test-matrix [3.11 unit]
test-matrix [3.11 integration]
test-matrix [3.12 unit]
test-matrix [3.12 integration]
```

### Limitations

| Limitation | Impact |
|---|---|
| Max combinations | GitLab version/instance limits can apply |
| Runner concurrency | Matrix jobs parallel slots kha sakte hain |
| Cache collisions | Same cache key se race/overwrite |
| Artifact path collisions | Same report path overwrite ho sakta hai |
| Debugging | Job names verbose, logs distributed |

### Cache key interaction

Bad:

```yaml
cache:
  key: pip-cache
  paths:
    - .cache/pip
```

Sab matrix jobs same cache key use karenge. Race/stale corruption risk.

Better:

```yaml
cache:
  key:
    prefix: pip-${PYTHON_VERSION}-${TEST_GROUP}
    files:
      - requirements.txt
  paths:
    - .cache/pip
```

### Artifact path interaction

Bad:

```yaml
artifacts:
  paths:
    - junit.xml
```

Parallel jobs same file likh sakte hain.

Better:

```yaml
artifacts:
  paths:
    - reports/${PYTHON_VERSION}/${TEST_GROUP}/junit.xml
  reports:
    junit: reports/${PYTHON_VERSION}/${TEST_GROUP}/junit.xml
```

Script:

```yaml
script:
  - mkdir -p reports/${PYTHON_VERSION}/${TEST_GROUP}
  - pytest -m $TEST_GROUP --junitxml=reports/${PYTHON_VERSION}/${TEST_GROUP}/junit.xml
```

---

## 2.8 `workflow:rules` inheritance and include order trap

`workflow` global keyword hai. Ye decide karta hai pipeline banega ya nahi.

Template:

```yaml
# templates/workflow.yml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
```

Consumer:

```yaml
include:
  - project: platform/ci-templates
    ref: v1.4.0
    file: templates/workflow.yml

deploy-prod:
  rules:
    - if: $CI_COMMIT_TAG
```

Problem:

Template workflow sirf MR pipelines allow karta hai. Tag pipeline create hi nahi hoga. `deploy-prod` kabhi run nahi karega.

Include order trap:

```yaml
include:
  - file: templates/workflow.yml
  - file: templates/custom-workflow.yml
```

Agar dono `workflow:rules` define karte hain, final resolved workflow replace/override ho sakta hai. Append nahi hoga.

Platform rule:

> `workflow:rules` ka single owner rakho.
> Ya toh consumer root `.gitlab-ci.yml` mein, ya ek dedicated `workflow.yml` template mein.
> Har language/security/deploy template mein `workflow` mat daalo.

Anti-pattern:

```yaml
# python.yml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"

# maven.yml
workflow:
  rules:
    - if: $CI_COMMIT_BRANCH
```

Consumer dono include karega toh confusion.

Correct pattern:

```yaml
# templates/workflow.yml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS
      when: never
    - if: $CI_COMMIT_BRANCH
    - if: $CI_COMMIT_TAG
    - if: $CI_PIPELINE_SOURCE == "schedule"
```

Consumers include only this workflow template.

---

## 2.9 Orchestration production pitfalls for 16GB VM

| Pitfall | Symptom | Fix |
|---|---|---|
| Too many parallel matrix jobs | Runner queue saturated, jobs pending | Limit matrix, tune `concurrent`, use dedicated runner |
| `strategy: depend` waiting jobs | Runner slot blocked for long time | Use sparingly, lightweight trigger runner, avoid deep chains |
| `needs: []` sab jobs ko immediate bana deta hai | Thundering herd on push | Prioritize critical jobs, limit concurrency |
| Cache key collision in matrix | Flaky dependency errors | Include matrix variables in cache key |
| Artifact path collision in matrix | Reports overwritten | Matrix-specific artifact paths |
| Cross-pipeline artifact dependency | Pipeline creation weird/failing | Use registry/package handoff, verify CE version |
| Workflow rules in multiple templates | Pipelines silently not created | Single workflow owner |
| Security scans hard gate too early | Developer velocity dies | Start report-only, mature to hard gate |

---

## ✅ Topic 2 — Key Takeaways / Interview Questions

### Key takeaways

1. Stages human-readable phases hain; `needs` actual DAG dependency hai.
2. `needs: []` job ko stage barrier se independent banata hai.
3. `needs` artifact download bhi control karta hai; `artifacts: false` se ordering-only dependency milta hai.
4. `needs:optional` missing job ke liye hai; `allow_failure` failing job ke liye hai.
5. Parallel matrix speed deta hai lekin cache/artifact/runner concurrency traps lata hai.
6. Child/multi-project pipelines orchestration ke liye hain, lekin 16GB VM pe waiting trigger jobs costly ho sakte hain.
7. `workflow:rules` ka single owner hona chahiye. Templates mein scattered workflow anti-pattern hai.
8. Security scans ko DAG mein intentional place karo: source scans pre-build, image scans post-build, DAST post-deploy, runtime outside CI.

### Interview questions

**Q1. `needs` stage ordering ko kaise bypass karta hai?**
Job sirf listed needed jobs ka wait karta hai, poori previous stage ka nahi.

**Q2. `needs: []` ka matlab?**
Job ka koi dependency nahi; wo as soon as possible run kar sakta hai.

**Q3. `needs:optional: true` kyun use karoge?**
Agar needed job rules ki wajah se pipeline mein exist hi nahi karta, toh downstream pipeline creation fail na ho.

**Q4. `allow_failure: true` aur `needs:optional` mein difference?**
`allow_failure` job failure ko ignore karta hai. `optional` job existence ko optional karta hai.

**Q5. Parallel matrix ke saath cache key kaise design karoge?**
Matrix variables ko cache key prefix mein include karo, jaise `pip-${PYTHON_VERSION}-${TEST_GROUP}`.

**Q6. Child pipeline se parent ko artifacts kaise pass karoge?**
Advanced cross-pipeline `needs` possible hai lekin version-sensitive. Production mein registry/package handoff preferred.

**Q7. `workflow:rules` template mein kyun dangerous hai?**
Include order/override se consumer pipelines silently block ho sakte hain. Single workflow owner rakho.

---

<a id="topic-3"></a>
# TOPIC 3 — Designing the Central CI Templates Repo

## 3.1 Repo anatomy: `platform/ci-templates`

Central template repo ka purpose:

```text
Reusable, versioned, tested CI contracts for all consumer projects.
```

Suggested layout:

```text
platform/ci-templates/
├── .gitlab-ci.yml
├── CODEOWNERS
├── README.md
├── CHANGELOG.md
├── CONTRIBUTING.md
├── templates/
│   ├── workflow.yml
│   ├── base.yml
│   ├── python.yml
│   ├── maven.yml
│   ├── kaniko.yml
│   ├── security-gitleaks.yml
│   ├── security-trivy.yml
│   ├── security-kubescape.yml
│   ├── quality-sonar.yml
│   ├── deploy-kind.yml
│   └── validate-contract.yml
├── fixtures/
│   ├── python-fastapi/
│   │   ├── .gitlab-ci.yml
│   │   ├── requirements.txt
│   │   └── tests/
│   ├── maven-spring/
│   │   ├── .gitlab-ci.yml
│   │   ├── pom.xml
│   │   └── src/
│   └── negative/
│       ├── missing-vars/
│       └── bad-dockerfile/
└── scripts/
    ├── lint-templates.sh
    ├── validate-contract.sh
    └── bump-consumers.sh
```

Nesting depth: GitLab deep include chains ko avoid karo. Platform design mein practical target 2–3 levels rakho:

```text
consumer .gitlab-ci.yml
  └── platform workflow/base template
        └── language/build/security/deploy template
```

Isse merged YAML debug karna asaan rehta hai. Limit se takrane se pehle readability aur blast radius problem ban jata hai.

---

## 3.2 Template repo ka apna `.gitlab-ci.yml`

Template repo ko self-test karna chahiye.

```yaml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
    - if: $CI_COMMIT_TAG

stages:
  - .pre
  - lint
  - test
  - release

default:
  tags:
    - docker
    - devsecops-net
  interruptible: true

include:
  - local: templates/self-lint.yml
  - local: templates/self-fixtures.yml
  - local: templates/self-release.yml
```

### Self-lint template

```yaml
# templates/self-lint.yml
lint-yaml:
  stage: lint
  image: python:3.12-slim
  script:
    - pip install yamllint
    - yamllint .

lint-ci-configs:
  stage: lint
  image: curlimages/curl:latest   # pin version in production
  script:
    - ./scripts/lint-templates.sh
```

`scripts/lint-templates.sh` concept:

```bash
#!/usr/bin/env bash
set -euo pipefail

for fixture in fixtures/*/.gitlab-ci.yml; do
  echo "Linting $fixture"
  payload=$(jq -Rs '{content: .}' "$fixture")
  curl --fail --silent --show-error \
    --header "PRIVATE-TOKEN: ${GITLAB_API_TOKEN}" \
    --header "Content-Type: application/json" \
    --data "$payload" \
    "${CI_SERVER_URL}/api/v4/projects/${CI_PROJECT_ID}/ci/lint" |
    jq -e '.valid == true'
done
```

### Fixture child pipeline test

Template repo ke andar local fixtures use karke current commit test karo:

```yaml
# templates/self-fixtures.yml
fixture-python:
  stage: test
  trigger:
    include:
      - local: fixtures/python-fastapi/.gitlab-ci.yml
    strategy: depend

fixture-maven:
  stage: test
  trigger:
    include:
      - local: fixtures/maven-spring/.gitlab-ci.yml
    strategy: depend
```

Fixture file:

```yaml
# fixtures/python-fastapi/.gitlab-ci.yml
include:
  - local: templates/workflow.yml
  - local: templates/python.yml
  - local: templates/kaniko.yml
  - local: templates/security-gitleaks.yml

variables:
  APP_NAME: fixture-python
  PYTHON_VERSION: "3.12"
```

Isse template repo ke MR pe hi pata chal jata hai ki templates actual pipeline create kar rahe hain.

---

## 3.3 CODEOWNERS for templates repo

```text
# CODEOWNERS
/templates/ @platform-ci-owners
/.gitlab-ci.yml @platform-ci-owners
/README.md @platform-ci-owners @platform-docs
/fixtures/ @platform-ci-owners
/scripts/ @platform-ci-owners
```

CE caveat:

> CODEOWNERS file CE mein review guidance de sakta hai, lekin mandatory code owner approval/enforcement advanced tier feature ho sakta hai.
> CE mein real control: protected branch + allowed to merge = Maintainers + required pipeline success.

---

## 3.4 Testing templates before rollout

### Layered testing strategy

```text
Layer 1: Static lint
  yamllint
  shellcheck
  hadolint for Dockerfile examples

Layer 2: GitLab CI lint
  project ci/lint API
  merged YAML inspection

Layer 3: Local fixture child pipelines
  template repo current commit

Layer 4: Canary consumer projects
  pinned tag v1.5.0-rc1

Layer 5: Batch consumer MR campaign
  bump ref to v1.5.0
```

### Lint API usage

Generic lint:

```bash
curl --request POST \
  --header "PRIVATE-TOKEN: $TOKEN" \
  --header "Content-Type: application/json" \
  --data @payload.json \
  "$GITLAB_URL/api/v4/ci/lint"
```

Project-specific lint better hai:

```bash
curl --request POST \
  --header "PRIVATE-TOKEN: $TOKEN" \
  --header "Content-Type: application/json" \
  --data @payload.json \
  "$GITLAB_URL/api/v4/projects/$PROJECT_ID/ci/lint"
```

Project-specific endpoint project context mein includes/variables better validate karta hai.

Response mein dekho:

```json
{
  "valid": true,
  "errors": [],
  "merged_yaml": "..."
}
```

`merged_yaml` platform debugging ka gold hai.

---

## 3.5 Semantic release of template repo

Template repo release process:

```text
main branch protected
MR merged after CI passes
maintainer creates annotated tag v1.5.0
tag pipeline validates release
consumers pin v1.5.0
```

Tag creation:

```bash
git tag -a v1.5.0 -m "CI templates v1.5.0"
git push origin v1.5.0
```

Protected tags:

```text
v*
```

Release job example:

```yaml
release-validate:
  stage: release
  rules:
    - if: $CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/
  script:
    - echo "Validating template release $CI_COMMIT_TAG"
    - ./scripts/lint-templates.sh
```

---

## 3.6 Staged rollout strategy

### Phase 1: internal fixtures

Template repo fixtures always run.

### Phase 2: canary consumers

Choose 1-2 low-risk projects:

```yaml
include:
  - project: platform/ci-templates
    ref: v1.5.0
    file: templates/python.yml
```

Observe:

- pipeline creation rate
- job failures
- cache hit/miss
- scan noise
- runner queue impact

### Phase 3: automated MR campaign

Remaining consumers bump karo:

```bash
./scripts/bump-consumers.sh v1.5.0
```

Script concept:

```bash
#!/usr/bin/env bash
set -euo pipefail

NEW_REF="$1"

for project in platform/apps/fastapi-service platform/apps/springboot-service; do
  glab mr create \
    --repo "$project" \
    --branch "ci/bump-templates-${NEW_REF}" \
    --title "chore(ci): bump templates to ${NEW_REF}" \
    --description "Automated template upgrade"
done
```

Actual implementation mein `sed`/`yq` se `ref:` line update karo, MR banao, pipeline success hone par merge policy follow karo.

Rollback:

```yaml
ref: v1.4.0
```

Tag pinning ki wajah se rollback simple hai.

---

## 3.7 Consumer ergonomics: thin `.gitlab-ci.yml`

Consumer ka ideal `.gitlab-ci.yml` ~20 lines hona chahiye.

```yaml
include:
  - project: platform/ci-templates
    ref: v1.4.0
    file:
      - templates/workflow.yml
      - templates/validate-contract.yml
      - templates/python.yml
      - templates/kaniko.yml
      - templates/security-gitleaks.yml
      - templates/quality-sonar.yml
      - templates/deploy-kind.yml

variables:
  APP_NAME: fastapi-service
  SONAR_PROJECT_KEY: platform-fastapi-service
  DEPLOY_NAMESPACE: apps
  DEPLOY_ENVIRONMENT: development
  PYTHON_VERSION: "3.12"
```

Consumer ko jobs define karne ki zaroorat nahi. Templates jobs provide karte hain.

---

## 3.8 Required variables contract

Template contract README mein document karo.

| Variable | Required | Default | Purpose |
|---|---:|---|---|
| `APP_NAME` | Yes | `$CI_PROJECT_NAME` | Deployment labels, report naming |
| `DEPLOY_NAMESPACE` | Yes for deploy | `apps` | Kubernetes namespace |
| `DEPLOY_ENVIRONMENT` | Yes for deploy | `development` | GitLab environment name |
| `SONAR_PROJECT_KEY` | Yes if Sonar included | `$CI_PROJECT_PATH_SLUG` | Sonar project identity |
| `PYTHON_VERSION` | No | `3.12` | Python image/cache key |
| `JAVA_VERSION` | No | `17` | Maven/JDK image |
| `KANIKO_CACHE` | No | `true` | Kaniko layer cache |
| `SCAN_MODE` | No | `report-only` | Security gate behavior |

Rule:

> Required variables 3-4 se zyada mat karo.
> Har required variable consumer burden hai.
> Defaults sensible rakho, overrides explicit rakho.

---

## 3.9 Contract validation template

```yaml
# templates/validate-contract.yml
.validate-contract:
  stage: .pre
  needs: []
  image: alpine:3.20
  script:
    - |
      missing=""
      for var in APP_NAME DEPLOY_NAMESPACE DEPLOY_ENVIRONMENT; do
        eval "value=\${$var:-}"
        if [ -z "$value" ]; then
          missing="$missing $var"
        fi
      done

      if [ -n "$missing" ]; then
        echo "Missing required CI variables:$missing"
        echo "See platform/ci-templates README for contract."
        exit 1
      fi

      echo "Contract validation passed"


python-test-contract-example:
  extends: .validate-contract   # consumer overrides job name
```

Simpler consumer usage:

```yaml
validate-contract:
  extends: .validate-contract
```

Isse missing variable ka error pipeline ke shuru mein milta hai, later Kaniko/Sonar fail hone ke bajaye.

---

## 3.10 Python template example

```yaml
# templates/python.yml
.python-base:
  image: python:${PYTHON_VERSION:-3.12}-slim
  variables:
    PYTHON_VERSION: "${PYTHON_VERSION:-3.12}"
    PIP_CACHE_DIR: "$CI_PROJECT_DIR/.cache/pip"
  cache:
    key:
      prefix: pip-${PYTHON_VERSION}-${CI_JOB_NAME}
      files:
        - requirements.txt
    paths:
      - $CI_PROJECT_DIR/.cache/pip
    policy: pull-push
    when: on_success

.python-lint:
  extends: .python-base
  stage: lint
  needs: []
  script:
    - python -m pip install ruff
    - ruff check .

.python-test:
  extends: .python-base
  stage: test
  script:
    - python -m pip install -r requirements.txt pytest
    - mkdir -p reports
    - pytest -q --junitxml=reports/junit-python.xml
  artifacts:
    when: always
    reports:
      junit: reports/junit-python.xml
    expire_in: 7 days
```

Visible consumer jobs:

```yaml
python-lint:
  extends: .python-lint

python-test:
  extends: .python-test
```

Platform choice:

> Templates visible jobs expose kar sakte hain, lekin hidden bases + consumer instantiation zyada flexible hai.
> Standardization chahiye toh visible template jobs do. Customization chahiye toh hidden bases do.

---

## 3.11 Maven/Spring Boot template example

```yaml
# templates/maven.yml
.maven-base:
  image: maven:3.9-eclipse-temurin-${JAVA_VERSION:-17}
  variables:
    JAVA_VERSION: "${JAVA_VERSION:-17}"
    MAVEN_OPTS: >-
      -Dmaven.repo.local=$CI_PROJECT_DIR/.m2/repository
      -Dorg.slf4j.simpleLogger.log.org.apache.maven.cli.transfer.Slf4jMavenTransferListener=warn
  cache:
    key:
      prefix: maven-${JAVA_VERSION}-${CI_JOB_NAME}
      files:
        - pom.xml
    paths:
      - $CI_PROJECT_DIR/.m2/repository
    policy: pull-push
    when: on_success

.maven-build:
  extends: .maven-base
  stage: build
  script:
    - mvn -B -DskipTests package
  artifacts:
    paths:
      - target/*.jar
    expire_in: 1 week

.maven-test:
  extends: .maven-base
  stage: test
  cache:
    policy: pull
  script:
    - mvn -B test
  artifacts:
    when: always
    reports:
      junit: target/surefire-reports/TEST-*.xml
    expire_in: 7 days
```

Consumer:

```yaml
mvn-package:
  extends: .maven-build

mvn-test:
  extends: .maven-test
```

---

## 3.12 Kaniko template example

```yaml
# templates/kaniko.yml
.kaniko-build:
  stage: build
  image: gcr.io/kaniko-project/executor:v1.23.2
  variables:
    DOCKERFILE: Dockerfile
    CONTEXT: $CI_PROJECT_DIR
    IMAGE_TAG: $CI_COMMIT_SHORT_SHA
    CACHE_REPO: $CI_REGISTRY_IMAGE/cache
  script:
    - mkdir -p /kaniko/.docker
    - |
      auth=$(printf '%s:%s' "gitlab-ci-token" "$CI_JOB_TOKEN" | base64 | tr -d '\n')
      printf '{"auths":{"%s":{"auth":"%s"}}}' "$CI_REGISTRY" "$auth" > /kaniko/.docker/config.json
    - |
      /kaniko/executor \
        --context "$CONTEXT" \
        --dockerfile "$DOCKERFILE" \
        --destination "$CI_REGISTRY_IMAGE:$IMAGE_TAG" \
        --cache=true \
        --cache-repo "$CACHE_REPO" \
        --single-snapshot
```

Consumer:

```yaml
kaniko-build:
  extends: .kaniko-build
```

Production notes:

| Concern | Recommendation |
|---|---|
| Kaniko image supply chain | Pin tag/digest, mirror internally if air-gapped |
| Registry auth | `gitlab-ci-token` + `$CI_JOB_TOKEN` for same project |
| Cross-project base image | Target project job token allowlist needed |
| Cache repo | `$CI_REGISTRY_IMAGE/cache` writable path |
| Dependency-first Dockerfile | Copy `requirements.txt`/`pom.xml` before source |
| Network | Runner job containers must resolve registry via `devsecops-net`/DNS |

Multi-stage Dockerfile pattern:

Python:

```dockerfile
FROM python:3.12-slim AS deps
COPY requirements.txt .
RUN pip install --prefix=/install -r requirements.txt

FROM python:3.12-slim
COPY --from=deps /install /usr/local
COPY app ./app
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0"]
```

Java:

```dockerfile
FROM maven:3.9-eclipse-temurin-17 AS build
COPY pom.xml .
RUN mvn -B dependency:go-offline
COPY src ./src
RUN mvn -B package

FROM eclipse-temurin:17-jre
COPY --from=build target/app.jar app.jar
ENTRYPOINT ["java", "-jar", "app.jar"]
```

Kaniko cache tabhi effective hai jab dependency layer unchanged rahe.

---

## 3.13 Deploy template for kind clusters

CE-friendly deploy pattern:

```yaml
.deploy-kind-base:
  stage: deploy
  environment:
    name: $DEPLOY_ENVIRONMENT
  resource_group: $DEPLOY_ENVIRONMENT
  interruptible: false
  variables:
    KUBE_CONTEXT: $DEPLOY_ENVIRONMENT
  script:
    - kubectl config use-context "$KUBE_CONTEXT"
    - kubectl apply -n "$DEPLOY_NAMESPACE" -f k8s/
    - kubectl rollout status -n "$DEPLOY_NAMESPACE" deployment/"$APP_NAME"
```

Prod manual gate:

```yaml
deploy-prod:
  extends: .deploy-kind-base
  rules:
    - if: $CI_COMMIT_TAG
  when: manual
  environment:
    name: production
  variables:
    DEPLOY_ENVIRONMENT: production
    DEPLOY_NAMESPACE: apps-prod
```

CE reality:

> Advanced deployment approvals Premium ho sakte hain.
> CE mein manual job + protected branch/tag + protected variables + resource_group practical gate hai.

---

## 3.14 Versioning and migration: pushing v2 without breaking 10 consumers

### Breaking change examples

These are major version changes:

- Rename required job: `python-test` → `python-unit-test`
- Remove variable: `APP_NAME` no longer supported
- Change default `rules` semantics
- Change artifact path that consumers depend on
- Make previously optional variable required
- Change security scan from `allow_failure: true` to `false`

### Backwards-compatible evolution rules

| Rule | Why |
|---|---|
| Never rename existing visible jobs in minor | Consumers may `needs` them |
| Only add new jobs in minor | Existing pipelines stable |
| New jobs default off or manual | Avoid unexpected runner load |
| New variables must have defaults | Consumer contract not broken |
| Deprecate before remove | Give migration window |
| Keep old job as alias for one major cycle | Smooth migration |
| CHANGELOG mandatory | Consumers can assess impact |
| Canary before batch rollout | Blast radius controlled |

Alias example:

```yaml
# v2 new job
python-unit-test:
  extends: .python-test-base

# backward compatibility alias
python-test:
  extends: python-unit-test
```

Deprecation warning:

```yaml
python-test:
  script:
    - echo "WARNING: python-test is deprecated. Use python-unit-test."
    - !reference [python-unit-test, script]
```

### v2 migration campaign

```text
1. Create v2.0.0-rc1 tag
2. Update 1 canary consumer
3. Run full pipeline matrix
4. Fix template regressions
5. Create v2.0.0 tag
6. Open MRs to all consumers:
   ref: v1.4.0 → ref: v2.0.0
7. Each consumer pipeline must pass
8. Merge batch-wise
9. Keep v1.4.0 tag immutable for rollback
```

Rollback:

```yaml
ref: v1.4.0
```

---

## 3.15 Anti-patterns to avoid

| Anti-pattern | Problem | Better pattern |
|---|---|---|
| One mega-template file | Huge blast radius, hard review | Split by concern: python, maven, kaniko, security |
| Templates requiring >10 variables | Consumer burden, fragile contract | Sensible defaults, required <=3-4 |
| Secrets in templates | Source code leak, history exposure | CI/CD variables, Vault later |
| `include: remote` external files | Air-gap trap, availability, supply chain | Internal `include: project:` or mirrored component |
| `ref: main` shared templates | Silent group-wide breakage | Semver tag pinning |
| Workflow rules scattered in templates | Pipeline creation confusion | Single `workflow.yml` owner |
| `extends` expecting array append | Lost scripts/rules/tags | Explicit `!reference` or redesign |
| Hard security gates day zero | Developer velocity dies | Report-only → advisory → hard gate |
| Cross-pipeline artifact dependency as core contract | Version-sensitive, fragile | Registry/package digest handoff |
| Template repo without fixtures | Regressions reach consumers | Local fixture child pipelines + canary consumers |
| Moving git tags | Consumers silently change behavior | Protected immutable tags |
| Using project UI variables to hide template contract | YAML behavior confusing | Document contract, validate in `.pre` |
| Relying on undocumented or version-sensitive job markers like `template: true` | Lint failures, CE version drift, confusing portability | Dot-prefixed hidden jobs for templates; CI/CD Components only after verified CE support |
| Using `latest` for security/build tool images | Non-reproducible pipelines, silent breaking changes | Pin exact version, preferably internal mirror or digest |

---

## ✅ Topic 3 — Key Takeaways / Interview Questions

### Key takeaways

1. Central template repo ko product ki tarah treat karo: versioning, tests, canary, rollback, CHANGELOG.
2. Template repo ka apna CI hona chahiye jo fixtures ke through templates ko validate kare.
3. Consumers ka `.gitlab-ci.yml` thin hona chahiye: include + variables contract.
4. Required variables kam rakho; defaults sensible rakho.
5. Semver tags pin karo; `ref: main` mat use karo.
6. Backwards compatibility: add-only in minor, breaking only in major, aliases for migration.
7. Security scans ko maturity model se introduce karo: report-only → advisory → hard gate.
8. CE mein CODEOWNERS/approvals advanced enforcement limited ho sakta hai; protected branches + required pipelines + manual gates primary control hain.

### Interview questions

**Q1. Central templates repo kaise test karoge?**
Static lint, GitLab ci/lint API, local fixture child pipelines, canary consumers, batch MR rollout.

**Q2. Consumer ergonomics ka goal kya hai?**
Thin `.gitlab-ci.yml`, minimal required variables, predictable jobs, no copy-paste pipeline logic.

**Q3. v2 template migrate kaise karoge without breaking 10 projects?**
Tag pinning, canary, automated MR campaign, required pipeline success, rollback by reverting ref.

**Q4. Template mein secrets kyun nahi rakhne chahiye?**
Git history leak, broad inheritance, rotation difficulty. Use CI/CD variables/Vault.

**Q5. `include: remote` ka production risk?**
External availability, air-gap failure, supply chain risk, pipeline creation time dependency.

**Q6. Required variables contract kaise enforce karoge?**
`.pre` validation job jo missing variables pe fail kare, clear error message ke saath.

**Q7. CE mein template governance kaise karoge?**
Protected main, required pipeline, Maintainer merge, protected tags, CHANGELOG, canary rollout, manual prod gates.

---

<a id="gotchas"></a>
# 🎯 Top 5 Interview Gotchas for Day 3

## Gotcha 1: `extends` arrays append nahi karta, replace karta hai

```yaml
.base:
  script:
    - setup

job:
  extends: .base
  script:
    - test
```

Expected by junior: `setup`, `test`. Actual: `test`.

Fix:

```yaml
job:
  extends: .base
  script:
    - !reference [.base, script]
    - test
```

Interview line:

> `extends` maps merge karta hai, arrays replace karta hai. Script/rules/tags lost hona classic platform bug hai.

---

## Gotcha 2: `include: project: ref: main` ek shared template MR ko group-wide incident bana sakta hai

Wrong:

```yaml
include:
  - project: platform/ci-templates
    ref: main
    file: templates/python.yml
```

Right:

```yaml
include:
  - project: platform/ci-templates
    ref: v1.4.0
    file: templates/python.yml
```

Interview line:

> Shared templates ko immutable release tags pe pin karo. Branch include convenience deta hai lekin blast radius control nahi karta.

---

## Gotcha 3: `workflow:rules` ka single owner hona chahiye

Anti-pattern:

```text
python.yml has workflow rules
maven.yml has workflow rules
deploy.yml has workflow rules
consumer includes all three

Result: pipeline creation behavior unpredictable
Tag/MR/schedule pipelines silently blocked
```

Rule:

> `workflow.yml` ek dedicated template ho, aur consumers sirf wahi workflow include karein. Language/security/deploy templates job `rules` use karein, pipeline `workflow` nahi.

---

## Gotcha 4: `needs:optional` aur `allow_failure` same problem solve nahi karte

| Situation | Correct tool |
|---|---|
| Scan job may not exist due to rules | `needs:optional: true` |
| Scan job exists but may fail and should not block | `allow_failure: true` |
| Scan must block promotion | `allow_failure: false` and required `needs` |

Interview line:

> Optional missing job ke liye hai, allow_failure failing job ke liye hai. Security gating design mein ye dono confuse karna production risk hai.

---

## Gotcha 5: CE mein advanced governance/features assume mat karo

CE reality:

- Advanced MR approval rules limited/Premium.
- Protected environments/deployment approvals tier-dependent.
- CODEOWNERS enforcement limited.
- CI/CD Components/Catalog version/tier dependent.
- Security dashboard/report UI features may be limited.

CE-friendly controls:

```text
protected main
allowed to merge = Maintainers
Pipelines must succeed
protected variables
manual prod deploy jobs
resource_group deploys
template tag pinning
fixture-tested templates
```

Interview line:

> Platform architecture GitLab tier assumptions pe depend nahi karna chahiye. CE mein strongest levers protected branches, required pipelines, variable protection, manual gates, aur disciplined template versioning hain.

---

<a id="lab-exercise"></a>
# 🧪 30-Minute Lab Exercise: `ci/lint` + Pipeline Simulation

Goal:

- Central template pattern samajhna
- `extends` array replacement dekhna
- `!reference` fix karna
- lint API se merged YAML inspect karna
- tag pinning ka importance feel karna

## Step 0: Prerequisites

GitLab mein do projects:

```text
platform/ci-templates
platform/ci-fixtures/python-demo
```

Runner available with tags:

```text
docker
devsecops-net
```

API token ready:

```bash
export GITLAB_URL="https://gitlab.example.com"
export PROJECT_ID="123" # ci-templates project id
export GITLAB_API_TOKEN="..."
```

Token requirements:

- API scope
- read repository
- preferably project access token, not personal token
- masked/protected variable if used in CI

---

## Step 1: Create minimal template (5 min)

`platform/ci-templates/templates/python.yml`:

```yaml
.python-base:
  stage: test
  image: python:3.12-slim
  script:
    - echo "install dependencies"
    - echo "run default tests"

python-test:
  extends: .python-base
```

Commit to `main`. Create tag:

```bash
git tag -a v0.1.0 -m "initial template"
git push origin v0.1.0
```

---

## Step 2: Create consumer fixture (5 min)

`platform/ci-fixtures/python-demo/.gitlab-ci.yml`:

```yaml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH

include:
  - project: platform/ci-templates
    ref: v0.1.0
    file: templates/python.yml

python-test:
  extends: .python-base
  script:
    - echo "consumer custom test"
```

Push branch, open MR. Observe:

```text
python-test script = consumer custom test only
template default script lost
```

Ye `extends` array replacement ka live proof hai.

---

## Step 3: Lint and inspect merged YAML (7 min)

Use project-specific lint endpoint:

```bash
payload=$(jq -Rs '{content: .}' .gitlab-ci.yml)

curl --request POST \
  --header "PRIVATE-TOKEN: $GITLAB_API_TOKEN" \
  --header "Content-Type: application/json" \
  --data "$payload" \
  "$GITLAB_URL/api/v4/projects/$FIXTURE_PROJECT_ID/ci/lint" | jq '.'
```

Check:

```bash
jq '.valid'
jq '.errors'
jq -r '.merged_yaml'
```

In `merged_yaml` mein dekho — template script missing honi chahiye.

---

## Step 4: Fix with `!reference` (5 min)

Update template `templates/python.yml`:

```yaml
.python-install:
  script:
    - echo "install dependencies"

.python-test-default:
  extends: .python-install
  stage: test
  image: python:3.12-slim
  script:
    - echo "run default tests"

python-test:
  extends: .python-test-default
```

Create new tag:

```bash
git tag -a v0.2.0 -m "add reference-friendly template"
git push origin v0.2.0
```

Consumer:

```yaml
include:
  - project: platform/ci-templates
    ref: v0.2.0
    file: templates/python.yml

python-test:
  extends: .python-test-default
  script:
    - !reference [.python-install, script]
    - echo "consumer custom test"
```

Lint again. Expected merged script:

```yaml
script:
  - echo "install dependencies"
  - echo "consumer custom test"
```

Lesson:

> `extends` ne array replace kiya. `!reference` ne explicit composition di.

---

## Step 5: Simulate `ref: main` blast radius (4 min)

Consumer ko temporarily change karo:

```yaml
include:
  - project: platform/ci-templates
    ref: main
    file: templates/python.yml
```

Template repo mein ek intentional breaking change MR banao:

```yaml
python-test:
  rules:
    - if: $CI_PIPELINE_SOURCE == "schedule"
```

Merge to template main. Consumer fixture ka next pipeline dekho:

```text
MR pipeline may disappear
or job rules become schedule-only
```

Rollback consumer:

```yaml
ref: v0.2.0
```

Lesson:

> `ref: main` ne template MR ko consumer incident bana diya. Tag pinning ne blast radius controlled rakha.

---

## Step 6: 2-minute reflection

Notes likho:

```text
1. extends arrays replace karta hai.
2. merged YAML lint API se debug karna essential hai.
3. !reference explicit composition ke liye best hai.
4. template releases ko tag pin karna platform governance hai.
5. workflow/rules ownership clear nahi hua toh pipelines silently break hote hain.
```

---

<a id="mental-model"></a>
# 🧠 Day 3 Final Mental Model

```text
Reusable CI =
  include composition
+ extends inheritance
+ !reference fragment injection
+ pinned template versions
+ fixture-tested contracts
+ DAG orchestration
+ intentional security gates
+ CE-friendly governance
```

Platform team mantra:

```text
Templates are products.
Hidden dot-jobs are the portable template primitive.
Components are optional parameterized packaging, only after CE verification.
Tags are contracts.
Merged YAML is truth.
Cache is speed.
Artifacts are evidence.
Registry digest is promotion unit.
Protected branches + manual gates are CE enforcement.
Security scans mature from report-only to hard gate.
```

---

*Saved on 2026-12-09. Errata applied: `template: true` removed (components verified-only), encoding glitch fixed, `Lekin` typo fixed, nesting wording aligned, security tool images pinned.*
