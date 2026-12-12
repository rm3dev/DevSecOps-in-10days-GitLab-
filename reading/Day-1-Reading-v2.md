# 🎧 Day 1 Reading v2 — DevSecOps Deep-Dive Study Guide

> **Git (Enterprise CI/CD) • GitLab CE Internals • Runner Architecture • Docker Networking Traps**
>
> Upgraded version of Day-1-Reading.md. Adds: final cheat sheet, merged results pipelines, squash merge, protected tags, `allowed_images`, `FF_NETWORK_PER_BUILD`, socket-binding exploit, debug toolkit.
> Intermediate level (basic Git + intermediate Linux/Docker assumed). Each section: architecture → internals → configs → production pitfalls → Key Takeaways → Interview Questions.
>
> **Fixes applied:** puma single-mode guidance scoped (lab/single-user only, production ≥ 2) · internal puma inconsistency resolved · encoding glitch (`几`) removed.

---

## 📑 Table of Contents

- [SECTION 1: Git for Enterprise CI/CD & DevSecOps](#section-1-git-for-enterprise-cicd--devsecops)
- [SECTION 2: Self-Hosted GitLab CE & Built-in Container Registry Internals](#section-2-self-hosted-gitlab-ce--built-in-container-registry-internals)
- [SECTION 3: GitLab Runner Architecture & Executors](#section-3-gitlab-runner-architecture--executors)
- [SECTION 4: Docker Networking Traps in Self-Hosted CI/CD](#section-4-docker-networking-traps-in-self-hosted-cicd)
- [🚀 Final 15-Minute Rapid Revision Cheat Sheet](#-final-15-minute-rapid-revision-cheat-sheet)
- [🧠 Mental Models](#-mental-models-interview-ke-liye)

---

# SECTION 1: Git for Enterprise CI/CD & DevSecOps

## 1.1 Trunk-Based Development (TBD) vs GitFlow

**Core problem kya hai?**

CI/CD ka sabse bada enemy hai long-lived branches aur late integration. Jitni der code main se alag rehta hai, utna zyada merge pain, utna zyada drift, aur utna zyada "works on my branch" bugs. Enterprise CI/CD ka golden principle hai:

> **"Build Once, Promote Anywhere"** — ek hi artifact (image/binary) banao, use same artifact ko dev → staging → production tak promote karo. Rebuild mat karo.

Is principle ko achieve karne ke liye branch strategy directly matter karti hai.

### GitFlow (classic)

```text
main:     ──●───────────────●────────────●──  (only releases, tags v1.0, v1.1...)
            \             / \          /
release:     \____●──●___/   \___●____/      (release prep, QA freeze)
              \                 /
develop: ──●───●───●───●───●───●───●──  (integration branch)
            \     /
feature:     ●──●──●                            (long-lived, weeks tak zinda)
hotfix:        ●──●                             (urgent prod fix → main + develop)
```

Problems enterprise CI/CD me:

- `develop` aur `main` do alag "source of truth" ban jaate hain → dono se alag-alag builds banti hain → "Build Once" principle break hota hai.
- Merge commits ka jungle → commit history unreadable → `git bisect` useless.
- Feature branches weeks tak zinda → merge conflicts, rebasing overhead, integration risk last moment pe.
- Pipeline ke liye confusing: kaunsa branch kaunsa environment deploy kare? `develop` → dev, `release/*` → staging, `main` → prod. Har branch ka build alag → artifact traceability lose.

### Trunk-Based Development (TBD)

```text
main: ──●──●──●──●──●──●──●──●──●──●──▶  (single source of truth)
         \ |   \ \    /  /
feature:  ●●    ●●●──●   /                (live < 1-2 days, small)
hotfix:          ●──●──                   (branched from main, merged back fast)
```

- Short-lived branches (hours, max 1-2 din), chhote increments.
- Incomplete features feature flags ke peeche chhupi rehti hain (`if (flags.darkMode) {...}`) — code main me hai, but user ko visible nahi.
- `main` pe har commit deployable hota hai → CD pipeline ek hi branch se ek hi artifact banati hai.

### Comparison Table

| Aspect | GitFlow | Trunk-Based |
|---|---|---|
| Branches | `develop`, `release/*`, `feature/*`, `hotfix/*` | Sirf `main` + short-lived feature branches |
| Feature branch lifetime | Days → weeks | Hours → 1-2 days |
| Integration frequency | Rare, painful merges | Continuous (daily, ideally multiple times/day) |
| Source of truth | 2 (main + develop) | 1 (main) |
| Build Once, Promote Anywhere | ❌ Har branch ka alag build | ✅ main se single build, promote by promotion pipeline |
| Incomplete features | Branch me daal ke rakho | Feature flags / dark launches |
| Merge conflicts | Big bang, last moment | Tiny, frequent, trivial |
| CI/CD pipeline complexity | Multi-branch logic, complex rules | Simple: `main` pe merge → build → promote |
| Reverts | Painful (cherry-pick across branches) | Trivial (`git revert` on main) |
| Team size fit | Big teams, scheduled releases | DevOps/CD teams, continuous deployment |
| Tooling need | kam (manual process ok) | Strong CI + feature flag system + good test coverage |
| Best for | Versioned desktop/embedded products, on-prem releases | SaaS, containers, microservices, k8s deployments |

### Why "Build Once, Promote Anywhere" needs TBD

```text
                    ┌──────────────────────────────┐
                    │   Single CI pipeline on main │
                    │  build → test → scan (SAST)  │
                    └──────────────┬───────────────┘
                                   │  produces ONE immutable artifact
                                   ▼
                    registry.example.com/app:1.4.2   (signed image digest)
                                   │
          ┌───────────────────────┼───────────────────────┐
          ▼                       ▼                       ▼
       DEV env                STAGING env               PROD env
    (same digest)           (same digest)           (same digest)
```

- Agar har environment ke liye alag branch se rebuild hua, to "same code" ki guarantee nahi — dependencies drift, base image drift, config drift. Compliance/audit me yeh disaster hai.
- TBD me main se ek hi build banta hai; environments me sirf config change hota hai (`values.yaml`, env vars), artifact same rehta hai. Rollback = wahi purana digest wapas deploy.

> ⚠️ **Production pitfall:** TBD tabhi kaam karta hai jab test suite fast aur reliable ho. Slow/flaky tests ke saath TBD = broken main = poori team blocked. Isliye TBD teams me merge queue / trunk-based "pre-merge CI" (GitLab **merged results pipelines**) use hota hai.

---

## 1.2 Git Internals & Commit History (Secrets Exposure)

### Git object model

Git fundamentally ek **content-addressable key-value store** hai. Har object ka naam uske content ka SHA-1 hash hota hai. 4 object types:

| Object | Kya store karta hai | Kaise refer hota hai |
|---|---|---|
| `blob` | File content (sirf content, filename nahi) | SHA-1 of content |
| `tree` | Directory snapshot: list of (mode, type, SHA, filename) | SHA-1 of tree listing |
| `commit` | Snapshot pointer: tree SHA + parent commit SHA(s) + author/committer + message | SHA-1 of commit content |
| `tag` (annotated) | Commit ko point karta hai + tagger + message (+ GPG sig) | SHA-1 of tag object |

```text
commit a1b2c3...  ──┐
   │  parent: 9f8e7d (previous commit)
   │  tree:   d4e5f6 ──────────────┐
   ▼                               ▼
 [parent commit]             tree d4e5f6
                               ├── blob 111aaa  "app.py"
                               ├── blob 222bbb  "config.py"
                               └── tree 333ccc  "src/"
                                     └── blob 444ddd "utils.py"
```

**Key insight:** Har commit poore tree ka pointer hold karta hai, aur har blob content hash se store hota hai. Content same → blob same (deduplication free me milti hai).

Disk pe:

```text
.git/
├── objects/
│   ├── a1/b2c3...        ← loose object (zlib compressed)
│   ├── pack/
│   │   ├── pack-xxx.pack  ← packed objects (gc/clone ke baad)
│   │   └── pack-xxx.idx
├── refs/
│   ├── heads/main         ← file containing commit SHA (branch = ref)
│   └── tags/v1.0.0        ← tag ref
├── HEAD                   ← symbolic ref: "ref: refs/heads/main"
└── logs/refs/heads/main   ← reflog (local history of ref movements)
```

- Branch = sirf ek 41-byte file jisme ek commit SHA hai. Isliye branch banana/switch karna itna fast hai.
- `git gc` loose objects ko packfiles me delta-compress karta hai.
- Push essentially = "ye naye objects (blobs/trees/commits) mere paas hain, le lo, aur `refs/heads/main` ko update kar do."

### 🔥 The critical DevSecOps insight: secret delete karna history se delete nahi karta

**Scenario:** Developer ne `config.py` me hardcoded AWS key commit ki. Agli commit me usne line delete karke push kiya. Sochta hai kaam ho gaya. Galat.

```text
commit C1 (BAD):  tree → blob XYZ ("config.py" WITH aws_key=AKIA...)
commit C2 (FIX):  tree → blob ABC ("config.py" WITHOUT key)
                  parent: C1   ← C1 ko still reference karta hai!
```

- Blob XYZ (secret wala) ab bhi object database me live hai, kyunki C2 ka parent chain C1 tak jaata hai, aur C1 ka tree blob XYZ ko point karta hai.
- Koi bhi: `git clone` → `git log -p` → `git show C1:config.py` → secret dekh sakta hai.
- Aur agar C1 kabhi kisi remote (GitLab) pe push hua, to server-side pe bhi objects hain — local delete se kuch nahi hota. GitLab pe ye objects GC tak (aur uske baad bhi forks/mirrors/CI caches me) zinda rehte hain.

**Kaise tools ye pakadte hain (Gitleaks / TruffleHog):**

- Ye tools repo history ko walk karte hain: `git log --all -p` ya directly object graph traverse karke har commit ke har blob ko scan karte hain.
- Regex + entropy detection: `AKIA[0-9A-Z]{16}` (AWS), `ghp_[A-Za-z0-9]{36}` (GitHub PAT), `-----BEGIN RSA PRIVATE KEY-----`, ya high-entropy strings.
- Gitleaks scan levels:
  - `gitleaks detect` → poore repo ki full history scan.
  - `gitleaks protect --staged` → pre-commit hook me staged changes scan (shift-left).
  - CI me: MR pipeline pe source branch scan + scheduled full-history scan.

Pipeline example:

```yaml
secret_detection:
  stage: test
  image: registry.gitlab.com/security-products/secrets:latest
  script:
    - gitleaks detect --source . --report-format json --report-path gl-secret-detection-report.json --redact
  artifacts:
    reports:
      secret_detection: gl-secret-detection-report.json
```

### Secret leak hone ke baad remediation (correct order — interview favourite)

1. **PEHLE secret rotate/revoke karo.** History rewrite se pehle. Kyunki attacker already use kar sakta hai; history cleanup baad me bhi ho sakta hai.
2. History rewrite karo: `git filter-repo --replace-text <(echo 'AKIA...==>REDACTED')` ya BFG Repo-Cleaner.
3. Force-push karo + GitLab side pe:
   - Housekeeping / repo GC trigger karo (Admin → Projects → Housekeeping), purane objects server se jane me time lagta hai.
   - Stale MRs, forks, mirrors, CI/CD variable logs check karo.
4. Rotate karna hi real fix hai — history rewrite kabhi 100% guaranteed nahi (clones, caches, forks).

**Prevention:** pre-commit/pre-push hooks (gitleaks), GitLab push rules (regex reject on push), protected branches, CI scan gate, aur ideally secrets manager (Vault) se dynamic secrets.

---

## 1.3 `git merge` vs `git rebase` — Commit Graph & CI Impact

### Merge (3-way / no-ff)

```text
Before:                        After git merge feature:

main:  A──B                    main:  A──B──────M──────
        \                              \    /
feature: C──D                    feature: C──D

                                 M = merge commit (2 parents: B and D)
```

- History ko as-is preserve karta hai — "kya hua wohi hua".
- Graph me diamond/loops bante hain, `git log` noisy but honest.
- Merge commit ka do parent hote hain — bisect karne me ab bhi linear-ish walk possible hai.

### Rebase

```text
Before:                        After git rebase main (on feature):

main:  A──B                    main:  A──B
        \                              \
feature: C──D                    feature: C'──D'   ← NEW SHAs! (C, D rewrite hue)
```

- Feature ke commits ko pluck karke main ke tip pe dobara replay karta hai.
- Commits ka SHA change ho jaata hai (kyunki commit object me parent SHA aur content dono shamil hote hain — parent change = hash change). C→C', D→D'.
- Linear, clean history — `git log` ek straight line.
- **Danger:** Agar C, D already push ho chuke the, to ab local aur remote diverge ho gaye → `git push --force` chahiye → agar koi aur ne C/D pull kar liye the, unka history break. **Golden rule: shared/pushed branches pe rebase + force-push kabhi nahi** (sirf apne local, unpushed commits pe rebase karo). `--force-with-lease` use karo agar kabhi force karna hi pade.

### CI trigger impact (GitLab MR context)

Yeh subtle but interview me bahut poocha jaata hai:

- GitLab MR pe do tarah ki pipelines:
  - **Branch pipeline:** source branch ke tip SHA pe chalti hai.
  - **Merged results pipeline (MR pipeline):** GitLab ek temporary merge commit banata hai (source branch + target main ka merge), aur pipeline USI simulated merge ref (`refs/merge-requests/<iid>/merge`) pe chalti hai. Matlab test hote hain "main ke saath merge hone ke baad wala code" — TBD ke liye essential.
- Rebase ka CI impact: rebase ke baad naya SHA → agar MR pipeline source SHA pe set hai, to fresh pipeline trigger hoti hai. Merge commit approach me bhi naye commits → new pipeline.
- Rebase ka hidden benefit CI me: "force-push rebase" se purani (stale, failing) pipeline ka noise khatam hota hai — sirf latest code ki pipeline relevant rehti hai.
- **Squash merge (GitLab MR setting):** poore feature ke 5 commits ko 1 commit me squash karke main pe daalta hai → main ki history linear + atomic reverts. TBD teams ka favourite. Note: squash merge bhi technically naya commit banata hai main pe.

### Team strategy table

| Aspect | rebase + fast-forward | merge --no-ff | squash merge |
|---|---|---|---|
| History shape | Linear, granular | Non-linear (true graph) | Linear, 1 commit per MR |
| Preserves individual commits | ✅ | ✅ | ❌ (flatten) |
| Safe on shared branches | ❌ (force push) | ✅ | ✅ (server-side) |
| `git bisect` readability | Great | Noisy | Great (atomic) |
| Revert granularity | Per-commit | Per-commit | Per-MR (whole feature) |
| Typical use | Local feature sync, before MR | Release branches, hotfix merges | TBD main integrations |

**Enterprise pattern (very common):** Local pe rebase karo main ke upar (clean, chhote commits), MR me squash merge with linear history enable karo, main ko protected + no direct push. Release tagging TBD + squash pe bhi kaam karta hai kyunki main linear hai.

---

## 1.4 Git Tags & Pipeline-driven Production Promotion

### Annotated vs Lightweight

| Aspect | Lightweight tag | Annotated tag |
|---|---|---|
| Kya hai | Sirf ek ref file jisme commit SHA hai | Ek poora Git object (type: tag) |
| Stores | Nothing extra (direct → commit SHA) | Tagger name/email/date, message, optional GPG signature |
| `git show v1.0` | Seedha commit dikhata hai | Tag object + message pehle, phir commit |
| Checksum/integrity | Nahi | ✅ (tag object ka apna SHA; signed tags verifiable) |
| CI/release metadata | Nahi | Release notes, changelog message |
| Command | `git tag v1.0` | `git tag -a v1.0 -m "Release 1.0" && git push origin v1.0` |
| Use when | Quick local bookmarks | **Releases, production promotions (always)** |

### Internals

```text
Lightweight:  refs/tags/v1.0  ──────────────▶ commit a1b2c3

Annotated:    refs/tags/v1.0.0  ──▶ tag object 77abc9 ──▶ commit a1b2c3
                                     (tagger, date, msg, [GPG sig])
```

### Pipelines me tags kaise use hote hain

```yaml
# .gitlab-ci.yml
docker_build:
  stage: build
  script:
    - docker build -t $CI_REGISTRY_IMAGE:$CI_COMMIT_TAG .
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_TAG
  rules:
    - if: '$CI_COMMIT_TAG'            # sirf tab chale jab tag push ho

deploy_prod:
  stage: deploy
  environment: production
  script: ./deploy.sh $CI_COMMIT_TAG
  rules:
    - if: '$CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/'   # semantic version filter
      when: manual                     # manual approval gate
```

- `$CI_COMMIT_TAG` variable pipeline ko tag ka naam deta hai; image bhi usi tag se push hoti hai → **image tag == git tag == deployable version** (traceability!).
- Regex filter se sirf `v*` semantic tags production trigger karte hain — internal/experimental tags skip.

### Production promotion flow (Build Once, Promote Anywhere)

```text
main pe merge ──▶ CI: build+test+scan ──▶ image :sha-abc123 (dev me deploy)
                                                  │
release lead: git tag -a v1.4.2 -m "..." && git push origin v1.4.2
                                                  │
                                                  ▼
Tag pipeline ──▶ retag/same digest ko staging promote ──▶ manual gate ──▶ PROD
```

### Production pitfalls

- Tags by default sabko move/delete kar sakte hain → GitLab me **Protected Tags** (`v*` sirf maintainers ko push/delete allowed) lagao. Warna koi `git tag -f v1.4.2` karke prod ke trust model ko tod dega.
- Lightweight tags re-tag ho sakte hain bina kisi record ke; annotated + signed tags audit/compliance ke liye standard hain.
- Tag push ke baad pipeline me `CI_COMMIT_TAG` available hota hai, lekin `CI_COMMIT_REF_NAME` bhi tag name ho jaata hai — rules me dhyan se likho.

---

## ✅ Section 1 — Key Takeaways

- TBD + short-lived branches = single source of truth → "Build Once, Promote Anywhere" possible. GitFlow multiple sources of truth banata hai.
- Feature flags incomplete code ko main me safely rakhte hain.
- Git = content-addressable object store (blob/tree/commit/tag, SHA-1 keys). Secret delete karne se blob history me zinda rehta hai — **rotate first, phir filter-repo**.
- Gitleaks har historical blob ko scan karta hai; CI me MR pipelines + scheduled full scans lagao.
- Rebase commits ke SHA rewrite karta hai; shared branches pe force-push never. MR me merged results pipeline test karti hai "merged with main" wala code.
- Annotated tags = object (metadata + signable); pipelines me `$CI_COMMIT_TAG` se production promotion; **tags ko protect karo**.

## ❓ Section 1 — Interview Questions

1. Trunk-based development me incomplete features ko safely main me kaise merge karte ho? (Feature flags, dark launch, branch by abstraction)
2. Agar ek AWS key push ho gayi ho, remediation steps kya honge? (Rotate → filter-repo/BFG → force-push → server housekeeping → audit)
3. Git internally merge commit kaise store karta hai? (Commit object with 2 parent SHAs + one tree)
4. Rebase ke baad commit SHA kyun change hota hai? (Parent pointer + tree content change → naya hash)
5. Merged results pipeline kya hai aur TBD me kyun zaroori hai?
6. Annotated tag lightweight se kaise alag hai, aur CI me kaunsa use karna chahiye?
7. "Build Once, Promote Anywhere" kaise achieve karte ho across environments?

---

# SECTION 2: Self-Hosted GitLab CE & Built-in Container Registry Internals

## 2.1 GitLab Omnibus Architecture

GitLab CE ek single container lagta hai, andar ek poora distributed system compressed hota hai. Core services:

| Service | Role | Default port/process |
|---|---|---|
| Nginx | Reverse proxy, TLS termination, routing | 80/443 |
| Workhorse | Smart reverse proxy for Rails — large HTTP ops handle karta hai | 8181 (internal) |
| Puma | Rails app server (web UI, API) | Socket via Workhorse |
| Sidekiq | Background jobs processor (async kaam) | Multiple queues |
| Gitaly | Git RPC service — saare git operations (clone, push, diff) | 8075 (internal) |
| Redis | Sessions, cache, Sidekiq job queue | 6379 |
| PostgreSQL | Source of truth: users, projects, issues, CI data | 5432 |
| Container Registry | Docker Registry v2 (Distribution) | 5050 / registry host |
| Prometheus + exporters | Self-monitoring | 9090 etc. |
| gitlab-runner | CI executor — hamesha alag | n/a |

### Request flow: jab developer `git push` karta hai

```text
Developer
    │  git push origin main  (SSH :22 ya HTTPS :443)
    ▼
┌─────────────────────────── GitLab Omnibus Container ───────────────────────────┐
│                                                                                │
│  [sshd]──(authorized_keys → internal API call)──┐     [Nginx :443]             │
│                                                 │         │  (HTTPS path)     │
│                                                 ▼         ▼                   │
│                                            ┌─────────────┐                    │
│                                            │  WORKHORSE  │  ← bada file       │
│                                            └──────┬──────┘    upload/patch   │
│                                                   │       pass-through      │
│                                                   ▼                         │
│  ┌──────────┐   Git RPC (gRPC :8075)   ┌──────────────┐                       │
│  │  GITALY  │◀─────────────────────────│    PUMA      │◀── sessions/cache ──┐ │
│  │ (git op) │  receive-pack: objects   │ (Rails/API)  │                     │ │
│  └────┬─────┘  write → post-receive     └──────┬───────┘                     │ │
│       │                                        │                             │ │
│       │  post-receive hook → Rails             ▼                             │ │
│       │            ┌──────────┐  enqueue jobs  ┌──────────────┐               │ │
│       └───────────▶│  REDIS   │◀──────────────▶│   SIDEKIQ    │               │ │
│                    │ (queue)  │                │ (bg workers) │               │ │
│                    └────┬─────┘                └──────┬───────┘               │ │
│                         │                             │                       │ │
│                         ▼                             ▼                       │ │
│                 ┌──────────────────────────────────────────┐                  │ │
│                 │              POSTGRESQL                  │                  │ │
│                 │  projects, users, MRs, pipelines, jobs   │──────────────────┘ │
│                 └──────────────────────────────────────────┘                    │
└──────────────────────────────────────────────────────────────────────────────────┘
```

### Step-by-step push flow

1. `git push` SSH se aata hai → sshd authorized_keys check karta hai via internal API (Rails se poochta hai "ye key kis user ki hai?").
2. Ya HTTPS se → Nginx → Workhorse → Rails auth (token check) → Workhorse git HTTP handling.
3. Actual git objects Gitaly ko jaate hain (gRPC) — Gitaly `git-receive-pack` chalata hai, objects likhta hai, aur post-receive hook fire karta hai.
4. post-receive → Rails (Puma) ko batata hai "refs update hue" → Rails:
   - PostgreSQL me project/commit metadata update,
   - Sidekiq queue me jobs enqueue: pipeline creation, webhooks, emails, cache invalidation.
5. Sidekiq worker uthata hai → pipeline record banata hai PostgreSQL me → statuses `created` → jab runner uthayega tab `pending` → `running`.

### Jab developer pipeline trigger karta hai (web UI / push)

```text
Web UI "Run pipeline" ──▶ Nginx ──▶ Workhorse ──▶ Puma (API)
                                        │
                                        ▼
                              PostgreSQL: pipelines + jobs rows (pending)
                                        │
                                        ▼
                              Runners POLL karte hain (Section 3 me detail)
```

### Production pitfalls

- **Gitaly is the hot path.** Large repos = Gitaly slow = push/clone/pipeline clone sab slow. Disk IOPS matter karte hain (SSD/NVMe).
- Sidekiq queue backlog = "pipeline stuck in pending/created" ka common reason. Admin Area → Monitoring → Sidekiq queues check karo.
- Ek hi container me sab kuch hai → ek component (Prometheus export scraping) bhi memory kha sakta hai — see 2.2.

---

## 2.2 Memory Optimization (`gitlab.rb`)

### GitLab default me RAM kyun khata hai?

Default Omnibus config "ek bhi service kaam nahi kare, chahe 1000 users ho" mindset pe tuned hai:

- **Puma:** `worker_processes` default CPU cores ke hisaab se (4-core machine → 4 workers), har worker apna Rails copy (≈1–1.5GB RSS).
- **Sidekiq:** concurrency default high (~20), har thread ka memory overhead.
- **Prometheus + exporters** (node_exporter, redis_exporter, postgres_exporter, gitlab_exporter...) — har ek 100–300MB.
- **PostgreSQL:** `shared_buffers`, `work_mem` generous defaults.
- Plus nginx, gitaly, workhorse, redis, registry...

Chhoti VM (4GB/8GB) pe sab milake 6GB+ chala jaata hai. Fix: `gitlab.rb` me explicit tuning.

### `gitlab.rb` tuning (6GB+ → ~2.5GB)

```ruby
# /etc/gitlab/gitlab.rb

####### 1. Puma — sabse bada khata hai #######
# LAB / SINGLE-USER instance (e.g. this 16GB practice VM): single mode is valid
puma['worker_processes'] = 0          # single mode, NO cluster — lab/single-user only!
puma['min_threads'] = 4
puma['max_threads'] = 4
puma['per_worker_max_memory_mb'] = 800
# PRODUCTION / multi-user: NEVER fewer than 2 workers, tune = CPU cores (max 4 small VMs)
# puma['worker_processes'] = 2

####### 2. Sidekiq #######
sidekiq['max_concurrency'] = 5      # default ~20; 5 small setups ke liye kaafi
sidekiq['metrics_enabled'] = false  # sidekiq exporter band

####### 3. Monitoring — chhoti setup me sabse pehle band #######
prometheus_monitoring['enable'] = false   # PROMETHEUS + saare exporters OFF
alertmanager['enable'] = false
node_exporter['enable'] = false
redis_exporter['enable'] = false
postgres_exporter['enable'] = false
gitlab_exporter['enable'] = false

####### 4. PostgreSQL #######
postgresql['shared_buffers'] = "256MB"    # default 1/4 RAM hota hai
postgresql['max_worker_processes'] = 4

####### 5. Unused services off #######
mattermost['enable'] = false
gitlab_kas['enable'] = false              # k8s agent server (agar nahi use karte)
gitlab_pages['enable'] = false
registry_nginx['enable'] = true           # registry chahiye to rakho

####### 6. Misc #######
nginx['worker_processes'] = 2
gitaly['configuration'] = {
  concurrency: [{ rpc: "/gitaly.SmartHTTPService/PostReceivePack", max_per_repo: 3 }]
}
```

Phir apply:

```bash
gitlab-ctl reconfigure       # config apply (service restarts as needed)
gitlab-ctl status            # sab services check
free -h                      # memory verify
```

### Before/After table

| Component | Default (4-core VM) | Tuned (lab/single-user) |
|---|---|---|
| Puma | 4 workers × ~1.2GB ≈ 4–5GB | 1 process (single mode), threads=4 ≈ 0.9–1.2GB |
| Sidekiq | concurrency 20 ≈ 0.8–1GB | concurrency 5 ≈ 0.3–0.5GB |
| Prometheus + exporters | ≈ 0.7–1GB | disabled ≈ 0 |
| PostgreSQL | shared_buffers default ≈ 0.5–0.8GB | 256MB ≈ 0.3–0.4GB |
| Redis, Nginx, Gitaly, Workhorse | ≈ 0.6–0.8GB | ≈ 0.5–0.6GB |
| **Total** | **≈ 6–8GB** | **≈ 2.3–2.8GB** |

### Trade-offs (yaad rakhna)

- `worker_processes = 0` → single process = ek slow request sabko block kar sakta hai. Users > ~50 concurrent ho to workers badhao (production rule: **≥ 2**).
- Prometheus band karna = blind monitoring. Alternative: external monitoring (node_exporter + Prometheus alag VM/host pe) ya sirf `prometheus` rakho exporters band karke.
- Sidekiq concurrency kam = slower background processing — push→pipeline creation latency badh sakti hai. 5–10 sweet spot hai chhoti teams ke liye.

---

## 2.3 Built-in Container Registry Internals

### Kya hai andar?

GitLab ka registry CNCF **Distribution (Docker Registry v2)** ka bundled instance hai, jo GitLab ke saath auth share karta hai. Har project ko free me ek private image repo milta hai.

### Image path = Group/Subgroup/Project mapping

```text
Registry hostname: registry.gitlab.example.com:5050

registry.gitlab.example.com/<group>/<subgroup>/<project>/<image-name>:<tag>
        │                        │       │          │
        │                        └───────┴──────────┘
        │                        GitLab namespace path (exact mirror)
        │
        └── registry external URL — gitlab.rb me set: registry_external_url
```

Example:

- GitLab project path: `platform/payments/billing-api`
- Image path: `registry.gitlab.example.com/platform/payments/billing-api:v1.2.0`

Multiple images per project bhi allowed: `.../billing-api/cache:v1` (extra path suffix project ke andar).

### Auth: `CI_JOB_TOKEN` magic

CI me login manually nahi karna padta — Runner GitLab se automatically short-lived credentials inject karta hai:

```text
Pipeline job start
   │
   ▼
Runner: GitLab API se job ko credentials milte hain:
   CI_REGISTRY          = registry.gitlab.example.com:5050
   CI_REGISTRY_USER     = gitlab-ci-token
   CI_REGISTRY_PASSWORD = <CI_JOB_TOKEN>   ← short-lived JWT-style token
   CI_REGISTRY_IMAGE    = registry.gitlab.example.com/group/project
   │
   ▼
docker login $CI_REGISTRY -u gitlab-ci-token -p $CI_JOB_TOKEN
   │
   ▼
Registry → GitLab internal API se token VERIFY karta hai
   (scope check: ye job kis project ki hai, pull/push allowed?)
```

- **Push rights:** job apne hi project ke registry me push kar sakta hai.
- **Pull rights:** same project + public projects; cross-project pull ke liye permission/scoped token chahiye (ya Dependency Proxy).
- Token job ke saath expire hota hai — long-lived password kahin store nahi karna padta. Yehi DevSecOps win hai.

```yaml
build:
  stage: build
  image: docker:27
  services: [docker:27-dind]
  script:
    - docker login -u $CI_REGISTRY_USER -p $CI_REGISTRY_PASSWORD $CI_REGISTRY  # auto-injected vars
    - docker build -t $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA .
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA
```

### `gitlab.rb` registry config (self-hosted)

```ruby
registry_external_url 'https://registry.gitlab.example.com:5050'
registry['storage'] = {
  'filesystem' => { 'rootdirectory' => '/var/opt/gitlab/gitlab-rails/shared/registry' }
  # ya S3: 's3' => { 'accesskey' => ..., 'secretkey' => ..., 'bucket' => ..., 'region' => ... }
}
# SSL: registry_nginx['ssl_certificate'] = '/etc/gitlab/ssl/registry.crt' (ya Let's Encrypt)
```

### Production pitfalls

- **Registry cert trust:** Runner job containers me registry self-signed cert ho to `x509: certificate signed by unknown authority` aata hai. Fix: CA cert ko runner config me volumes se mount karo (Section 4 me).
- **Registry storage full** = push fail. S3/OSS backend better for scale.
- **Garbage collection:** deleted images ka blob storage me rehna — `gitlab-ctl registry-garbage-collect` (registry ko read-only mode me daal ke) periodically.
- `CI_JOB_TOKEN` ka scope **job lifetime tak hi** — runtime me registry pull karne wale k8s nodes ke liye alag se deploy token/service account chahiye.

---

## ✅ Section 2 — Key Takeaways

- Omnibus = Nginx → Workhorse → Puma (Rails), Gitaly (git RPC), Sidekiq (async), Redis (queue/cache), PostgreSQL (truth) — sab ek container me.
- Push flow: sshd/nginx → Workhorse → Gitaly writes objects → post-receive → Sidekiq jobs → pipeline rows in PostgreSQL.
- Memory killers in order: Puma workers, Prometheus stack, Sidekiq concurrency, PostgreSQL buffers. `puma` single/≥2, `sidekiq max_concurrency=5`, `prometheus_monitoring=false` → ~2.5GB.
- Registry path mirrors GitLab namespace exactly; `CI_JOB_TOKEN` se push apne project me automatic, short-lived, password-free.
- Registry GC, cert trust in job containers, aur storage backend — self-hosted ke top 3 operational pains.

## ❓ Section 2 — Interview Questions

1. GitLab me ek push ke baad pipeline create hone tak ka internal flow explain karo. (sshd/nginx → Workhorse → Gitaly → post-receive → Sidekiq → PostgreSQL)
2. Puma `worker_processes = 0` karna safe kab hai, unsafe kab?
3. Prometheus disable karke memory bachana — kya trade-offs hain, kaise mitigate karoge?
4. `CI_JOB_TOKEN` kya hai, kitni der tak valid rehta hai, kya scope hai?
5. Ek project ka image doosre project ke pipeline me pull karna hai — options kya hain? (permissions, deploy token, dependency proxy)
6. Registry garbage collection kyun aur kaise karte hain?

---

# SECTION 3: GitLab Runner Architecture & Executors

## 3.1 Runner Communication Flow: The Long-Polling (Pull) Model

### Fundamental point: RUNNER PULL karta hai, GitLab PUSH nahi

Runner GitLab server ke andar nahi hota — ye alag process/host hai jo actively poll karta hai. Iska matlab:

- Runner **outbound-only** connection banata hai (no inbound port exposure on runner!) — firewall-friendly, NAT-friendly.
- GitLab ko runners ke baare me "actively" kuch pata nahi hota jab tak runner poll na kare.
- Isi wajah se shared runners internet pe bhi kaam karte hain bina port khol ke.

### The long-polling mechanism

```text
┌──────────────────┐                          ┌──────────────────────────┐
│  GITLAB RUNNER   │                          │      GITLAB SERVER       │
│  (separate host) │                          │  /api/v4/jobs/request    │
└────────┬─────────┘                          └────────────┬─────────────┘
         │  1. POST /api/v4/jobs/request            │
         │     {token: <runner auth token>,          │
         │      info: {executor: docker,...}}        │
         │─────────── long-poll request ────────────▶│
         │                                           │ 2. DB/Redis me
         │      3. Koi pending job? Nahi →           │    matching job find
         │         connection OPEN rakhta hai          │    (tags, runner type,
         │         (few seconds hang)                  │    concurrency limits)
         │◀─── hold... hold... ──────────────────────│
         │                                           │
         │      4. Naya job enqueue hua → response   │
         │◀──── {job_id, job_info, variables...} ────│
         │                                           │
         │  5. Job TRACE update (heartbeat):         │
         │──── PATCH /api/v4/jobs/<id>/trace ───────▶│  (job log live streaming)
         │  6. PUT/final trace → success/fail        │
```

- Long polling: Runner request bhejta hai; agar koi job nahi, GitLab connection ko kuch seconds hold rakhta hai, phir "no job" return. Runner turant dobara poll. Net effect: near-real-time job pickup without hammering the server.
- Interval tuning: `config.toml` me `check_interval` (seconds) — multiple runners hain to GitLab inko round-robin-ish distribute karta hai.

### Runner types & auth tokens

| Type | Kaun use kar sakta hai | Scope |
|---|---|---|
| Shared (instance-level) | Sab projects | Admin sets |
| Group | Us group ke projects | Group maintainers |
| Specific/Project | Sirf ek project | Project maintainers |

- Registration: purane flow me runner **registration token** (GR1348941...) se register karte the → runner ko **runner authentication token** (`glrt-...`) milta hai jo config.toml me save hota hai. (Naya flow: directly `glrt-` token create karte hain — registration tokens deprecated ho rahe hain.)
- `glrt-` token = runner ki identity. Har job ke waqt ye token job-specific credentials me exchange hota hai.

### `config.toml` anatomy

```toml
# /etc/gitlab-runner/config.toml

########## GLOBAL SETTINGS ##########
concurrent = 4              # ⚠️ IS machine ke SAARE runners combined
                            #    max parallel jobs. Sabse common misconfig:
                            #    concurrent=1 → sab jobs queue me atke!
check_interval = 3          # polling interval (seconds)
log_level = "info"

[[runners]]                 # ek file me multiple [[runners]] blocks ho sakte hain
  name = "docker-runner-01"
  url = "https://gitlab.example.com"
  token = "glrt-xxxxxxxxxxxxxxxx"          # auth token (server validates)
  executor = "docker"
  builds_dir = "/srv/builds"               # host path for build workspaces
  cache_dir = "/srv/cache"
  environment = ["FF_NETWORK_PER_BUILD=1"] # global env for jobs
  [runners.docker]
    image = "docker:27"
    privileged = false
    volumes = ["/cache", "/var/run/docker.sock:/var/run/docker.sock"]
    network_mode = "gitlab-net"            # Section 4 ka hero!
```

- `concurrent` **global** hai, per-runner nahi. `[[runners]]` blocks define "kaunse runners is process me live hain".
- Runner process reload: `gitlab-runner verify` (token valid?), `gitlab-runner run` (foreground), systemd me `gitlab-runner restart`.

### Production pitfalls

- `concurrent = 1` chhod dena = CI throughput dead. Runner scale = is number ko CPU/RAM ke hisaab se badhana.
- Runner **disk full** (`builds_dir`/cache accumulate) → jobs random fail with "no space left". Cache cleanup cron lagao.
- Runner version GitLab version se bahut peeche → API incompatibilities. GitLab upgrade pe runners bhi karo.

---

## 3.2 Executors Compared

| Aspect | Shell | Docker | Kubernetes |
|---|---|---|---|
| Job kahan chalta hai | Runner machine pe directly (host OS) | Fresh container (host Docker daemon) | Pod in k8s cluster |
| Isolation | ❌ Almost none (host user) | ✅ Container-level | ✅✅ Pod + namespace + RBAC |
| Environment reproducibility | ❌ Host dependencies pollute | ✅ Image-defined | ✅✅ Image-defined + cluster config |
| Dependencies per job | Manual, conflict-prone | Image me baked | Image + per-pod resources |
| Setup effort | Trivial | Low (Docker needed) | High (cluster + RBAC + storage) |
| Autoscaling | ❌ | ❌ (manual) | ✅ Cluster autoscaler |
| Security risk | Highest (host compromise) | Medium (daemon/socket risks) | Lowest (properly configured) |
| Multi-tenancy | ❌ Never | Possible (careful) | ✅ Designed for it |
| Clean workspace guarantee | ❌ (hands cleanup) | ✅ Ephemeral containers | ✅ Ephemeral pods |
| Best for | Legacy/build host tightly controlled | Self-hosted single/few teams | Enterprise, scale, cloud-native |

**Guidance:** Production me shell executor avoid karo — job script host pe direct chalta hai, ek malicious `.gitlab-ci.yml` (compromised dependency se aaya) host compromise kar sakta hai. Docker executor default choice; K8s executor jab scale/multi-tenancy chahiye. (There's also **docker+machine** autoscaling executor — Docker executor + auto-created ephemeral VMs via cloud provider; GitLab.com SaaS shared runners isi pe hain.)

---

## 3.3 Under the Hood: Docker Executor Job Lifecycle

### The setup

Runner bhi ek container/host process hai jo host ka Docker daemon use karta hai (Docker socket ya TCP). Job ke waqt runner us daemon se containers spawn karta hai.

```text
┌────────────────────────── HOST (runs Docker daemon) ──────────────────────────┐
│                                                                               │
│  ┌────────────────────┐        docker API (unix:///var/run/docker.sock)       │
│  │  gitlab-runner     │──────────────────────────────┐                        │
│  │  (process/container)│                             │                        │
│  └────────────────────┘                             ▼                        │
│                                            ┌──────────────┐                  │
│                                            │ dockerd      │                  │
│                                            └──────┬───────┘                  │
│                        creates at job start          │                        │
│        ┌─────────────────────────────────────────────┼──────────────┐         │
│        ▼                                             ▼              │         │
│  ┌─────────────────────┐                 ┌─────────────────────┐    │         │
│  │ HELPER container    │                 │ BUILD container     │    │         │
│  │ gitlab-runner-helper│                 │ (job image:         │    │         │
│  │ - git clone/pull    │                 │  docker:27, node:20)│    │         │
│  │ - artifacts up/down │                 │ - runs user script  │    │         │
│  │ - cache extract     │                 └──────────┬──────────┘    │         │
│  └──────────┬──────────┘                            │               │         │
│             │        SHARED VOLUMES (bind mounts)   │               │         │
│             └───────────────┬───────────────────────┘               │         │
│                             ▼                                       │         │
│      /builds/<ns>/<project>/<runner>/<id>   ← workspace (host dir)  │         │
│      /cache                                         ← cache dir     │         │
│      /etc/ssl/certs (optional CA mounts)                            │         │
└───────────────────────────────────────────────────────────────────────────────┘
```

### Step-by-step job start

1. **Job claim:** Runner long-poll se job JSON uthata hai (image, variables, script, services list, repo info sab usme hota hai).
2. **Prepare phase:** Runner host Docker daemon se check karta hai ki job image (`node:20`) locally hai ya pull karega. (Helper image already pulled hota hai.)
3. **Helper container spawn:** `gitlab-runner-helper` image se ek chhota container — isme built-in git hai. Ye `git clone`/`fetch` + submodules + artifacts upload/download + cache restore karega. Helper ko runner khud manage karta hai, tum touch nahi karte.
4. **Build container spawn:** Tumhari `image:` wala container, job environment variables inject karke (`CI_JOB_TOKEN`, `CI_REGISTRY`, etc.).
5. **Volumes wiring:** Runner dono containers me same bind mounts attach karta hai:
   - `/builds/...` → shared workspace (helper clone karta hai, build container usi dir me script chalata hai)
   - `/cache` → shared cache (helper restore/save karta hai — `cache:` config se)
   - `config.toml` ke extra volumes (jaise docker.sock) bhi yahin mount hote hain.
6. **Job script execution:** Build container ke andar runner script inject karta hai jo 3 phases me chalta hai:
   - pre-job: helper artifacts/cache restore
   - job: tumhara `script:` (line by line, har line ka exit code check — `set -e` jaisa behaviour via runner-generated shell wrapper)
   - post-job: cache save, artifacts upload (helper), cleanup
7. **Cleanup:** job khatam → containers remove (unless `KEEP_CONTAINERS` debug), agar `FF_NETWORK_PER_BUILD` hai to per-build network bhi delete.
8. **Trace final upload:** log GitLab ko bheja, status update.

### Important implications

- **"Ephemeral" by design** — har job fresh containers. State carry-over ke liye `cache:` ya `artifacts:` hi raste hain.
- **Job containers runner ke siblings hain, child nahi** — dono host daemon ke direct clients. Yehi Section 4 ka networking trap banata hai.
- `services:` (jaise `docker:dind`, `postgres:16`) = extra containers jo build container ke saath ek network me join karte hain aur service alias (e.g., `postgres`) se resolve hote hain.

---

## 3.4 Building Containers in CI: DinD vs Socket Binding vs Kaniko

### Option A: Docker-in-Docker (dind)

```yaml
build:
  stage: build
  image: docker:27
  services:
    - docker:27-dind
  variables:
    DOCKER_HOST: tcp://docker:2376          # build container → dind service container
    DOCKER_TLS_CERTDIR: "/certs"            # TLS enabled (default, achha)
    DOCKER_TLS_VERIFY: 1
  script:
    - docker build -t $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA .
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA
```

- Ek separate dind service container chalta hai jiske andar poora dockerd hai; build container TCP+TLS pe usse baat karta hai.
- Runner ke `[runners.docker]` me `privileged = true` **CHAHIYE** (dind ko kernel privileges chahiye — namespaces, cgroups).
- Isolation **best**: build ka docker uska apna daemon hai, host daemon ko touch nahi karta.

### Option B: Docker Socket Binding

```toml
# config.toml:  volumes = ["/var/run/docker.sock:/var/run/docker.sock"]
```

```yaml
build:
  stage: build
  image: docker:27
  script:
    - docker build -t $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA .
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA
```

- Build container host ka docker daemon directly control karta hai. `privileged` nahi chahiye — bas socket mount.
- Speed: daemon already hot hai, image cache host-level shared (concurrent jobs same cache hit karte hain).

### Option C: Kaniko (daemonless, rootless)

```yaml
build:
  stage: build
  image:
    name: gcr.io/kaniko-project/executor:debug
    entrypoint: [""]
  script:
    - mkdir -p /kaniko/.docker
    - echo "{\"auths\":{\"$CI_REGISTRY\":{\"username\":\"$CI_REGISTRY_USER\",\"password\":\"$CI_REGISTRY_PASSWORD\"}}}" > /kaniko/.docker/config.json
    - /kaniko/executor --context $CI_PROJECT_DIR
        --dockerfile $CI_PROJECT_DIR/Dockerfile
        --destination $CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA
```

- Kaniko Dockerfile ko userspace me build karta hai — koi dockerd nahi, koi privileged nahi. Directly registry pe push.
- Ye ek static Go binary + rootfs extraction approach hai: har Dockerfile instruction ke liye filesystem snapshots bana kar layers banata hai.

### Head-to-head comparison

| Aspect | DinD | Socket Binding | Kaniko |
|---|---|---|---|
| Host docker access | ❌ (apna daemon) | ✅✅ FULL | ❌ (koi daemon hi nahi) |
| Privileged runner chahiye | ✅ (big attack surface) | ❌ (socket only) | ❌ |
| Security risk | Medium (privileged container) | **SEVERE** (job me `docker run -v /:/host` → host root compromise; hostile MR code = host pwned) | Lowest (rootless, daemonless) |
| Image cache sharing | Per-job (isolated, fresh each time) | Host-wide shared (fast) | N/A (tar layer cache optional) |
| Speed (cold) | Slow (daemon boot + pulls) | Fast | Medium |
| Concurrency pollution | ✅ Isolated | ❌ Jobs host images/networks share kar sakte hain (name collisions, dangling images) | ✅ Isolated |
| `docker run`/compose/test containers | ✅ | ✅ | ❌ (build-only) |
| Push to registry | ✅ | ✅ | ✅ direct |
| Typical use | Isolated builds, integration tests needing containers | Trusted internal teams, speed needed | Hardened environments, untrusted code, K8s CI |

### Security deep-dive (interview gold): Socket binding attack

Socket binding me job ka docker client = **host daemon ka root-equivalent client**. Script me sirf `docker build` ka restriction nahi — job script chahe to:

```bash
docker run -v /:/host alpine cat /host/etc/shadow   # HOST PASSWORD FILE
```

Isliye: **public/internal projects pe socket binding never.** Agar use karna hi hai to specific runners on protected, trusted projects only + `image:` pinning + restrictive `allowed_images` in `config.toml`:

```toml
[runners.docker]
  allowed_images = ["docker:27", "registry.gitlab.example.com/trusted/*:*"]
  allowed_services = ["docker:27-dind", "postgres:16"]
```

### Recommendation matrix

- Untrusted/community MRs → **Kaniko**.
- Internal trusted + need `docker run` for tests → **DinD** (privileged, but isolated).
- Small trusted team, performance-first, private repos → **Socket binding** (eyes open rakh ke).
- *(Our lab decision: multi-stage Dockerfile + Kaniko + `--cache` — see Discussion doc.)*

---

## ✅ Section 3 — Key Takeaways

- Runner **pull model** use karta hai (long polling `/api/v4/jobs/request`) — runner pe koi inbound port nahi, sab outbound.
- `concurrent` **global** hai — sabse common throughput killer `concurrent=1` reh jaana.
- Auth: `glrt-` runner token config.toml me; job ke waqt `CI_JOB_TOKEN` exchange hota hai.
- Docker executor: helper + build containers **siblings** on the host daemon, shared bind-mount volumes (`/builds`, `/cache`) se workspace share karte hain. Ephemeral by design.
- Shell executor = host compromise risk; **production me avoid**.
- Build-in-build: DinD (isolated, privileged), socket binding (fast but host-root equivalent), **Kaniko (daemonless/rootless, safest)**. Untrusted code ke liye Kaniko.

## ❓ Section 3 — Interview Questions

1. Runner GitLab se kaise communicate karta hai? Inbound ya outbound, kyun? (Long-poll, outbound-only, firewall/NAT friendly)
2. `concurrent` setting kya control karti hai aur yeh per-runner hai ya global?
3. Docker executor me helper container kya karta hai, build container se kaise share karta hai? (Bind mounts: `/builds`, `/cache`)
4. Job containers host Docker daemon ke "child" hain ya "sibling"? Networking implications kya hain? (Sibling → Section 4 trap)
5. Socket binding me security risk exactly kya hai? Ek exploit dikhao.
6. Kaniko kaise Dockerfile build karta hai bina daemon ke?
7. Runner disk full issue ke common causes aur fixes? (builds_dir/cache accumulation, cleanup cron, concurrent tuning)

---

# SECTION 4: Docker Networking Traps in Self-Hosted CI/CD

## 4.1 Docker Embedded DNS & Custom Bridge Networks

### Embedded DNS server

Har container ka `/etc/resolv.conf` Docker ka embedded DNS point karta hai: `127.0.0.11`. Ye Docker daemon ke andar chalne wala DNS resolver hai jo container names → IPs resolve karta hai.

```text
┌──────────────── Docker Host ────────────────────────────────┐
│  dockerd (embedded DNS at 127.0.0.11 in each container)     │
│                                                             │
│  USER-DEFINED BRIDGE: gitlab-net                            │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐          │
│  │ gitlab      │  │ sonarqube   │  │ vault       │          │
│  │ 172.20.0.2  │  │ 172.20.0.3  │  │ 172.20.0.4  │          │
│  └─────────────┘  └─────────────┘  └─────────────┘          │
│      ▲    automatic DNS: gitlab, sonarqube, vault           │
│      │    (name → IP, network-scoped)                       │
│                                                             │
│  DEFAULT BRIDGE (bridge):                                   │
│  ┌─────────────┐   ❌ NO automatic name resolution          │
│  │ random app  │      (legacy --link only; IP use karo)    │
│  │ 172.17.0.5  │                                           │
│  └─────────────┘                                            │
└─────────────────────────────────────────────────────────────┘
```

### Rules yaad rakho

| Network type | Name resolution | Kaise |
|---|---|---|
| Default bridge | ❌ Container names se nahi | Sirf IP (ya legacy `--link`) |
| User-defined bridge | ✅ | Embedded DNS: container/service name, network aliases |
| Host networking | n/a | Host DNS use hota hai |
| none | ❌ | No network |

**Scope crucial hai:** DNS resolution per-network hai. `gitlab` naam sirf un networks pe resolve hota hai jisme gitlab container actually attached hai. Do networks me same naam do alag containers ke ho sakte hain.

```bash
# Setup jo self-hosted stack me common hai:
docker network create gitlab-net
docker run -d --name gitlab   --network gitlab-net ...
docker run -d --name sonarqube --network gitlab-net ...
docker run -d --name runner   --network gitlab-net ...

# Ab runner ke andar: curl http://gitlab  ✅ (DNS resolve hua)
```

**Outside a network:** Container jo `gitlab-net` pe nahi hai, wo `gitlab` naam resolve nahi kar sakta, chahe same host pe ho. (Uske liye: `docker network connect gitlab-net <container>` runtime pe attach, ya host-gateway IP + `extra_hosts`.)

---

## 4.2 🔥 The "Spawned Job Container" Network Trap

### The mystery

Setup: GitLab, SonarQube, Vault, Runner — sab `gitlab-net` custom bridge pe. Runner ke andar se `curl http://gitlab` ✅ chalta hai. Lekin jab pipeline job chalta hai:

```bash
$ curl http://gitlab
curl: (6) Could not resolve host: gitlab      # ❌ KYUN??
```

### Why: job containers runner ke siblings hain, host daemon ke clients

```text
┌─────────────────────────── Docker Host ─────────────────────────────────────┐
│                                                                             │
│  Network: gitlab-net (user-defined)          Network: bridge (default)      │
│  ┌───────────────┐                           ┌──────────────────────┐        │
│  │ gitlab        │                           │  build container     │        │
│  │ sonarqube     │        ✗ connected?       │  (docker:27 image)   │        │
│  │ vault         │            NO!            │  "curl http://gitlab"│        │
│  │ ┌───────────┐ │                           │  → DNS FAIL ❌       │        │
│  │ │ runner    │ │                           └──────────────────────┘        │
│  │ └───────────┘ │                                                           │
│  └───────────────┘                                                           │
│         ▲                                                                    │
│         │ runner: "docker create ..." (Docker API)                           │
│         └──────────────▶ dockerd: naya container BANAYA,                      │
│                          par kisi network me attach kiya?                    │
│                          DEFAULT: 'bridge' (ya config me jo set ho)          │
└──────────────────────────────────────────────────────────────────────────────┘
```

### Root cause chain

1. Runner container `gitlab-net` pe hai — isliye runner khud `gitlab` resolve kar sakta hai. ✅
2. Jab job start hota hai, runner Docker daemon ko API call karta hai: "naya container banao". Ye call Docker API ko jaati hai, **network inheritance nahi hoti**. Container creation me Docker daemon decide karta hai network.
3. Runner config me network specify nahi hai → daemon job container ko default `bridge` (ya per-build network, service ke case me) pe attach karta hai.
4. `bridge` (default) pe embedded DNS by-name resolution nahi karta, aur `gitlab-net` ka DNS scope me `gitlab` hai, `bridge` ka nahi.
5. Result: job container me `gitlab`, `sonarqube`, `vault` — sab fail. Sirf host-gateway IP ya external DNS kaam karega.

> ⚠️ **Vicious detail:** Runner ka network_mode set karna bhool jaana isliye common hai kyunki runner ka health check pass ho jaata hai (runner to GitLab se baat kar raha hai), aur fail job containers hi hote hain. Debug karne me log tangle ho jaata hai.

**Ek aur layer:** `services:` (jaise dind) use karte ho to GitLab runner services aur build container ko ek per-build network me daalta hai. To `docker:27-dind` service alias `docker` resolve hota hai, lekin tumhare custom stack ke containers (sonarqube, vault) wahan nahi hote.

---

## 4.3 The Fix: `config.toml` Configurations

### Fix 1: `network_mode` — job containers ko custom network pe daalo

```toml
# /etc/gitlab-runner/config.toml

concurrent = 4
check_interval = 3

[[runners]]
  name = "docker-runner-01"
  url = "https://gitlab.example.com"
  token = "glrt-xxxxxxxx"
  executor = "docker"
  [runners.docker]
    image = "docker:27"
    privileged = true                       # dind support ke liye (Kaniko ho to false)
    # ★★★ THE FIX: job containers ko custom network me daal do ★★★
    network_mode = "gitlab-net"             # wahi network jisme gitlab/sonarqube/vault hain
    volumes = ["/cache", "/srv/ca/certs:/etc/gitlab-runner/certs:ro"]
    # ★ Registry TLS trust: self-signed CA cert job containers me inject
    #   (mount to /etc/gitlab-runner/certs/registry.gitlab.example.com.crt)
```

Ab job container `gitlab-net` pe spawn hoga → embedded DNS `gitlab`, `sonarqube`, `vault` sab resolve karega. ✅

**DinD service ke saath caveat:** `network_mode` set karte waqt services (dind) ka behaviour check karo — kuch runner versions me service + custom `network_mode` combination alag behave karta hai. Reliable pattern:

```toml
[runners.docker]
  network_mode = "gitlab-net"
  # ya modern alternative: feature flag
  # environment = ["FF_NETWORK_PER_BUILD=1"]
  # → har build ka apna bridge network banta hai, services + build container
  #   usme hote hain. Lekin tab gitlab-net ke containers wahan NAHI honge —
  #   unke liye extra_hosts use karo (Fix 2).
```

### Fix 2: `extra_hosts` — host-level services ke liye

Agar koi service container me nahi, host pe ya kisi aur network pe hai (naam DNS me nahi milega), to `extra_hosts` se `/etc/hosts` entry inject karo:

```toml
[runners.docker]
  network_mode = "gitlab-net"
  extra_hosts = [
    "gitlab.example.com:192.168.1.50",      # GitLab host (registry URL is domain pe)
    "vault.internal:192.168.1.60",          # host-mode service
    "nexus:10.0.0.15"
  ]
```

Job container ke andar `/etc/hosts` me ye entries aa jaati hain → `https://gitlab.example.com` resolve hoga. Iska sabse common use case: **Container Registry ka FQDN** (`registry.gitlab.example.com`) jo host/nginx pe serve ho raha hai, container DNS me nahi milega.

### Fix 3: Full production config.toml (recommended baseline)

```toml
concurrent = 4
check_interval = 3

[[runners]]
  name = "prod-docker-runner"
  url = "https://gitlab.example.com"
  token = "glrt-xxxxxxxxxxxxxxxx"
  executor = "docker"
  [runners.docker]
    # ---- Networking ----
    network_mode = "gitlab-net"                        # jobs on same bridge as stack
    extra_hosts = ["gitlab.example.com:192.168.1.50"]  # registry/API FQDN
    dns = ["127.0.0.11", "8.8.8.8"]                    # embedded DNS + fallback
    # ---- Images & security ----
    image = "docker:27"
    privileged = true                                  # (Kaniko-only setup: false)
    allowed_images = ["docker:*", "node:*", "python:*",
                      "gcr.io/kaniko-project/executor:*",
                      "registry.gitlab.example.com/*"]
    allowed_services = ["docker:*-dind", "postgres:16", "redis:7"]
    # ---- Volumes ----
    volumes = [
      "/cache",                                        # named volume for cache_dir
      "/srv/gitlab-runner/certs:/etc/gitlab-runner/certs:ro"  # self-signed CA
    ]
    # ---- Pull policy ----
    pull_policy = ["if-not-present"]   # avoid re-pulling heavy images every job
    shm_size = 268435456               # 256MB (bade builds/tests ke liye)
  [runners.cache]
    Type = "s3"
    Shared = true
    [runners.cache.s3]
      ServerAddress = "minio.internal:9000"
      BucketName = "gitlab-runner-cache"
```

### Fix 4: Pipeline-side patterns that must match

```yaml
# .gitlab-ci.yml — job me sab kuch environment variables se hi use karo
variables:
  SONAR_HOST_URL: "http://sonarqube:9000"      # custom network name (DNS se resolve)
  VAULT_ADDR: "http://vault:8200"              # custom network name
  GITLAB_FQDN: "https://gitlab.example.com"    # extra_hosts se resolve

# Registry login: CI_JOB_TOKEN + CI_REGISTRY (auto-injected)
docker_login:
  script:
    - echo "$CI_REGISTRY_PASSWORD" | docker login -u "$CI_REGISTRY_USER" --password-stdin "$CI_REGISTRY"
```

**Rule of thumb:** Container-to-container communication → short names (`sonarqube`, `vault`) via custom network DNS. Host ya FQDN-based services → `extra_hosts`. Kabhi bhi hardcoded IP use mat karo (IPs Docker me unstable hain).

### Verification & debugging toolkit

```bash
# 1. Kis network me kaun hai?
docker network inspect gitlab-net --format '{{range .Containers}}{{.Name}} {{end}}'

# 2. Job container ke andar DNS test (job me debug step):
docker run --rm --network gitlab-net busybox nslookup gitlab
docker run --rm busybox nslookup gitlab          # bridge pe fail hoga — trap reproduce!

# 3. Job container ka resolv.conf:
docker run --rm --network gitlab-net alpine cat /etc/resolv.conf
#   → nameserver 127.0.0.11 (embedded DNS)

# 4. Runner se actual spawned containers dekho (job run ke dauraan):
docker ps --filter "name=runner"

# 5. Runner logs:
gitlab-runner --debug run   # ya journalctl -u gitlab-runner -f
```

### Checklist jab job me "could not resolve host" aaye

1. Service kis network pe hai? (`docker network inspect`)
2. Runner ka `network_mode` usi network pe set hai?
3. Kya service FQDN/host pe hai? → `extra_hosts` lagao
4. Registry FQDN cert trust bhi hai? (certs volume)
5. Feature flags (`FF_NETWORK_PER_BUILD`) ka behaviour tumhare runner version me kya hai?

---

## ✅ Section 4 — Key Takeaways

- Docker embedded DNS (`127.0.0.11`) per-network scope me naam resolve karta hai; default bridge pe by-name resolution nahi hota.
- **The trap:** Runner kisi custom network pe ho sakta hai, lekin job containers Docker API se daemon dwara banaye jaate hain — jo network na ho to default bridge pe jaate hain → `gitlab`/`sonarqube`/`vault` fail.
- **Fix:** `config.toml` me `[runners.docker] network_mode = "gitlab-net"` → jobs same bridge pe, DNS sab resolve.
- Host/FQDN services ke liye `extra_hosts` (`/etc/hosts` injection) — registry FQDN ka classic case.
- Self-signed registry cert → certs volume mount job containers me.
- Debug pattern: `docker network inspect` → `busybox nslookup` → `resolv.conf` → `runner --debug`.

## ❓ Section 4 — Interview Questions

1. Docker embedded DNS kya hai aur default bridge vs user-defined bridge me farak?
2. Runner custom network pe hai, phir bhi job container `gitlab` resolve nahi kar pata — explain karo step by step. (Siblings, Docker API, default bridge)
3. `network_mode` vs `extra_hosts` — kab kaunsa?
4. Self-signed container registry ko CI jobs se kaise kaam karvaoge? (CA cert mount + extra_hosts FQDN)
5. `FF_NETWORK_PER_BUILD` kya karta hai, aur custom `network_mode` ke saath iska interplay?
6. Production me Docker IPs hardcode karna kyun galat hai?

---

# 🚀 Final 15-Minute Rapid Revision Cheat Sheet

| # | Topic | One-liner |
|---|---|---|
| 1 | TBD vs GitFlow | Single main + short branches + feature flags = Build Once, Promote Anywhere |
| 2 | Git object model | Content-addressed SHA-1: blob (content), tree (dir), commit (snapshot+parent), tag (annotated) |
| 3 | Secret in history | Blob object zinda rehta hai; rotate first, phir filter-repo; Gitleaks scans all blobs |
| 4 | merge vs rebase | Merge = true history, 2 parents; Rebase = SHA rewrite; shared branch pe force-push never |
| 5 | Merged results pipeline | Test "merge with main" wala code before merge — TBD essential |
| 6 | Tags | Annotated = object (metadata+sign); `$CI_COMMIT_TAG` triggers prod pipeline; **protected tags** |
| 7 | GitLab push flow | sshd/nginx → Workhorse → Gitaly → post-receive → Sidekiq → PostgreSQL |
| 8 | Memory tuning | puma 0/≥2, sidekiq concurrency=5, prometheus_monitoring=false → ~2.5GB |
| 9 | Registry path | `registry/<group>/<subgroup>/<project>:<tag>`; auth via CI_JOB_TOKEN (short-lived) |
| 10 | Runner comms | Long-poll, outbound-only; `concurrent` global; `glrt-` auth token |
| 11 | Docker executor | Helper + build containers = siblings on host daemon, shared bind mounts /builds /cache |
| 12 | DinD vs Socket vs Kaniko | DinD = isolated+privileged; Socket = fast but host-root equivalent; Kaniko = daemonless/rootless (safest) |
| 13 | Embedded DNS | `127.0.0.11`, per-network scope; default bridge = no name resolution |
| 14 | The networking trap | Job containers Docker API se spawn hote hain → default bridge → custom network DNS fail |
| 15 | The fix | `network_mode = "gitlab-net"` + `extra_hosts` for FQDNs + certs volume for registry TLS |

---

# 🧠 Mental Models (Interview ke liye)

- **Git = blockchain of snapshots** — har commit full-tree pointer + parent chain; delete = naya commit, purana blob zinda.
- **GitLab = compressed microservices in one box** — request plane (Nginx/Workhorse/Puma), data plane (Gitaly/PostgreSQL), async plane (Sidekiq/Redis).
- **Runner = stateless pull worker** — jitna `concurrent`, utni capacity; job lifecycle = helper(clone) → build(run) → trace(upload).
- **Job containers = daemon ke clients, runner ke siblings** — networking inheritance kabhi mat maano, explicitly configure karo (`network_mode`).
- **Security ladder for builds:** Socket binding (riskiest) < DinD (privileged) < Kaniko (safest).

---

*Saved on 2026-12-09. Upgraded Day 1 guide — see Day-1-Reading.md for original. Verified fixes: puma guidance scoped (production ≥ 2), encoding glitch removed.*
