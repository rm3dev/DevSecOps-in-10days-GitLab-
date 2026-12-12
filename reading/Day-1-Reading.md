# 📘 Day 1 Reading — Git, GitLab, Runner & Docker Networking (Deep Dive)

> Saved for future reference. Covers: Git for CI/CD, GitLab CE internals, Runner & Executors, Docker networking traps.

---

## 📑 Table of Contents

- **TOPIC 1 — Git for Enterprise CI/CD & DevSecOps**
  - 1.1 Trunk-Based Development vs GitFlow
  - 1.2 Git Internals — Blobs/Trees/Commits
  - 1.3 `git merge` vs `git rebase`
  - 1.4 Git Tags
- **TOPIC 2 — Self-Hosted GitLab CE & Container Registry**
  - 2.1 GitLab Omnibus Architecture
  - 2.2 Memory Optimization (`gitlab.rb`)
  - 2.3 Built-in Container Registry
- **TOPIC 3 — GitLab Runner Architecture & Executors**
  - 3.1 Runner Communication Flow (Long-Polling)
  - 3.2 Executors Compared — Shell vs Docker vs Kubernetes
  - 3.3 Docker Executor — Under the Hood
  - 3.4 Building Containers in CI — DinD vs Socket Bind vs Kaniko
- **TOPIC 4 — Docker Networking Traps in Self-Hosted CI/CD**
  - 4.1 Custom Bridge Networks & Embedded DNS
  - 4.2 The "Spawned Job Container" Network Trap
  - 4.3 The Fix — `network_mode`, `extra_hosts`, `volumes`
- **🎯 Master Summary — Cross-Topic Production Checklist**

---

## 📘 TOPIC 1 — Git for Enterprise CI/CD & DevSecOps

### 1.1 Trunk-Based Development vs GitFlow — "Build Once, Promote Anywhere" ka logic

Enterprise CI/CD ka core mantra hai: **ek hi artifact banao, phir usse environments ke across promote karo** (dev → staging → prod). GitFlow iske against kaam karta hai kyunki usme code ko *rebuild* karna padta hai har environment ke liye.

```
GITFLOW (multi-branch, long-lived)          TRUNK-BASED (short-lived, single main)
--------------------------------------      ------------------------------------------
feature/login ──┐                            developer ── PR ──► main (always green)
feature/pay ────┼──► develop ──► release/1.2            ▲                │
bugfix/x ───────┘       │           │                   │                │
                        ▼           ▼                merge ≤ 1-2 days   tag v1.2.0
                      main      release/1.1             (trunk)           │
                  (prod hotfix)                                          ▼
                                                                  promote artifact
                                                                  (same binary everywhere)
```

| Aspect | GitFlow | Trunk-Based (Enterprise CI/CD preferred) |
|---|---|---|
| Branch count | 5+ long-lived (main, develop, release/*, hotfix/*, feature/*) | 1 permanent (`main`) + short-lived feature branches |
| Branch lifespan | Weeks–months | Hours–max 1–2 days |
| Merge conflicts | Bahut zyada (long-lived branches drift karte hain) | Kam (frequent small merges) |
| Artifact promotion | Har branch pe alag build → "build many" | Ek build, phir promote → **"Build Once, Promote Anywhere"** |
| CI feedback loop | Slow (develop pe bhi build hona padta hai) | Fast (har commit main pe, pipeline immediate) |
| Feature flags | Optional (release branch se hide karte hain) | **Mandatory** — incomplete features flag ke peeche ship hote hain |
| Release cadence | Batched, risky | Continuous, low-risk |

**Kyunki enterprise CI/CD trunk-based prefer karta hai:**
1. **Drift kam** — jitni der branch `main` se alag rehti hai, utna merge conflict + integration bug ka chance badhta hai. Chhota branch = chhota blast radius.
2. **Promotion model** — Tum `main` se ek Docker image/tag banate ho (`v1.2.0`), phir *usi image* ko staging → prod mein deploy karte ho. GitFlow mein `release/1.2` aur `main` alag build karte hain, toh "jo prod mein gaya wo test hua tha?" ka guarantee nahi milta.
3. **Feature flags** se adhoora code `main` mein merge ho sakta hai bina user ko dikhe — isliye long-lived feature branches ki zaroorat hi nahi.

> ⚠️ **Production Pitfall:** Agar tum GitFlow use kar rahe ho aur `develop` pe build karke `release` pe promote karte ho, toh **do alag artifacts** ban rahe hain. Ek baar `develop` ka build green tha, `release` ka build red — aur tumhe pata hi nahi chalega kyunki "wo toh develop tha". Trunk-based + single artifact yeh gap band karta hai.

---

### 1.2 Git Internals — Blobs/Trees/Commits aur "secret delete karne pe bhi leak"

Ye part DevSecOps ke liye **sabse critical** hai. Git ek content-addressable filesystem hai — har cheez SHA-1 hash se store hoti hai.

```
                    CONTENT-ADDRESSABLE STORE (.git/objects)
   ┌──────────────────────────────────────────────────────────────┐
   │  BLOB (file ka raw content)   TREE (folder listing)          │
   │  sha1: a3f2...  "password=   sha1: 7b9c...                  │
   │          hunter2"             ├─ blob a3f2 (app.py)          │
   │                               ├─ blob 9e1d (config.yaml)     │
   │                               └─ tree  c4a8 (subdir/)        │
   └──────────────────────────────────────────────────────────────┘
                         ▲              ▲
                         │              │
              COMMIT  e8d1...  ─────────┘
              ├─ tree:   7b9c...   (snapshot of repo at this commit)
              ├─ parent: 2f4a...   (previous commit)
              ├─ author: you@corp.com
              ├─ message: "fix: remove hardcoded password"
              └─ committer + timestamp
```

**Ab crucial baat samajh:** Jab tum ek nayi commit mein hardcoded secret *delete* karte ho, toh Git purani blob ko **delete nahi karta**. Purani commit (`2f4a...`) abhi bhi us blob (`a3f2...` = `password=hunter2`) ko point karti hai. Sirf nayi commit (`e8d1...`) nayi blob point karti hai. Purani history intact hai.

```
Timeline:
  commit 2f4a (OLD)  ──► tree ──► blob a3f2 = "password=hunter2"   ← SECRET ABHI BHI YAHAN
        │
        ▼
  commit e8d1 (NEW)  ──► tree ──► blob f1c9 = "password=<REDACTED>"  ← tumne yahan fix kiya
```

Isliye **Gitleaks / TruffleHog** poore commit history ko scan karte hain, sirf latest working tree ko nahi. Gitleaks `git log -p` ke patches ya har commit ke trees/blobs walk karke regex + entropy rules match karta hai — matlab secret ek baar commit ho gaya toh wo history mein hamesha rahega, chahe tumne delete kar diya ho.

**Gitleaks kaise pakadta hai (workflow):**
```bash
# 1. Poore repo ka history scan (staged + untracked + full history)
gitleaks detect --source . --report-format json --report-path leaks.json

# 2. Pre-commit hook (secret staging se pehle hi block karo)
gitleaks protect --staged --redact
```

| Tool | Kya scan karta hai | Kaam kab |
|---|---|---|
| Gitleaks | Full git history (blobs/trees/commits) + working dir + staged | Pre-commit hook ya CI mein |
| TruffleHog | History + verified credentials (API call karke check karta hai live hai ya nahi) | Post-commit audit |
| Git-secrets / detect-secrets | Staged diff (regex patterns) | Pre-commit |

> ⚠️ **Production Pitfall #1:** "Maine secret delete kar diya" = **galat mental model.** Secret history mein zinda hai. Asli fix: (a) secret ko **rotate/revoke** karo turant (AWS key, DB password), (b) phir history clean karo `git filter-repo` ya BFG Repo-Cleaner se, (c) phir **force-push** + saare clones ko re-clone karwana padega. Rotation sabse zaroori hai — history cleanup se pehle bhi attacker ne clone kar liya hota hai.
>
> ⚠️ **Production Pitfall #2:** Force-push ke baad bhi agar kisi ne purana commit `git fetch` kar liya hai, toh uske local repo mein secret abhi bhi hai. Isliye **prevention > cleanup**: pre-commit hook + CI secret scanning + `.gitignore` + Vault/secrets manager.

---

### 1.3 `git merge` vs `git rebase` — Commit Graph aur CI Triggers

Dono ka kaam same hai (feature branch ka code `main` mein laana), par **commit graph aur CI behaviour bilkul alag** hota hai.

```
BEFORE:
        main:    A───B───C───D
                          \
        feature:           E───F───G

────────────────────────────────────────────────────────────
git merge feature → main (no-ff):
        main:    A───B───C───D───────M   ← M = merge commit (2 parents: D aur G)
                          \         /
        feature:           E───F───G
   • History preserve hoti hai (branch ka existence dikhta hai)
   • Extra merge commit M banta hai
   • Non-linear graph

────────────────────────────────────────────────────────────
git rebase feature onto main:
        main:    A───B───C───D
                                   \
        feature:                    E'──F'──G'   ← E,F,G REWRITTEN (naye SHAs!)
   • Linear history (clean, "straight line")
   • Purane E,F,G ke SHAs change ho gaye (E',F',G')
   • Original branch commits discard
```

| | `git merge` | `git rebase` |
|---|---|---|
| Commit SHAs | Purane commits intact, naya merge commit | Feature commits **rewritten** (naye SHAs) |
| History shape | Non-linear (branch topology visible) | Linear (clean) |
| CI trigger | Merge commit `M` pe ek pipeline run | Rebase ke baad **force-push** → purane commits ka CI cancel/re-run |
| Risk | Safe (rewrite nahi) | **Dangerous** agar shared branch pe kiya (dusron ka history tod deta hai) |
| Rule | Kabhi bhi safe | **Golden rule: public/shared branch pe rebase mat karo** |

**CI trigger ka real-world scenario (Merge Request se pehle):**

```
Developer rebase karta hai feature branch ko latest main pe:
  git rebase origin/main
  git push --force-with-lease origin feature/login
        │
        ▼
  GitLab dekhta hai: force-push → purane commits (E,F,G) ke SHAs ab invalid
        │
        ▼
  Purane pipelines CANCEL ho jaate hain, naye (E',F',G') pe fresh pipeline trigger
        │
        ▼
  MR pe "Rebase" button dabane pe bhi yahi hota hai
```

> ⚠️ **Production Pitfall:** `git push --force` (bina `--force-with-lease`) khatarnak hai — agar kisi aur ne usi branch pe kuch push kar diya hota hai, toh tum uska kaam **overwrite** kar dete ho. Hamesha `--force-with-lease` use karo — ye check karta hai ki remote tumhare last-known state se match karta ho.
>
> ⚠️ **Pitfall #2:** Rebase ke baad agar tumhara CI cache `commit SHA` pe keyed hai, toh pura cache miss ho jayega (kyunki SHAs badal gaye). Ye pipeline ko slow kar deta hai. Isliye cache ko `branch` ya `pipeline` pe key karna behtar hai.

---

### 1.4 Git Tags — Annotated vs Lightweight aur Production Promotion Trigger

Tags Git mein **pointers to commits** hote hain, lekin do type ke hote hain:

```
LIGHTWEIGHT TAG:  v1.0  ──────────────► commit e8d1   (bas ek ref, SHA direct)

ANNOTATED TAG:    v1.0  ──► tag object 9a2f ──► commit e8d1
                              ├─ tagger: you@corp
                              ├─ date: 2026-12-08
                              ├─ message: "Release 1.0 GA"
                              └─ GPG signature (optional)  ← security ke liye zaroori
```

| | Lightweight | Annotated |
|---|---|---|
| Storage | Direct SHA pointer (`.git/refs/tags/v1.0`) | Alag **tag object** banta hai (blob jaisa) |
| Metadata | Kuch nahi | Tagger, date, message, GPG sig |
| Use case | Personal/temporary | **Enterprise releases (recommended)** |
| Auditable? | ❌ | ✅ (GPG sign karke verify kiya ja sakta hai) |

**Pipeline kaise tags se production promotion trigger karta hai:**

```yaml
# .gitlab-ci.yml
stages: [build, test, release, deploy-prod]

build_image:
  stage: build
  script:
    - docker build -t $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA .
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA

deploy_prod:
  stage: deploy-prod
  rules:
    - if: '$CI_COMMIT_TAG =~ /^v\d+\.\d+\.\d+$/'   # sirf v1.2.3 type tags pe chalega
  script:
    - echo "Promoting image $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA to PROD"
    # image ko tag karo production version se
    - docker tag $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA $CI_REGISTRY_IMAGE:$CI_COMMIT_TAG
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_TAG
```

```
Workflow:
  developer commit ──► main ──► pipeline build+test (image tagged with SHA)
                                  │
                     git tag -a v1.2.0 -m "GA"  ──► push tag
                                  │
                                  ▼
                     rules: $CI_COMMIT_TAG match ──► deploy_prod job trigger
                                  │
                                  ▼
                     SAME image (SHA-wala) ko v1.2.0 tag dekar promote
                     → "Build Once, Promote Anywhere" ✅
```

> ⚠️ **Production Pitfall:** Agar tum tag pe **dobara build** karte ho (rebuild), toh "Build Once" rule toot jaata hai — prod mein wo image jaayegi jo tumne test nahi ki thi. Sahi pattern: **SHA-tagged image ko build/test karo, phir tag job sirf us image ko re-tag kare**. Isse guarantee milta hai ki prod = tested artifact.
>
> ⚠️ **Pitfall #2:** Annotated tag ko **GPG sign** karo (`git tag -s`). Bina signature ke koi bhi ek rogue tag `v1.2.0` bana kar malicious image promote kar sakta hai. Signed tags se pipeline `git verify-tag` karke authenticity check karta hai.

#### ✅ Topic 1 — Key Takeaways / Interview Questions
- **Q:** "Maine secret delete kar diya, kya wo safe hai?" → **Nahi.** Git immutable history rakhta hai; purani blob abhi bhi exist karti hai. Gitleaks full history scan karta hai. Pehle **rotate**, phir `git filter-repo`/BFG, phir force-push.
- **Q:** "Merge vs Rebase — CI pe kya asar?" → Merge = extra commit, history intact, ek pipeline. Rebase = SHAs rewrite, force-push, purane pipelines cancel + naye trigger. Shared branch pe rebase mana hai.
- **Q:** "Tag se production kaise trigger?" → `rules: if $CI_COMMIT_TAG =~ /^v.../` — aur **rebuild mat karo**, SHA-image ko re-tag karo (Build Once).
- **Q:** "Trunk-based vs GitFlow enterprise mein?" → Trunk-based = short-lived branches + feature flags + single artifact promotion. GitFlow = long-lived branches, multi-build, drift + integration risk.

---

## 📘 TOPIC 2 — Self-Hosted GitLab CE & Built-in Container Registry Internals

### 2.1 GitLab Omnibus Architecture — Push aur Pipeline ke dauraan kya hota hai

Omnibus = ek package jisme GitLab ki saari services (Rails app, DB, cache, Git backend, web server) **ek hi container/host** mein bundle hoti hain. `gitlab-ctl` se manage karte hain.

```
                         ┌─────────────────────────────────────────────┐
                         │           GITLAB OMNIBUS NODE               │
                         │                                             │
  Developer ──HTTPS──►   │  ┌─────────┐   reverse proxy   ┌────────┐  │
  git push /             │  │  Nginx  │ ────────────────► │ Puma   │  │
  browser / API          │  │ (80/443)│   (Ruby app)      │(Rails) │  │
                         │  └────┬────┘                   └───┬────┘  │
                         │       │                            │       │
                         │       │ static files               │ HTTP  │
                         │       ▼                            ▼       │
                         │  ┌─────────┐              ┌──────────────┐ │
                         │  │ GitLab  │   enqueue    │   Sidekiq    │ │
                         │  │ Workhorse│ ──────────► │ (background  │ │
                         │  │(upload/ │   (Redis     │  workers)    │ │
                         │  │ git rpc)│    queue)    └──────┬───────┘ │
                         │  └────┬────┘                     │         │
                         │       │ gRPC (Git ops)           │ read/   │
                         │       ▼                          ▼ write   │
                         │  ┌─────────┐              ┌──────────────┐ │
                         │  │ Gitaly  │              │  PostgreSQL  │ │
                         │  │(Git RPC │              │  (metadata,  │ │
                         │  │ server) │              │  users, MRs) │ │
                         │  └────┬────┘              └──────────────┘ │
                         │       │                                    │
                         │       ▼                                    │
                         │  ┌─────────┐    ┌──────────────────────┐   │
                         │  │ .git on │    │  Redis (cache +      │   │
                         │  │ disk    │    │  pub/sub + Sidekiq   │   │
                         │  └─────────┘    │  queue)              │   │
                         │                 └──────────────────────┘   │
                         │   + Prometheus/Grafana (monitoring)        │
                         │   + Registry (container images)            │
                         └─────────────────────────────────────────────┘
```

**Service-by-service kaam:**

| Service | Kaam | Push/Pipeline mein role |
|---|---|---|
| **Nginx** | Reverse proxy, TLS termination, static file serving | Sabse pehle request aati hai yahan |
| **GitLab Workhorse** | Specialized HTTP handler — heavy uploads, git smart-HTTP, zip downloads | `git push` ka raw stream handle karta hai (Rails ko block nahi karta) |
| **Puma** | Ruby on Rails app server (web UI + API) | MR, pipeline config, user sessions serve karta hai |
| **Sidekiq** | Background job processor (Ruby) | Pipeline creation, webhooks, emails, notifications — async |
| **Gitaly** | Git RPC server (Go) — saare git operations centralize karta hai | `git push`, clone, merge, diff — sab Gitaly se |
| **PostgreSQL** | Relational DB — metadata (users, projects, MRs, pipeline records) | Konsa commit kis pipeline se juda hai, ye store |
| **Redis** | In-memory cache + Sidekiq queue + pub/sub | Sidekiq jobs ka queue, caching |

**`git push` ka end-to-end flow:**
```
1. Developer: git push origin main
2. Nginx → Workhorse (smart-HTTP endpoint /git-upload-pack)
3. Workhorse → Gitaly (gRPC): "ye refs update karo, objects store karo"
4. Gitaly: .git/objects mein loose objects pack karke write, refs update
5. Gitaly → Workhorse: "push received, new SHA = e8d1"
6. Workhorse → Puma/Sidekiq: webhook "repository updated"
7. Sidekiq: .gitlab-ci.yml parse karo, pipeline row DB mein banao,
   pending jobs ko queue karo
8. Runner (topic 3) queue se job pick karta hai
```

**Pipeline trigger ka flow:**
```
1. Push → Gitaly → webhook → Sidekiq
2. Sidekiq: ci.yml read, pipeline + jobs rows PostgreSQL mein insert
3. Jobs "pending" state mein Redis queue mein
4. Runner long-poll karke pending job pick karta hai (Topic 3)
5. Runner job chalaata hai, status wapas API se bhejta hai
6. Puma/Sidekiq status update karta hai, UI mein dikhata hai
```

> ⚠️ **Production Pitfall:** Logon ko lagta hai "Rails sab kar raha hai" — nahi. **Heavy I/O (git push, large uploads) Workhorse + Gitaly karte hain**, Rails (Puma) sirf UI/API. Agar tum Puma workers badha rahe ho memory bachane ke liye, toh git push performance pe asar nahi padega — wo Gitaly/Workhorse pe depend karta hai. Isliye **Gitaly ko under-provision mat karo** — ye bottleneck ban sakta hai.
>
> ⚠️ **Pitfall #2:** Sidekiq queue Redis mein hai. Agar Redis crash/restart ho gaya, toh **pending jobs gaye** (Redis non-persistent hai default mein). Production mein Redis ko persistent (RDB/AOF) karo ya external managed Redis use karo.

---

### 2.2 Memory Optimization (`gitlab.rb`) — 6GB+ se ~2.5GB tak

GitLab default mein **enterprise-scale** ke liye tuned hota hai — matlab 4+ CPU cores pe Puma workers = cores-2, Sidekiq concurrency = 20, Prometheus + Grafana + Mattermost + ClamAV sab ON. Ek chhote VPS pe ye 6–8GB RAM kha jaata hai.

**Default memory hogs:**
```
Puma workers × ~1GB each         = 4-6 GB   (cores-2 workers default)
Sidekiq (concurrency 20)         = 1-2 GB
Prometheus + Grafana + exporters = 1-2 GB
PostgreSQL shared_buffers        = 0.5-1 GB
Mattermost (agar ON)             = 1 GB
ClamAV (virus scan, agar ON)     = 1-3 GB   ← sabse bada hidden hog!
```

**Tuned `gitlab.rb` (small/self-hosted, ~2.5GB target):**

```ruby
# ── /etc/gitlab/gitlab.rb ──────────────────────────────────────

# 1. PUMA — web server workers kam karo (min 2 rakhna zaroori hai)
puma['worker_processes'] = 2          # default = CPU cores - 2
puma['min_threads'] = 1
puma['max_threads'] = 4
puma['per_worker_max_memory_mb'] = 800  # worker-killer: limit cross hone pe restart

# 2. SIDEKIQ — background concurrency kam (default 20)
sidekiq['max_concurrency'] = 5
sidekiq['min_concurrency'] = 1
sidekiq['memory_limit'] = 1.0          # GB per process, memory killer enable

# 3. MONITORING — Prometheus/Grafana band karo (RAM bachao)
prometheus_monitoring['enable'] = false
grafana['enable'] = false
prometheus['enable'] = false
node_exporter['enable'] = false
redis_exporter['enable'] = false
postgres_exporter['enable'] = false

# 4. OPTIONAL SERVICES — agar use nahi kar rahe toh OFF
mattermost['enable'] = false
gitlab_pages['enable'] = false
registry['enable'] = true              # registry chahiye toh ON rakho
clamav['enable'] = false               # virus scan off (huge RAM saver)
gitlab_rails['clamav_enabled'] = false

# 5. POSTGRESQL — buffer chhota
postgresql['shared_buffers'] = "256MB"
postgresql['max_worker_processes'] = 4

# 6. REDIS — memory cap
redis['max_memory'] = '200MB'
redis['max_memory_policy'] = 'allkeys-lru'

# 7. GITALY — concurrency limit
gitaly['concurrency'] = [
  { 'rpc' => "/gitaly.SmartHTTPService/PostReceivePack", 'max_per_repo' => 5 },
  { 'rpc' => "/gitaly.SSHService/SSHUploadPack",         'max_per_repo' => 5 }
]
```

```bash
# Apply karo:
sudo gitlab-ctl reconfigure
sudo gitlab-ctl restart
free -h   # verify
```

| Tuning knob | Default | Tuned | RAM saved | Risk |
|---|---|---|---|---|
| `puma.worker_processes` | cores−2 (e.g. 6) | 2 | ~3–4 GB | Concurrent web requests kam handle honge |
| `sidekiq.max_concurrency` | 20 | 5 | ~0.5–1 GB | Background jobs queue mein zyada wait karenge |
| `prometheus/grafana` | ON | OFF | ~1–2 GB | Monitoring blind spot (external Prometheus se cover karo) |
| `clamav` | ON | OFF | ~1–3 GB | Upload virus scan nahi hoga |
| `mattermost` | ON | OFF | ~1 GB | Chat feature gaya |
| `postgresql.shared_buffers` | ~1GB | 256MB | ~0.7 GB | DB cache kam, slow queries |

> ⚠️ **Production Pitfall:** Puma workers **2 se kam mat karo** — GitLab docs kehte hain "never fewer than two". Ek worker crash/restart ke dauraan dusra serve karta rahe. Agar tum 1 worker rakhoge, toh restart ke dauraan **502 Bad Gateway** aayega.
>
> ⚠️ **Pitfall #2:** `per_worker_max_memory_mb` + `sidekiq.memory_limit` = **memory killer**. Ye processes ko automatically restart karta hai jab memory limit cross ho jaaye — kyunki GitLab Rails code mein memory leaks hain. Bina iske, long-running nodes pe memory slowly leak hota hai aur OOM kill tak jaata hai. Isko **ON rakho**, bhale hi workers kam karo.
>
> ⚠️ **Pitfall #3:** Prometheus band karne se tumhe **kuch dikhega hi nahi** — na disk usage, na DB connection pool, na Sidekiq queue depth. Production mein Prometheus band karo toh **external monitoring** (node_exporter + apna Prometheus, ya Datadog/Grafana Cloud) zaroor jodo. Blind self-hosted GitLab = disaster waiting to happen.

---

### 2.3 Built-in Container Registry — Path Mapping aur `CI_JOB_TOKEN`

GitLab ka built-in registry **Distribution (registry)** project pe based hai, GitLab ke saath integrated. Images GitLab Groups/Subgroups/Projects ke hierarchy mein map hote hain.

**Path mapping:**
```
Group/Subgroup/Project  ──►  Registry Image Path
─────────────────────────────────────────────────────────────
myorg                    ──►  registry.gitlab.com/myorg/<project>
myorg/backend            ──►  registry.gitlab.com/myorg/backend/api
myorg/frontend/react-app ►  registry.gitlab.com/myorg/frontend/react-app

Self-hosted:
gitlab.example.com/<group>/<subgroup>/<project>[:tag]
```

```
REGISTRY STORAGE (disk pe):
/var/opt/gitlab/gitlab-rails/shared/registry/
   ├── docker/
   │     ├── repositories/        ← manifest (tag → digest mapping)
   │     ├── layers/sha256/       ← actual image layers (blobs)
   │     └── ...
   └── ...
   (ya S3/MinIO/GCS pe — object storage recommended for prod)
```

**`CI_JOB_TOKEN` se authentication (auto, pipeline ke dauraan):**

Jab ek pipeline job chalti hai, GitLab us job ke liye ek **unique, short-lived token** generate karta hai — `CI_JOB_TOKEN`. Isse job ko manually login karne ki zaroorat nahi; GitLab ise inject karta hai.

```yaml
# .gitlab-ci.yml — image push karo registry mein
build_and_push:
  stage: build
  image: docker:24
  services:
    - docker:24-dind
  variables:
    DOCKER_HOST: tcp://docker:2376
    DOCKER_TLS_CERTDIR: "/certs"
  script:
    # CI_JOB_TOKEN auto-available hai, username = gitlab-ci-token
    - echo "$CI_JOB_TOKEN" | docker login -u gitlab-ci-token --password-stdin $CI_REGISTRY
    - docker build -t $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA .
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA
```

```
Auth flow:
  Pipeline job start
       │
       ▼
  GitLab generates CI_JOB_TOKEN (scoped to THIS job, expires with job)
       │
       ▼
  Job: docker login -u gitlab-ci-token --password $CI_JOB_TOKEN $CI_REGISTRY
       │
       ▼
  Registry → GitLab API: "ye token valid hai? kis project ko access?"
       │
       ▼
  GitLab: haan, scope = project_id X, permission = pull/push (job ke permissions se)
       │
       ▼
  Push allowed (sirf us project ke path pe)
```

| Variable | Value | Kaam |
|---|---|---|
| `$CI_REGISTRY` | `registry.gitlab.com` ya `gitlab.example.com` | Registry hostname |
| `$CI_REGISTRY_IMAGE` | `registry.gitlab.com/myorg/backend/api` | Project ka image base path |
| `$CI_JOB_TOKEN` | short-lived secret | Auth password (username = `gitlab-ci-token`) |
| `$CI_COMMIT_SHA` | commit SHA | Image tag (immutable) |

> ⚠️ **Production Pitfall #1:** `CI_JOB_TOKEN` **job ke khatam hote hi expire** ho jaata hai. Agar tumhara build script token ko cache karke baad mein use kare, toh fail hoga. Aur **cross-project push** ke liye `CI_JOB_TOKEN` default mein allow nahi karta — target project mein "CI/CD job token allowlist" mein source project ko add karna padta hai (GitLab 16+ mein default restricted hai security ke liye).
>
> ⚠️ **Pitfall #2:** Registry storage **local disk** pe default hai. Prod mein ye **disaster** hai — node crash = saare images gaye. Hamesha **Object Storage (S3/MinIO/GCS)** configure karo `registry['storage']` mein. Aur `registry['enable'] = true` rakho, par `gitlab.rb` mein storage backend explicitly set karo.
>
> ⚠️ **Pitfall #3:** `CI_REGISTRY_IMAGE` mein agar tum subgroup use karte ho, toh path `group/subgroup/project` banta hai — logon ko lagta hai `group/project` hoga aur push 404 deta hai. `echo $CI_REGISTRY_IMAGE` se verify karo pehle.

#### ✅ Topic 2 — Key Takeaways / Interview Questions
- **Q:** "GitLab push ka flow batao?" → Nginx → Workhorse (raw stream) → Gitaly (gRPC, objects write) → webhook → Sidekiq (pipeline create) → Redis queue → Runner pick.
- **Q:** "RAM 6GB se 2.5GB kaise?" → Puma workers 2, Sidekiq concurrency 5, Prometheus/Grafana/ClamAV/Mattermost OFF, PG shared_buffers 256MB, Redis cap 200MB. Par Puma ≥2 aur memory killer ON rakho.
- **Q:** "CI_JOB_TOKEN kya hai?" → Per-job, short-lived, auto-injected token. Username `gitlab-ci-token`, password `$CI_JOB_TOKEN`. Cross-project push ke liye allowlist chahiye.
- **Q:** "Registry path kaise map hota hai?" → `registry.host/group/subgroup/project:tag`. Storage default local disk — prod mein Object Storage (S3/MinIO) mandatory.

---

## 📘 TOPIC 3 — GitLab Runner Architecture & Executors

### 3.1 Runner Communication Flow — Long-Polling (Pull) Mechanism

Ye concept **interview favourite** hai. Runner GitLab se **connect nahi karta** (push nahi); balki Runner **poll karta hai** (pull). Isse Runner ko public IP/ports ki zaroorat nahi — firewall ke peeche bhi chal jaata hai.

```
┌──────────────┐                              ┌──────────────────┐
│  GitLab      │   1. POST /api/v4/jobs/request│  GitLab Runner   │
│  Server      │ ◄────────────────────────────│  (poller)        │
│  (Puma/      │                              │                  │
│   Sidekiq)   │   2. 202 Accepted (empty)    │  long-poll       │
│              │ ────────────────────────────►│  timeout ~3s     │
│              │      "koi job nahi"          │  repeat          │
│              │                              │                  │
│              │   3. POST /jobs/request      │  (every ~3s)     │
│              │ ◄────────────────────────────│                  │
│              │      4. 200 OK + job payload │                  │
│              │ ────────────────────────────►│  (script, vars,  │
│              │                              │   image, etc.)   │
│              │                              │                  │
│              │   5. PATCH /jobs/:id (trace) │  job chalaata hai│
│              │ ◄────────────────────────────│  (stream logs)   │
│              │      6. POST /jobs/:id       │                  │
│              │ ◄────────────────────────────│  final status    │
│              │         (success/failed)     │  (PATCH)         │
└──────────────┘                              └──────────────────┘

KEY: Runner hamesha INITIATOR hai. GitLab kabhi Runner ko connect nahi karta.
     Isliye Runner NAT/firewall ke peeche bhi kaam karta hai.
```

**`config.toml` — registration aur concurrency:**

```toml
# /etc/gitlab-runner/config.toml

concurrent = 4              # ← GLOBAL: ek runner kitne jobs parallel chala sakta hai
check_interval = 3          # ← poll frequency (seconds), default 3

[[runners]]
  name = "shared-docker-runner"
  url = "https://gitlab.example.com"
  token = "GLRT-xxxxx..."          # registration token (deprecated)
  # GitLab 16+: authentication via "runner authentication token" better hai
  executor = "docker"
  [runners.docker]
    image = "alpine:latest"
    privileged = false
    volumes = ["/cache"]
  [runners.cache]
    Type = "s3"                    # distributed cache (prod)
    [runners.cache.s3]
      ServerAddress = "s3.amazonaws.com"
      BucketName = "gitlab-runner-cache"
```

```
Registration flow (once):
  gitlab-runner register \
    --url https://gitlab.example.com \
    --token "glrt-xxxx" \        # admin se mila token
    --executor docker \
    --docker-image alpine:latest
        │
        ▼
  Runner → GitLab API: "mujhe register karo" (token verify)
  GitLab → DB mein runner row create, authentication token wapas
  Runner → config.toml mein [[runners]] entry likhta hai
        │
        ▼
  Ab Runner long-poll shuru: POST /jobs/request with its token
```

| Config | Default | Kaam | Pitfall |
|---|---|---|---|
| `concurrent` (global) | 1 | Ek runner kitne jobs parallel | Zyada = host overload; kam = queue backlog |
| `check_interval` | 3s | Poll frequency | Kam = CPU waste; zyada = job pickup delay |
| `token` | — | Runner identity | Leak = koi bhi tumhare runner pe job chala sakta hai |
| `[runners.cache]` | none | Distributed caching | Na ho toh har job deps re-download karta hai |

> ⚠️ **Production Pitfall:** `check_interval` bahut kam (e.g. 1s) rakhne se **GitLab API pe load** badhta hai (har runner har second poll kar raha hai). Aur agar bahut zyada (e.g. 60s) rakha, toh jobs **pick hone mein 1 minute delay**. Sweet spot: 3s.
>
> ⚠️ **Pitfall #2:** Runner token leak ho gaya toh attacker **tumhare runner pe arbitrary code** chala sakta hai (kyunki Runner host pe execute karta hai). Docker executor mein ye container ke andar hota hai, par **shell executor** mein seedha host pe — isliye shell executor production mein **avoid** karo.

---

### 3.2 Executors Compared — Shell vs Docker vs Kubernetes

```
┌─────────────┬──────────────────┬──────────────────┬──────────────────┐
│   SHELL     │     DOCKER       │   KUBERNETES     │
│  executor   │    executor      │    executor      │
├─────────────┼──────────────────┼──────────────────┼
│ Job directly│ Runner host pe   │ K8s cluster mein │
│ host pe     │ docker run se    │ Pod banata hai   │
│ execute     │ ephemeral        │ per job          │
│ karta hai   │ container        │                  │
│             │                  │                  │
│ ┌─────────┐ │ ┌──────────────┐ │ ┌──────────────┐ │
│ │ Host OS │ │ │ Runner Host  │ │ │  K8s Node    │ │
│ │ ┌─────┐ │ │ │ ┌──────────┐ │ │ │ ┌──────────┐ │ │
│ │ │ Job │ │ │ │ │Job Ctnr  │ │ │ │ │ Job Pod  │ │ │
│ │ └─────┘ │ │ │ └──────────┘ │ │ │ └──────────┘ │ │
│ └─────────┘ │ └──────────────┘ │ └──────────────┘ │
│ NO isolation│ Container        │ Pod isolation    │
│             │ isolation        │ + scheduling     │
└─────────────┴──────────────────┴──────────────────┘
```

| | Shell | Docker | Kubernetes |
|---|---|---|---|
| Isolation | ❌ None (host pe direct) | ✅ Container | ✅ Pod |
| Setup | Easy (bas host pe install) | Docker daemon chahiye | K8s cluster chahiye |
| Performance | Fastest (no overhead) | Medium (container spin-up) | Medium (Pod scheduling) |
| Autoscaling | ❌ Manual | ❌ (Docker-Machine se possible, deprecated) | ✅ (cluster autoscaler) |
| Security | ❌❌ Dangerous (shared host) | ✅ Good | ✅✅ Best (namespace, RBAC, PSP) |
| Image control | ❌ Host ka environment | ✅ Per-job image | ✅ Per-job image |
| Use case | Dev/testing, trusted | **Self-hosted CI standard** | Cloud-native, scale |
| Cache | Host disk | Volume mount | PVC / S3 |

> ⚠️ **Production Pitfall:** Shell executor = **zero isolation**. Ek malicious ya buggy job host ka `/etc/passwd` bhi modify kar sakta hai, ya dusre project ke files padh sakta hai. Multi-tenant ya security-sensitive environment mein shell executor **kabhi use mat karo**. Docker/K8s hi jao.

---

### 3.3 Under the Hood — Docker Executor ka Step-by-Step

Jab Runner ek job pick karta hai (Docker executor), toh ye hota hai:

```
STEP-BY-STEP (Docker executor):

1. Runner ko job mila (POST /jobs/request → 200 OK with payload)
   payload = { image: "python:3.11", script: [...], variables: {...} }

2. Runner host ke Docker daemon ko command bhejta hai:
   docker run -d \
     --name runner-abc123-build-job \
     -e CI_PROJECT_PATH=myorg/app \
     -e CI_COMMIT_SHA=e8d1... \
     -e CI_JOB_TOKEN=glrt-xxx \
     -v /cache:/cache \
     -v /builds:/builds \
     python:3.11 \
     /bin/sh -c 'git clone ... && python -m pytest'

3. Docker daemon image pull karta hai (agar local nahi hai):
   docker pull python:3.11  (registry se)

4. Container start hota hai → Runner container ke andar:
   ┌─────────────────────────────────────────────┐
   │  Job Container (python:3.11)                │
   │  ├─ git clone $CI_REPOSITORY_URL            │
   │  ├─ checkout $CI_COMMIT_SHA                 │
   │  ├─ run script steps                        │
   │  └─ upload artifacts/logs to GitLab         │
   └─────────────────────────────────────────────┘

5. Runner container ke logs stream karta hai:
   docker logs -f runner-abc123 → PATCH /jobs/:id/trace (GitLab ko)

6. Job khatam → exit code capture → POST /jobs/:id (success/failed)

7. Cleanup: docker rm -f runner-abc123
   (garbage collection: docker system prune periodic)
```

**Helper aur build containers — workspace sharing:**

```
Docker executor mein 2 tarah ke containers:

HELPER CONTAINER (pehle wala):
  - Job container ke saath share karta hai /builds volume
  - Git clone karta hai (helper image = gitlab-runner-helper)
  - Phir job container usi /builds pe code milta hai

BUILD CONTAINER (tumhara image, e.g. python:3.11):
  - Script steps run karta hai
  - /builds mount pe code available

WORKSPACE FLOW:
  ┌──────────────┐   clone    ┌──────────────────┐
  │ Helper Ctnr  │ ─────────► │ /builds/myorg/app│  (shared volume)
  │ (git)        │            │ (checkout)       │
  └──────────────┘            └────────┬─────────┘
                                       │ mount
                                       ▼
                              ┌──────────────────┐
                              │ Build Ctnr       │
                              │ (python:3.11)    │
                              │ runs script      │
                              └──────────────────┘
```

> ⚠️ **Production Pitfall:** Docker executor **host ke Docker daemon** pe depend karta hai. Agar Runner khud ek container mein chal raha hai (common deployment), toh usse **host ka `/var/run/docker.sock` mount** karna padta hai — aur ye **security risk** hai (Topic 3.4 mein detail). Bina socket mount ke, Runner apne andar docker nahi chala payega.
>
> ⚠️ **Pitfall #2:** `--restart unless-stopped` nahi lagaya toh host reboot pe Runner gaye. Aur **garbage collection** (`gitlab-runner verify` + `docker system prune`) periodic mat karo toh disk full ho jaati hai — dead containers aur images jamte rehte hain.

---

### 3.4 Building Containers in CI — DinD vs Socket Bind vs Kaniko

Jab tumhara CI job **khud ek Docker image build** kare (e.g. app ka image banao), toh 3 options hain. Har ek ka **security aur performance trade-off** alag hai.

```
OPTION A: Docker-in-Docker (dind)
┌────────────────────────────────────────────┐
│  Runner Host                               │
│  ┌──────────────────────────────────────┐  │
│  │  Job Container (privileged=true)     │  │
│  │  ┌────────────────────────────────┐  │  │
│  │  │  Inner Docker Daemon (dind)    │  │  │  ← NESTED daemon
│  │  │  docker build / docker push    │  │  │
│  │  └────────────────────────────────┘  │  │
│  └──────────────────────────────────────┘  │
└────────────────────────────────────────────┘
  • Job container PRIVILEGED chahiye (nested daemon ke liye)
  • Isolation toot-ta hai (privileged = host kernel access)

OPTION B: Docker Socket Binding
┌────────────────────────────────────────────┐
│  Runner Host                               │
│  ┌──────────────┐   mount /var/run/        │
│  │ Docker       │◄──docker.sock──────────┐ │
│  │ Daemon (host)│                         │ │
│  └──────────────┘   ┌──────────────────┐ │ │
│                      │ Job Container    │ │ │
│                      │ docker build ────┘ │ │
│                      │ (talks to host     │ │
│                      │  daemon via sock)  │ │
│                      └──────────────────┘  │
└────────────────────────────────────────────┘
  • Job container privileged NAHI, lekin host daemon ka FULL access
  • Socket = root-equivalent on host

OPTION C: Kaniko (daemonless/rootless)
┌────────────────────────────────────────────┐
│  Runner Host                               │
│  ┌──────────────────────────────────────┐  │
│  │  Job Container (unprivileged)        │  │
│  │  /executor --dockerfile Dockerfile   │  │
│  │     --context . --destination img    │  │
│  │  (userspace mein layers build,       │  │
│  │   NO daemon needed)                  │  │
│  └──────────────────────────────────────┘  │
└────────────────────────────────────────────┘
  • Koi daemon nahi, koi privileged nahi
  • BuildKit-style, rootless-friendly
```

| | Docker-in-Docker (dind) | Socket Binding | Kaniko |
|---|---|---|---|
| Privileged needed? | ✅ Haan (nested daemon) | ❌ Nahi | ❌ Nahi |
| Security risk | **High** — privileged container = host kernel escape | **High** — socket = host Docker root | **Low** — daemonless, unprivileged |
| Performance | Medium (image pull nested, cache alag) | Fast (host daemon cache share) | Slower build (no daemon cache), lekin parallel ok |
| Image cache | Inner daemon ka apna cache (host se alag) | Host daemon ka cache (shared, faster) | No daemon cache (per-build re-fetch) |
| Rootless-friendly | ❌ | ❌ (socket root) | ✅ |
| K8s compatible | ❌ (privileged pod) | ❌ | ✅ (default) |
| BuildKit features | ✅ full | ✅ full | ⚠️ partial (some Dockerfile edge cases) |
| GitLab recommendation | Allowed but discouraged | Discouraged | **Preferred for security** |

**Config examples:**

```yaml
# ── OPTION A: dind ──
build_dind:
  image: docker:24
  services:
    - docker:24-dind
  variables:
    DOCKER_TLS_CERTDIR: "/certs"
  script:
    - docker build -t $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA .
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA
```

```toml
# config.toml for dind service:
[[runners]]
  executor = "docker"
  [runners.docker]
    privileged = true        # ← dind ke liye ZAROORI (security risk)
    volumes = ["/cache"]
```

```yaml
# ── OPTION B: Socket Binding ──
build_sock:
  image: docker:24
  variables:
    DOCKER_HOST: unix:///var/run/docker.sock
  script:
    - docker build -t $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA .
    - docker push $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA
```

```toml
# config.toml for socket bind:
[[runners]]
  executor = "docker"
  [runners.docker]
    privileged = false
    volumes = [
      "/cache",
      "/var/run/docker.sock:/var/run/docker.sock"   # ← host socket mount
    ]
```

```yaml
# ── OPTION C: Kaniko (RECOMMENDED) ──
build_kaniko:
  image: gcr.io/kaniko-project/executor:latest
  script:
    - mkdir -p /kaniko/.docker
    - echo "{\"auths\":{\"$CI_REGISTRY\":{\"auth\":\"$(echo -n ${CI_REGISTRY_USER}:${CI_REGISTRY_PASSWORD} | base64)\"}}}" > /kaniko/.docker/config.json
    - /kaniko/executor
      --context $CI_PROJECT_DIR
      --dockerfile $CI_PROJECT_DIR/Dockerfile
      --destination $CI_REGISTRY_IMAGE:$CI_COMMIT_SHA
```

> ⚠️ **Production Pitfall #1 (dind):** `privileged = true` = container ko host ke **saare devices, kernel capabilities** mil jaate hain. Ek CVE (e.g. container escape) se attacker **host root** ban jaata hai. Multi-tenant GitLab mein ye **unacceptable** hai.
>
> ⚠️ **Pitfall #2 (Socket bind):** `/var/run/docker.sock` mount = **root on host**. Kyunki Docker daemon root pe chalta hai, socket ke through koi bhi container host ke saare containers/images/deamons control kar sakta hai. Ye **privileged se bhi bura** hai — koi isolation hi nahi.
>
> ⚠️ **Pitfall #3 (Kaniko):** Kaniko **daemonless** hai isliye safe, lekin **build speed slower** hai (cache nahi, layers userspace mein banta hai). Aur kuch advanced Dockerfile features (e.g. `RUN --mount=type=cache`, BuildKit secrets) Kaniko support nahi karta. Trade-off: security vs performance/features.
>
> ⚠️ **Pitfall #4:** Kaniko mein auth ke liye `config.json` banana padta hai — agar tum `CI_JOB_TOKEN` use kar rahe ho, toh `CI_REGISTRY_USER` = `gitlab-ci-token` aur password = `$CI_JOB_TOKEN`. Base64 encode karke `auths` mein daalo. Galat encode = 401 Unauthorized.

#### ✅ Topic 3 — Key Takeaways / Interview Questions
- **Q:** "Runner GitLab se kaise baat karta hai?" → **Long-polling (pull)**. Runner `POST /jobs/request` bhejta hai har ~3s; GitLab kabhi Runner ko connect nahi karta. Isliye Runner NAT/firewall ke peeche bhi chalega.
- **Q:** "Shell vs Docker vs K8s executor?" → Shell = no isolation (avoid prod); Docker = container isolation (self-hosted standard); K8s = Pod isolation + autoscaling (cloud-native best).
- **Q:** "Docker executor mein kya hota hai?" → Runner host daemon ko `docker run` bhejta hai → helper container git clone karta hai → build container `/builds` share karke script chalata hai → logs stream → cleanup.
- **Q:** "dind vs socket vs Kaniko?" → dind = privileged (kernel escape risk); socket = root-on-host (worst); Kaniko = daemonless/rootless (safest, slower build). **Prod mein Kaniko preferred.**

---

## 📘 TOPIC 4 — Docker Networking Traps in Self-Hosted CI/CD

### 4.1 Custom Bridge Networks & Embedded DNS

Docker networking ka **sabse important rule** jo log miss karte hain:

> **Embedded DNS (container name resolution) SIRF custom bridge networks pe kaam karta hai, default `bridge` network pe NAHI.**

```
DEFAULT BRIDGE (docker0):
┌─────────────────────────────────────────┐
│  docker0 (172.17.0.1)                   │
│  ┌─────────┐  ┌─────────┐              │
│  │ gitlab  │  │ sonarq  │              │
│  │172.17.0.2│ │172.17.0.3│             │
│  └─────────┘  └─────────┘              │
│  • IP se communicate kar sakte ho       │
│  • NAME se nahi (no embedded DNS) ❌    │
│  • ping sonarqube → FAIL               │
└─────────────────────────────────────────┘

CUSTOM BRIDGE (gitlab-net):
┌─────────────────────────────────────────┐
│  gitlab-net (172.16.239.1)              │
│  ┌─────────┐  ┌─────────┐  ┌────────┐ │
│  │ gitlab  │  │ sonarq  │  │ vault  │ │
│  └────┬────┘  └────┬────┘  └───┬────┘ │
│       │             │           │      │
│       └──── embedded DNS (127.0.0.11) ┘│
│  • http://gitlab, http://sonarqube ✅  │
│  • Name → IP auto-resolve              │
└─────────────────────────────────────────┘
```

```bash
# Custom network banao:
docker network create gitlab-net

# Services usi network pe attach karo:
docker run -d --name gitlab --network gitlab-net gitlab/gitlab-ce
docker run -d --name sonarqube --network gitlab-net sonarqube
docker run -d --name vault --network gitlab-net vault

# Ab gitlab container se:
docker exec gitlab ping sonarqube   # ✅ kaam karega (embedded DNS)
docker exec gitlab curl http://vault:8200  # ✅
```

| Network type | Name resolution | Use case |
|---|---|---|
| Default `bridge` (docker0) | ❌ IP only | Legacy, single container |
| Custom bridge | ✅ Embedded DNS (127.0.0.11) | **Self-hosted stack (gitlab+runner+sonar+vault)** |
| `host` | ❌ (container host network use karta hai) | Performance, port conflicts |
| Overlay (Swarm) | ✅ Service discovery | Multi-host |

---

### 4.2 The "Spawned Job Container" Network Trap — YE SABSE BADI PITFALL HAI

Ab imagine karo: tumhara **GitLab Runner khud ek container** hai jo `gitlab-net` pe hai. Wo `http://gitlab` resolve kar leta hai. Lekin jab wo ek **job container spawn** karta hai (Docker executor), toh **wo job container default `bridge` network pe jaata hai** — aur wahan embedded DNS nahi hai!

```
THE TRAP:
┌──────────────────────────────────────────────────────────────┐
│  Runner Host                                                 │
│                                                              │
│  ┌─────────────────┐                                         │
│  │ gitlab-net       │  ← Runner container YAHAN hai         │
│  │ ┌─────────────┐ │     http://gitlab ✅ resolve            │
│  │ │ Runner Ctnr │ │     http://sonarqube ✅                 │
│  │ │ (on net)    │ │                                         │
│  │ └──────┬──────┘ │                                         │
│  └────────┼────────┘                                         │
│           │ docker run (spawn job)                           │
│           ▼                                                   │
│  ┌─────────────────┐                                         │
│  │ default bridge   │  ← Job container YAHAN spawn hota hai │
│  │ (docker0)        │     (NO embedded DNS!) ❌              │
│  │ ┌─────────────┐ │                                         │
│  │ │ Job Ctnr    │ │  curl http://gitlab → Could not resolve │
│  │ │ (python)    │ │  curl http://sonarqube → FAIL           │
│  │ └─────────────┘ │  curl http://vault → FAIL               │
│  └─────────────────┘                                         │
│                                                              │
│  ❌❌❌ JOB CONTAINER CAN'T REACH SELF-HOSTED SERVICES ❌❌❌   │
└──────────────────────────────────────────────────────────────┘
```

**Root cause:** Docker executor `docker run` karta hai **bina `--network` flag** ke, toh job container default `bridge` pe jaata hai. Default bridge pe embedded DNS nahi hota. Isliye `http://gitlab`, `http://sonarqube`, `http://vault` — sab **resolve fail**.

**Symptoms (logon ko confuse karta hai):**
```
$ curl http://gitlab
curl: (6) Could not resolve host: gitlab     ← DNS fail

$ curl http://172.16.239.2
# kaam karega (IP se), lekin IP dynamic hai, brittle hai

$ docker exec runner-container ping gitlab
# ✅ kaam karega (runner custom network pe hai)

$ docker exec job-container ping gitlab
# ❌ FAIL (job default bridge pe hai)
```

---

### 4.3 The Fix — `config.toml` mein `network_mode`, `extra_hosts`, `volumes`

Teen solutions hain, **best practice combination** ke saath:

#### Fix 1: `network_mode` — job ko custom network pe daalo

```toml
# /etc/gitlab-runner/config.toml
[[runners]]
  name = "docker-runner"
  url = "https://gitlab.example.com"
  token = "glrt-xxxx"
  executor = "docker"

  [runners.docker]
    image = "alpine:latest"
    privileged = false
    network_mode = "gitlab-net"        # ← KEY FIX: job container custom network pe
    volumes = [
      "/cache",
      "/var/run/docker.sock:/var/run/docker.sock"   # agar socket bind use kar rahe ho
    ]
    # DNS: custom network pe embedded DNS (127.0.0.11) auto milega
    dns = ["127.0.0.11", "8.8.8.8"]    # embedded DNS first, public fallback
```

```
AB:
  ┌─────────────────┐
  │ gitlab-net       │
  │ ┌─────────────┐ │
  │ │ Runner Ctnr │ │
  │ └─────────────┘ │
  │ ┌─────────────┐ │  ← job bhi ab YAHAN
  │ │ Job Ctnr    │ │     http://gitlab ✅
  │ │ (on net)    │ │     http://sonarqube ✅
  │ └─────────────┘ │     http://vault ✅
  └─────────────────┘
```

#### Fix 2: `extra_hosts` — manual hostname→IP mapping (fallback / cross-network)

Agar `network_mode` se kaam na bane (e.g. job container alag network pe hai lekin gitlab dusre pe), toh **manual hosts entry** daalo:

```toml
  [runners.docker]
    image = "alpine:latest"
    network_mode = "gitlab-net"
    extra_hosts = [
      "gitlab:172.16.239.2",         # ← static mapping (IP ya host gateway)
      "sonarqube:172.16.239.3",
      "vault:172.16.239.4",
      "host.docker.internal:host-gateway"   # host ke services ke liye
    ]
```

```
extra_hosts = /etc/hosts entries inject karta hai job container mein:
  172.16.239.2   gitlab
  172.16.239.3   sonarqube
  172.16.239.4   vault
  → curl http://gitlab ✅ (ab DNS ki zaroorat nahi, hosts file se resolve)
```

> `host.docker.internal:host-gateway` — ye **Linux pe bhi** kaam karta hai ab (Docker 20.10+). Job container se host machine ke ports (e.g. host pe chal raha Postgres) tak jaane ke liye.

#### Fix 3: `volumes` — socket aur cache share

```toml
  [runners.docker]
    volumes = [
      "/cache",                                    # runner cache dir
      "/var/run/docker.sock:/var/run/docker.sock",  # agar dind/sock build karna hai
      "/builds:/builds"                             # workspace (optional explicit)
    ]
```

#### Complete production-ready `config.toml`:

```toml
concurrent = 4
check_interval = 3

[[runners]]
  name = "self-hosted-docker-runner"
  url = "https://gitlab.example.com"
  token = "glrt-xxxxxxxx"
  executor = "docker"

  [runners.docker]
    image = "alpine:latest"
    privileged = false
    network_mode = "gitlab-net"                    # ← custom network
    dns = ["127.0.0.11", "8.8.8.8"]                # embedded + public
    extra_hosts = [
      "gitlab:172.16.239.2",
      "sonarqube:172.16.239.3",
      "vault:172.16.239.4",
      "host.docker.internal:host-gateway"
    ]
    volumes = [
      "/cache",
      "/var/run/docker.sock:/var/run/docker.sock"
    ]
    shm_size = "256mb"                             # /dev/shm (chrome/selenium ke liye)

  [runners.cache]
    Type = "s3"
    Shared = true
    [runners.cache.s3]
      ServerAddress = "minio.example.com:9000"
      AccessKey = "AKIA..."
      SecretKey = "..."
      BucketName = "gitlab-runner-cache"
      Insecure = false
```

```bash
# Apply:
sudo systemctl restart gitlab-runner
# Verify:
gitlab-runner verify
```

#### Alternative Fix: `network_mode = "host"`

```toml
  [runners.docker]
    network_mode = "host"    # ← job container host ka network use karega
```

```
PROFIT:  http://gitlab resolve hoga (host ke /etc/hosts ya DNS se)
         Port conflicts nahi (host network)
LOSS:    ❌❌❌ SECURITY — job container host ke saare ports dekh sakta hai,
         localhost:25 (SMTP), localhost:5432 (DB) sab accessible!
         Isolation ZERO. Multi-tenant mein KABHI mat karo.
```

| Fix | Kaam karta hai | Security | Complexity | Recommendation |
|---|---|---|---|---|
| `network_mode = "gitlab-net"` | ✅ Name resolution | ✅ Isolated | Low | **BEST — use this** |
| `extra_hosts` (static IPs) | ✅ (hosts file) | ✅ | Medium | Fallback / cross-network |
| `network_mode = "host"` | ✅ | ❌❌ No isolation | Low | Avoid in prod |
| IP hardcode in scripts | ✅ | ✅ | High (brittle) | ❌ Never |

> ⚠️ **Production Pitfall #1:** `network_mode = "gitlab-net"` set karne ke baad **Runner container khud bhi usi network pe hona chahiye** (ya kam se kam Docker daemon wahi network dekh sake). Agar Runner ek alag network pe hai aur `gitlab-net` nahi jaanta, toh `docker run --network gitlab-net` fail hoga ("network not found").
>
> ⚠️ **Pitfall #2:** `extra_hosts` mein **static IP** daalna brittle hai — agar `gitlab` container restart ho gaya toh IP badal sakta hai (172.16.239.2 → 172.16.239.5). Better: **custom network pe rakho (Fix 1)** jahan embedded DNS dynamic IP resolve karta hai. `extra_hosts` sirf fallback/cross-network ke liye.
>
> ⚠️ **Pitfall #3:** Container Registry (`$CI_REGISTRY`) bhi isi network trap mein fas jaata hai. Job container se `docker push $CI_REGISTRY_IMAGE` karne ke liye, `gitlab.example.com` resolve hona chahiye. Agar GitLab public hostname pe hai, toh DNS theek hai. Lekin **self-hosted** mein agar tum `http://gitlab` (short name) use kar rahe ho registry ke liye, toh `network_mode = "gitlab-net"` zaroori hai — warna push fail.
>
> ⚠️ **Pitfall #4:** `dns = ["127.0.0.11"]` — ye embedded DNS ka address hai. Lekin agar tum `network_mode = "host"` use kar rahe ho, toh `127.0.0.11` **available nahi** (host network pe Docker DNS nahi hota). Isliye `host` mode pe `extra_hosts` ya `/etc/resolv.conf` rely karna padta hai.

#### ✅ Topic 4 — Key Takeaways / Interview Questions
- **Q:** "Docker embedded DNS kahan kaam karta hai?" → **Sirf custom bridge networks** pe. Default `bridge` (docker0) pe name resolution nahi hota, sirf IP.
- **Q:** "Runner `http://gitlab` resolve kar leta hai lekin job container kyun nahi?" → Kyunki job container **default bridge** pe spawn hota hai (bina `--network` flag ke). Fix: `config.toml` mein `network_mode = "gitlab-net"`.
- **Q:** "`network_mode` vs `extra_hosts` vs `host`?" → `network_mode=custom` = best (isolated + DNS); `extra_hosts` = static mapping fallback; `host` = no isolation (avoid).
- **Q:** "Registry push fail kyun hota hai CI mein?" → Job container default bridge pe hai, `gitlab.example.com` ya short name `gitlab` resolve nahi ho raha. `network_mode` fix karta hai.

---

## 🎯 MASTER SUMMARY — Cross-Topic Production Checklist

```
╔══════════════════════════════════════════════════════════════╗
║           DEVSECOPS SELF-HOSTED CI/CD — GOLDEN RULES          ║
╠══════════════════════════════════════════════════════════════╣
║ 1. Git: Pre-commit gitleaks + CI history scan.               ║
║    Secret leak = ROTATE first, then filter-repo.             ║
║ 2. Branching: Trunk-based, short-lived, feature flags.       ║
║    Tag pe rebuild mat karo — SHA image re-tag karo.          ║
║ 3. GitLab: Puma≥2, Sidekiq≤5, Prometheus/ClamAV OFF          ║
║    (external monitoring jodo). Memory killer ON.             ║
║ 4. Registry: Object storage (S3/MinIO), CI_JOB_TOKEN         ║
║    cross-project allowlist check karo.                       ║
║ 5. Runner: Long-poll (pull). Shell executor AVOID.           ║
║    Token leak = host compromise.                             ║
║ 6. Build: Kaniko > dind > socket. Privileged = red flag.     ║
║ 7. Network: network_mode="custom-net" for jobs.              ║
║    Default bridge = no DNS = job fail.                       ║
║ 8. Always: --force-with-lease, not --force.                  ║
║    GPG-sign annotated tags.                                  ║
╚══════════════════════════════════════════════════════════════╝
```

**Top 5 Interview "gotcha" questions jo ye guide cover karti hai:**
1. *"Delete secret = safe?"* → Nahi, Git immutable history. Gitleaks full history scan.
2. *"Runner GitLab ko kaise pata hai job ready hai?"* → Nahi pata; Runner **poll** karta hai (pull model).
3. *"Job container `http://gitlab` resolve kyun nahi karta?"* → Default bridge pe spawn, no embedded DNS. Fix: `network_mode`.
4. *"dind vs Kaniko — kya choose karoge?"* → Kaniko (daemonless, unprivileged). dind = privileged = escape risk.
5. *"GitLab 6GB RAM kyun kha raha hai?"* → Default Puma workers + Sidekiq 20 + Prometheus + ClamAV. Tune: workers 2, concurrency 5, monitoring off.

---

*Saved on 2026-12-08 for future reference.*
