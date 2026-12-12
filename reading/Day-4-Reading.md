# 📘 Day 4 Reading — Shift-Left: Gitleaks + SonarQube Quality Gates

> Day 4 deep-dive guide — **user-supplied content, errata applied on save (2026-12-11):**
> (1) anti-pattern table had a CJK encoding glitch (`Leak扩大`) → replaced with English text;
> (2) `sonarsource/sonar-scanner-cli:5.0.1.4593` did not exist → corrected to the real tag **`5.0.1.3006`** (GitHub release 5.0.1.3006 / Docker Hub `5.0.1`), both occurrences;
> (3) Security Hotspots clarified: **hotspot rules + review ARE available in SonarQube Community Edition** — the paid differentiator is **taint analysis / injection vulnerability rules (Developer Edition+)**, not hotspot review itself; naming varies by version (Standard Experience vs MQR mode).
>
> **Day 1–3 scope assumed** (not repeated here): Git history immutability, GitLab CE + Runner + `devsecops-net`, `include: project:` + semver tag pinning, hidden dot-jobs as portable templates, `extends` arrays replace (never append), CE = protected branches + "Pipelines must succeed" + manual jobs (no Premium MR approvals/governance assumed).
>
> Day 4 fills the two Day 3 templates with real content:
>
> ```text
> platform/ci-templates/templates/gitleaks.yml
> platform/ci-templates/templates/sonarqube.yml
> ```
>
> And keeps one architectural truth:
>
> > **SonarQube Community Edition is not a GitLab MR decoration tool.**
> > CE mein native branch analysis / MR comments / taint analysis pe design mat karo. Gate via pipeline, triage via Sonar web UI, and pre-merge fast feedback via local linters/tests.
>
> Accuracy guardrails followed:
> - No invented stats/CVEs/breach counts.
> - Tool images pinned to specific versions in examples.
> - Uncertain feature/version/tier details marked as "verify on docs".
> - SonarQube CE vs paid edition distinction kept explicit.

---

# TOPIC 1 — Gitleaks: Secret Detection Deep Dive

## 1.1 Gitleaks internally kaise kaam karta hai?

Gitleaks ek Go binary hai jo secrets detect karta hai:

- Git repositories
- Working directories
- Files / stdin
- CI pipelines

Uska core detection model:

```text
Rules
  ├── regex patterns
  ├── keyword pre-filters
  ├── entropy thresholds
  └── allowlists
          │
          ▼
Scanner
  ├── Git history walker
  ├── Working tree walker
  └── File/stdin walker
          │
          ▼
Findings
  ├── rule ID
  ├── commit metadata
  ├── file path
  ├── line number
  ├── fingerprint
  └── secret value, optionally redacted
```

### History scan vs working-tree scan

| Mode | Kya scan karta hai | Use case | Limitation |
|---|---|---|---|
| Git history scan | Commits, blobs, diffs reachable from refs | Detect secrets already committed | Expensive on large repos |
| Working-tree scan `--no-git` | Files on disk, ignoring `.git` | Non-git dirs, generated configs, quick file scan | Misses deleted-but-still-in-history secrets |
| Staged/pre-commit scan | Local changes before commit | Developer shift-left | Misses history if only staged scanned |

Day 1 ka core lesson yahan directly apply hota hai:

```text
Commit mein secret ek baar gaya
        │
        ▼
New commit mein delete kar diya
        │
        ▼
Purani blob/commit abhi bhi history mein exist karti hai
        │
        ▼
Gitleaks history scan use karo, sirf working tree nahi
```

### `--log-opts` kya karta hai?

Gitleaks history scan internally commit range traverse karta hai. `--log-opts` tumhe `git log`-style scoping deta hai.

Examples:

```bash
# Full history
gitleaks detect --source .

# Only all refs
gitleaks detect --source . --log-opts="--all"

# Only commits between base and HEAD
gitleaks detect --source . --log-opts="MAIN_COMMIT..HEAD"

# Exclude merges
gitleaks detect --source . --log-opts="--no-merges"
```

Practical meaning:

```text
No --log-opts
  └── broader history scan

--log-opts with range
  └── scoped scan, faster, good for MR incremental gating
```

But important:

> Scoped MR scan only catches secrets introduced in that MR commit range.
> Existing historical secrets need scheduled full-history scans.

---

## 1.2 Gitleaks configuration: `.gitleaks.toml`

Gitleaks default rules use karta hai, lekin production mein tumhe custom config chahiye:

- false positives reduce karne ke liye
- org-specific token formats detect karne ke liye
- test fixtures allowlist karne ke liye
- baseline legacy findings manage karne ke liye

### Basic config structure

```toml
title = "Platform Gitleaks Config"

[extend]
useDefault = true

[[rules]]
id = "internal-api-token"
description = "Internal API token pattern"
regex = '''INT-API-[A-Z0-9]{20}'''
keywords = [
  "INT-API-",
]
entropy = 3.0

[allowlist]
description = "Global allowlist"
paths = [
  '''tests/fixtures/''',
  '''docs/examples/''',
  '''labs/''',
]
regexes = [
  '''AKIAFAKEFAKEFAKEFAKE''',
]
commits = [
  "0000000000000000000000000000000000000000",
]
stopwords = [
  "EXAMPLE",
  "FAKE",
  "PLACEHOLDER",
]
```

### Config scopes

| Scope | Where | Purpose |
|---|---|---|
| Built-in default rules | Gitleaks binary | Common cloud/token patterns |
| Repo `.gitleaks.toml` | Application repo | Local exceptions, repo-specific rules |
| Org/platform config | Central security repo or mirrored image | Standard baseline across all repos |
| CI-passed config | `--config` flag | Controlled rollout, versioned policy |

Production recommendation:

```text
Org baseline = central, versioned, pinned
Repo config = narrow exceptions only
Never allow repo to disable core rules silently
```

Options for delivering org config:

1. Bake config into internal mirrored Gitleaks image.
2. Store config in `platform/security/gitleaks-config` and copy it in CI using a pinned internal method.
3. Use file-type CI/CD variable for small configs.
4. Avoid runtime raw external fetch unless internal, pinned, authenticated, and air-gap-safe.

---

## 1.3 CI job design: production-grade Gitleaks gate

Tumhara Day 3 policy:

```text
Gitleaks = hard gate from day 1
stage = .pre
needs = []
allow_failure = false
```

Why `.pre` + `needs: []`?

```text
Expensive build/test se pehle secret check
        │
        ▼
Fail fast
        │
        ▼
Runner hours/network/save registry pushes protected from leaked secret
```

ASCII DAG placement:

```text
Push / MR
    │
    ▼
┌──────────────┐
│ gitleaks     │  stage .pre, needs []
│ hard gate    │  allow_failure: false
└──────┬───────┘
       │
       ▼
┌──────────────┐
│ lint/tests   │
└──────┬───────┘
       │
       ▼
┌──────────────┐
│ kaniko build │
└──────┬───────┘
       │
       ▼
┌──────────────┐
│ trivy/sonar  │
└──────────────┘
```

### Core command

```bash
gitleaks detect \
  --source . \
  --report-format json \
  --report-path gitleaks.json \
  --redact \
  --exit-code 1 \
  -v
```

Flags:

| Flag | Purpose |
|---|---|
| `--source .` | Scan current repo |
| `--report-format json` | Machine-readable report |
| `--report-path gitleaks.json` | Artifact upload path |
| `--redact` | Secret value ko report/log mein redact karo |
| `--exit-code 1` | Findings hone par non-zero exit |
| `-v` | Verbose logs, but ensure redaction |

### Exit code meaning

| Exit code | Meaning |
|---|---|
| 0 | Clean, no findings |
| non-zero | Findings or error |
| 1 typical | Leaks found, depending config/version |

CI job should treat any non-zero as failure unless explicitly report-only.

### Redaction is not optional

Bad:

```yaml
script:
  - gitleaks detect --source . -v
```

Risk:

```text
Found secret can appear in job log
Job log can be visible to project members
Secret leak becomes CI leak
```

Good:

```yaml
script:
  - gitleaks detect --source . --redact --report-format json --report-path gitleaks.json
```

Still careful:

- Artifacts can contain redacted report, but metadata may reveal paths/commits.
- Restrict artifact access where needed.
- Never `echo` secret variables.
- Avoid `set -x` around secret scanning unless redaction verified.

---

## 1.4 False positives at scale: allowlist vs suppression vs baseline

False positives inevitable hain:

- test fixtures
- example keys
- documentation placeholders
- generated files
- legacy encoded blobs
- random high-entropy strings

But response strategy matters.

| Strategy | Meaning | When use | Danger |
|---|---|---|---|
| Fix | Remove real secret, rotate, replace with variable/Vault | Real credential | None, correct path |
| Allowlist path | Ignore certain directories/files | Test fixtures, docs | Can hide real secret in same path |
| Allowlist regex | Ignore specific fake/example pattern | Known placeholder | Overly broad regex = blindfold |
| Allowlist commit | Ignore specific historical commit | Known legacy false positive | Commit rewriting changes SHA |
| Rule suppression | Disable/modify rule | Rule genuinely bad for org | Weakens detection |
| Baseline | Accept existing findings temporarily, block new ones | Legacy repo onboarding | Technical debt can become permanent |

### “Ignore” vs “Fix”

```text
Real secret found:
  rotate/revoke first
  then remove from code/history
  then allowlist only if needed for non-secret pattern

False positive:
  prove it is fake/test/example
  then allowlist narrowly
  add comment/owner/expiry
```

Never do:

```text
real secret → allowlist → sleep
```

### Review checklist for a real finding

```text
1. What credential is it?
   - cloud key? DB password? SSH private key? API token?

2. Is it active?
   - check provider/account logs
   - check service usage

3. What is blast radius?
   - repo visibility
   - forks/mirrors/backups
   - CI artifacts/logs
   - developer clones

4. Rotate/revoke immediately?
   - YES before history cleanup

5. Where was it used?
   - app config
   - infra scripts
   - pipelines
   - local developer machines

6. Remove from current code?
   - replace with CI variable/Vault/secret manager

7. Purge history?
   - git filter-repo / BFG

8. Coordinate force-push?
   - team re-clone required

9. Post-mortem?
   - how did it enter?
   - was pre-commit hook missing?
   - was CI scan missing?
   - was developer training missing?
```

---

## 1.5 Found-secret incident playbook — order matters

```text
Secret discovered
       │
       ▼
1. ROTATE / REVOKE CREDENTIAL
       │
       ▼
2. AUDIT USAGE AND EXPOSURE
       │
       ▼
3. REMOVE FROM CURRENT CODE
       │
       ▼
4. PURGE GIT HISTORY
       │
       ▼
5. FORCE-PUSH + TEAM COORDINATION
       │
       ▼
6. POST-MORTEM + PREVENTION
```

### Why rotate first?

History rewrite takes time. During that window:

- repo may already be cloned
- mirrors may exist
- backups may exist
- CI artifacts may exist
- attacker may already have token

Deleting line or rewriting history does not un-leak a live credential.

### Why “just delete the line” is useless

```text
commit A: password = real-secret
commit B: password removed
```

Git still has:

```text
commit A blob containing real-secret
```

Unless you rewrite history and ensure all clones/mirrors/backups are handled, secret remains recoverable.

---

## 1.6 Template artifact: `platform/ci-templates/templates/gitleaks.yml`

Ye Day 3 contract compliant hai:

- dot-prefixed hidden base job
- ready-to-run visible job
- pinned image
- `tags: [docker]`
- `.pre`
- `needs: []`
- hard gate by default
- report artifact always uploaded
- redaction enabled

```yaml
# platform/ci-templates/templates/gitleaks.yml

.gitleaks-base:
  stage: .pre
  needs: []
  tags:
    - docker
  image: zricethresearch/gitleaks:v8.18.4
  interruptible: true
  variables:
    GIT_DEPTH: "0"
    GITLEAKS_REPORT: "gitleaks.json"
    GITLEAKS_CONFIG_FILE: ".gitleaks.toml"
    GITLEAKS_LOG_OPTS: ""
  artifacts:
    when: always
    paths:
      - $GITLEAKS_REPORT
    expire_in: 7 days
    # If your GitLab edition/version supports native secret detection reports,
    # you may additionally enable:
    # reports:
    #   secret_detection: $GITLEAKS_REPORT
    # Verify on docs for your GitLab CE version/tier.
  before_script:
    - |
      if [ -n "${GITLEAKS_CONFIG_FILE:-}" ] && [ -f "$GITLEAKS_CONFIG_FILE" ]; then
        export GITLEAKS_CONFIG_FLAG="--config $GITLEAKS_CONFIG_FILE"
      else
        export GITLEAKS_CONFIG_FLAG=""
      fi
  script:
    - |
      set -eu

      REPORT="${GITLEAKS_REPORT:-gitleaks.json}"

      # shellcheck disable=SC2086
      gitleaks detect \
        --source . \
        ${GITLEAKS_CONFIG_FLAG} \
        ${GITLEAKS_LOG_OPTS} \
        --report-format json \
        --report-path "${REPORT}" \
        --redact \
        --exit-code 1 \
        -v

gitleaks_gate:
  extends: .gitleaks-base
  allow_failure: false
```

### Notes for production scaling

Full history with `GIT_DEPTH: "0"` simple but expensive.

For larger repos, use incremental MR scanning + scheduled full scans.

Example conceptual incremental script:

```yaml
script:
  - |
    set -eu

    REPORT="${GITLEAKS_REPORT:-gitleaks.json}"

    if [ "${CI_PIPELINE_SOURCE:-}" = "merge_request_event" ] && [ -n "${CI_MERGE_REQUEST_TARGET_BRANCH_NAME:-}" ]; then
      git fetch --no-tags origin "${CI_MERGE_REQUEST_TARGET_BRANCH_NAME}"
      BASE="$(git merge-base FETCH_HEAD HEAD)"
      LOG_OPTS="--log-opts=${BASE}..HEAD"
    else
      LOG_OPTS=""
    fi

    # shellcheck disable=SC2086
    gitleaks detect \
      --source . \
      ${GITLEAKS_CONFIG_FLAG} \
      ${LOG_OPTS} \
      --report-format json \
      --report-path "${REPORT}" \
      --redact \
      --exit-code 1 \
      -v
```

Caveats:

- Incremental scan requires working `git` binary in image or job environment.
- If upstream Gitleaks image in your environment does not include `git`, mirror it with `git` installed.
- Incremental MR scan does not replace scheduled full-history scans.

Recommended rollout:

```text
Phase 1:
  full history on main/tag
  incremental on MR if feasible
  scheduled nightly full history

Phase 2:
  repo-specific allowlists
  org baseline config
  hard gate everywhere
```

---

## ✅ Topic 1 — Key Takeaways / Interview Questions

### Key takeaways

1. Gitleaks history scan catches secrets that were later deleted.
2. Working-tree scan is useful but insufficient for committed-secret detection.
3. `--log-opts` scopes history scan; good for MR incremental checks.
4. Hard gate should be `.pre` + `needs: []` + `allow_failure: false`.
5. `--redact` is mandatory to avoid leaking found secrets into CI logs.
6. Real secret = rotate first, then clean history.
7. Allowlists must be narrow, reviewed, and time-bound where possible.
8. Template should be pinned, versioned, and centrally governed.

### Interview questions

**Q1. Gitleaks history scan aur `--no-git` working tree scan mein difference?**
History scan commits/blobs traverse karta hai aur deleted-but-committed secrets pakadta hai. `--no-git` sirf disk files scan karta hai, history miss kar deta hai.

**Q2. `--log-opts` kya karta hai?**
Wo `git log`-style revision range/options pass karta hai, scan ko commit range tak scope karta hai.

**Q3. Secret mila, sabse pehle kya karoge?**
Credential rotate/revoke. History cleanup uske baad.

**Q4. Gitleaks job ko `.pre` + `needs: []` kyun rakhte hain?**
Fail-fast: expensive build/test se pehle secret leak block ho jata hai.

**Q5. `--redact` kyun zaroori hai?**
Finding report/logs mein actual secret value leak na ho.

**Q6. False positive ka sahi response?**
Prove fake/test/example, then narrow allowlist. Real secret ko allowlist karna anti-pattern hai.

---

# TOPIC 2 — SonarQube SAST Deep Dive, CE Edition Reality

## 2.1 SonarQube architecture: scanner → server → DB/search

SonarQube ka basic flow:

```text
Developer / CI Runner
        │
        │ SonarScanner CLI or Maven plugin
        │ HTTP to SonarQube server
        ▼
┌──────────────────────┐
│ SonarQube Web Server │
│ port 9000            │
└──────────┬───────────┘
           │
           ▼
┌──────────────────────┐
│ PostgreSQL           │
│ project/config/issues│
└──────────┬───────────┘
           │
           ▼
┌──────────────────────┐
│ Compute Engine       │
│ analyzes report,     │
│ applies rules,       │
│ calculates measures  │
└──────────┬───────────┘
           │
           ▼
┌──────────────────────┐
│ Elasticsearch index  │
│ search/filter UI     │
└──────────────────────┘
```

Important components:

| Component | Role | RAM/ops concern |
|---|---|---|
| Web server | UI, API, receives scanner reports | Heap pressure, request queue |
| Compute Engine | Processes submitted analysis reports | Background task queue, CPU/RAM |
| PostgreSQL | Persistent metadata, issues, measures | Connections, disk IO, vacuum |
| Elasticsearch | Search indexing for UI filters | Heap sensitive, indexing pressure |

Tumhari VM reality:

```text
GitLab CE tuned
SonarQube Community
PostgreSQL
Runner
future kind clusters
```

16GB RAM par ye tight ho sakta hai, especially agar kind clusters same VM pe chalaye. SonarQube RAM pressure aksar analysis queueing/indexing ke time dikhta hai:

- multiple projects simultaneously analyze
- large Java/Python codebases
- ES indexing backlog
- Compute Engine tasks pile up
- PostgreSQL connections spike

---

## 2.2 SonarQube kya analyze karta hai?

Core issue categories:

| Category | Meaning | Example |
|---|---|---|
| Bug | Code correctness issue | Null pointer risk, resource leak |
| Vulnerability | Security weakness | Injection risk, weak crypto |
| Code Smell | Maintainability issue | Complex method, duplicated code |
| Coverage | Tests cover kitna code? | line coverage from Jacoco/pytest-cov |
| Duplication | Repeated code blocks | copy-paste logic |
| Security Hotspot | Suspicious area needing human review | hardcoded crypto, unsafe deserialization pattern |

### Security Hotspots caveat for CE

Security Hotspot concept:

```text
Code pattern potentially security-sensitive
        │
        ▼
Not automatically confirmed vulnerability
        │
        ▼
Human reviewer decides: safe / risky / fix needed
```

Why human review?

- Many hotspots are context-dependent.
- Automatic tools cannot always prove exploitability.
- False positives are common.

**CE reality (corrected on save):** hotspot rules **are available in SonarQube Community Edition/Community Build**, including the review workflow. What CE does **not** include are the **injection vulnerability rules and taint analysis** (source→sink flows) — those start at **Developer Edition+**. Rule availability per language and version varies — always check "Available in" on the rule details / docs for your exact version.

Also note: in newer SonarQube versions the hotspot lifecycle/terminology differs by experience mode (**Standard Experience** — bugs/vulnerabilities/hotspots/code smells, vs **MQR mode** — security/reliability/maintainability/hotspots). Verify the mode your instance runs.

---

## 2.3 Quality Profile vs Quality Gate

Ye dono confuse hote hain.

| Concept | Question it answers | Scope |
|---|---|---|
| Quality Profile | Which rules are active? | Per language, per profile |
| Quality Gate | Pass/fail conditions kaun se metrics pe? | Project/global gate |

### Quality Profile

Example:

```text
Java:
  Sonar way profile
  active rules for Spring/Bug patterns

Python:
  Sonar way profile
  active rules for FastAPI/common Python issues
```

Profile decides:

- which checks run
- severity mapping
- rule activation/deactivation

### Quality Gate

Gate decides pass/fail based on measures.

Example gate conditions for your stack:

```text
New Code:
  Coverage < 80%        → fail
  Duplicated Lines > 3% → fail
  Reliability Rating worse than A → fail
  Security Rating worse than A → fail
```

Metric names conceptually:

| Metric | Meaning |
|---|---|
| `new_coverage` | Coverage on new code |
| `new_duplicated_lines_density` | Duplication on new code |
| `new_reliability_rating` | Bug rating on new code |
| `new_security_rating` | Vulnerability rating on new code |
| `new_maintainability_rating` | Code smell rating on new code |

Clean-as-you-code principle:

```text
Legacy debt = tolerated but tracked
New code = must meet gate
```

Overall code gate se team discouraged ho sakti hai:

```text
Total smells = 10,000
Developer: "already broken, why care?"
```

New code gate:

```text
Your changed code = must be clean
Developer: actionable boundary
```

---

## 2.4 SonarQube CE limitations — design driver

Known CE limitations to design around:

| Feature | CE reality | Architectural implication |
|---|---|---|
| Branch analysis | Not available in Community Edition | Do not rely on per-MR/per-branch dashboards |
| MR decoration/comments | Not available natively | No Sonar PR comments; gate via CI job status |
| Taint analysis (injection rules) | Developer Edition+ generally | Do not rely on source-to-sink vulnerability flows |
| Security Hotspot review | **Available in CE** (rules + review workflow) | Use it, but every hotspot needs human sign-off by design |
| Quality gate API/wait | Available enough for CI gating via scanner wait | Use `sonar.qualitygate.wait=true` |

### Trunk-based flow with CE

Recommended CE pattern:

```text
MR pipeline:
  - Gitleaks hard gate
  - lint
  - unit tests
  - coverage thresholds via pytest/maven/Jacoco
  - optional fast static checks

Main branch pipeline:
  - SonarQube analysis of default branch
  - quality gate wait
  - report-only initially, hard gate later

Tag/release pipeline:
  - SonarQube analysis or reuse main result
  - promotion gate
```

Why not Sonar on every MR in CE?

Because without branch analysis:

- MR-specific Sonar view nahi milega
- analysis may pollute main project results if same project key used
- no native PR comments
- token/protected variable complexity increases

If you still want MR Sonar gating, options:

1. Use disposable project key per MR:

   ```text
   SONAR_PROJECT_KEY = base-key + "-mr-" + CI_MERGE_REQUEST_IID
   ```

   Pros:
   - MR can fail based on quality gate
   Cons:
   - project proliferation
   - cleanup burden
   - token may need unprotected access
   - noisy

2. Use local pre-merge quality checks instead:

   ```text
   pytest coverage threshold
   Maven Jacoco check
   ruff/checkstyle/PMD
   ```

   Pros:
   - fast
   - no Sonar branch pollution
   Cons:
   - not full Sonar rule set

Architect recommendation for your setup:

> Day 4 default: SonarQube analysis on default branch/main and scheduled/tag pipelines.
> MR merge-blocking via GitLab CE “Pipelines must succeed” using tests/lint/Gitleaks and local coverage thresholds.
> Sonar hard gate later for main/promotion, not MR decoration.

---

## 2.5 Analysis setup: Java Spring Boot + Maven + Jacoco

### Maven `pom.xml` essentials

```xml
<properties>
  <sonar.host.url>http://sonarqube:9000</sonar.host.url>
  <sonar.coverage.jacoco.xmlReportPaths>
    target/site/jacoco/jacoco.xml
  </sonar.coverage.jacoco.xmlReportPaths>
</properties>

<build>
  <plugins>
    <plugin>
      <groupId>org.jacoco</groupId>
      <artifactId>jacoco-maven-plugin</artifactId>
      <version>0.8.12</version>
      <executions>
        <execution>
          <id>prepare-agent</id>
          <goals>
            <goal>prepare-agent</goal>
          </goals>
        </execution>
        <execution>
          <id>report</id>
          <phase>verify</phase>
          <goals>
            <goal>report</goal>
          </goals>
        </execution>
      </executions>
    </plugin>

    <plugin>
      <groupId>org.sonarsource.scanner.maven</groupId>
      <artifactId>sonar-maven-plugin</artifactId>
      <version>3.11.0.3922</version>
    </plugin>
  </plugins>
</build>
```

Version caveat:

> Plugin versions should be pinned to versions you have tested. The above are example pins; verify compatibility with your Maven/JDK/SonarQube version.

### CI test job producing Jacoco report

```yaml
unit_tests:
  stage: test
  image: maven:3.9-eclipse-temurin-17
  cache:
    key:
      prefix: maven-${CI_JOB_NAME}
      files:
        - pom.xml
    paths:
      - .m2/repository
  script:
    - mvn -B verify
  artifacts:
    when: always
    paths:
      - target/site/jacoco/jacoco.xml
      - target/surefire-reports/TEST-*.xml
    reports:
      junit: target/surefire-reports/TEST-*.xml
    expire_in: 7 days
```

Important:

- `unit_tests` name standardized because Sonar template needs it.
- Jacoco XML artifact must be available to Sonar job.
- If report path wrong, Sonar shows 0% coverage.

### Sonar analysis command

```bash
mvn -B sonar:sonar \
  -Dsonar.projectKey="$SONAR_PROJECT_KEY" \
  -Dsonar.host.url="$SONAR_HOST_URL" \
  -Dsonar.token="$SONAR_TOKEN" \
  -Dsonar.qualitygate.wait=true
```

---

## 2.6 Analysis setup: Python FastAPI + pytest-cov

### Requirements

```text
pytest
pytest-cov
```

### Test command

```bash
pytest -q \
  --cov=app \
  --cov-report=xml \
  --junitxml=reports/junit-python.xml
```

### CI job

```yaml
unit_tests:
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
    - python -m pip install -r requirements.txt pytest pytest-cov
    - mkdir -p reports
    - pytest -q --cov=app --cov-report=xml --junitxml=reports/junit-python.xml
  artifacts:
    when: always
    paths:
      - coverage.xml
      - reports/junit-python.xml
    reports:
      junit: reports/junit-python.xml
    expire_in: 7 days
```

### `sonar-project.properties`

```properties
sonar.sources=app
sonar.tests=tests
sonar.python.coverage.reportPaths=coverage.xml
sonar.sourceEncoding=UTF-8
```

Optional exclusions:

```properties
sonar.exclusions=**/migrations/**,**/generated/**,**/vendor/**,**/.m2/**,**/node_modules/**
```

---

## 2.7 Sonar project tokens: never admin token

Token types:

| Token type | Use | Risk |
|---|---|---|
| Admin token | Server administration | Catastrophic if leaked |
| Global analysis token | Broad analysis access | Avoid |
| Project analysis token | Single project analysis | Preferred |

GitLab CE variable setup:

```text
Key: SONAR_TOKEN
Value: squ_<project-token>
Type: Variable
Protect: yes
Mask: yes
```

Why protected?

If Sonar runs only on protected main/tag pipelines, protected token works.

If you run Sonar on MR pipelines, protected token will not be available. Then you face a tradeoff:

- unprotected token = weaker secret control
- disposable MR project token = lower blast radius but still secret
- avoid MR Sonar in CE = cleanest

Recommended:

```text
SONAR_TOKEN = project-scoped, masked, protected
Sonar job runs on protected default branch/tags only
```

---

## 2.8 Scanner in CI with Docker executor and `devsecops-net`

Your Runner jobs need to resolve:

```text
http://sonarqube:9000
```

Day 1 networking context:

- Runner on custom network `devsecops-net`
- SonarQube container on `devsecops-net`
- Job containers must also be on `devsecops-net` or have `extra_hosts`

If using Docker executor `network_mode = "devsecops-net"`, job container can resolve `sonarqube`.

If not, you’ll see:

```text
Could not resolve host: sonarqube
```

Scanner image pin example:

```yaml
image: sonarsource/sonar-scanner-cli:5.0.1.3006
```

Caveat:

> Use a scanner version tested against your SonarQube server version. Mirror internally if possible. Verify current compatible version on docs.

---

## 2.9 16GB VM realities

Tumhara stack:

```text
GitLab CE
SonarQube CE
PostgreSQL
GitLab Runner
future kind clusters
```

Potential pressure points:

| Component | Pressure symptom | Mitigation |
|---|---|---|
| Sonar Web | UI slow, API timeouts | Cap heap, reduce concurrent requests |
| Compute Engine | Analysis queued long time | Limit concurrent analyses, scale CE if needed |
| Elasticsearch | Search slow, indexing lag | Cap heap, avoid huge issue volume |
| PostgreSQL | Connection saturation | Pool sizing, idle timeout, indexing |
| Runner | Jobs pending | Limit `concurrent`, separate runner node if needed |
| kind clusters | Node OOM/resource starvation | Prefer separate VMs/nodes for kind |

Heap example concept:

```text
Sonar web heap: 512MB
Sonar CE heap: 512MB
Elasticsearch heap: 512MB
PostgreSQL: modest shared buffers
```

Exact env property names vary by SonarQube version; verify on docs. But principle:

> Do not let SonarQube consume all VM RAM. Cap heaps explicitly.

### What breaks when Sonar OOM-kills?

Possible symptoms:

- scanner job hangs waiting for compute engine
- quality gate status never returns
- UI unavailable
- analysis stuck in background task queue
- Elasticsearch red/yellow status
- web.log / ce.log / es.log show OOM or connection errors

Debug locations:

```text
SonarQube logs:
  web.log
  ce.log
  es.log

PostgreSQL logs
Docker container status
free -h
docker stats
```

CI mitigation:

- use `sonar.qualitygate.wait=true` but set reasonable job timeout
- avoid too many parallel Sonar jobs on 16GB VM
- schedule heavy analyses nightly instead of every commit

---

## ✅ Topic 2 — Key Takeaways / Interview Questions

### Key takeaways

1. SonarQube CE is not an MR decoration tool.
2. Branch analysis, MR comments, injection taint rules are paid-oriented; design around absence. Security hotspots themselves exist in CE.
3. Quality Profile = which rules run. Quality Gate = pass/fail conditions.
4. Use new-code gates for clean-as-you-code.
5. Coverage reports must be produced by tests and passed as artifacts to Sonar job.
6. Project-scoped tokens only. Admin token in CI = anti-pattern.
7. On 16GB VM, cap Sonar heaps and limit concurrent analyses.
8. CE-friendly pattern: Sonar on main/tag, MR gate via tests/lint/Gitleaks/local coverage checks.

### Interview questions

**Q1. SonarQube CE mein MR comments kyun nahi aate?**
MR decoration/branch analysis paid features hain. CE mein native MR decoration nahi hota.

**Q2. Quality Profile vs Quality Gate?**
Profile rules activate karta hai; gate metrics pe pass/fail conditions define karta hai.

**Q3. Coverage 0% kyun dikhta hai?**
Report path galat, artifact missing, test job ne report generate nahi ki, ya Sonar job ko artifact download nahi hua.

**Q4. `sonar.qualitygate.wait=true` kya karta hai?**
Scanner analysis completion aur quality gate result ka wait karta hai; gate fail hone par CI job fail hota hai.

**Q5. Sonar token protected variable kyun?**
Prod/main analysis token ko feature branches/MR se protect karta hai. Lekin MR Sonar gating chahiye toh protected token available nahi hoga; tradeoff samajhna padta hai.

---

# TOPIC 3 — Gates, Rollout & Template Integration

## 3.1 Report-only → baseline → hard gate rollout

Day 3 policy:

```text
Gitleaks = hard gate day 1
SonarQube = report-only initially
Trivy = report-only initially
```

SonarQube rollout maturity:

```text
Phase 1: Report-only
  allow_failure: true
  quality gate visible but not blocking
  team learns noise level

Phase 2: Baseline
  new-code rules stabilized
  false positives triaged
  coverage thresholds realistic

Phase 3: Advisory hard gate
  fail only severe new issues
  allow_failure: false for selected conditions

Phase 4: Full hard gate
  quality gate blocks main promotion/deploy
```

ASCII:

```text
Phase 1
┌──────────────┐
│ sonar_scan   │ allow_failure: true
│ report only  │
└──────────────┘

Phase 2
┌──────────────┐
│ sonar_scan   │ baseline established
│ triage done  │
└──────────────┘

Phase 3
┌──────────────┐
│ sonar_scan   │ allow_failure: false
│ hard gate    │ blocks promotion/deploy
└──────────────┘
```

### When to flip `allow_failure`

Flip only when:

- false positive rate is manageable
- quality gate conditions are understood
- team has triage ownership
- legacy debt is excluded via new-code focus
- Sonar server stability is acceptable on VM
- pipeline runtime is predictable

Do not flip when:

- Sonar frequently times out
- coverage reports broken
- rules not tuned
- nobody owns triage
- gate conditions are vanity metrics

---

## 3.2 Noise management

Legacy repos mein total issue count useless gate ho sakta hai:

```text
Total code smells: 12,000
New code smells: 2
```

Gate should focus on:

```text
New code
New vulnerabilities
New bugs
New coverage
New duplication
```

### Triage workflow

```text
Sonar issue
   │
   ▼
Is it real?
   ├── No → mark false positive / won't fix with reason
   └── Yes
        │
        ▼
Is it security?
   ├── Yes → priority fix / rotate if secret
   └── No → normal backlog
        │
        ▼
Can it be prevented?
   ├── lint rule
   ├── test
   ├── template default
   └── code review checklist
```

Weekly gate review:

```text
1. New gate failures last week
2. Top 10 recurring issue types
3. False positives needing rule/profile change
4. Coverage drop hotspots
5. Security rating movement
```

Measure signal, not vanity:

| Good signal | Vanity metric |
|---|---|
| New vulnerabilities | Total historical smells |
| New bug count | Overall rating only |
| New code coverage | Total repo coverage |
| Mean time to fix new blocker | Raw issue count |
| Gate failure rate by service | Global Sonar score |

---

## 3.3 Template artifact: `platform/ci-templates/templates/sonarqube.yml`

Design goals:

- hidden `.sonar-base`
- visible `sonar_scan`
- pinned scanner image
- defaults for `SONAR_HOST_URL`
- required `SONAR_PROJECT_KEY`, `SONAR_TOKEN`
- needs `unit_tests` with artifacts
- report-only by default
- runs on protected default branch/tags by default
- no workflow ownership, only job rules

```yaml
# platform/ci-templates/templates/sonarqube.yml

.sonar-base:
  stage: quality
  tags:
    - docker
  image: sonarsource/sonar-scanner-cli:5.0.1.3006
  interruptible: false
  variables:
    SONAR_HOST_URL: "http://sonarqube:9000"
    SONAR_PROJECT_KEY: ""
    SONAR_TOKEN: ""
    SONAR_QUALITY_GATE_WAIT: "true"
    SONAR_SCANNER_OPTS: ""
  cache:
    key:
      prefix: sonar-${CI_JOB_NAME}
    paths:
      - .sonar/cache
  needs:
    - job: unit_tests
      artifacts: true
  before_script:
    - |
      set -eu

      if [ -z "${SONAR_PROJECT_KEY:-}" ]; then
        echo "ERROR: SONAR_PROJECT_KEY is required."
        echo "Set it in project/group CI/CD variables or consumer .gitlab-ci.yml."
        exit 1
      fi

      if [ -z "${SONAR_TOKEN:-}" ]; then
        echo "ERROR: SONAR_TOKEN is required."
        echo "Use a project-scoped SonarQube token, masked and protected."
        exit 1
      fi

      if [ -z "${SONAR_HOST_URL:-}" ]; then
        echo "ERROR: SONAR_HOST_URL is required."
        exit 1
      fi
  script:
    - |
      set -eu

      # shellcheck disable=SC2086
      sonar-scanner \
        -Dsonar.host.url="${SONAR_HOST_URL}" \
        -Dsonar.token="${SONAR_TOKEN}" \
        -Dsonar.projectKey="${SONAR_PROJECT_KEY}" \
        -Dsonar.qualitygate.wait="${SONAR_QUALITY_GATE_WAIT}" \
        ${SONAR_SCANNER_OPTS}

sonar_scan:
  extends: .sonar-base
  allow_failure: true
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
    - if: $CI_COMMIT_TAG
    - if: $CI_PIPELINE_SOURCE == "schedule"
```

### Consumer contract

Consumer must provide:

| Variable | Required | Protection | Purpose |
|---|---:|---|---|
| `SONAR_PROJECT_KEY` | Yes | unprotected or group default okay | Sonar project identity |
| `SONAR_TOKEN` | Yes | masked + protected | Project analysis token |
| `SONAR_HOST_URL` | No | default provided | Sonar server URL |
| `SONAR_QUALITY_GATE_WAIT` | No | default true | Wait for gate result |
| `SONAR_SCANNER_OPTS` | No | unprotected | Extra `-D` properties |

Consumer must also provide a job named:

```yaml
unit_tests:
  ...
```

That job must produce coverage artifacts:

- Java: `target/site/jacoco/jacoco.xml`
- Python: `coverage.xml`

If consumer’s test job has another name, either:

1. Rename to `unit_tests`, or
2. Add alias:

```yaml
unit_tests:
  extends: python-test
```

or override `sonar_scan` needs:

```yaml
sonar_scan:
  extends: .sonar-base
  needs:
    - job: python-test
      artifacts: true
```

But for platform standardization, `unit_tests` contract is cleaner.

---

## 3.4 Gitleaks + SonarQube in the DAG

Recall Day 3 DAG:

```text
Push / MR
    │
    ▼
┌──────────────────┐
│ gitleaks_gate    │
│ stage .pre       │
│ needs []         │
│ allow_failure false │
└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ lint             │
└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ unit_tests       │
│ coverage + junit │
└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ sonar_scan       │
│ needs unit_tests │
│ report-only now  │
└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ kaniko_build     │
└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ trivy_scan       │
└──────────────────┘
```

CE merge-blocking mechanism:

```text
Protected main branch
  + Pipelines must succeed
  + MR pipeline includes gitleaks/lint/tests
  + main pipeline includes sonar/kaniko/trivy/deploy gates
```

Important nuance:

- Gitleaks can block MR directly because it runs in MR pipeline.
- SonarQube CE, if run only on main/tag, does not block MR directly.
- To make Sonar block MR, you need either disposable MR project keys or local pre-merge quality checks.

Recommended Day 4 stance:

```text
MR blocking:
  Gitleaks + lint + unit tests + coverage threshold local

Main/promotion blocking:
  SonarQube quality gate + Trivy + deploy manual gate
```

---

## 3.5 Quality gate wait vs report-only

### Report-only

```yaml
sonar_scan:
  allow_failure: true
```

Use when:

- onboarding
- noisy rules
- unstable Sonar server
- baseline not set

### Hard gate

```yaml
sonar_scan:
  allow_failure: false
```

Use when:

- gate conditions stable
- triage process exists
- false positives managed
- Sonar availability acceptable

### Quality gate wait

```bash
-Dsonar.qualitygate.wait=true
```

Meaning:

```text
Scanner submits analysis
   │
   ▼
Waits for Compute Engine processing
   │
   ▼
Checks Quality Gate status
   │
   ├── OK → exit 0
   └── FAIL → exit non-zero
```

Without wait:

```text
Scanner submits analysis and exits
CI job may pass even if gate later fails
```

So for gating, wait is essential.

---

## 3.6 Anti-patterns

| Anti-pattern | Why bad | Better pattern |
|---|---|---|
| Quality gate hard block from day 1 | Team revolts, noise blocks delivery | Report-only → baseline → hard gate |
| Sonar admin token in CI | Full server compromise if leaked | Project-scoped token |
| Scanning generated/build dirs | False positives, slow analysis | `sonar.exclusions` |
| Wrong coverage report path | 0% coverage, gate fails incorrectly | Verify artifact path and Sonar property |
| Expect CE to comment on MRs | Feature not available | Gate via pipeline, triage in Sonar UI |
| Secrets pasted into CI logs | Leak spreads into job logs | `--redact`, masked variables, no debug echo |
| Running Gitleaks only on MR diff | Misses historical secrets | Scheduled full-history scans |
| Allowlisting real secrets | Live credential remains | Rotate first, then narrow allowlist only for fake/test |
| Sonar on every MR with same project key in CE | Branch pollution/confusing results | Main/tag Sonar or disposable MR keys |
| Using total smell count as gate | Legacy debt demotivates | New-code metrics |
| `latest` scanner/gitleaks images | Non-reproducible pipelines | Pin versions, mirror internally |
| Remote config fetched at runtime without pinning | Air-gap/supply-chain trap | Internal pinned config/image |

---

## ✅ Topic 3 — Key Takeaways / Interview Questions

### Key takeaways

1. Gitleaks day-1 hard gate; SonarQube report-only first.
2. CE Sonar cannot decorate MRs natively; gate via pipeline or use local pre-merge checks.
3. `sonar.qualitygate.wait=true` turns Sonar gate result into CI pass/fail.
4. Required variables contract keeps templates usable: `SONAR_PROJECT_KEY`, `SONAR_TOKEN`, `unit_tests` job.
5. New-code metrics are the sane gate; total legacy debt is noise.
6. Template images pinned; no `latest`.
7. Secrets in findings must be redacted; real secrets rotated before cleanup.

### Interview questions

**Q1. SonarQube report-only se hard gate kaise karoge?**
Pehle `allow_failure: true`, baseline/triage, phir `allow_failure: false` aur `sonar.qualitygate.wait=true`.

**Q2. CE mein MR Sonar comments kyun nahi? Alternative?**
Branch analysis/MR decoration paid. Alternative: pipeline gate + Sonar UI triage + local pre-merge checks.

**Q3. `unit_tests` job Sonar template ke liye kyun important?**
Sonar ko coverage artifact chahiye. Standard job name contract simplifies template reuse.

**Q4. Gitleaks ko Sonar se pehle kyun rakhte hain?**
Secret leak expensive build/push se pehle block karna fail-fast security pattern hai.

**Q5. Legacy repo mein quality gate kaise introduce karoge?**
New-code only, report-only first, allowlist/baseline temporary, triage ownership, then hard gate.

---

# 🎯 Top 5 Interview Gotchas for Day 4

## Gotcha 1: SonarQube CE does not give you native MR decoration

Junior assumption:

```text
Sonar will comment on GitLab MR automatically
```

CE reality:

```text
No branch analysis
No MR decoration
No native PR comments
```

Correct answer:

> On CE, use Sonar as a pipeline gate on main/tag and triage in Sonar UI. For MR feedback, use fast local checks: lint, tests, coverage thresholds, Gitleaks.

---

## Gotcha 2: Coverage 0% is usually an artifact/path problem, not a test problem

Symptoms:

```text
Tests pass
Sonar says coverage 0%
```

Common causes:

- coverage file not generated
- artifact not uploaded
- Sonar job did not download artifact
- property path wrong
- path case/relative path mismatch

Java:

```text
sonar.coverage.jacoco.xmlReportPaths=target/site/jacoco/jacoco.xml
```

Python:

```text
sonar.python.coverage.reportPaths=coverage.xml
```

Debug:

```yaml
script:
  - ls -la
  - find . -name "coverage.xml" -o -name "jacoco.xml"
```

But do not leave `ls -la` in production templates; use temporary debug job.

---

## Gotcha 3: Gitleaks `--redact` protects logs, not your incident response

Redaction prevents secret value in report/logs, but if finding is real:

```text
rotate first
```

Allowlisting a real secret is not remediation.

---

## Gotcha 4: Quality gate on total code is vanity; gate on new code

Bad:

```text
Fail if total code smells > 1000
```

Good:

```text
Fail if new code coverage < 80%
Fail if new vulnerabilities > 0
Fail if new duplicated lines > 3%
```

Clean-as-you-code is the only scalable legacy strategy.

---

## Gotcha 5: Protected Sonar token + MR pipeline = empty variable trap

If `SONAR_TOKEN` is protected:

```text
MR pipeline does not receive it
```

So if your `sonar_scan` runs on MR pipelines, it fails with missing token.

Options:

1. Run Sonar only on protected main/tag pipelines.
2. Use unprotected low-privilege token for MR temporary projects, accept risk.
3. Do MR quality checks locally without Sonar.

For CE, option 1 or 3 is usually cleanest.

---

# 🧪 30–45 Minute Lab Exercise

Goal:

1. Plant fake AWS-style secret.
2. Watch Gitleaks fail pipeline.
3. Remediate correctly: allowlist fake vs treat real secret.
4. Wire SonarQube for one app, Python recommended.
5. Deliberately break quality gate.
6. Restore.

---

## Part A — Gitleaks hard gate lab

### Step 1: Ensure template is available

In `platform/ci-templates`, commit `templates/gitleaks.yml` from Topic 1.

Tag it:

```bash
git tag -a v0.4.0 -m "gitleaks template"
git push origin v0.4.0
```

Consumer app `.gitlab-ci.yml`:

```yaml
include:
  - project: platform/ci-templates
    ref: v0.4.0
    file: templates/gitleaks.yml
```

Push to a branch and open MR.

Expected:

```text
gitleaks_gate runs in .pre
needs []
MR pipeline fails if secret found
```

---

### Step 2: Plant fake AWS-style key

Create file:

```bash
mkdir -p labs
cat > labs/aws-fake.env <<'EOF'
# FAKE credentials for lab only
AWS_ACCESS_KEY_ID=AKIAFAKEFAKEFAKEFAKE
AWS_SECRET_ACCESS_KEY=FAKEfakeFAKEfakeFAKEfake1234567890
EOF

git add labs/aws-fake.env
git commit -m "chore: add fake aws config for lab"
git push origin HEAD
```

Observe pipeline:

```text
gitleaks_gate failed
artifact gitleaks.json uploaded
secret redacted in report if --redact worked
```

If not detected, adjust fake key to match default AWS access key pattern more clearly, but keep obviously fake:

```text
AKIA + 16 uppercase alphanumeric chars
```

Example:

```text
AKIAFAKEFAKEFAKEFAKE
```

---

### Step 3: Remediate as if fake

Because this is a lab fake, allowlist narrowly.

Create `.gitleaks.toml`:

```toml
title = "App Gitleaks Config"

[extend]
useDefault = true

[allowlist]
description = "Lab fake credentials"
paths = [
  '''labs/aws-fake\.env''',
]
regexes = [
  '''AKIAFAKEFAKEFAKEFAKE''',
]
stopwords = [
  "FAKE",
]
```

Commit:

```bash
git add .gitleaks.toml
git commit -m "chore(gitleaks): allowlist lab fake credentials"
git push
```

Pipeline should pass.

Now understand: in real life, if this were a real AWS key:

```text
1. Rotate AWS key immediately
2. Revoke old key
3. Audit CloudTrail/IAM usage
4. Remove file from code
5. Purge history if committed
6. Then allowlist only if needed for non-secret pattern
```

---

### Step 4: Optional history cleanup practice

If you want to see history issue:

```bash
git log --all --full-history -- labs/aws-fake.env
```

Even after deleting file in new commit, old commit may still exist locally.

For real cleanup, tools like `git filter-repo` or BFG can rewrite history, but require force-push and team coordination. In lab, do not force-push shared branches unless isolated.

---

## Part B — SonarQube Python lab

Choose Python FastAPI app because setup lighter than Maven/Jacoco.

### Step 1: SonarQube project create

Browser:

```text
http://sonarqube:9000
```

First login:

```text
admin/admin
```

Immediately change admin password.

Create project:

```text
Project key: fastapi-demo
Display name: FastAPI Demo
```

Generate project analysis token:

```text
Project Settings → Analysis Token
Name: gitlab-ci-analysis
```

Copy token.

---

### Step 2: GitLab CI/CD variables

Project → Settings → CI/CD → Variables:

```text
Key: SONAR_PROJECT_KEY
Value: fastapi-demo
Type: Variable
Protect: no
Mask: no

Key: SONAR_TOKEN
Value: squ_xxxxxxxx
Type: Variable
Protect: yes
Mask: yes
```

Why protected token?

Because Sonar job will run on protected main branch.

---

### Step 3: Add Sonar config to app

Create `sonar-project.properties`:

```properties
sonar.sources=app
sonar.tests=tests
sonar.python.coverage.reportPaths=coverage.xml
sonar.sourceEncoding=UTF-8
sonar.exclusions=**/migrations/**,**/generated/**,**/vendor/**
```

Ensure app structure:

```text
app/
  __init__.py
  main.py
tests/
  test_main.py
requirements.txt
```

---

### Step 4: Ensure `unit_tests` job exists

Consumer `.gitlab-ci.yml`:

```yaml
include:
  - project: platform/ci-templates
    ref: v0.4.0
    file:
      - templates/gitleaks.yml
      - templates/sonarqube.yml

stages:
  - .pre
  - test
  - quality

unit_tests:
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
    - python -m pip install -r requirements.txt pytest pytest-cov
    - mkdir -p reports
    - pytest -q --cov=app --cov-report=xml --junitxml=reports/junit-python.xml
  artifacts:
    when: always
    paths:
      - coverage.xml
      - reports/junit-python.xml
    reports:
      junit: reports/junit-python.xml
    expire_in: 7 days
```

Make sure `main` is protected and pipeline runs on branch pipeline for main.

Push to main or merge MR to main.

Expected:

```text
unit_tests produces coverage.xml
sonar_scan downloads artifact
scanner submits analysis
Sonar UI shows project
quality gate status visible
```

---

### Step 5: Deliberately break quality gate

Option 1: add untested code.

Create:

```python
# app/untested.py
def risky_calculation(x):
    if x > 10:
        return x * 2
    elif x > 5:
        return x + 1
    else:
        return 0
```

Do not add tests.

Commit to main:

```bash
git add app/untested.py
git commit -m "feat: add untested calculation"
git push origin main
```

If quality gate has new coverage < 80% fail, `sonar_scan` should fail once gate is hard. But in report-only template, `allow_failure: true`, so pipeline may still pass.

To see failure, temporarily override:

```yaml
sonar_scan:
  extends: .sonar-base
  allow_failure: false
```

Now pipeline fails.

Option 2: change Sonar quality gate threshold to impossible:

```text
Project Settings → Quality Gates → custom gate
New Code Coverage >= 99%
```

Then push small untested change.

---

### Step 6: Restore

Add test:

```python
# tests/test_untested.py
from app.untested import risky_calculation

def test_risky_calculation():
    assert risky_calculation(0) == 0
    assert risky_calculation(6) == 7
    assert risky_calculation(11) == 22
```

Commit:

```bash
git add tests/test_untested.py
git commit -m "test: cover risky calculation"
git push origin main
```

Restore gate threshold if changed.

Pipeline passes.

---

# 🧠 Day 4 Final Mental Model

```text
Gitleaks = secret containment
  - history scan
  - fail fast
  - redact
  - rotate first

SonarQube CE = quality visibility + main-branch gate
  - no MR decoration
  - no branch analysis reliance
  - quality profile = rules
  - quality gate = pass/fail
  - new code > total debt

GitLab CE = enforcement via pipeline status
  - protected branches
  - pipelines must succeed
  - manual jobs
  - protected variables
```

Production pattern:

```text
MR:
  gitleaks hard gate
  lint
  unit tests
  local coverage threshold

Main:
  sonar_scan report-only → hard gate
  kaniko build
  trivy scan
  deploy-dev

Tag:
  promotion gate
  deploy-stage/prod manual
```

Save karne layak one-liner:

> Gitleaks protects secrets from entering/promoting; SonarQube CE protects code quality on main; GitLab CE enforces both through pipeline status, not premium MR decorations.
