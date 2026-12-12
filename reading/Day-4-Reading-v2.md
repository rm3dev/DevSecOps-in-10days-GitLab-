# 🎧 DevSecOps Deep-Dive Study Guide — DAY 4 (V2)

### Gitleaks (Secret Detection) • SonarQube CE (SAST) • Gates, Rollout & Template Integration

> **Day 4 Reading — V2 (saved 2026-12-11).** User-supplied deep-dive companion to `Day-4-Reading.md`; errata applied on save vs pasted draft:
> (1) `.gitleaks-base` was **missing `GIT_DEPTH: "0"`** — GitLab's default shallow clone (depth 20) would have blinded the "hard gate" to history (the exact failure mode Day 1 blob physics warns about);
> (2) template hardcoded `--config .gitleaks.toml` — a consumer **without** that file would fail on every pipeline; now conditional with built-in-defaults fallback;
> (3) `sonarsource/sonar-scanner-cli:5.0` → verified pin **`5.0.1.3006`**; deprecated `sonar.login` → **`sonar.token`**;
> (4) `.gitleaksignore` section corrected — fingerprint format is `commit:file:rule-id:line` (history scans) or `file:rule-id:line` (non-git), copied **verbatim** from the report; the pasted `:inline-suppress-comment` format does not exist; `gitleaks:allow` inline suppression documented; added baseline caution (baseline must be **unredacted** and kept **outside** the repo);
> (5) version note: commands shown match the pinned **gitleaks v8.18.4**; v8.19.0+ restructured the CLI (`detect`→`git`/`dir`) — check release notes before bumping the pin. All other content unchanged.
>
> **Assumed (Day 1–3 done):** Omnibus/Runner/Docker networking, variable precedence + file/masked/protected vars, DAG orchestration (`needs: []`, fail-fast scanner placement), templates repo design (dot-prefixed reusable jobs, semver pinning, staged rollout, `allow_failure` policy), GitLab CE gate mechanism (protected branches + "Pipelines must succeed" + manual jobs).

> **Your fixed context (Day 4 builds on this):** GitLab CE (16GB tuned) + registry • SonarQube Community + PostgreSQL in docker-compose (heap 512MB capped, port 9000, `devsecops-net`, admin/admin first login) • Runner Docker executor on `devsecops-net` • TBD / Kaniko • `platform/ci-templates` with Day 3 staged `templates/gitleaks.yml` + `templates/sonarqube.yml` — **aaj inme real content bharoge** • Rollout: Gitleaks hard gate day-1, Trivy/Sonar report-only → baseline → gate • kind clusters + Vault later • FastAPI (pytest+pytest-cov) & Spring Boot (Maven+Jacoco).

> **Accuracy note:** jahan feature/tier detail 100% verify nahi hai, "verify on docs" likha hai. Tool images **specific versions pe pinned** hain — kabhi `:latest` nahi.

---

## 📑 Table of Contents

1. [Gitleaks — Secret Detection Deep Dive](#topic-1)
2. [SonarQube — SAST Deep Dive (Community Edition)](#topic-2)
3. [Gates, Rollout & Template Integration](#topic-3)
4. [Top 5 Interview Gotchas for Day 4](#gotchas)
5. [Lab (30-45 min): Plant a Secret, Break the Gate, Remediate](#lab)

---

<a id="topic-1"></a>
# TOPIC 1: Gitleaks — Secret Detection Deep Dive

---

## 1.1 How Gitleaks Actually Works

**Gitleaks = ek Go binary** jo git repositories (ya plain directories) ke andar secrets detect karta hai. Koi server nahi, koi agent nahi — single static binary, CI me container me daal ke chalate ho.

### Detection engine: regex + Shannon entropy

```
Har diff hunk / file content line
        │
        ▼
┌───────────────────────────────────────────────┐
│ 1. RULES (regex patterns)                     │
│    e.g. AWS: AKIA[0-9A-Z]{16}                 │
│    e.g. Slack: xox[baprs]-...                 │
│    e.g. Generic API key patterns              │
├───────────────────────────────────────────────┤
│ 2. KEYWORDS (fast pre-filter)                 │
│    rule me "keywords" declared hote hain      │
│    (e.g. "AKIA", "xox", "BEGIN PRIVATE KEY")  │
│    → pehle ye substring hota hai kya?         │
│    Nahin to regex chalane ka point nahi       │
│    (performance optimization)                 │
├───────────────────────────────────────────────┤
│ 3. ENTROPY (Shannon entropy heuristic)        │
│    matched string ka entropy compute:         │
│    H = -Σ p(x)·log2(p(x))                     │
│    Random high-entropy string (API key jaisa) │
│    = high H;  "password123" = low H.          │
│    Rule entropy threshold set kar sakta hai   │
│    (false positives kam karne ke liye)        │
├───────────────────────────────────────────────┤
│ 4. ALLOWLIST filters                          │
│    paths / regexes / commits / stopwords      │
│    match hua? → finding drop                  │
└───────────────────────────────────────────────┘
        │
        ▼
   FINDING (file, line, commit SHA, rule, secret)
```

**Shannon entropy in one line:** ek string me kitni "randomness" hai — `AKIAIOSFODNN7EXAMPLE` jaisi value ka entropy high hota hai (broad charset, no pattern), `changeme` ka low. Gitleaks isko **noise filter** ke roop me use karta hai — sirf regex match kaafi nahi, string ko "secret jaisa" bhi dikhna chahiye.

### History scan vs working-tree scan — the critical difference (Day 1 recall)

Day 1 me dekha tha: Git = content-addressed object store, secret delete karne se blob history me zinda rehta hai. Gitleaks usi fact pe built hai:

| Mode | Command | Kya scan karta hai | Kab use |
|---|---|---|---|
| **History scan** (default) | `gitleaks detect --source .` | **Poora git history** — har commit ka diff, root commit se HEAD tak (internally `git log -p` / rev-list walk) | CI gate, audit, incident response |
| **Working-tree only** | `gitleaks detect --no-git` | Sirf current files on disk (git nahi chahiye — copied folders pe bhi chalta hai) | Artifact scans, unzipped code, kisi bhi directory ka quick check |
| **Staged/pre-commit** | `gitleaks protect --staged` | Sirf staged changes | Developer machine hook (shift-left) |
| **Baseline scan** | `gitleaks detect --baseline-path gitleaks-baseline.json` | History MINUS baseline me documented purane findings | Legacy repos: purane findings ko "known debt" bana ke naye findings pe gate |

> ⚠️ **Baseline caution:** `--baseline-path` ko ek **unredacted** report chahiye (redacted report match nahi hoti — findings firse dikhenge), aur wo baseline file **repo ke bahar** rakho — usme real findings hote hain.

**Day 1 connect:** history scan isliye zaroori hai kyunki **sirf MR diff scan karne se history me maujood purana secret kabhi nahi pakda jaata** — aur attacker purane commits se hi secret uthata hai. Isliye tumhara design: MR pipeline me **full-history** `gitleaks detect` (repo chhota hai, fast) + weekly scheduled full scan.

### Commit blame attribution

Finding me **commit SHA + author + date** aata hai (`gitleaks -v` verbose output me) — kyunki gitleaks history walk karte waqt har diff hunk ko us commit se associate karta hai. Ye incident response me gold hai: "ye key kab aayi, kaun laya, kitni der tak expose rahi" — poora timeline commits se reconstruct hota hai. (Rotated secret ki blast-radius audit isi se hoti hai — 1.5.)

### `--log-opts` — scan ko commit range me scope karna

```bash
# Sirf last 30 dino ke commits scan karo:
gitleaks detect --source . --log-opts="--since=2026-11-11" --report-path recent.json

# Sirf ek branch/range:
gitleaks detect --source . --log-opts="main..feature-x"

# Sirf specific commit se aage:
gitleaks detect --source . --log-opts="abc1234..HEAD"
```

- `--log-opts` ke andar wahi args jaate hain jo `git log` leta hai — internally gitleaks wahi rev-list walk range ke against karta hai.
- **Use case:** incremental/range scans bade monorepos pe, ya "sirf is release ke naye commits" checks.
- **Danger (Day 3 anti-pattern echo):** `--log-opts` se scope **chhota** kiya to purana history unscanned reh jaata hai — MR pipeline me full history chahiye. Range scans sirf special jobs (release gate, incremental nightly) ke liye.

---

## 1.2 Configuration — `.gitleaks.toml`

### Built-in defaults + extend pattern

```toml
# .gitleaks.toml (repo root — gitleaks automatically detect karta hai)
title = "billing-api gitleaks config"

[extend]
useDefault = true        # ★ Gitleaks ke built-in default rules (AWS/GitHub/Slack/generic...)
                         #   saath me load hote hain. Ye likhna BHOOL jaana =
                         #   sirf tumhare custom rules chalenge = blind spot!
```

- Gitleaks ke **default rules** built-in hain — `useDefault = true` inhe extend karta hai.
- **Org-level config pattern:** `platform/ci-templates` repo me ek canonical `.gitleaks.toml` rakho; consumer jobs usse `--config` flag se le sakte hain, ya repo me thin local config jo `[extend]` se org config point kare. Simple design: **local config + `useDefault`** abhi; org centralization baad me jab rules tuning mature ho.

### Custom rules

```toml
[[rules]]
id = "internal-payment-api-key"
description = "Internal Payments Service API key"
regex = '''paylive_[A-Za-z0-9]{32}'''      # Go RE2 regex (lookarounds limited hote hain)
keywords = ["paylive_"]                     # fast pre-filter — is substring ke bina regex nahi chalega
secretGroup = 0                             # kaunsa capture group actual secret hai (0 = whole match)
# entropy = 3.5                             # optional threshold (rules level pe)
tags = ["internal", "payments"]
```

- `keywords` **required practically** — bina keyword ke har line pe regex chalana performance killer hai.
- Go regex (RE2) hai: lookbehind **nahi hota** — PCRE patterns seedha port mat karo.

### Allowlist — global vs per-rule

```toml
[allowlist]
description = "global allowlists"

# 1. Paths (test fixtures, docs, vendored code):
paths = [
  '''gitleaks\.toml''',
  '''(.*?)(jpg|gif|doc|pdf|bin)$''',
  '''testdata/.*''',
]

# 2. Regexes (known safe strings jo pattern match karte hain):
regexes = [
  '''AKIAIOSFODNN7EXAMPLE''',            # AWS docs ka canonical example key
  '''EXAMPLE-PLACEHOLDER-KEY''',
]

# 3. Commits (ek specific historical commit ke findings ignore — e.g. test seed data commit):
commits = [
  "commit-sha-40-hex-chars-here",
]

# 4. Stopwords (regex match hone ke baad bhi agar ye words hain to drop):
stopwords = ["EXAMPLE", "PLACEHOLDER", "xxxxx"]

# Per-rule allowlist bhi hota hai (rule ke andar [rules.allowlist] block) —
# ek rule ke false positives globally baki rules ko affect kiye bina.
# Newer 8.x: global allowlist me targetRules field (specific rule IDs restrict) —
# verify on docs for your pinned version.
```

### Per-finding suppression: `.gitleaksignore`

```text
# repo root me .gitleaksignore — ek line per finding (fingerprint)
# format depends on scan type:
#   history scan:  <commit-sha>:<file>:<rule-id>:<line>
#   non-git scan:  <file>:<rule-id>:<line>
a3f29c1:test/fixtures/token.py:generic-api-key:12
```

- Fingerprint ko **verbatim** copy karo JSON report ke `Fingerprint` field se — hand-type mat karo (path normalization aur line numbering detector ke internal computation se match honi chahiye).
- ⚠️ Ek aur legitimate escape hatch bhi exist karta hai: **inline suppression** — offending line pe `gitleaks:allow` comment (same line only; preceding line ka comment kaam nahi karta). Isko CI me `--ignore-gitleaks-allow` flag se force-disable kiya ja sakta hai.
- **Allowlist vs suppression:** allowlist = "ye pattern/path type hi false positive hai" (rule-level thinking); `.gitleaksignore` = "ye EK specific finding jaanta hoon" (triage-level). Dono me **reason comment + owner + date** mandatory rakho — warna audit trail hollow ho jaata hai.

### "Ignore" vs "Fix" — the line that matters

| Situation | Correct action |
|---|---|
| Docs me example key (`AKIAIOSFODNN7EXAMPLE`) | Allowlist/stopword — pattern false positive hai |
| Test fixture me dummy key jo kabhi real nahi thi | Allowlist path — **but pattern ko test data se hatao long-term** |
| Test me REAL key kisi sandbox account ki | **Rotation + remove** — sandbox creds bhi creds hain |
| kisi bhi **real** credential ka match | **ROTATE. Kabhi allowlist nahi.** |
| Finding theek hai but repo legacy debt | Baseline (documented debt) — timeline ke saath khatam karo |

**Interview one-liner:** "Allowlist is for false positives, baseline is for known debt, rotation is for real secrets. 'Ignore' kabhi 'fix' ka substitute nahi hota."

---

## 1.3 CI Job Design (production-grade) — and the `gitleaks.yml` template

### Exit codes & flags

| Exit code | Matlab |
|---|---|
| `0` | Clean — koi finding nahi |
| `1` (default, `--exit-code` se configurable) | **Findings mile** — isko hi CI fail banate hain |
| other non-zero | Tool/runtime error |

Version note: commands in this guide match the pinned **v8.18.4**. v8.19.0+ restructured the CLI (`detect` → `git`/`dir`, `protect` → `stdin`-style flows) — bump the pin only after reading release notes and re-validating your flags.

Key flags: `--source .`, `--report-path gitleaks.json`, `--report-format json` (ya `sarif`), `--redact` (report + verbose output me secret **masked**), `-v` (verbose — findings ka detail log), `--no-banner`, `--baseline-path` (legacy repos).

### `platform/ci-templates/templates/gitleaks.yml` — FINAL content (Day 3 contract compliant)

```yaml
# platform/ci-templates/templates/gitleaks.yml
# Contract (Day 3): dot-prefixed reusable job + ready-to-run gate job,
# pinned image, tags: [docker], NO workflow: here, NO secrets here.
# Rollout (Day 3 policy): Gitleaks = HARD GATE from day 1.

.gitleaks-base:
  # Reusable definition — consumer extend/!reference kare. Pipeline me NAHI chalega.
  image:
    name: gitleaks/gitleaks:v8.18.4          # ★ pinned, never :latest
    entrypoint: [""]                          # binary image ka entrypoint override zaroori
  stage: .pre
  tags: [docker]
  variables:
    GIT_DEPTH: "0"                  # ★ FULL history — GitLab default shallow clone
                                    #   (depth 20) is gate ko blind bana deta hai
    GITLEAKS_REPORT: "gitleaks-report.json"
    GITLEAKS_CONFIG_FILE: ".gitleaks.toml"
  before_script:
    # Local config optional — bina config wale consumers bhi kaam karein:
    - |
      if [ -n "${GITLEAKS_CONFIG_FILE:-}" ] && [ -f "$GITLEAKS_CONFIG_FILE" ]; then
        export GITLEAKS_CONFIG_FLAG="--config $GITLEAKS_CONFIG_FILE"
      else
        export GITLEAKS_CONFIG_FLAG=""   # falls back to built-in default rules
      fi
  script:
    - |
      # shellcheck disable=SC2086
      gitleaks detect \
        --source "$CI_PROJECT_DIR" \
        ${GITLEAKS_CONFIG_FLAG} \
        --report-format json \
        --report-path "$CI_PROJECT_DIR/$GITLEAKS_REPORT" \
        --redact \
        -v --no-banner
  artifacts:
    when: always                              # ★ failed job ki report BHI upload ho (triage ke liye)
    expire_in: 1 week
    paths:
      - $GITLEAKS_REPORT
    # NOTE: SARIF/GitLab SAST report schema integration optional — abhi json report
    # triage ke liye kaafi hai (GitLab reports schema alag hai — verify on docs
    # before wiring into `artifacts:reports:sast`).

gitleaks_gate:
  # Ready-to-run HARD GATE — consumer is naam se hi use karega (job name = API contract).
  extends: .gitleaks-base
  needs: []                                   # ★ fail-fast: pipeline start hote hi chalao
  allow_failure: false                        # ★ THE GATE (Day 3 policy)
  interruptible: true
  rules:
    - if: '$CI_PIPELINE_SOURCE == "merge_request_event"'
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
```

**Design decisions explained (interview bullets):**

- **`entrypoint: [""]`:** gitleaks image ka default entrypoint hi binary hai — GitLab runner script inject karne ke liye entrypoint clear karna padta hai.
- **`GIT_DEPTH: "0"`:** mandatory. GitLab ka default clone depth 20 hai — sirf recent commits scan honge. History gate ko poora hi khatam karne wali ek line.
- **`needs: []`:** Day 3 DAG principle — gitleaks ko kisi artifact ki zaroorat nahi, 10-20 sec me result. Secret mila to **build/test jobs start hi nahi hote**.
- **`allow_failure: false`:** Day 3 policy — Gitleaks day-1 gate hai. (Trivy/Sonar contrast: `allow_failure: true` initially.)
- **`--redact`:** ⚠️ sabse important flag. Bina iske, gitleaks verbose log me poora secret print karta hai — CI job log me **secret ka second leak**. Redaction ke bina gate = naya incident.
- **`when: always` on artifacts:** finding report fail hue job me bhi chahiye — MR me triage ke liye (Day 2 lesson recall).
- **`rules` template me include kiye** kyunki ye ready-to-run gate hai; consumer workflow uske upar layer karega (template me `workflow:` NAHI — Day 3 anti-pattern).

### Masked CI output + redaction layers

```
Secret protection layers (in order):
1. Prevention:  pre-commit hooks (gitleaks protect --staged) — dev machine
2. Gate:        CI pipeline (gitleaks_gate, --redact)     — GitLab
3. Log hygiene: --redact + GitLab masked variables          — logs me partial mask
4. Report:      gitleaks.json artifacts me bhi REDACTED hota hai (--redact)
```

---

## 1.4 False Positives at Scale — Triage Checklist

**Jab gitleaks_gate red ho jaye, is checklist ko follow karo (is order me):**

1. **Kya ye REAL credential hai?** Report me file/line/commit dekho. Agar haan → **1.5 playbook (rotate first!)**. Is step se aage badhne se pehle rotation start karo.
2. **Pattern false positive hai?** (example keys, docs strings, placeholder values) → stopword/regexes allowlist entry + comment.
3. **Path false positive hai?** (testdata, docs, vendored) → paths allowlist + comment. (Long-term: real-looking test data se hat jao.)
4. **One-off historical finding?** → `.gitleaksignore` fingerprint verbatim + reason comment.
5. **Legacy repo, bahut saare known purane findings?** → `--baseline-path` se documented baseline banao (unredacted, repo ke bahar), timeline set karo cleanup ka.

**Team-level:** har allowlist/suppression me **reason comment + owner + review date**. Bina reason wale allowlists 6 mahine me security program ko hollow kar dete hain.

---

## 1.5 🔥 The Found-a-Secret Playbook (Order Matters!)

```
            SECRET FINDING (gitleaks_gate RED)
                        │
                        ▼
   ┌─────────────────────────────────────────────────┐
   │ STEP 1: ROTATE / REVOKE (FIRST, ABHI, HISTORY   │
   │ REWRITE SE PEHLE!)                              │
   │ - Attacker ke paas already ho sakta hai         │
   │ - Purana credential MARNA hi real fix hai       │
   │ - Naya credential sirf secure channel se        │
   │   (Vault baad me; abhi GitLab file-type         │
   │   protected variable — Day 2 recall)            │
   └────────────────────┬────────────────────────────┘
                        ▼
   ┌─────────────────────────────────────────────────┐
   │ STEP 2: AUDIT USAGE                             │
   │ - Commit blame (gitleaks -v) se timeline        │
   │ - Credential ke provider logs me anomalous use  │
   │ - Blast radius: kaun kaunse systems ne dekha    │
   │   (repo forks, CI logs, mirrors)                │
   └────────────────────┬────────────────────────────┘
                        ▼
   ┌─────────────────────────────────────────────────┐
   │ STEP 3: PURGE HISTORY                           │
   │ - git filter-repo --replace-text (preferred)    │
   │   ya BFG Repo-Cleaner                           │
   │ - POORI TEAM KO COORDINATE karo: sab clone      │
   │   fresh, in-flight branches rebase              │
   └────────────────────┬────────────────────────────┘
                        ▼
   ┌─────────────────────────────────────────────────┐
   │ STEP 4: FORCE-PUSH + SERVER-SIDE                │
   │ - --force-with-lease                            │
   │ - GitLab: Housekeeping/GC (Day 1 recall —       │
   │   purane blobs server pe reh sakte hain),       │
   │   forks/mirrors/CI caches audit                 │
   └────────────────────┬────────────────────────────┘
                        ▼
   ┌─────────────────────────────────────────────────┐
   │ STEP 5: POST-MORTEM (blameless)                 │
   │ - Kaise aaya? (dev machine? AI-generated code?  │
   │   copy-paste from portal?)                      │
   │ - Prevention: pre-commit hooks enable,          │
   │   push rules, gitleaks_gate already red tha —   │
   │   kya MR bypass hua?                            │
   └─────────────────────────────────────────────────┘
```

**Why "just delete the line" is useless (Day 1 physics):** delete = naya commit + naya blob **without** secret; purana blob (secret wala) **parent chain me zinda** rehta hai. Har clone, har fork, GitLab ke server-side objects me wo blob accessible hai. Sirf **rotation** credential ko dead banata hai — history cleanup isliye hota hai ki *future archaeology* me secret na mile, current risk isliye rotate hi kam karta hai.

```bash
# Step 3 practical (filter-repo — BFG se zyada precise):
pip install git-filter-repo
echo 'AKIA...REALKEY==>REDACTED' > replacements.txt
git filter-repo --replace-text replacements.txt --force
# phir: git remote add origin <url> && git push --force --all origin --tags
# phir: GitLab Admin → project → Housekeeping (purane objects GC)
```

---

### ✅ Topic 1 — Key Takeaways

- Gitleaks = Go binary; regex + keywords (perf pre-filter) + Shannon entropy (noise filter) + allowlists.
- **History scan (default) is the point** — `--no-git` sirf working tree; `--log-opts` range scoping (careful: unscanned history = blind spot); **GitLab shallow clone (depth 20) se poora khel bigad jaata hai** — `GIT_DEPTH: "0"` mandatory.
- Config: `[extend] useDefault = true` bhoolna = custom-only rules = blind spot; allowlist ke 4 tools (paths/regexes/commits/stopwords) + `.gitleaksignore` per-finding (verbatim fingerprint).
- Job design: `needs: []` + `.pre` + `allow_failure: false` + **`--redact`** + `when: always` artifacts + conditional config fallback.
- Playbook order: **rotate → audit → filter-repo → force-push/housekeeping → post-mortem**. Delete-the-line se kuch nahi hota (Day 1 blob physics).
- Ignore ≠ Fix: allowlist = false positive, baseline = documented debt, rotation = real secret.

### ❓ Topic 1 — Interview Questions

1. Gitleaks ke detection engine ke layers kya hain? Shannon entropy kyu use hota hai?
2. `gitleaks detect` vs `detect --no-git` vs `protect --staged` — kab kaunsa?
3. MR pipeline me sirf diff scan karna kyu galat hai? (history blobs — Day 1 recall) Aur default GIT_DEPTH ka khatra?
4. `[extend] useDefault = true` miss ho gaya to kya hota hai?
5. `--redact` kyu production-mandatory hai? Bina iske kya incident ban jaata hai?
6. Secret push ho gaya — steps order me batao. History rewrite kyun rotation ke BAAD aata hai?
7. Allowlist vs baseline vs `.gitleaksignore` — kab kaunsa? Team policy me reason-comment kyu mandatory?
8. `--log-opts` ka legit use aur uska hidden danger?

---

<a id="topic-2"></a>
# TOPIC 2: SonarQube — SAST Deep Dive (Community Edition)

---

## 2.1 Architecture — Scanner → Server → PostgreSQL + Elasticsearch

```
┌──────────────────── CI (GitLab Runner, devsecops-net) ────────────────────┐
│  job container: sonarsource/sonar-scanner-cli:5.0.1.3006                   │
│  (ya Maven: sonar-maven-plugin goal `sonar:sonar`)                        │
│       │  analysis report (source + metrics) upload                        │
│       │  SONAR_TOKEN (project analysis token) + SONAR_HOST_URL           │
└───────┼───────────────────────────────────────────────────────────────────┘
        ▼  HTTP :9000
┌────────────────── SonarQube Server (sonarqube container) ─────────────────┐
│                                                                           │
│  ┌────────────┐   issue/measure DB queries   ┌─────────────────────────┐  │
│  │  WEB APP   │◀────────────────────────────▶│ ELASTICSEARCH (search   │  │
│  │ :9000 UI+API                              │   index for issues,     │  │
│  │            │                              │   measures, facets)     │  │
│  └─────┬──────┘                              │  ★ 512MB heap (tumhara) │  │
│        │ puts analysis REPORT in queue       └────────────▲────────────┘  │
│        ▼                                                  │               │
│  ┌──────────────────┐  background task (compute)          │               │
│  │ COMPUTE ENGINE   │  parses report → rules run →        │               │
│  │ :9001 (internal) │  issues/metrics BANATA hai ─────────┘               │
│  └─────┬────────────┘                                                     │
│        │ stores final issues/metrics                                      │
└────────┼──────────────────────────────────────────────────────────────────┘
         ▼
┌─────────────────────────────────────────┐
│  POSTGRESQL (sonarqube-db container)    │
│  projects, rules, quality profiles,     │
│  gates, users, issues (source of truth) │
└─────────────────────────────────────────┘
```

**Key internals (interview ke liye):**

- **Scanner sirf report banata/bhejta hai** — actual rule execution **server-side, Compute Engine** me hota hai. Isliye analysis "submit" hote hi CI job khatam ho sakta hai (CE me) — result baad me server pe process hota hai. `sonar.qualitygate.wait=true` is async gap ko close karta hai (2.4).
- **Elasticsearch** = search/index layer. UI ke har issue-list/filter/facet query ES pe jaata hai, DB pe nahi. Isliye **RAM pressure sabse pehle ES/queue me dikhta hai**: analysis reports aane lagte hain → Compute Engine indexing load → ES heap GC pressure → UI slow / "background task pending" lambe. Tumhare 512MB cap me yehi pehli jagah choke hogi.
- **Community Edition me Compute Engine ek waqt me EK background task process karta hai** (CE limitation) — 10 projects ke parallel analyses = **queue**. Small VM + multi-project me analysis latency ka main reason. (Behaviour details version-dependent — verify on docs for your pinned SonarQube version.)
- **Heap 512MB each (web, compute, search):** tumhare docker-compose me capped. Kam heap = OOM risk analysis pe; zyada = 16GB VM pressure. Tune karte waqt **poore stack ka budget** yaad rakho: GitLab (~2.5GB Day 1) + SonarQube trio + Sonar's PostgreSQL + Runner + job containers. (Exact heap tuning recommendations version ke docs me verify karo.)

### What breaks when SonarQube OOM-kills (debugging map)

| Symptom | Log file | Typical cause |
|---|---|---|
| UI 502/down, container restarts | `logs/web.log` | Web heap exhausted |
| "Background task failed" / stuck | `logs/ce.log` | Compute Engine heap / task too big |
| Search errors, facets blank, UI timeouts | `logs/es.log` | ES heap (pehla victim tumhare setup me) |
| All three slowly dying | `docker stats` | Host-level memory pressure — stack total > 16GB |

**Practical rule:** SonarQube ke logs volume-mounted hone chahiye docker-compose me — OOM ki post-mortem ke liye `es.log`/`ce.log` hi evidence hote hain.

---

## 2.2 What SonarQube Analyzes — Metric Families

| Metric family | Kya hai | Example |
|---|---|---|
| **Bugs** | Code jo runtime pe galat behave karega (NPE paths, resource leaks, wrong comparisons) | Java: null dereference; Python: mutable default arg misuse |
| **Vulnerabilities** | Security rules ka direct match (SQLi patterns, weak crypto, hardcoded creds) | Weak TLS version, `eval()` in Python |
| **Code Smells** | Maintainability issues (dead code, complexity, duplication of logic) | Function 200 lines, deep nesting |
| **Security Hotspots** | ⚠️ **Security-sensitive constructs jo HUMAN REVIEW chahiye** — automatically vulnerability nahi | CORS `*`, `md5` use (kabhi kabhi legit), regex injection possibility |
| **Coverage** | Unit tests kitna code execute karte hain (Jacoco/pytest-cov se) | `coverage` metric |
| **Duplications** | Copy-pasted blocks | `duplicated_lines_density` |

### Hotspots — the human-review flow (why UI triage is mandatory)

```
Scanner: "ye code pattern security-sensitive lag raha hai"
        │  (e.g. HTTP used instead of HTTPS, weak hash function)
        ▼
SonarQube: SECURITY HOTSPOT (status: TO REVIEW)   ← issue NAHI hai abhi!
        │
        ▼
Developer (web UI me): review karo
   ├── "Safe — hamara internal network hai"  →  status: SAFE  (reason ke saath)
   └── "Real issue hai"                      →  status: ISSUE (fix required,
                                                 vulnerability metric me count)
```

- Hotspot = **"insaan decide kare"** designed hai. Isliye **CI-only flow me hotspots kaam nahi aate** — koi to UI me review karna hi padega. Tumhare design me: hotspot triage = weekly routine (Topic 3.2), gate conditions hotspots pe sensitive rakho (`new_security_hotspots_reviewed`).
- **Hotspot rules CE me available hain** (review workflow ke saath). Jo CE me nahi hai: **taint analysis (source→sink flows) aur injection vulnerability rules — Developer Edition+** se shuru. "Available in" har rule ke details me likha hoti hai — docs check karo. Naming/lifecycle experience-mode pe depend karta hai (Standard Experience vs MQR mode; newer versions me hotspots ko vulnerabilities me migrate kiya ja raha hai) — verify on docs for your pinned version.
- **Design implication:** CE + TBD ke liye expectation realistic rakho: code quality + pattern-based security rules + coverage — injection-class coverage ke liye ZAP (DAST) runtime complement hai.

---

## 2.3 Quality Profile vs Quality Gate — the two dials

```
QUALITY PROFILE (per language)          QUALITY GATE (per project)
"KAUNSE rules chalenge"                 "PASS ya FAIL kaise decide hota hai"

Java: ~rules for bugs/vulns/smells      CONDITIONS on METRICS:
  default: "Sonar way"                    new_coverage ≥ 80%
Python: "Sonar way" subset                  new_duplicated_lines_density ≤ 3%
  (rule sets per language alag)             new_security_rating = A
                                            new_reliability_rating = A
                                        "new" = NEW CODE (clean-as-you-code)
                                        ya overall code (legacy approach)
```

| Concept | Scope | Example condition (tumhare stack) |
|---|---|---|
| Quality **Profile** | Language-level: kaunse rules active, severity | Java profile: Spring-specific rules; Python profile: FastAPI/common Python rules |
| Quality **Gate** | Project-level: metric conditions, PASS/FAIL | `new_coverage ≥ 80%`, `new_security_rating = A`, `new_maintainability_rating = A` |
| **New Code period** | "Naya code" ki definition (changes since baseline date/version) | CE me new-code baseline **specific analysis date** pe set hota hai (branch/version-based new-code definition = paid; verify on docs for your version) |

**Clean-as-you-code philosophy (legacy debt ka jawab):** Overall code pe 0%→80% coverage gate lagana legacy repo me impossible hai. New-code conditions pe gate lagao — **naya code** quality maintain karo, purana debt baseline trend se khatam karo. Yehi Topic 3 ke rollout strategy ka foundation hai.

**Gate example (tumhare apps ke liye recommended start):**

| Condition | Start value | Note |
|---|---|---|
| `new_coverage` | ≥ 80% | FastAPI/pytest-cov + Jacoco se aata hai |
| `new_duplicated_lines_density` | ≤ 3% | — |
| `new_security_rating` | A | CE vulnerabilities on new code |
| `new_reliability_rating` | A | Bugs on new code |
| `new_security_hotspots_reviewed` | 100% | Har naya hotspot review ho |
| overall coverage / smells | **NO gate initially** | Legacy debt — trend hi kaafi hai |

---

## 2.4 CE Edition Limitations — Design Driver (the most important section)

| Capability | Community (FREE — tumhara) | Developer/Enterprise (PAID) |
|---|---|---|
| Analysis of **main branch only** | ✅ | ✅ |
| **Branch analysis** (feature branches per-branch issues) | ❌ | ✅ |
| **MR/PR decoration** (comments, gate status on MR) | ❌ | ✅ |
| **Taint analysis** (data-flow security) | ❌ | ✅ (edition-dependent) |
| Rules, quality profiles, gates, hotspots, coverage | ✅ | ✅ |
| Compute Engine concurrent tasks | 1 at a time | Multiple (edition-dependent) |

**CE reality → tumhara pipeline design:**

```
TBD FLOW CE ME:

feature branch (short-lived)          main (protected, Day 2 recall)
        │                                     │
        │  MR pipeline:                        │  push pipeline:
        │  - gitleaks (full history)           │  - gitleaks
        │  - unit tests (MR me bhi!)           │  - unit tests
        │  - ❌ Sonar analysis NAHI            │  - ✅ SonarScanner (main branch)
        │    (CE main-branch-only hai —        │  - sonar.qualitygate.wait=true
        │     feature branch analyze karne     │    → quality gate FAIL = job FAIL
        │     ka option hi nahi)               │  - "Pipelines must succeed" ON
        ▼                                     ▼      (Day 2 CE gate mechanism)
     MERGE ────────────────▶ post-merge analysis hi asli Sonar gate hai
```

**Implications (interview me exactly ye structure):**

1. **Feature branch/MR pe Sonar analysis skip** — CE main-branch-only. MR pipeline me sirf tests + gitleaks + trivy.
2. **MR decoration nahi milega** — quality gate result MR ke comments me nahi dikhega. **Gate = CI job fail + "Pipelines must succeed"** = merge block. Ye CE-native mechanism hai aur TBD ke saath perfectly kaam karta hai (Day 2 protected-branch pattern).
3. **sonar.qualitygate.wait=true = CE ka asli "gate"**:

```yaml
# Scanner CLI me:
sonar-scanner
  -Dsonar.qualitygate.wait=true          # ★ scanner compute-engine ka result WAIT karta hai
  -Dsonar.qualitygate.timeout=300        # seconds (default 300; queue lambee ho to badhao)
# Quality gate FAIL → sonar-scanner exit code NON-ZERO → GitLab job RED → merge blocked
```

- Ye flag scanner ko **synchronous** bana deta hai: analysis submit → compute engine process → gate evaluate → exit code. CE me MR decoration ke bina **yehi akele trustworthy gate path hai**.
4. **Taint analysis absent** — SAST coverage pattern-based; injection classes ke liye ZAP DAST + manual review routine compensate karta hai.
5. **Compute engine 1 task at a time** — multiple apps ka analysis schedule stagger karo (sab app pipelines ek hi time pe Sonar na maare).

---

## 2.5 Analysis Setup for BOTH Apps

### Java (Spring Boot, Maven + Jacoco)

```xml
<!-- pom.xml (extract) -->
<build>
  <plugins>
    <plugin>
      <groupId>org.jacoco</groupId>
      <artifactId>jacoco-maven-plugin</artifactId>
      <version>0.8.12</version>
      <executions>
        <execution><goals><goal>prepare-agent</goal></goals></execution>
        <execution>
          <id>report</id>
          <phase>test</phase>
          <goals><goal>report</goal></goals>   <!-- target/site/jacoco/jacoco.xml -->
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

```properties
# sonar-project.properties (ya CI me -D flags — preferred)
sonar.projectKey=${SONAR_PROJECT_KEY}     # Day 3 variable contract!
sonar.sources=src/main/java
sonar.tests=src/test/java
sonar.java.binaries=target/classes
sonar.coverage.jacoco.xmlReportPaths=target/site/jacoco/jacoco.xml
sonar.exclusions=**/generated/**,**/*Config.java,**/*Application.java
```

```yaml
# GitLab job (consumer ya template — 3.x me final template)
sonar_scan_java:
  stage: test
  image: maven:3.9-eclipse-temurin-21        # pinned
  variables:
    SONAR_HOST_URL: "http://sonarqube:9000"  # devsecops-net DNS (Day 1 trap recall)
    SONAR_PROJECT_KEY: "platform_apps_orders-service"   # contract variable (Day 3)
  script:
    - mvn -B org.jacoco:jacoco-maven-plugin:0.8.12:prepare-agent test
        jacoco:report
    - mvn -B sonar:sonar
        -Dsonar.projectKey=$SONAR_PROJECT_KEY
        -Dsonar.host.url=$SONAR_HOST_URL
        -Dsonar.token=$SONAR_TOKEN
        -Dsonar.qualitygate.wait=true
```

### Python (FastAPI, pytest + pytest-cov)

```properties
# sonar-project.properties (project root)
sonar.projectKey=platform_apps_billing-api
sonar.sources=app
sonar.tests=tests
sonar.python.coverage.reportPaths=coverage.xml
sonar.python.version=3.12
sonar.exclusions=**/__init__.py,**/migrations/**,**/*_pb2.py
```

```yaml
sonar_scan_python:
  stage: test
  image: sonarsource/sonar-scanner-cli:5.0.1.3006   # ★ pinned scanner image
  needs: [{job: unit_tests, artifacts: true}]       # coverage.xml laata hai
  variables:
    SONAR_HOST_URL: "http://sonarqube:9000"
    SONAR_PROJECT_KEY: "platform_apps_billing-api"
  script:
    - sonar-scanner
        -Dsonar.projectKey=$SONAR_PROJECT_KEY
        -Dsonar.host.url=$SONAR_HOST_URL
        -Dsonar.token=$SONAR_TOKEN
        -Dsonar.qualitygate.wait=true
```

Notes:
- Unit-test job (consumer): `pytest --cov=app --cov-report=xml` — coverage.xml `artifacts:paths` me hoga, sonar job `needs:` se laayega.
- Pip alternative bhi valid hai (`pip install sonar-scanner-cli==<pin>` — PyPI pe exact version verify karo before pinning), lekin scanner image zyada reproducible hai.
- `sonar.token` scanner-cli 5.x / SonarQube 10 recommended property hai; `sonar.login` deprecated hai (purane CLI examples copy-paste mat karo — token property use karo).

### Tokens — project analysis token, NOT admin

```
SonarQube UI: My Account → Security → Generate Token
  ├── User token          — personal, UI/API use ke liye — ❌ CI me NAHI
  ├── Project analysis token  — ★ SIRF ek project ko analyze karne ke liye — CI me YEHI
  └── Global analysis token   — saare projects analyze — scope bada, avoid

GitLab me:
  SONAR_TOKEN = project analysis token
  → type: Variable (ya File), MASKED ✓, PROTECTED ✓ (Day 2 variable precedence —
    protected = sirf main/tags pe inject, feature MR pipeline me undefined hoga —
    to sonar job ko sirf main pipeline pe rule karo — CE main-only design se anyway
    consistent hai)
```

**First-login gotcha:** tumhara compose `admin/admin` se start hota hai — SonarQube pehla change force karta hai (login pe password change). CI se pehle ek baar manually login karke password change + project create karna hoga.

---

## 2.6 Scanner in CI (Docker executor) — placement & tuning

### Dedicated scanner image (preferred pattern — tumhare templates ke liye)

```yaml
.sonar-base:
  image:
    name: sonarsource/sonar-scanner-cli:5.0.1.3006   # ★ pinned (official scanner image)
    entrypoint: [""]                                  # scanner image entrypoint override
  variables:
    SONAR_HOST_URL: "http://sonarqube:9000"
  needs: [{job: unit_tests, artifacts: true}]         # ★ coverage artifact (coverage.xml / jacoco.xml)
  # ya Java me scanner Maven image ke andar hi chalata hai (2.5) — dono valid patterns
```

**Two valid patterns (comparison):**

| Pattern | Pros | Cons |
|---|---|---|
| **Scanner CLI image + `sonar-project.properties`** | Uniform for both apps; image pinned; language runtime alag chahiye nahi (report files kaafi) | Java me `sonar.java.binaries` compile ke baad chahiye — coverage artifact kaam aata hai |
| **Language image + Maven/pip scanner plugin** | Compile+test+analyze ek container me; Maven lifecycle natural | Image bada; scanner version language image pe dependent |

**Tumhare templates ke liye recommendation:** Python = scanner CLI image (coverage.xml artifact se); Java = Maven image + sonar plugin (binaries waise bhi container me hain).

### `needs:` wiring (Day 3 DAG recall)

```
unit_tests (pytest --cov-report=xml | mvn test jacoco:report)
   │  artifacts: coverage.xml / jacoco.xml (+ junit reports)
   ▼
sonar_scan (needs: [{job: unit_tests, artifacts: true}])
   │  coverage report path sonar ko batata hai
   ▼
quality gate evaluate (qualitygate.wait=true) → job pass/fail
```

- **Coverage artifact missing = "0% coverage shown"** classic bug — reportPath galat ya artifact download nahi hua. Debug: coverage file ko explicit `artifacts:paths` me daalo (Day 2 artifacts recall), aur Sonar log me "coverage report parsed" line check karo.

### 16GB VM realities — operational tuning

| Concern | Reality | Action |
|---|---|---|
| ES + web + compute heap (512MB each) | Analysis me ES GC pressure first | Logs monitor; `sonar.qualitygate.timeout` badhao; bade analyses stagger |
| Compute engine 1 task (CE) | Parallel pipelines queue banate hain | App pipelines me sonar stage stagger, ya instance upgrade path plan |
| PostgreSQL (Sonar ka apna) | Issues/metrics store grow karta hai | Volume monitoring; retention/cleanup policy (verify on docs) |
| `sonar.exclusions` miss | Build dirs/binaries/deps analyze → task huge + fake findings | `sonar.exclusions=**/target/**,**/.m2/**,**/node_modules/**,**/__pycache__/**` |
| OOM kill | es.log/web.log/ce.log me evidence | Heap badhane se pehle exclusions + analysis size dekho |

---

### ✅ Topic 2 — Key Takeaways

- Scanner report bhejta hai; **Compute Engine** rules chalata hai; **Elasticsearch** index/search layer (512MB heap me pehla choke point); PostgreSQL = source of truth.
- Hotspots = human-review flow (TO REVIEW → SAFE/ISSUE) — CI-only flow me kaam nahi karte, UI triage weekly routine. Hotspot rules **CE me hain**; taint/injection rules paid hain.
- **Quality Profile = kaunse rules; Quality Gate = PASS/FAIL conditions**; clean-as-you-code = `new_*` conditions pe gate (legacy debt ka jawab).
- **CE = main-branch only, no MR decoration, no taint analysis, 1 background task at a time** — isliye: Sonar sirf main pipeline me, gate via `sonar.qualitygate.wait=true` + "Pipelines must succeed", MR me tests+gitleaks+trivy.
- Java: Jacoco 0.8.12 → `sonar.coverage.jacoco.xmlReportPaths`; Python: pytest-cov → `sonar.python.coverage.reportPaths`. **Project analysis token** (masked+protected), `SONAR_HOST_URL=http://sonarqube:9000` (devsecops-net DNS).
- `sonar.exclusions` build dirs ke liye mandatory; missing coverage artifact = fake 0%.

### ❓ Topic 2 — Interview Questions

1. SonarQube ke 4 components ka role? Analysis report CI se aane ke baad kya hota hai?
2. Tumhare 16GB VM pe RAM pressure sabse pehle kahan dikhega aur kyu? (ES + CE single-task queue)
3. Hotspot vs Vulnerability? Hotspot ka human-review flow explain karo.
4. Quality Profile vs Quality Gate? "new code" conditions kyu legacy debt ke liye better hain?
5. SonarQube Community ke 3 limitations aur unke design implications tumhare TBD flow me?
6. CE me MR quality gate kaise implement karte ho bina MR decoration ke? (`qualitygate.wait` + pipelines-must-succeed)
7. Coverage 0% kyu dikha raha hai — debug approach? (artifact wiring, reportPaths, exclusions)
8. Admin token CI me kyu nahi? Project analysis token kya scope rakhta hai?

---

<a id="topic-3"></a>
# TOPIC 3: Gates, Rollout & Template Integration (the Production Pattern)

---

## 3.1 The Gate Rollout Lifecycle (SonarQube mirror of Day 3 Trivy policy)

```
PHASE 1: OBSERVE (weeks 1-4)          PHASE 2: BASELINE (weeks 5-10)       PHASE 3: GATE
─────────────────────────────        ──────────────────────────────       ───────────────
sonar_scan:                           sonar_scan:                          sonar_scan:
  allow_failure: true                   allow_failure: true                  allow_failure: false
  qualitygate.wait = false              qualitygate.wait = true              qualitygate.wait = true
  (analysis ho rahi hai,                (gate result LOG me dikhta hai,      (gate FAIL = job RED =
   job kabhi red nahi hota,              job abhi bhi green)                  merge blocked)
   team ko dashboards me               New-code conditions set              GATE CONDITIONS (2.3):
   issues explore karne do)            (new_coverage ≥ 80% etc.)            new_coverage ≥ 80%
                                                                            new_security_rating = A
                                       weekly gate review:                 Hotspot triage routine
                                       "kya trend dekh rahe hain?"         stable
                                            │
                                            ▼
                                  Team ke paas debt visibility hai,
                                  new code discipline aa gayi
                                  → AB hard gate safe hai
```

**Flip trigger (`allow_failure: true → false`)** — in conditions ke saath flip karo, calendar se nahi:

| Condition | Kyun |
|---|---|
| New-code gate conditions 2 hafte tak **consistently green** | Gate lagane se naye pipelines randomly red nahi honge |
| Hotspot triage routine chal rahi hai (weekly) | Gate ke "reviewed = 100%" condition feasible hai |
| Team ko dashboards/issue workflow familiar hai | Gate = surprise nahi, confirmation |
| False-positive tuning done (exclusions, profile) | Noise pe gate = trust kill |

**Phase-1 me `qualitygate.wait` OFF rakhna kyun?** Kyunki wait=true + gate fail = job red = Phase 1 me team already frustrated. Phase 1 me analysis **report-only background task** hai — dashboards me data aata hai, CI pe zero pressure.

---

## 3.2 Noise Management — Signal vs Vanity

| Metric type | Example | Kyu |
|---|---|---|
| ✅ **Signal** | `new vulnerabilities = 0`, `new hotspots reviewed = 100%`, `new coverage = 85%`, gate pass trend | Aaj ke code ki quality — actionable, gate-able |
| ⚠️ **Vanity** | Total smells 12,000 (legacy), overall coverage 34% | Teams isko "fix" karne ki jagah hide karte hain; number ke liye refactors |

**Legacy debt strategy (TBD + clean-as-you-code):**

1. New-code conditions pe gate (2.3 table) — purana code **untouched trend** pe dekho.
2. Overall-code metrics ko **weekly review metric** banao (gate nahi): "overall coverage 34% → 38% trend acha hai".
3. Hotspot triage: har week 30 min — naye hotspots review (SAFE/ISSUE decide), purane high-priority hotspots me se 2-3 khatam karo. Backlog ka hissa bana do, "extra kaam" nahi.
4. Debt ko code me **TODO-with-owner** ya Sonar issue assignment se track karo — "baad me dekhenge" = kabhi nahi.

**False-positive/hotspot triage workflow:**

```
Naya issue/hotspot aaya
   │
   ├─ False positive lag raha? → Sonar UI me issue resolve (False Positive) +
   │                             resolve reason likho; agar pattern-level ho to
   │                             quality profile rule adjust (platform team se)
   ├─ Real bug? → fix karo (gate pe new-code issues zero rakhne ke liye)
   └─ Hotspot? → review flow (2.2): SAFE with reason ya ISSUE (fix)
```

---

## 3.3 `platform/ci-templates/templates/sonarqube.yml` — FINAL content (Day 3 contract compliant)

```yaml
# platform/ci-templates/templates/sonarqube.yml
# Contract (Day 3): dot-prefixed .sonar-base + ready-to-run sonar_scan,
# pinned image, tags: [docker], NO workflow:, NO secrets (sirf variable references).
# Rollout (Day 3 policy + Topic 3.1): report-only pehle; gate flip consumer-controlled.

.sonar-base:
  # Reusable definition — dot-prefixed, pipeline me NAHI chalega
  image:
    name: sonarsource/sonar-scanner-cli:5.0.1.3006   # ★ pinned scanner image
    entrypoint: [""]
  stage: test
  tags: [docker]
  variables:
    # ── REQUIRED CONTRACT (consumer set karega, Day 3 contract table) ──
    # SONAR_PROJECT_KEY : consumer-specific (e.g. platform_apps_billing-api)
    # ── SENSIBLE DEFAULTS (consumer override kar sakta hai — extends deep-merge) ──
    SONAR_HOST_URL: "http://sonarqube:9000"      # devsecops-net DNS (Day 1 trap recall)
    SONAR_SCANNER_OPTS: ""                        # e.g. extra -D flags
    # ── NOT here (deliberately): SONAR_TOKEN — GitLab CI/CD variable (masked+protected),
    #    templates repo me secrets KABHI nahi (Day 3 anti-pattern) ──
  script:
    - |
      sonar-scanner \
        -Dsonar.projectKey="$SONAR_PROJECT_KEY" \
        -Dsonar.host.url="$SONAR_HOST_URL" \
        -Dsonar.token="$SONAR_TOKEN" \
        -Dsonar.qualitygate.wait="$SONAR_QUALITYGATE_WAIT" \
        -Dsonar.qualitygate.timeout="${SONAR_QUALITYGATE_TIMEOUT:-300}" \
        $SONAR_SCANNER_OPTS
  # Coverage report path: consumer override (Java: sonar.coverage.jacoco.xmlReportPaths,
  # Python: sonar.python.coverage.reportPaths) — ya sonar-project.properties me.
  # Isliye template GENERIC rakha — report wiring consumer/app-level.

sonar_scan:
  # Ready-to-run job — job name = API contract (consumers ke needs: isi naam pe)
  extends: .sonar-base
  # ★ CE design (Topic 2.4): Sonar sirf MAIN branch pe (CE main-branch-only)
  needs:
    - job: unit_tests          # ★ consumer ke unit-test job ka naam (contract!)
      artifacts: true          # coverage artifact (coverage.xml / jacoco.xml)
  #         ^ CONSUMER NOTE: agar tumhara test job ka naam alag hai (e.g. pytest),
  #           to consumer me needs override karo — extends deep-merge se
  #           needs (array) REPLACE hota hai (Day 3 Topic 1.2 — yehi feature
  #           yahan USE ho raha hai, deliberately)
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'      # main pipeline only
  # Rollout control (Topic 3.1) — consumer apne phase ke hisaab se:
  #   Phase 1 (observe):       SONAR_QUALITYGATE_WAIT=false + allow_failure: true
  #   Phase 2 (baseline):      SONAR_QUALITYGATE_WAIT=true  + allow_failure: true
  #   Phase 3 (gate):          SONAR_QUALITYGATE_WAIT=true  + allow_failure: false
  allow_failure: true        # template default = report-only (safe start)
  variables:
    SONAR_QUALITYGATE_WAIT: "false"   # Phase-1 default; consumer/baseline phase me true
```

**Design decisions (interview bullets):**

- **`allow_failure: true` as template default** — templates repo ka kaam safe defaults dena hai; gate flip = consumer ka deliberate decision (one-line change) with CHANGELOG-level visibility.
- **`needs: unit_tests`** — job name contract. Day 3 lesson apply: array replace se consumer apne test job ka naam wire kar sakta hai without template fork.
- **Generic scanner (no language assumption)** — coverage wiring consumer-level; template sirf orchestration + defaults.
- **Sonar token variable reference only** — templates repo me secret value kabhi nahi (Day 3 anti-pattern).
- **`rules: main only`** — CE main-branch-only ke saath consistent; MR pipelines me ye job skip hoga automatically (Day 2 workflow/rules recall).

### Required variables contract (consumer's checklist)

| Variable | Type | Kahan set | Notes |
|---|---|---|---|
| `SONAR_PROJECT_KEY` | GitLab project CI/CD variable (ya consumer `variables:`) | Project | Day 3 contract — e.g. `platform_apps_billing-api` |
| `SONAR_TOKEN` | GitLab CI/CD variable | **Project-level, masked + protected** | Project analysis token (SonarQube se), NEVER admin token |
| `SONAR_HOST_URL` | Template default | Override nahi (ya group variable) | `http://sonarqube:9000` (devsecops-net) |
| Coverage report path | `sonar-project.properties` ya consumer override | Project | Java jacoco.xml / Python coverage.xml |

---

## 3.4 Gitleaks + SonarQube in the DAG — Full Placement Map

```
PIPELINE (push to main — CE-relevant full flow):          MR PIPELINE (CE):
stage .pre                                                 └── gitleaks_gate  (same, MR me bhi)
  └── gitleaks_gate    needs: []   HARD GATE                                │
stage build                                              unit_tests (MR me bhi chalta hai —
  └── kaniko_build      needs: []                      merge quality ka asli proof)
stage test                                                                      │
  ├── unit_tests       needs: []                                              ▼
  └── sonar_scan       needs: [unit_tests]               trivy… (image MR me nahi banti
      (CE: main-only;             artifacts:true          — Kaniko main-only rule)
       allow_failure phase-wise)                                              │
stage scan                                                                      ▼
  └── trivy_scan       needs: [kaniko_build,             MERGE — "Pipelines must succeed"
                             artifacts: false]             (Day 2 CE gate) MR ko block karta hai
stage deploy                                                          agar koi job red ho
  └── deploy_dev        needs: [unit_tests, trivy_scan]
                        (manual prod gate — Day 2)
```

**CE merge-blocking = the native gate mechanism:**

```
Protected branch main (Day 2):
   allowed to merge: Maintainers
   allowed to push: No one
   "Pipelines must succeed": ON
        +
gitleaks_gate (allow_failure: false)  ─┐
sonar_scan   (Phase 3: allow_failure:false) ─┼─▶ koi bhi red = MERGE BLOCKED
trivy_scan   (Phase 3: allow_failure:false) ─┘    (CE me MR decoration ke bina
                                                   yehi functional gate hai)
```

**Interview framing:** "GitLab CE me MR approval rules Premium hain; functional security gate = scanner jobs ka `allow_failure: false` + protected branch + pipelines-must-succeed. SonarQube CE ka MR decoration nahi hota, to gate CI-side se aata hai — aur TBD me post-merge analysis main pipeline pe hota hai jo merged-results ke spirit ke closest hai."

---

## 3.5 Anti-Patterns (Day 4 editions)

| Anti-pattern | Kyun fatal | Fix |
|---|---|---|
| **Quality gate day-1 hard block** | Team pehle din se Sonar se nafrat karegi; legacy debt pe gate = har MR red = pipeline bypass culture | Phase 1 observe → Phase 2 baseline → Phase 3 gate (3.1) |
| **Sonar admin token in CI** | Token leak = poore SonarQube ka admin compromise (users, rules, projects sab change) | **Project analysis token**, masked + protected |
| **Scanning build/generated dirs** | `target/`, `.m2/`, `node_modules/`, `__pycache__/` analyze = task huge, fake findings, CE queue choke, ES OOM | `sonar.exclusions` mandatory |
| **0% coverage shown** | Coverage reportPath galat ya artifact missing — gate meaningless | Unit-test job me coverage file `artifacts:paths` + `needs: artifacts: true` + Sonar log "coverage report parsed" verify |
| **CE se MR comments expect karna** | Feature hi nahi hai — team wait karegi, "Sonar kaam nahi kar raha" | Gate via `qualitygate.wait` + pipelines-must-succeed; UI/dashboard triage |
| **Secrets in CI logs (no redact)** | Gitleaks verbose output me secret print = **second leak** | `--redact` mandatory (1.3) |
| **Gitleaks only on MR diff** | History ka secret kabhi nahi pakda (Day 1 blob physics) | Full-history `gitleaks detect` default + weekly scheduled scan |
| **Gitleaks shallow clone (no GIT_DEPTH=0)** | CI clone depth 20 → history scan meaningless → gate green on leaked secrets | `GIT_DEPTH: "0"` template variable |
| **Sonar MR/feature-branch analysis attempt (CE)** | CE main-only — branch analysis paid; teams time waste karenge | MR me tests+gitleaks+trivy; Sonar main pe |

---

### ✅ Topic 3 — Key Takeaways

- Rollout = observe → baseline → gate; flip trigger **conditions** hai (2 hafte green + triage routine), calendar nahi.
- Signal metrics (`new_*`) gate-able; vanity totals (overall smells) sirf trend-review. Legacy debt = clean-as-you-code se manage, big-bang cleanup se nahi.
- `templates/sonarqube.yml`: `.sonar-base` + `sonar_scan` (main-only rules), `needs: unit_tests` contract, `allow_failure: true` + `SONAR_QUALITYGATE_WAIT=false` as safe defaults, token reference-only.
- Gate flow CE me: scanners `allow_failure: false` + protected main + "Pipelines must succeed" — MR decoration ke bina functional gate.
- Anti-patterns ka common thread: **noise se trust marta hai, missing redaction se incidents bante hain, galat scope (diff-only, shallow clone, build dirs) se program hollow hota hai.**

### ❓ Topic 3 — Interview Questions

1. SonarQube ke gate ko hard block kab banate ho? Flip trigger kya hai?
2. Clean-as-you-code kya hai aur legacy repo me kaise apply karoge?
3. Signal vs vanity metrics — tum SonarQube dashboard me kya dekhoge har week?
4. `templates/sonarqube.yml` ka design walk-through karo — kyun generic scanner, kyun main-only rules?
5. GitLab CE me security gate kaise functional hota hai bina MR approval rules ke?
6. Coverage 0% bug — iska root cause wiring me kahan hota hai?
7. Trivy/Sonar/Gitleaks ki allow_failure policies alag kyu hain tumhare design me?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 4

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **`--redact` ke bina gitleaks log me secret dobara leak karta hai** | "Found-secret ka second leak CI job log hota hai — `--redact` + `when: always` artifacts + masked variables = log hygiene mandatory in the gate job." |
| **2** | **SonarQube CE = main-branch only, no MR decoration, no taint analysis** | "CE me gate ka path `sonar.qualitygate.wait=true` + pipelines-must-succeed hai; MR me Sonar skip, tests+gitleaks+trivy — aur taint-analysis ki kami ZAP + manual review se compensate." |
| **3** | **Coverage 0% = artifact wiring bug, Sonar ka bug nahi** | "Unit-test job coverage file ko `artifacts:paths` me deta hai, `needs: artifacts: true` se scanner job laata hai, reportPaths property match karta hai — teeno me se koi ek miss = fake 0%." |
| **4** | **Rotate BEFORE history rewrite** | "History purge se credential mara nahi jaata — attacker ke paas already ho sakta hai; rotation hi risk ko cancel karta hai, filter-repo sirf archaeology rokti hai. Aur delete-the-line se blob zinda rehta hai (Day 1)." |
| **5** | **Gate day-1 hard block = team revolt = bypass culture** | "Rollout observe→baseline→gate; flip condition = 2 hafte green new-code conditions + hotspot triage routine — calendar-based flip nahi." |

---

<a id="lab"></a>
# 🧪 Lab (30-45 min): Plant a Secret, Break the Gate, Remediate

**Goal:** Gitleaks gate ko live fail karna, remediation ke dono raste feel karna (allowlist vs rotation), phir SonarQube ko ek app pe wire karke quality gate deliberately break aur restore karna.

### Part A — Gitleaks (15 min)

1. Sandbox app project me (ya Day 3 fixture me) ek branch banao, aur **fake** key commit karo:

```python
# app/config.py (TEST ONLY — fake pattern, real key NAHI)
AWS_ACCESS_KEY_ID = "AKIAIOSFODNN7EXAMPLE"        # AWS docs ka example — commonly allowlisted
                                                   # in gitleaks default config (docs example)
PAYMENTS_API_KEY = "paylive_abc123DEF456ghi789JKL012MN"   # tumhara custom rule (1.2)
```

2. `.gitleaks.toml` banao (custom rule wala — Topic 1.2), push karo, MR kholo.
3. **Observe:** `gitleaks_gate` RED. Verbose log me findings dekho — commit SHA, rule, file. **Confirm:** `--redact` ki wajah se log me `REDACTED` dikh raha hai, key nahi.
4. **Custom rule check:** `AKIAIOSFODNN7EXAMPLE` default allowlist me aa gaya hoga (docs example); `paylive_` wala **hard fail** hoga. Yehi difference feel karo: pattern-level allowlist vs real finding.
5. **Remediation path A (false positive):** `AKIA` example ko stopword/regexes allowlist me add karo → pipeline green.
6. **Remediation path B (real secret simulation):** `paylive_` key ko **remove karo + allowlist MAT karo** → phir history se purify karo: `git filter-repo --replace-text` (1.5) → force push → green. Comment: is simulation me rotation skip kar sakte ho (fake key), real life me step 1 hota.

### Part B — SonarQube (20-25 min)

7. SonarQube UI me login (`admin/admin`) → **password change** → ek Python project create karo (ya scanner ko auto-create karne do — permissions depend, verify on docs).
8. Project analysis token generate karo → GitLab CI/CD variable `SONAR_TOKEN` (masked + protected).
9. `billing-api` (ya fixture) me `sonar-project.properties` + `sonar_scan` job wire karo (2.5 Python config). Phase-1 mode: template default (`allow_failure: true`, `SONAR_QUALITYGATE_WAIT=false`).
10. Push to main → pipeline dekho → SonarQube me **Background Tasks** me analysis aayi (compute engine queue — Topic 2.1 live). Issues/hotspots dashboard me dekho.
11. `SONAR_QUALITYGATE_WAIT=true` karo (consumer variables me) → push → job log me quality gate result wait ho raha hai. (Phase-2 feel.)
12. **Deliberately break the gate:** SonarQube UI me quality gate edit karo — `new_coverage ≥ 90%` set karo (tumhara coverage isse kam hoga) → push → job **RED with quality gate fail** (Phase-3 feel).
13. **Restore:** gate conditions wapas 2.3 ke recommended values pe lao → push → green.

### Part C — Wrap (5 min)

14. DAG dekho: gitleaks `.pre` fail-fast, sonar mid-DAG `needs: unit_tests` — GitLab pipeline graph me placement confirm karo (Day 3 diagram match).
15. Ek para likho (apne notes me): "agar real secret hota to pehla step kya hota" — answer ready rahe: **rotate**.

**Lab se seekhne wali 3 cheezein:** (1) gitleaks red = finding, redaction hi log-safe hai; (2) allowlist sirf false positives ke liye — real secret ka path rotate+purge hai; (3) CE me Sonar gate = `qualitygate.wait` + pipelines-must-succeed, MR decoration ke bina.

---

**Commute tip:** Pehla pass — Gitleaks engine layers + playbook flowchart; doosra pass — SonarQube architecture + CE limitation table (2.4 sabse important); teesra pass — rollout phases + `sonarqube.yml` design decisions; last 15 min — Top 5 Gotchas + lab walkthrough mentally. All the best! 🎧
