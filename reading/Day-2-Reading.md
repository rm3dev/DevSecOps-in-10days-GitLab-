# 📘 Day 2 Reading — GitLab CI/CD Core, Platform Structure & First Real Pipeline

> Saved for future reference. Citation-safe: no numeric reference IDs.
> Variable precedence and job states are **version-sensitive** — verify against your GitLab CE version.
> For formal traceability, check official GitLab docs by page title:
> `CI/CD variables` · `Caching in GitLab CI/CD` · `Merge request pipelines` · `Protected branches` · `Container registry` · `CI Lint API` · `Runners` · `Groups and subgroups`

---

## 📑 Table of Contents

- **TOPIC 1 — GitLab CI/CD Core: Deep Dive**
  - 1.1 Pipeline Anatomy — Stages, Jobs, Sidekiq, Job States
  - 1.2 `.gitlab-ci.yml` Resolution Order & Include Internals
  - 1.3 Variables & Precedence Hierarchy
  - 1.4 Artifacts vs Cache
- **TOPIC 2 — GitLab Groups, Subgroups & Project Structure for Platform Teams**
  - 2.1 Group → Subgroup → Project Hierarchy
  - 2.2 Runner Scope — Instance vs Group vs Project
  - 2.3 CI/CD Variable Inheritance — Secret Kahan Rakhein?
  - 2.4 Container Registry Path Mapping & Promotion
  - 2.5 Protected Branches, Environments, Approvals — CE Reality
  - 2.6 CI/CD Job Token Allowlist
- **TOPIC 3 — Writing Your First Real Pipeline**
  - 3.1 Minimal Working Pipeline Anatomy
  - 3.2 Pipeline Triggers & Duplicate Pipelines
  - 3.3 Maven / Spring Boot Pipeline
  - 3.4 Python FastAPI / pip Pipeline
  - 3.5 `gitlab-ci.yml` Validation & Linting
- **🎯 Final: Top 5 Interview Gotchas**
- **🧠 Mental Model — One-Slide Version**
- **🛠️ 30-Minute Lab Exercise After Commute**

---

**Assumptions (final decisions):**
- Self-hosted **GitLab CE** + built-in Container Registry
- 16GB VM, resource-optimized
- GitLab Runner with Docker executor on custom network `devsecops-net`
- Trunk-based development
- "Build Once, Promote Anywhere"
- Python FastAPI + Java Spring Boot/Maven
- Kaniko + multi-stage Dockerfiles + cache
- Future: 3 kind clusters for `dev`, `stage`, `prod`, Vault JWT/OIDC later

Day 1 topics — Git internals, Omnibus architecture, Runner executors, Docker networking traps — are NOT repeated here.

---

# 📘 TOPIC 1 — GitLab CI/CD Core: Deep Dive

## 1.1 Pipeline Anatomy — Stages, Jobs, Pipelines, Sidekiq, Job States

GitLab CI ka mental model simple lagta hai, lekin internally ye ek **state machine + DAG compiler + background job system** hai.

```text
.gitlab-ci.yml
      │
      ▼
Pipeline definition
      │
      ├── Stage: lint
      │     ├── Job: ruff
      │     └── Job: checkstyle
      │
      ├── Stage: test
      │     ├── Job: pytest
      │     └── Job: mvn-test
      │
      ├── Stage: build
      │     └── Job: kaniko-build
      │
      └── Stage: deploy
            ├── Job: deploy-dev
            └── Job: deploy-prod
```

### Core objects

| Object | Kya hai | Execution meaning |
|---|---|---|
| **Pipeline** | Ek commit/ref ke liye resolved CI configuration ka run instance | Pipeline ek DAG/graph banta hai |
| **Stage** | Jobs ka ordering bucket | Same stage ke jobs usually parallel chalte hain |
| **Job** | Smallest executable unit, Runner pe run hota hai | Job ka apna `script`, `image`, `rules`, `cache`, `artifacts` hota hai |
| **needs** | Job-level dependency, stage ordering ko bypass kar sakta hai | Faster DAG, lekin galat use se pipeline creation fail ho sakta hai |
| **workflow** | Pipeline-level rule engine | Decide karta hai pipeline banega ya nahi |

### Push se pipeline creation tak internal flow

Day 1 ka context: `git push` Gitaly tak jata hai. Uske baad CI side mein kya hota hai:

```text
Developer git push
        │
        ▼
Gitaly receives refs/objects
        │
        ▼
Post-receive / pipeline creation request
        │
        ▼
Sidekiq background worker
        │
        ├── Resolve .gitlab-ci.yml
        ├── Resolve includes
        ├── Validate GitLab CI schema
        ├── Apply workflow:rules
        ├── Apply job rules
        ├── Build DAG
        └── Insert pipeline/job records into PostgreSQL
        │
        ▼
Jobs become created/pending/preparing/waiting_for_resource depending on state
        │
        ▼
GitLab Runner long-polls and picks eligible jobs
```

Sidekiq GitLab ka background job processor hai. Pipeline creation, notifications, webhooks, repository housekeeping jaise async kaam Sidekiq handle karta hai. CI pipeline start karna bhi isi background system ka part hai.

### Job states — corrected and more complete

Modern GitLab mein job states sirf `pending → running → success/failed` nahi hain. Kuch transitional states bhi dikhai de sakte hain, especially newer versions/API/UI mein.

| State | Meaning | Practical interpretation |
|---|---|---|
| `created` | Job record bana hai, lekin abhi fully ready/enqueued nahi | Server-side creation/transition pending ho sakta hai |
| `pending` | Job runner ke lene ke liye ready hai | Runner poll karke utha sakta hai |
| `preparing` | Job prepare ho raha hai, example resources/setup | Transitional state; version/executor dependent |
| `waiting_for_resource` | Job kisi resource/runner/quota/condition ka wait kar raha hai | Runner capacity, tags, environment, approvals, etc. |
| `running` | Runner job execute kar raha hai | Logs stream ho rahe hain |
| `canceling` | Cancel request aaya hai, lekin job abhi fully stop nahi hua | Transitional state |
| `success` | Job pass | Exit code 0 |
| `failed` | Job fail | Non-zero exit ya script failure |
| `canceled` | Job cancel ho gaya | Manual cancel/pipeline cancel |
| `skipped` | Job pipeline mein include nahi hua ya prerequisite skip | Rules/needs/dependencies |
| `manual` | Job manual trigger ka wait kar raha hai | `when: manual` |
| `scheduled` | Future time pe run hone wala delayed job | Schedule/delayed triggers |

Important caveat:

> Exact state names aur UI visibility GitLab version, executor, API endpoint, aur feature flags pe depend kar sakti hai.
> Isliye debug karte waqt sirf UI badge dekh ke conclude mat kar; job details, Runner logs, Sidekiq queues, aur API status dekho.

### Common state confusion

| Symptom | Likely layer | Debug direction |
|---|---|---|
| Job stuck in `created` | GitLab server-side pipeline/job creation or transition | Sidekiq queue, PostgreSQL, Redis, GitLab Rails logs |
| Job stuck in `pending` | Runner eligibility/pickup | Runner online? tags match? concurrency full? network? |
| Job stuck in `waiting_for_resource` | Resource/runner/environment/approval constraint | Runner capacity, protected environment, approval, Kubernetes quota |
| Job `running` but no logs | Runner-log streaming issue | Runner config, GitLab API reachability, trace upload |
| Job `failed` instantly | Image pull/script/env issue | Job image, variables, network, Docker executor config |

### Production pitfalls

| Pitfall | Why it bites | Fix |
|---|---|---|
| "Pending = Runner down" | Pending ka reason runner bhi ho sakta hai, config/tags/concurrency bhi | Runner status + job tags + concurrency check |
| Overusing `needs` | DAG invalid ho sakta hai agar needed job rules se exclude ho gaya | `needs` ko stable jobs pe use karo |
| Assuming stage strictly sequential | `needs` aur manual jobs ordering change kar sakte hain | Pipeline graph dekho, stage list ke bharose mat jao |
| Ignoring Sidekiq | Server-side pipeline creation fail ho sakta hai | Self-hosted GitLab pe Sidekiq queues monitor karo |
| Treating transitional states as errors | `preparing`, `waiting_for_resource`, `canceling` normal ho sakte hain | Timeout + logs + resource availability dekho |

### ✅ Topic 1.1 — Key Takeaways / Interview Questions

**Q: Pipeline creation mein Sidekiq ka role kya hai?**
Sidekiq background worker push ke baad CI config resolve karke pipeline/job records create karta hai aur state transitions drive karta hai.

**Q: `created` aur `pending` mein difference?**
`created` ka matlab job record exist karta hai lekin abhi fully ready/enqueued nahi. `pending` ka matlab job runner ke pickup ke liye ready hai.

**Q: Job stuck in `created` — Runner problem hai?**
Zaroori nahi. Ye GitLab server-side Sidekiq/DB/Redis transition issue bhi ho sakta hai.

**Q: Modern GitLab mein additional job states kaun se hain?**
Examples: `preparing`, `waiting_for_resource`, `canceling`. Exact availability version-dependent hai.

---

## 1.2 `.gitlab-ci.yml` Resolution Order & Include Internals

GitLab pipeline create karne se pehle configuration resolve karta hai. Ye resolution order samajhna bohot important hai, kyunki "YAML locally valid" ka matlab "GitLab pipeline valid" nahi hota.

```text
1. Determine CI config path
   default: .gitlab-ci.yml
   custom: Project Settings > CI/CD > CI/CD configuration file
   visible inside jobs as CI_CONFIG_PATH

2. Fetch top-level config from repository at pipeline SHA

3. Resolve include:
   - local
   - project
   - remote
   - template

4. Merge included configuration with top-level configuration

5. Apply workflow:rules

6. Validate GitLab CI schema

7. Apply job rules and build DAG

8. Create pipeline/job records
```

### CI config path

Default expectation:

```text
.gitlab-ci.yml at repository root
```

Custom path possible:

```text
Project Settings > CI/CD > General pipelines > CI/CD configuration file
```

Example:

```text
.gitlab/ci/main.yml
```

Inside pipeline, predefined variable:

```yaml
script:
  - echo "Config path: $CI_CONFIG_PATH"
```

### Include types

```yaml
include:
  - local: '.gitlab/ci/common.yml'
  - project: 'platform/ci/templates'
    ref: main
    file: 'maven.yml'
  - remote: 'https://gitlab.example.com/platform/ci/raw/main/security.yml'
  - template: 'Security/Container-Scanning.gitlab-ci.yml'
```

| Include type | Source | Common use | Risk |
|---|---|---|---|
| `local` | Same repository | Split monolithic YAML | Path/ref mistakes |
| `project` | Another GitLab project | Shared platform templates | Permission/include resolution |
| `remote` | HTTP(S) URL | External YAML | Availability, trust, injection risk |
| `template` | GitLab built-in templates | Security, DAST, SAST, etc. | Version/template availability |

### Include evaluation order — important rule

Includes are resolved **before jobs run**, aur even before job-level variables are meaningful. Isliye:

```yaml
variables:
  TEMPLATE_REF: main

include:
  - project: 'platform/ci/templates'
    ref: $TEMPLATE_REF
    file: 'maven.yml'
```

Ye pattern reliable nahi hai. Custom variables include resolution ke liye predictably available nahi hote.

Kuch limited predefined variables include context mein use ho sakte hain, lekin custom project/group/YAML variables ko include fields mein expect karna classic mistake hai.

### Merge behavior mental model

```text
Top-level .gitlab-ci.yml
        │
        ├── includes processed
        │
        ▼
Merged configuration
        │
        ├── duplicate mapping keys merged
        ├── arrays usually replaced, not appended
        └── top-level/local explicit config often wins
```

Practical rules:

1. Same job name included aur top-level dono jagah ho toh merge/override behavior confusing ho sakta hai.
2. `rules` array merge nahi hoti; usually replacement scope wins.
3. Include order matter kar sakta hai jab multiple includes same key override karte hain.
4. Duplicate job names avoid karo; unique naming convention rakho.
5. `extends` se job templates reuse karo, lekin arrays ka merge behavior yaad rakho.

Example:

```yaml
include:
  - local: '.gitlab/ci/base.yml'

test:
  extends: .base-test
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
```

Yahan `rules` replace hoti hai, append nahi hoti.

### "Pipeline could not be created" internally kya mean karta hai?

GitLab ko pipeline banane ke liye config resolve aur validate karna padta hai. Failure ke common internal reasons:

| Category | Examples |
|---|---|
| Missing config | `.gitlab-ci.yml` expected path pe nahi hai |
| Custom path mismatch | Settings mein `CI_CONFIG_PATH` galat file point kar raha hai |
| YAML syntax issue | Invalid indentation, tabs, malformed mapping |
| GitLab schema issue | Unknown keyword, job without `script`, invalid `stage` |
| Include resolution failure | Remote 404, project permission denied, template unavailable |
| Nested include limit | Bahut zyada chained includes |
| Invalid DAG | `needs` references job jo pipeline mein include nahi hua |
| Duplicate/conflicting definitions | Same job name multiple places mein unpredictable merge |
| Unsupported variable in include | Custom variable include `project/ref/file` mein use hua |
| Mixed legacy syntax | `rules` aur `only/except` ka inconsistent mixing |

### Include production pitfalls

| Pitfall | Symptom | Fix |
|---|---|---|
| Remote include unavailable | Pipeline invalid/creation failed | Trusted internal template project use karo; URL pinning |
| Bot/user lacks permission for included project | Works for admin, fails for scheduler/bot | Include target project permission verify karo |
| `include:local` inside remote/template file | Local path resolve nahi hota | Remote/template files self-contained rakho |
| Too many nested includes | Hard to debug, limit risk | Flat template structure; max 2-3 levels |
| Duplicate job names | Random job override | Naming convention: `.python-test`, `maven-test`, etc. |
| Custom variable in include | Pipeline cannot be created | Only supported predefined variables use karo |
| Mixing `rules` and `only/except` | Confusing MR/branch behavior | New pipelines mein only `rules` use karo |

### ✅ Topic 1.2 — Key Takeaways / Interview Questions

**Q: Include kab evaluate hota hai?**
Pipeline creation time pe, jobs se pehle. Isliye job-level custom variables include ke liye reliable nahi hote.

**Q: `include:remote` ka security risk kya hai?**
External URL se CI config aa sakti hai. Agar URL compromise ho ya permission model weak ho, toh pipeline logic change ho sakta hai.

**Q: "Pipeline could not be created" ka common reason?**
Config missing, invalid schema, include resolution failure, invalid `needs`, duplicate job definitions, unsupported variable usage.

**Q: `rules` merge hoti hai ya replace?**
Usually replace. Arrays merge nahi hoti. Isliye included `rules` ko top-level `rules` se override kiya ja sakta hai.

---

## 1.3 Variables & Precedence Hierarchy

Variables GitLab CI ka sabse common production bug source hain. Ek hi variable name multiple places mein define ho sakta hai:

- Instance variables
- Group variables
- Subgroup variables
- Project variables
- `.gitlab-ci.yml` global variables
- Job variables
- dotenv reports
- Pipeline trigger variables
- Manual job variables
- Policy variables, if enabled

### Practical precedence model

Important caveat:

> Variable precedence GitLab version, instance settings, execution policies, scan policies, aur feature availability ke saath shift kar sakta hai.
> Apne self-hosted GitLab CE version pe actual behavior verify karo. Neeche diya gaya order ek practical architect model hai, absolute law nahi.

Common highest-to-lowest pattern:

```text
Highest precedence
  │
  ├── Pipeline execution policy / scan execution policy variables, if used
  ├── Manual job variables
  ├── Pipeline variables: run pipeline form, schedule, API, trigger, downstream
  ├── Project CI/CD variables from UI
  ├── Group CI/CD variables, closest subgroup wins
  ├── Instance CI/CD variables
  ├── dotenv report variables
  ├── Job-level variables in .gitlab-ci.yml
  ├── Global variables in .gitlab-ci.yml
  └── Predefined variables, mostly lowest; avoid overriding
Lowest precedence
```

### Example: kaun jeetega?

```yaml
# .gitlab-ci.yml
variables:
  APP_ENV: "global-yaml"

build:
  stage: build
  variables:
    APP_ENV: "job-yaml"
  script:
    - echo "$APP_ENV"
```

Case 1: Koi UI variable nahi
Output:

```text
job-yaml
```

Reason: job-level YAML variable global YAML variable ko override karta hai.

Case 2: Project UI mein `APP_ENV=project-ui` set hai
Likely output:

```text
project-ui
```

Reason: project UI variable usually YAML variables ko outrank karta hai.

Case 3: Group aur subgroup dono mein variable hai
Closest subgroup wins.

```text
platform
  APP_ENV=group-platform

platform/apps
  APP_ENV=subgroup-apps

platform/apps/fastapi-service
  no project variable
```

Effective value:

```text
subgroup-apps
```

### Variable types: masked, protected, file, regular

| Type | Purpose | Behavior | Common trap |
|---|---|---|---|
| Regular variable | Plain env var | Value available in job env | Secret leak if logged |
| Masked variable | Hide value in job logs | Logs mein redacted | Minimum length and character constraints |
| Protected variable | Restrict to protected branches/tags | Not available in normal feature branch or MR pipelines | Prod secret expected in MR test |
| File-type variable | Value written to temp file | Env var contains file path, not content | Treating `$KUBECONFIG` as file content |
| Environment-scoped variable | Variable per environment | Useful for deploy targets | CE/paid tier limitations verify karo |

### Masked variables

Masking ka matlab hai job logs mein value appear nahi hogi. Lekin masking **access control nahi** hai. Jo job variable access kar sakta hai, wo use print/transform/upload kar sakta hai unless network/artifact controls hain.

Masking requirements practical points:

- Value usually minimum length requirement satisfy karni hoti hai, commonly 8 characters.
- Special characters ya unsupported formats masking fail kar sakte hain.
- Masking log redaction ke liye hai, secret storage policy nahi.

Example:

```text
VAR_ACCESS_TOKEN=glpat-abcdef123456
```

Job log:

```text
VAR_ACCESS_TOKEN=[MASKED]
```

Lekin agar script:

```yaml
script:
  - echo "token is ${VAR_ACCESS_TOKEN:0:5}..."
```

to partial value leak ho sakta hai.

### Protected variables

Protected variable sirf protected branches aur protected tags ki pipelines mein available hota hai.

Critical gotcha:

> Merge request pipelines ko protected variables nahi milte, even if MR target is `main` and `main` is protected.

Isliye:

```yaml
test-mr:
  script:
    - echo "$PROD_DB_PASSWORD"
```

MR pipeline mein empty/unset ho sakta hai.

Correct pattern:

```text
MR pipeline:
  use dummy/test variables or non-secret defaults

Branch pipeline on protected main:
  use protected prod variables

Tag pipeline on protected tag:
  use protected release variables
```

### File-type variables

File-type variable ka value Runner ek temporary file mein likhta hai aur environment variable us file ka path deta hai.

Example: kubeconfig

GitLab UI:

```text
Key: DEV_KUBECONFIG
Type: File
Value:
apiVersion: v1
kind: Config
...
```

Pipeline:

```yaml
deploy-dev:
  image: bitnami/kubectl:latest
  script:
    - kubectl --kubeconfig "$DEV_KUBECONFIG" get pods
```

Wrong:

```yaml
script:
  - echo "$DEV_KUBECONFIG" > kubeconfig
```

Kyunki `$DEV_KUBECONFIG` content nahi, **path** hai.

File-type use cases:

- kubeconfig
- SSH private key
- Maven `settings.xml`
- Docker config.json
- service account JSON
- TLS cert/key bundles

### Variable precedence bites — real production examples

| Situation | Symptom | Root cause |
|---|---|---|
| Prod secret protected, MR test fails | `PROD_DB_PASSWORD: unbound variable` | Protected variables MR pipelines mein nahi milte |
| Developer changes YAML variable, old value persists | Pipeline uses UI value | Project UI variable YAML ko override karta hai |
| Group variable expected, subgroup value used | Unexpected config | Closest subgroup wins |
| Masked variable visible in logs | Secret leak | Value too short/special chars or partial expansion |
| kubeconfig script fails | kubectl cannot parse | File-type variable path treated as content |
| dotenv variable overrides intended job variable | Weird runtime config | dotenv reports can override lower-precedence variables |
| Predefined variable overridden accidentally | Pipeline behavior breaks | `CI_*` variables ko custom logic ke liye redefine mat karo |

### Recommended secret placement strategy

| Secret type | Scope | Protection |
|---|---|---|
| Non-secret defaults | Group YAML or group variables | Unprotected |
| Shared test credentials | Group/subgroup | Unprotected or masked |
| SonarQube token | Subgroup/group | Masked |
| Registry robot token | Project/group | Masked |
| Prod DB password | Project | Protected + masked |
| Prod kubeconfig | Project | Protected + file-type |
| Vault/AppRole secret ID | Project/environment | Protected + masked, ideally short-lived |
| Maven private repo password | Project | File-type settings.xml or masked variables |

Rule:

> Secrets ko jitna narrow scope possible ho, wahan rakho. Group-wide prod secret convenience deta hai lekin blast radius badhata hai.

### ✅ Topic 1.3 — Key Takeaways / Interview Questions

**Q: Variable precedence ka practical rule?**
Policy/manual/pipeline variables generally upar, phir project UI, group closest subgroup, instance, dotenv, job YAML, global YAML. Version-dependent hai, verify karo.

**Q: Protected variable MR pipeline mein kyun nahi milta?**
Protected variables sirf protected branch/tag pipelines mein available hote hain. MR pipeline alag category hai.

**Q: File-type variable ka env var kya contain karta hai?**
File ka path, content nahi.

**Q: Masking ka limitation?**
Masking log redaction hai, access control nahi. Partial printing, transformation, artifact upload se leak ho sakta hai.

**Q: Project UI variable vs YAML variable?**
Usually project UI variable YAML ko override karta hai.

---

## 1.4 Artifacts vs Cache — Guaranteed Output vs Best-Effort Optimization

Simple mantra:

```text
Artifacts = truth.
Cache = speed.
```

Pipeline correctness artifacts pe depend karni chahiye, cache pe nahi.

### Conceptual difference

```text
ARTIFACT FLOW:
Job produces file
    │
    ▼
Uploaded to GitLab storage/object storage
    │
    ▼
Downloaded by later jobs / available in UI / reports parsed
    │
    ▼
Expected to exist if upload succeeded and not expired


CACHE FLOW:
Job restores dependency directory
    │
    ▼
Runs faster if cache exists
    │
    ▼
May upload updated cache
    │
    ▼
Can be missing, stale, corrupted, purged, or overwritten
```

| Aspect | Artifacts | Cache |
|---|---|---|
| Purpose | Job outputs, reports, packages | Dependency/package reuse |
| Guarantee | Expected output mechanism | Best-effort optimization |
| Storage | GitLab server/object storage | Runner local storage or distributed cache |
| Between jobs | Yes, via stage/needs/download | Yes, via cache key |
| UI download | Yes | Usually not primary |
| Reports | JUnit, coverage, security reports | No |
| Failure behavior | Missing artifact can break downstream | Missing cache should only slow job |
| Corruption risk | Lower, but expiry/upload issues possible | Higher: stale/race/corruption |
| Use for `.m2/repository` | No | Yes |
| Use for built JAR | Yes | No |
| Use for test reports | Yes | No |

### Cache keys

Cache key decide karta hai cache reuse ka scope.

```yaml
cache:
  key:
    prefix: maven-${CI_JOB_NAME}
    files:
      - pom.xml
  paths:
    - .m2/repository
```

Meaning:

- `prefix`: logical namespace, example job name
- `files`: content-based hash input, example `pom.xml`
- Effective key roughly:

```text
maven-maven-test-<hash-of-pom.xml>
```

Lock/dependency file pe key base karna best practice hai:

- Maven: `pom.xml`
- Python pip: `requirements.txt`
- Poetry: `poetry.lock`
- uv: `uv.lock` or `pyproject.toml` depending setup
- Node: `package-lock.json` / `yarn.lock`

### Cache policies

| Policy | Behavior | Use case |
|---|---|---|
| `pull-push` | Download cache at start, upload at end | Default-ish for dependency install jobs |
| `pull` | Download only | Test/build jobs that should not mutate cache |
| `push` | Upload only | Specialized cache warmup jobs |

Example:

```yaml
maven-test:
  cache:
    policy: pull
```

Test job ko dependencies chahiye, lekin cache upload nahi karna chahiye.

### Cache when

| Value | Behavior |
|---|---|
| `on_success` | Cache only save if job succeeds |
| `always` | Cache save even if job fails |

Default usually `on_success`. `always` tab use karo jab partial cache safe ho. Example: dependency download ho gaya lekin test fail hua — cache save karna useful ho sakta hai.

### Critical trap: cache restored before artifacts

Agar cache aur artifacts same path use karte hain, toh cache restore hone ke baad artifacts overwrite kar sakte hain.

Bad:

```yaml
build:
  cache:
    paths:
      - target/
  artifacts:
    paths:
      - target/
```

Better:

```yaml
build:
  cache:
    paths:
      - .m2/repository
  artifacts:
    paths:
      - dist/
```

Rule:

> Cache source/dependency dirs ke liye, artifacts output dirs ke liye. Same path overlap avoid karo.

### Cache miss/corruption behavior

| Scenario | Expected behavior | Design response |
|---|---|---|
| Cache miss | Dependencies download from scratch | Pipeline should still pass |
| Cache stale | Old deps used | Key on lock files |
| Cache corrupted | Weird compile/test failures | Unique prefixes, fallback keys, cache reset strategy |
| Concurrent jobs same key | Overwrite/race | Use `prefix: ${CI_JOB_NAME}` or branch-specific keys |
| Cache upload fails | Job may still succeed | Treat cache as optimization, not correctness |
| Cache deleted by retention | Next job slower | Acceptable; don't depend on cache for correctness |

### Cache fallback keys

Fallback keys ka idea:

```yaml
cache:
  key:
    files:
      - requirements.txt
  fallback_keys:
    - pip-${CI_DEFAULT_BRANCH}
  paths:
    - .cache/pip
```

Behavior:

1. Exact key try karo.
2. Miss ho toh fallback keys order mein try karo.
3. Koi cache na mile toh bina cache ke job chalo.

### Artifacts examples

#### JUnit test report

```yaml
pytest:
  stage: test
  script:
    - pytest -q --junitxml=junit.xml
  artifacts:
    when: always
    reports:
      junit: junit.xml
    expire_in: 7 days
```

`when: always` is important for test reports. Agar test fail hota hai, tab bhi JUnit XML upload hona chahiye taaki MR UI mein failure dikhe.

#### Build output

```yaml
mvn-package:
  stage: build
  script:
    - mvn -B -DskipTests package
  artifacts:
    paths:
      - target/*.jar
    expire_in: 1 week
```

#### dotenv report

```yaml
prepare-env:
  stage: .pre
  script:
    - echo "RESOLVED_IMAGE=registry.example.com/team/app:sha-$CI_COMMIT_SHORT_SHA" > build.env
  artifacts:
    reports:
      dotenv: build.env
```

Downstream jobs ko `RESOLVED_IMAGE` env var milega. Dotenv reports powerful hain lekin precedence aur security ka dhyan rakho.

### ✅ Topic 1.4 — Key Takeaways / Interview Questions

**Q: Artifact vs cache?**
Artifact job ka official output hai. Cache best-effort speed optimization hai.

**Q: Cache missing ho toh pipeline fail hona chahiye?**
Nahi. Pipeline cache ke bina bhi kaam karna chahiye. Fail ho toh design galat hai.

**Q: Same path cache/artifacts ka risk?**
Cache restore artifacts se pehle ho sakta hai, isliye overlap se stale/overwrite issues aate hain.

**Q: Test reports ke liye kya use karo?**
`artifacts:reports:junit`, aur failure pe bhi chahiye toh `artifacts:when: always`.

**Q: Maven cache kya karna chahiye?**
`.m2/repository` cache karo, `target/` artifact karo.

---

# 📘 TOPIC 2 — GitLab Groups, Subgroups & Project Structure for Platform Teams

## 2.1 Group → Subgroup → Project Hierarchy

Platform team ke liye GitLab hierarchy sirf folders nahi hai. Ye boundary hai:

- permissions
- CI/CD variable inheritance
- runner scope
- registry namespace
- policy enforcement
- secret blast radius

Example structure:

```text
platform
├── ci
│   ├── runner-config
│   └── templates
├── security
│   ├── policies
│   └── secret-scanning
├── images
│   ├── python-base
│   └── java-base
└── apps
    ├── fastapi-service
    └── springboot-service
```

### Permission inheritance model

```text
Group: platform
   members:
      platform-eng: Maintainer

Subgroup: platform/apps
   inherits platform members

Project: platform/apps/fastapi-service
   inherits platform and apps members
```

Important rule:

> GitLab permissions are generally additive/inherited. You cannot easily "subtract" access at a lower level. If a user has Maintainer in parent group, adding Reporter in child project usually does not reduce effective access.

Isliye structure design karte waqt:

- Broad access ko top group pe mat do agar lower projects restrict karne hain.
- Sensitive projects ko separate group/subgroup boundary mein rakho.
- Direct project membership ko exception ke liye use karo, primary control nahi.

### Recommended role boundaries

| Level | Purpose | Typical role |
|---|---|---|
| Top group `platform` | Platform engineering shared assets | Maintainer/Owner for platform leads |
| Subgroup `platform/ci` | CI templates, runner config | Maintainer for CI owners |
| Subgroup `platform/apps` | Business services | Developer for app teams |
| Project `fastapi-service` | Service code + deploy secrets | Maintainer restricted to release owners |
| Project `platform/images/python-base` | Shared base images | Maintainer for image owners |

---

## 2.2 Runner Scope — Instance vs Group vs Project

Runner scope decide karta hai kaunse projects jobs ko kis runner pe bhej sakte hain.

| Runner scope | Available to | Best for | Risk |
|---|---|---|---|
| Instance runner | Whole GitLab instance | Generic shared CI | Too broad for sensitive deploy jobs |
| Group runner | Group and subgroups | Platform/team runners | Group variable/permission leakage if careless |
| Project runner | Single project | Isolated prod/deploy runners | Operational overhead |

Teri self-hosted 16GB VM ke liye practical pattern:

```text
Group: platform
Runner: platform-docker-runner
Tags: docker, devsecops-net, linux
Executor: docker
Network: devsecops-net
```

Projects under `platform` group use this runner. Instance-wide shared runner ko sensitive deploy jobs ke liye avoid karo.

### Runner selection mechanism

Runner selection depends on:

- runner scope
- tags
- protected/unprotected status
- group/project runner settings
- concurrency
- online status
- executor compatibility

Example job:

```yaml
build:
  tags:
    - docker
    - devsecops-net
```

Agar runner tags match nahi karte, job pending rahega.

---

## 2.3 CI/CD Variable Inheritance — Secret Kahan Rakhein?

Group variables recursively inherit hote hain. Subgroup variables bhi inherit hote hain. Same name group aur subgroup mein ho toh closest subgroup wins.

```text
platform
  REGISTRY_PREFIX=registry.gitlab.example.com/platform

platform/apps
  REGISTRY_PREFIX=registry.gitlab.example.com/platform/apps

platform/apps/fastapi-service
  no variable
```

Effective:

```text
registry.gitlab.example.com/platform/apps
```

### Where does a secret belong?

| Secret/config type | Best scope | Reason |
|---|---|---|
| Registry host, default image, non-secret Maven options | Group | All apps need it |
| SonarQube token for team | Subgroup/group | Team-wide but not instance-wide |
| Prod DB password | Project protected | Narrow blast radius |
| Prod kubeconfig | Project protected file-type | Only deploy-prod needs it |
| MR test dummy secret | Project unprotected or YAML default | MR pipelines need non-secret value |
| Shared base image pull token | Target image project + job token allowlist | Cross-project trust boundary |
| Vault AppRole secret-id | Project/environment | Short-lived, narrow use |

Rule:

> Convenience ke liye prod secret group-wide mat karo. Group variables inheritance ke saath bohot door tak chal jate hain.

---

## 2.4 Container Registry Path Mapping & Promotion

GitLab built-in registry path project namespace se map hota hai:

```text
registry.gitlab.example.com/<group>/<subgroup>/<project>[:tag]
```

Examples:

```text
registry.gitlab.example.com/platform/apps/fastapi-service:sha-8f3a1c2
registry.gitlab.example.com/platform/apps/fastapi-service:v1.4.0
registry.gitlab.example.com/platform/apps/springboot-service:main-20260109
```

Inside pipeline:

```yaml
script:
  - echo "$CI_REGISTRY_IMAGE"
```

Possible output:

```text
registry.gitlab.example.com/platform/apps/fastapi-service
```

### Build Once, Promote Anywhere registry pattern

```text
Build:
  kaniko builds:
    registry.../platform/apps/fastapi-service:sha-8f3a1c2

Test/scan:
  use same digest

Promotion:
  tag v1.4.0 points to same digest

Deploy:
  dev   -> digest sha-8f3a1c2
  stage -> digest sha-8f3a1c2
  prod  -> digest sha-8f3a1c2
```

Best practice:

> Tags mutable convenience hain. Digest immutable truth hai. Production deploy mein digest pin karo.

Example:

```yaml
promote-prod:
  stage: deploy
  rules:
    - if: $CI_COMMIT_TAG
  script:
    - echo "Deploy image digest $CI_COMMIT_SHA"
```

Better:

```text
Deploy manifest/image reference:
  registry.gitlab.example.com/platform/apps/fastapi-service@sha256:<digest>
```

### Registry path pitfalls

| Pitfall | Impact | Fix |
|---|---|---|
| Project path change | Registry tags/path issues, migration complexity | Namespace planning upfront |
| Subgroup path confusion | `$CI_REGISTRY_IMAGE` longer than expected | Echo variable before push |
| Cross-project pull | 401/403 | Job token allowlist/target project permission |
| Mutable tag promotion | Tested image guarantee weak | Digest pin |
| Local registry storage | VM crash = image loss | Object storage/backup strategy |
| Tag retention explosion | Storage bloat | Registry retention policies/GC |

---

## 2.5 Protected Branches, Environments, Approvals — CE Reality

GitLab CE mein governance features ka tier split samajhna important hai. Assume mat karo ki sab approvals/protected environments CE mein available hain.

### Protected branches

Protected branches branch-level control dete hain:

- who can push
- who can merge
- who can force push
- whether pipeline must succeed
- whether code owner approval required, depending tier/feature

Recommended trunk-based `main` protection:

| Setting | Recommendation |
|---|---|
| Allowed to merge | Maintainers |
| Allowed to push | No one, or Maintainers only if hotfix process exists |
| Allowed to force push | No one |
| Require pipeline to succeed | Yes |
| Require approval | Yes if available in your tier |
| Code owner approval | Yes if available and configured correctly |

Gotcha:

> Users allowed to push directly to protected branch can bypass MR process unless you restrict push access. Trunk-based CI/CD ke liye "allowed to merge = Maintainers, allowed to push = No one" usually safer hai.

### Merge request approvals

Basic approvals aur advanced approval rules tier-dependent hain.

CE/free reality:

- Users may be able to approve MRs.
- Strict required approval rules, multiple approval rules, code owner required approvals, approval policies jaise advanced features paid tiers mein zyada robust hote hain.

CE-friendly fallback:

```yaml
merge-gate:
  stage: .post
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
  when: manual
  script:
    - echo "Manual gate. Combine with protected branch pipeline requirement."
```

Lekin manual job alone strong governance nahi hai. Real control:

```text
protected main
+ required pipeline success
+ restricted merge role
+ optional manual gate
+ external audit/policy if needed
```

### Environments

Environment deploy target represent karta hai:

```yaml
deploy-dev:
  stage: deploy
  environment:
    name: development
    url: https://dev.example.com
  script:
    - echo "Deploy to dev kind cluster"
```

Environments useful hain:

- deployment tracking
- environment URLs
- scoped variables, if available
- protected environments, if tier supports
- deployment approvals, if tier supports
- deploy freeze, if tier supports

### Protected environments and deployment approvals

Paid-tier caveat:

> Protected environments, deployment approvals, advanced environment controls generally are not fully available in CE. Apne GitLab edition/version mein Settings > CI/CD > Protected environments check karo.

Agar available ho to:

- production environment protect karo
- deploy access restrict karo
- required approvals configure karo
- deploy freeze windows use karo

Important:

> Protected environment tabhi effective hota hai jab deploy job `environment` declaration use karta ho.

### CE-friendly production gate pattern

```text
MR:
  run tests with non-secret variables

Merge to main:
  protected branch requires pipeline success
  Maintainers merge only

Tag v*:
  protected tag pipeline
  prod secrets available because protected
  deploy-prod manual or automatic based policy
```

Example:

```yaml
deploy-prod:
  stage: deploy
  rules:
    - if: $CI_COMMIT_TAG
  when: manual
  environment:
    name: production
  script:
    - kubectl --kubeconfig "$PROD_KUBECONFIG" rollout status deployment/app
```

### ✅ Topic 2.5 — Key Takeaways

**Q: CE mein strongest governance lever kya hai?**
Protected branches + required pipeline success + restricted merge role + protected variables.

**Q: Protected environment CE mein milega?**
Generally paid feature. Verify your instance.

**Q: MR approvals CE mein reliable blocking mechanism hain?**
Basic approvals optional ho sakte hain. Advanced required approval rules paid tiers mein stronger hain.

---

## 2.6 CI/CD Job Token Allowlist — Cross-Project Trust Boundary

Modern GitLab mein CI/CD job token default restricted hota hai. Job token generally sirf us project ke pipelines mein kaam karta hai jahan pipeline chal raha hai. Cross-project access chahiye toh target project/source ko allowlist mein add karna padta hai.

### Example: shared base image

```text
Source project:
  platform/apps/fastapi-service

Target project:
  platform/images/python-base
```

FastAPI pipeline wants:

```dockerfile
FROM registry.gitlab.example.com/platform/images/python-base:3.12
```

For job token to pull from target registry, target project must allow source project or appropriate group.

### Allowlist principles

| Principle | Why |
|---|---|
| Prefer exact project path over whole group | Smaller blast radius |
| Grant only needed permission | Read vs write vs repository access |
| Do not disable allowlist globally | Security regression |
| Audit allowlist changes | Cross-project access is supply-chain boundary |
| Use fine-grained permissions if available | Reduces token capability |

### Pitfalls

| Pitfall | Risk | Fix |
|---|---|---|
| Whole group allowlist | Broad access | Exact project |
| Repository write permission | Job token push commits | Only registry read/push as needed |
| Allowlist disabled | Unrestricted cross-project access | Keep default restriction |
| Missing allowlist | 401/403 registry pull/push | Add target project allowlist |

### ✅ Topic 2 — Key Takeaways / Interview Questions

**Q: Group hierarchy ka main purpose?**
Permission, variable, runner, registry, policy boundary.

**Q: Inherited access ko lower level pe reduce kar sakte hain?**
Generally nahi. Permissions additive/inherited hote hain. Separate boundary design karo.

**Q: Registry path kya hota hai?**
`host/group/subgroup/project:tag`.

**Q: Build Once promote anywhere ke liye kya pin karna chahiye?**
Digest, not mutable tag.

**Q: Job token allowlist kyun important?**
Cross-project registry/repo access ka security gate hai.

**Q: CE mein production approvals ka realistic pattern?**
Protected branch + required pipeline + protected variables + manual tag deploy gate. Paid protected environments/approvals agar available ho toh use karo.

---

# 📘 TOPIC 3 — Writing Your First Real Pipeline: Hello-World → Maven/Pip Build

## 3.1 Minimal Working Pipeline Anatomy

Ek production-minded `.gitlab-ci.yml` ka skeleton:

```yaml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS
      when: never
    - if: $CI_COMMIT_BRANCH
    - if: $CI_COMMIT_TAG
    - if: $CI_PIPELINE_SOURCE == "web"
    - if: $CI_PIPELINE_SOURCE == "schedule"
    - if: $CI_PIPELINE_SOURCE == "api"
    - if: $CI_PIPELINE_SOURCE == "trigger"
    - if: $CI_PIPELINE_SOURCE == "pipeline"
    - if: $CI_PIPELINE_SOURCE == "parent_pipeline"

stages:
  - .pre
  - lint
  - test
  - build
  - package
  - deploy-dev

default:
  interruptible: true
  retry:
    max: 1
    when: script_failure

variables:
  PYTHON_VERSION: "3.12"
  JAVA_VERSION: "17"
```

### Keyword responsibilities

| Keyword | Scope | Purpose |
|---|---|---|
| `workflow:rules` | Pipeline | Decide pipeline banega ya nahi |
| `stages` | Pipeline | Stage order |
| `default` | Jobs | Default retry/interruptible/image/etc. |
| `variables` global | Pipeline | Default env vars |
| Job `rules` | Job | Job include/exclude |
| `image` | Job | Container image |
| `script` | Job | Commands |
| `cache` | Job/global | Dependency reuse |
| `artifacts` | Job | Outputs/reports |
| `environment` | Deploy job | Deployment tracking/gating |
| `needs` | Job | DAG shortcut |

### `rules` vs legacy `only/except`

New pipelines mein `rules` use karo.

Avoid mixing:

```yaml
old-job:
  only:
    - main

new-job:
  rules:
    - if: $CI_COMMIT_BRANCH == "main"
```

Ye YAML invalid necessarily nahi hoga, lekin behavior confusing ho sakta hai, especially MR pipelines ke context mein.

Rule:

> Ek pipeline mein either `rules` use karo, ya legacy `only/except`, mix nahi.

---

## 3.2 Pipeline Triggers & Duplicate Pipelines

`CI_PIPELINE_SOURCE` batata hai pipeline kaise trigger hua.

Common values:

| Value | Meaning |
|---|---|
| `push` | Git push, branch ya tag |
| `merge_request_event` | MR pipeline |
| `web` | UI se manual run |
| `schedule` | Scheduled pipeline |
| `api` | API triggered |
| `trigger` | Trigger token/API context |
| `pipeline` | Multi-project downstream pipeline |
| `parent_pipeline` | Parent-child child pipeline |
| `external` | External source |
| `chat` | ChatOps |
| `webide` | Web IDE |

### Critical gotcha: tag pipeline source is `push`

Tag pipeline ke liye:

```yaml
CI_PIPELINE_SOURCE == "push"
```

Tag detect karne ke liye:

```yaml
CI_COMMIT_TAG
```

Wrong:

```yaml
rules:
  - if: $CI_PIPELINE_SOURCE == "tag"
```

Correct:

```yaml
rules:
  - if: $CI_COMMIT_TAG
```

### Duplicate pipeline problem

Same event can create:

```text
branch pipeline
merge request pipeline
```

Example:

```text
Developer pushes to feature/login
feature/login ka open MR main into hai
```

GitLab can trigger both:

```text
push to feature/login branch
merge_request_event for MR
```

Fix with `workflow:rules`:

```yaml
workflow:
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS
      when: never
    - if: $CI_COMMIT_BRANCH
    - if: $CI_COMMIT_TAG
```

Logic:

```text
If MR pipeline exists, do not create duplicate branch pipeline for same branch push.
```

### Recommended workflow block for your setup

```yaml
workflow:
  rules:
    # MR pipelines for pre-merge validation
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"

    # Avoid duplicate branch pipeline when MR is open
    - if: $CI_COMMIT_BRANCH && $CI_OPEN_MERGE_REQUESTS
      when: never

    # Branch pipelines, especially main
    - if: $CI_COMMIT_BRANCH

    # Tag pipelines for releases
    - if: $CI_COMMIT_TAG

    # Manual/API/schedule/downstream triggers
    - if: $CI_PIPELINE_SOURCE == "web"
    - if: $CI_PIPELINE_SOURCE == "schedule"
    - if: $CI_PIPELINE_SOURCE == "api"
    - if: $CI_PIPELINE_SOURCE == "trigger"
    - if: $CI_PIPELINE_SOURCE == "pipeline"
    - if: $CI_PIPELINE_SOURCE == "parent_pipeline"
```

---

## 3.3 Maven / Spring Boot Pipeline

Goal:

1. Cache Maven dependencies.
2. Build JAR as artifact.
3. Run tests.
4. Publish JUnit reports to MR.
5. Keep `settings.xml` secrets out of repo.

### Maven base template

```yaml
.maven-base:
  image: maven:3.9-eclipse-temurin-17
  variables:
    MAVEN_OPTS: >-
      -Dmaven.repo.local=$CI_PROJECT_DIR/.m2/repository
      -Dorg.slf4j.simpleLogger.log.org.apache.maven.cli.transfer.Slf4jMavenTransferListener=warn
  cache:
    key:
      prefix: maven-${CI_JOB_NAME}
      files:
        - pom.xml
    paths:
      - $CI_PROJECT_DIR/.m2/repository
    policy: pull-push
    when: on_success
```

### Maven build job

```yaml
mvn-package:
  stage: build
  script:
    - mvn -B -DskipTests package
  artifacts:
    paths:
      - target/*.jar
    expire_in: 1 week
```

### Maven test job

```yaml
mvn-test:
  extends: .maven-base
  stage: test
  cache:
    policy: pull
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - mvn -B test
  artifacts:
    when: always
    reports:
      junit: target/surefire-reports/TEST-*.xml
    expire_in: 1 week
```

### Maven settings.xml pattern

Bad:

```text
repo mein settings.xml with username/password
```

Better:

GitLab UI:

```text
Key: MAVEN_SETTINGS
Type: File
Value: settings.xml content
```

Pipeline:

```yaml
mvn-deploy:
  extends: .maven-base
  stage: package
  rules:
    - if: $CI_COMMIT_TAG
  script:
    - mvn -B -s "$MAVEN_SETTINGS" deploy
```

Remember:

> File-type variable env var path deta hai, content nahi.

### Maven pitfalls

| Pitfall | Symptom | Fix |
|---|---|---|
| Cache `target/` | Stale classes/tests | Cache only `.m2/repository` |
| Same cache key for all jobs | Race/overwrite | `prefix: ${CI_JOB_NAME}` |
| `settings.xml` committed | Secret leak | File-type variable |
| Tests fail but JUnit missing | MR report absent | `artifacts:when: always` |
| Maven downloads every time | Slow pipeline | Key on `pom.xml`, verify cache restore |

---

## 3.4 Python FastAPI / pip Pipeline

Goal:

1. Cache pip wheels/downloads.
2. Install dependencies.
3. Run pytest.
4. Publish JUnit XML.
5. Optionally produce wheelhouse artifact for reproducible installs.

### Python base template

```yaml
.python-base:
  image: python:3.12-slim
  variables:
    PYTHON_VERSION: "3.12"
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
```

### Python install/wheel build

```yaml
python-install:
  extends: .python-base
  stage: build
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - python -m pip install --upgrade pip
    - pip install -r requirements.txt
    - pip wheel -r requirements.txt -w dist
  artifacts:
    paths:
      - dist/
    expire_in: 1 week
```

### Python test job

```yaml
python-test:
  extends: .python-base
  stage: test
  cache:
    policy: pull
  needs:
    - job: python-install
      artifacts: true
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - pip install --no-index --find-links=dist -r requirements.txt
    - pip install pytest
    - pytest -q --junitxml=junit-python.xml
  artifacts:
    when: always
    reports:
      junit: junit-python.xml
    expire_in: 1 week
```

Why this pattern is strong:

- `dist/` artifact hai, cache nahi.
- Test job official wheelhouse use karta hai.
- Cache corruption se pipeline correctness affected nahi hoti.
- JUnit report failure pe bhi upload hota hai.

### Python pitfalls

| Pitfall | Symptom | Fix |
|---|---|---|
| Cache key only branch name | Stale deps after requirements change | Key on `requirements.txt` |
| Python version change but same cache | ABI/wheel issues | Include Python version in prefix |
| Cache full virtualenv | Permission/corruption weirdness | Cache pip download/wheel dir |
| Test reports missing on failure | MR mein no JUnit | `artifacts:when: always` |
| Private PyPI creds in YAML | Secret leak | File-type variable/Vault |

---

## 3.5 `gitlab-ci.yml` Validation & Linting

Local YAML lint pass karna kaafi nahi. GitLab apna schema validate karta hai aur includes resolve karta hai.

### Lint approaches

| Method | Context | Use case |
|---|---|---|
| Local YAML linter | Syntax only | Formatting |
| `gitlab-ci-local` | Approximate simulation | Developer fast feedback |
| Generic CI Lint API | Basic GitLab schema | Quick validation |
| Project-specific CI Lint endpoint | Project context, includes, variables | Best for real pipeline validation |

Project-specific lint better hai kyunki wo project context mein config validate karta hai.

### Example project lint call

```bash
jq -Rs '{content: .}' .gitlab-ci.yml |
curl --request POST \
  --header "PRIVATE-TOKEN: $GITLAB_TOKEN" \
  --header "Content-Type: application/json" \
  --data @- \
  "https://gitlab.example.com/api/v4/projects/<PROJECT_ID>/ci/lint"
```

Replace `<PROJECT_ID>` with numeric project ID or URL-encoded path.

### Classic "locally valid but pipeline fails" cases

| Case | Why local lint misses it | GitLab behavior |
|---|---|---|
| Missing config at configured path | File exists locally but wrong repo path/ref | Missing CI config |
| Unknown GitLab keyword | YAML valid, schema invalid | Pipeline creation failed |
| Job without `script` | YAML valid | Invalid job |
| Stage undefined | YAML valid | Invalid config |
| `needs` points to excluded job | Static YAML ok | DAG invalid |
| Remote include 404/permission denied | Local file not checked | Include resolution failed |
| Nested includes too deep | Local tree looks fine | Include limit error |
| Duplicate job names | YAML anchors may hide it | Unpredictable merge |
| Custom variable in include | YAML valid | Unsupported include variable |
| Mix `rules` and `only/except` | YAML valid | Inconsistent behavior |

### Recommended validation workflow

```text
Developer IDE
  │
  ├── YAML formatting/linting
  ├── gitlab-ci-local for quick simulation
  │
  ▼
Pre-commit or CI
  ├── GitLab project CI Lint API
  ├── validate merged config
  └── fail fast before merge
```

### ✅ Topic 3 — Key Takeaways / Interview Questions

**Q: `workflow:rules` vs job `rules`?**
`workflow:rules` pipeline creation control karta hai. Job `rules` individual job inclusion control karta hai.

**Q: Duplicate MR + branch pipeline kaise roko?**
`workflow:rules` mein `CI_OPEN_MERGE_REQUESTS` use karke branch pipeline block karo jab open MR ho.

**Q: Tag pipeline ka source kya hota hai?**
`push`. Tag detect karne ke liye `$CI_COMMIT_TAG` use karo.

**Q: Maven cache kaise kare?**
`.m2/repository` cache karo, key `pom.xml` pe, prefix job name se, test job `policy: pull`.

**Q: Python pip cache kaise kare?**
`PIP_CACHE_DIR` set karo, cache key `requirements.txt`/lock file pe, Python version prefix mein.

**Q: JUnit reports kaise dikhao?**
`artifacts:reports:junit`, failure pe bhi chahiye to `artifacts:when: always`.

**Q: Lint API ka use?**
Project-specific lint endpoint best hai kyunki wo project context mein includes/config validate karta hai.

---

# 🎯 Final Top 5 Interview Gotchas for Day 2 — Corrected

## Gotcha 1: Tag pipeline ka source `tag` nahi, `push` hota hai

Wrong:

```yaml
rules:
  - if: $CI_PIPELINE_SOURCE == "tag"
```

Correct:

```yaml
rules:
  - if: $CI_COMMIT_TAG
```

Explanation: Tag pipeline GitLab mein exist karta hai, lekin `CI_PIPELINE_SOURCE` value `push` hoti hai. Tag presence `$CI_COMMIT_TAG` se detect karo.

---

## Gotcha 2: Protected variables MR pipelines mein nahi milte

Protected variable sirf protected branches/tags ki branch/tag pipelines mein available hota hai.

Even if:

```text
MR target = main
main = protected
```

MR pipeline ko protected variable **nahi** milega.

Interview answer:

> Prod secrets protected rakho, lekin MR tests ke liye dummy/non-secret variables use karo. Protected variable ko MR pipeline mein expect karna classic production bug hai.

---

## Gotcha 3: Cache best-effort hai, artifacts guaranteed output

Cache missing, stale, purged, corrupted, ya overwritten ho sakta hai.

Artifacts job ke official outputs hain. Pipeline correctness artifacts pe depend karni chahiye.

Examples:

| Data | Mechanism |
|---|---|
| Maven `.m2/repository` | Cache |
| Built JAR | Artifact |
| pytest wheelhouse | Artifact |
| JUnit XML | Artifact report |
| Coverage report | Artifact report |
| dotenv resolved image digest | Artifact report |

---

## Gotcha 4: `include` resolution jobs se pehle hota hai, aur remote/template includes pipeline creation ko break kar sakte hain

Includes resolve hone ke liye:

- file exist karna chahiye
- permission honi chahiye
- URL reachable hona chahiye
- template available hona chahiye
- nested include limit cross nahi honi chahiye

Custom variables include fields mein reliably use nahi kar sakte.

Interview answer:

> `.gitlab-ci.yml` valid YAML hona kaafi nahi. GitLab ko include resolve karna padta hai. Remote/template/project includes ka permission aur availability pipeline creation time pe matter karta hai.

---

## Gotcha 5: Variable precedence mein project UI YAML ko override kar sakta hai

Developer `.gitlab-ci.yml` mein variable change karta hai, push karta hai, phir bhi old value dikhti hai.

Reason:

Project UI variable usually YAML variable ko outrank karta hai.

Debug job:

```yaml
debug-vars:
  stage: .pre
  script:
    - echo "APP_ENV=$APP_ENV"
    - env | grep -E '^(APP_ENV|PYTHON_VERSION|MAVEN_OPTS)' | sort
```

Version caveat:

> Precedence GitLab version aur policies ke saath change kar sakta hai. Apne instance pe empirical test karo.

---

# 🧠 Day 2 Mental Model — One-Slide Version

```text
GitLab CI =
  YAML resolution
+ include merging
+ workflow filtering
+ variable precedence
+ DAG creation
+ Sidekiq state transitions
+ Runner job execution
+ artifact/cache lifecycle
+ registry namespace contract
+ group/project permission boundary
```

Platform design mantra:

```text
Group = reusable boundary.
Project = secret/deploy boundary.
Registry path = namespace contract.
Job token allowlist = cross-project trust boundary.
Cache = speed.
Artifacts = truth.
Protected variables = production guardrail.
Digest = immutable promotion unit.
```

---

# 🛠️ 30-Minute Lab Exercise After Commute

## Step 1: Create demo project

```text
platform/apps/fastapi-demo
```

Add:

```text
requirements.txt
test_app.py
.gitlab-ci.yml
```

## Step 2: Add workflow rules

Use the dedup `workflow:rules` block from Section 3.2.

## Step 3: Add Python test pipeline

```yaml
python-test:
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
    - pip install -r requirements.txt pytest
    - pytest -q --junitxml=junit.xml
  artifacts:
    when: always
    reports:
      junit: junit.xml
```

## Step 4: Test variable precedence

Project UI mein set karo:

```text
PYTHON_VERSION=3.11
```

YAML mein set karo:

```yaml
variables:
  PYTHON_VERSION: "3.12"
```

Debug job:

```yaml
show-python-version:
  stage: .pre
  script:
    - echo "$PYTHON_VERSION"
```

Observe which wins — project UI jeetega (verify on your instance).

## Step 5: Test protected variable behavior

Create variable:

```text
SECRET_TOKEN=supersecret123
Protected: yes
Masked: yes
```

Run:

1. Feature branch without MR
2. MR pipeline
3. Merge to protected main
4. Tag pipeline

Observe where variable is available.

## Step 6: Test cache invalidation

Change `requirements.txt`. Run pipeline. Observe cache key changes and dependency download behavior.

---

*Saved on 2026-12-08. Citation-safe. Variable precedence and job states are version-sensitive.*
