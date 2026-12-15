# 🎧 DevSecOps Deep-Dive Study Guide — DAY 8
### OWASP ZAP DAST Deep Dive • ZAP-in-CI on kind + NodePort • Gates, Triage & the DAST Debt Burndown

> **Assumed (Day 1-7 done):** Templates v1.3.0 (Kaniko digest + dotenv, Trivy/Kubescape), Vault JWT/OIDC handshake, per-cluster `gitlab-deployer` RBAC, promotion DAG (dev auto → stage/prod manual), smoke tests + auto-rollback, CE gate pattern (manual jobs + protected refs + pipelines-must-succeed), egress reality (pypi blocked, Docker Hub OK, ghcr.io UNKNOWN).

> **⚠️ Note on this prompt:** Tumhara Day-8 message truncated tha (formal topic headers missing) — maine scope tumhare lab spec + gotchas + coordination notes se reconstruct kiya hai: (1) ZAP fundamentals & modes, (2) ZAP-in-CI is stack pe, (3) Gates/triage/metrics/runbook. Agar tumhare paas original topic list hai, diff batana.

> **Version pins (deploy se pehle VERIFY karo):**
> - `ghcr.io/zaproxy/zaproxy:2.15.0` — ★ **egress flag: ghcr.io reachability Day 5 se UNKNOWN hai!** Docker Hub mirror image: `zaproxy/zap-stable:2.15.0` (**verify exact tag on Docker Hub**) — tumhare stack ke liye **Docker Hub wala pin primary rakho**, ghcr wala fallback.
> - Vulnerable scan target: `bkimminich/juice-shop:18.0.0` (**verify current tag**) — lab me use.
> - `alpine/k8s:1.31.4`, `kindest/node:v1.31.4` (Day 7).

---

## 📑 Table of Contents

1. [ZAP Fundamentals — Scan Modes, Alerts & the DAST Model](#topic-1)
2. [ZAP-in-CI on Our Stack — Target Reachability, API Scan, NodePort Path](#topic-2)
3. [Gates, Placement, Triage, Metrics & the 3 a.m. Runbook](#topic-3)
4. [Top 5 Interview Gotchas for Day 8](#gotchas)
5. [Lab (30-45 min): Wire ZAP, Triage Honestly, Break-It, Evidence Chain](#lab)

---

<a id="topic-1"></a>
# TOPIC 1: ZAP Fundamentals — Scan Modes, Alerts & the DAST Model

---

## 1.1 What ZAP Is (and the CE-tier trap)

**OWASP ZAP (Zed Attack Proxy) = OSS dynamic application security testing (DAST) tool.** Tumhare apps ko **deploy hone ke baad, live HTTP pe** attack karta hai — source code nahi dekhta, **running behavior** dekhta hai. Yehi iska value hai: Wo bugs jo static analysis me dikh hi nahi rahe (auth bypass, missing headers, XSS reflection, insecure cookies) — runtime pe pakadta hai.

**GitLab DAST tier trap (guardrail):** GitLab ka **built-in DAST analyzer Premium/Ultimate-tier feature hai** (CE me nahi — verify exact tier scope on docs). **Never assume a DAST toggle exists in CE.** Tumhara path: **open-source ZAP directly in CI jobs** — same capability, zero tier dependency. Ye Top-5 gotcha #1 hai.

### SAST vs SCA vs DAST — triangulation (Day 4-5 recall, ab third leg)

```
                 SAST (SonarQube)          SCA (Trivy fs/image)      DAST (ZAP)
                 ───────────────           ─────────────────         ──────────
Kya dekhta hai   Source code               Dependencies (CVEs)       RUNNING app (HTTP)
Kab              Test stage (main)         Test + post-build         Post-deploy (live)
Kya pakadta      Code patterns, bugs       Known vulns in packages   Runtime flaws:
                 smells, hotspots                                    missing security
                                                                     headers, XSS, auth
                                                                     issues, cookie flags
Kya MISS karta   Runtime config, infra,    App logic flaws           Source-level issues,
                 taint (CE)                custom logic              (context blind)
                 ─────────────────────────────────────────────────────────────
                 ★ TEENO ka intersection = coverage. Ek bhi leg kaam nahi
                   kare to blind spot ban jaata hai (triangulation map, Topic 3).
```

---

## 1.2 ZAP Scan Modes — Which Mode When

| Mode | Script (image ke andar `/zap/`) | Kya karta hai | Kab (tumhare stack me) |
|---|---|---|---|
| **Baseline** | `zap-baseline.py` | **Passive scan only** — proxy karta hai, spider thoda, existing traffic analyze. App ko actively attack nahi karta | Pehla DAST rollout, prod-adjacent targets, fast smoke-grade |
| **API scan** | `zap-api-scan.py` | **OpenAPI/Swagger definition** ko parse karke **har endpoint pe active + passive scan** — structured API testing | ★ **python-order-service ka primary mode** (FastAPI auto-`/openapi.json` deta hai!) |
| **Full scan** | `zap-full-scan.py` | Spider + active attack (traditional web apps, forms, AJAX) | Web frontend hoga to (Day 8+); API-first apps ke liye overkill/noisy |

**Alert anatomy (har finding ka structure):**

| Field | Kya hai | Tumhare triage me role |
|---|---|---|
| **Alert name / rule ID** | e.g. `10035` Missing Security Header, `40018` SQL Injection (active) | Config files me rule ID se gate/suppress hota hai |
| **Risk** | Informational / Low / Medium / **High** | Gate threshold ka input (`--fail` level) |
| **Confidence** | Low / Medium / **High** | ★ False-positive filter — Low confidence + High risk = pehle verify, blind gate nahi |
| **Evidence/URL/Param** | Kahan mila | Repro/fix ke liye |
| **Solution/Reference** | ZAP ka fix guidance + links | Ticket me paste karo |

**Passive vs active — the honest difference:**

- **Passive:** traffic observe karta hai (headers, cookies, error pages) — app pe koi "attack" nahi. Safe kisi bhi env ke liye.
- **Active:** actual attack requests bhejta hai (payloads, fuzzing, injection probes) — **target ke data/state ko disturb kar sakta hai**. Isliye **active-scan prod pe KABHI NAHI** (Top-5 gotcha #3; placement policy Topic 3.1 — prod = smoke only).

---

## 1.3 The ZAP-in-DAG Flow (deployment-coupled)

```
PIPELINE (main push — Day 7 DAG me integrate):

.gitleaks_gate ──────────────────────────────── needs: []           (Day 4 hard gate)
kaniko_build ────────────────────────────────── needs: []           (digest + dotenv)
trivy_image / kubescape / sonar ─────────────── needs wiring        (Day 5/4)
deploy_dev ──────────────────────────────────── needs: [gates]      (Day 7, auto)
     │  digest abc123 deploy HUA (k8s me live)
     ▼
zap_baseline_dev / zap_api_scan_dev ─────────── needs: [deploy_dev] ★ DAST digest ke khilaaf
     │                                              (git-push se NAHI — 2.4 contract)
     ▼
smoke_dev ───────────────────────────────────── (Day 7) — parallel bhi possible
deploy_stage (manual) → [stage scans PRE-CLICK neeche — Topic 3.1]
deploy_prod (manual) → smoke_prod ONLY (active-scan prod pe KABHI NAHI — gotcha #3)
```

**Key principle (aaj ka sabse important line):** **DAST job deploy ke BAAD chalta hai — deployed DIGEST ke against, git-push ke against nahi.** Digest-coupling hi wo contract hai jo Day 10 ArgoCD cutover me survive karegi.

---

### ✅ Topic 1 — Key Takeaways

- ZAP = OSS DAST — running app ko HTTP pe test karta hai; GitLab built-in DAST **CE me nahi hai** (tier trap — verify on docs) — ZAP directly use karo.
- Triangulation: SAST (code) + SCA (deps) + DAST (runtime) — teeno ke bina blind spots.
- Modes: **Baseline (passive, safe)** / **API scan (OpenAPI-driven, FastAPI ke liye perfect)** / Full (web apps). Active scan = data-disturbing — prod pe never.
- Alerts: rule ID + **risk × confidence** — gate threshold + FP triage dono isi pe.
- DAST digest-coupled hai (deploy ke baad), git-coupled nahi — Phase-2 survival contract.

### ❓ Topic 1 — Interview Questions

1. SAST vs SCA vs DAST — kya har ek pakadta hai jo baaki miss karte hain?
2. ZAP baseline vs API scan vs full scan — kab kaunsa? FastAPI ke liye kyun API scan?
3. Risk aur confidence dono kyu track karte hain? Blind risk-gate kya galat karta?
4. Active scan prod pe kyu kabhi nahi? Kya hota hai agar kar diya?
5. GitLab CE me DAST ka path kya hai? Built-in analyzer ka tier status kya hai?

---

<a id="topic-2"></a>
# TOPIC 2: ZAP-in-CI on Our Stack — Target Reachability, API Scan, NodePort Path

---

## 2.1 The Target Reachability Path (job-container → NodePort → pod)

```
KIND NODE (container on <lab-host>, host network mapped)
┌──────────────────────────────────────────────────────────────┐
│  kind node "dev" (control-plane, kindest/node:v1.31.4)       │
│  ┌──────────────────────────────┐                            │
│  │  Pod: python-order-service   │   :8080 (UID 10001)        │
│  │  /health, /openapi.json      │◀──────────┐                │
│  └──────────────────────────────┘           │ Service        │
│                                     NodePort :30080         │
│  extraPortMappings (kind config):           │                │
│    host 30080 → node 30080 ─────────────────┘                │
└──────────────────────────────────────────────────────────────┘
        ▲ host port 30080 (<lab-host>:30080)
        │
        │ job container: extra_hosts: gitlab:host-gateway (Day 1/7)
        │ → 30080 host-gateway IP pe mapped
┌───────┴──────────────────────────────────────────────┐
│  CI JOB (devsecops-net)                              │
│  ZAP_TARGET=http://<host-gateway-ip>:30080           │
│  (ya https://gitlab-host-alias agar /etc/hosts style  │
│   env-scope variable use kar rahe ho)                 │
└───────────────────────────────────────────────────────┘
```

**kind `extraPortMappings` (host-level NodePort exposure):**

```yaml
# kind-dev.yaml me add (Day 7 config ke upar):
nodes:
- role: control-plane
  extraPortMappings:
  - containerPort: 30080
    hostPort: 30080
    protocol: TCP
  # (stage: 30081, prod: 30082 — jab stage/prod pe bhi smoke/endpoint chahiye)
```

- **ZAP_TARGET environment-scoped variable** (non-secret — Day 7 2.5 pattern): `dev` scope = `http://<lab-host>:30080`, `stage` scope = `http://<lab-host>:30081` ( jab stage cluster upar ho).
- **Verify this path in the Lab:** `curl -fsS http://<host-gateway>:30080/health` from a job container — yehi pehli sanity check hai. Agar fail: `kind get clusters`, extraPortMappings, host firewall (3 layers — job → host → node → pod).

---

## 2.2 `zap_api_scan` — OpenAPI-Driven (FastAPI ka perfect match)

```yaml
# .gitlab-ci.yml (consumer-level first proof — templates v1.4.0-candidate)
zap_api_scan_dev:
  stage: verify                    # deploy ke baad (Day 7 verify stage — smoke ke saath)
  image:
    name: zaproxy/zap-stable:2.15.0          # ★ Docker Hub pin (ghcr egress unknown — verify both)
    entrypoint: [""]                          # ZAP image wrapper scripts entrypoint override
  needs:
    - job: deploy_dev
      artifacts: false
  id_tokens: []                   # (no Vault needed — DAST ko secret nahi chahiye;
                                  #  target public-internal dev endpoint hai)
  environment:
    name: dev                      # ZAP_TARGET env-scoped variable isse aayega
  variables:
    ZAP_REPORT: "zap-api-report.html"
  script:
    - |
      curl -fsS "$ZAP_TARGET/openapi.json" > /tmp/openapi.json   # ★ FastAPI auto-generates!
      /zap/zap-api-scan.py \
        -t /tmp/openapi.json \
        -f openapi \                       # format flag (verify on docs)
        -r "$ZAP_REPORT" \
        -w "$CI_PROJECT_DIR/zap-warnings.md" \
        -I                                 # ★ exit-code semantics — Topic 3.2 (verify flag on docs)
  artifacts:
    when: always                            # failed scan ki report BHI (Day 4 DNA)
    paths: [zap-api-report.html, zap-warnings.md, zap-api-report.json]
    expire_in: 1 week
  allow_failure: true                       # ★ report-only start (3.1 rollout)
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
```

**Why API scan for FastAPI (interview line):** "FastAPI khud OpenAPI spec generate karta hai (`/openapi.json`) — ZAP ko manual spidering ki zaroorat nahi, wo spec se **har endpoint ko systematically** test karta hai. Spider-based scanning API apps me endpoints miss karta hai (hidden/query-param-heavy routes)."

**Baseline scan (fallback/adjacent mode):**

```yaml
zap_baseline_dev:
  script:
    - /zap/zap-baseline.py -t "$ZAP_TARGET" -r "$ZAP_REPORT" -I
  # passive-only — pehla rollout ya jab OpenAPI spec unavailable ho
```

**Wrapper script config (rules gating) — `-c` config file pattern:**

```text
# zap-rules.conf (verify exact syntax on pinned ZAP version docs)
# rule-id<tab>ACTION<tab>optional-context
10015   IGNORE   (Incidental)      # e.g. timestamp-ish informational rules
10038   WARN                       # content security policy — warn not fail
40018   FAIL                       # SQL injection (active) — hard fail on Highs
```

---

## 2.3 Report Artifacts & the Evidence Chain

```
REPORT ARTIFACT FLOW:

zap-api-scan.py ──▶ HTML (human triage, MR/review link)
              ───▶ JSON (machine-parsable — metrics/summary job)
              ───▶ Markdown warnings (job log me readable)
                    │
                    ▼
   GitLab job artifacts (1 week expiry) ← evidence retention
                    │
                    ▼
   Pipeline # + artifact SHA + deploy digest (dotenv) — EK pipeline pe:
   ★ gitleaks report + trivy json + kubescape json + sonar gate + zap html
     = THE 360° EVIDENCE CHAIN (Topic 3.3 compliance narrative)
```

- **Artifact SHA capture** (evidence discipline): ZAP report artifact ka SHA256 job log me echo karo — audit me "isi report ke against triage hua tha" provable.
- ZAP reports **sensitive data bhi contain kar sakte hain** (endpoint paths, internal URLs) — artifacts internal-only GitLab pe hain (intranet stack — theek), lekin public repo me kabhi leak mat karo.

---

### ✅ Topic 2 — Key Takeaways

- Reachability chain: job container → `host-gateway` → kind `extraPortMappings` → NodePort → Service → pod. **Lab me `curl /health` sanity first.**
- **API scan = FastAPI ka native mode** — `/openapi.json` se har endpoint systematically tested (spider miss karta hai).
- Docker Hub pin (`zaproxy/zap-stable:2.15.0`) primary — ghcr egress unknown (Day 5 flag echo).
- Wrapper scripts: `zap-baseline.py` (passive), `zap-api-scan.py` (OpenAPI), config file (`-c`) se rule-level gating.
- Report artifacts: HTML+JSON+MD, `when: always`, evidence = pipeline # + artifact SHA + digest.

### ❓ Topic 2 — Interview Questions

1. kind me deployed pod ko CI job se kaise reach karte ho — full path batao?
2. `extraPortMappings` kya karta hai? NodePort host pe kaise expose hota hai kind me?
3. API scan spider-based scan se kaise better hai FastAPI ke liye?
4. ZAP image ka pin kyun Docker Hub pe kiya (ghcr ke bajaye)? Egress angle?
5. ZAP report artifacts me kya kya rakhoge aur evidence chain kaise banega?

---

<a id="topic-3"></a>
# TOPIC 3: Gates, Placement, Triage, Metrics & the 3 a.m. Runbook

---

## 3.1 Scan Placement Policy (dev / stage / prod — tumhara decision, formalized)

| Env | Kya chalta hai | Kyun |
|---|---|---|
| **dev** | `deploy_dev` (auto) → **`zap_api_scan` (report-only → gate later)** — **digest-coupled** | Live dev pe active scan safe (fake/test data); findings dev me fix karna cheapest |
| **stage** | **ZAP scan PRE-manual-click** (`deploy_stage` ke `needs:` me scan job, ya stage deploy ke baad but stage manual click se pehle gate) | Stage = prod-jaisa config — **wahin pre-promotion DAST gate** hona chahiye; prod me scan karne ka risk zero karna |
| **prod** | **Smoke test only** (Day 7) — **NO active ZAP scan** | Active scan prod data/state disturb kar sakta hai (gotcha #3); prod ki DAST coverage stage pe + (Day 9) **Falco runtime** se aati hai |

**Stage pre-manual-click wiring:**

```yaml
zap_api_scan_stage:
  stage: verify
  needs: [{job: deploy_stage_prep, artifacts: false}]   # ya smoke_stage ke baad
  # deploy_prod ke needs me is scan ko include karo —
  # ★ prod manual click tabhi available jab stage DAST clean
deploy_prod:
  needs:
    - {job: deploy_stage, artifacts: false}
    - {job: zap_api_scan_stage, artifacts: false}        # ← gate wiring
```

**Coordination contract (Day 9 Falco + Day 10 ArgoCD — tumhara point, formalized):**

```
DAST (ZAP, aaj)  ── "deployed digest ka ATTACK SURFACE prove karta hai"
Falco (Day 9)    ── "USI pod ko runtime me watch karta hai"        ← defence-in-depth
ArgoCD (Day 10)  ── "digests automatically re-deploy karega"

★ THE CONTRACT: DAST job digest-DEPLOY se tied hai, git-push se NAHI.
  Phase 2 flow: sync → smoke → ZAP (report-only).
  Ye wiring aaj ban rahi hai — ArgoCD cutover pe sirf TRIGGER badlega,
  contract survive karta hai. (Day 10 pointer — yehi line, once.)
```

---

## 3.2 Exit-Code Semantics & Gate Policy

**ZAP wrapper exit codes (common semantics — VERIFY exact codes on pinned version docs):**

| Exit | Matlab |
|---|---|
| `0` | Clean — koi FAIL-level alert nahi |
| `1` | **FAILs mile** (gate condition) — isko hi CI fail banate hain |
| `2` | Tool error (ZAP crash, bad args) |
| `3` | **Target not reachable** — ★ **app ki problem ya scanner ki?** (3.5 runbook) |

**`-I` flag (ignore warnings) ka trap:** wrapper scripts me `-I` = FAIL counting off / warnings-only mode — **gate phase me iska use galat green de deta hai.** Report-only phase me theek, hard-gate phase me hata do (exact flag semantics verify on docs — gotcha #4).

**Gate rollout (Day 4/5 DNA — same policy):**

```
Phase 1 (weeks 1-2): allow_failure: true + report-only (baseline ban rahi)
Phase 2 (weeks 3-6): allow_failure: true + rule-config FAILs (gate simulation,
                     .zap-ignore entries with tickets — 3.4)
Phase 3 (later):     allow_failure: false — SIRF tab jab zero untriaged HIGHs
                     + triage routine stable
★ Flip trigger = conditions (zero Highs + triage discipline), calendar NAHI (Day 4 lesson)
```

---

## 3.3 Triage Workflow & False-Positive Discipline

```
ALERT MILA (e.g. 10035 Missing Security Header — HIGH risk, HIGH confidence)
    │
    ▼ 1. REACHABLE/REAL? (target sahi tha? warmup complete? staging data pe?)
    │
    ▼ 2. RISK × CONFIDENCE check:
    │      High/High  → priority fix (header missing = config fix, 5 min)
    │      High/Low   → verify manually (curl reproduce) — blind gate nahi
    │      Low/High   → batch fix (headers config)
    │      Low/Low    → documentation-level (note karo, ignore nahi)
    ▼ 3. FIX ya TICKET:
    │      FIX ho sakta → app/config fix (headers FastAPI middleware me)
    │      Fix nahi ho sakta → IGNORE entry + TICKET + owner + expiry
    │                          (Day 4 allowlist DNA — bare ignore KABHI nahi)
    ▼ 4. RE-SCAN → green verify → triage notes evidence me
```

**False-positive suppression (ZAP config file me, ticket ke saath):**

```text
# zap-rules.conf — IGNORE = documented suppression (ticket DAY8-LAB-001)
# owner: platform/ci-core, expires: 2027-03-01, review: weekly
10035   IGNORE   https://<lab-host>:30080     # e.g. header deliberately off in dev-only
```

- **Path-level vs global:** ZAP config me context/regex scope hota hai — **poore rule ko globally ignore karna = package-family suppression jaisa galat** (Day 5 Trivy DNA).
- **The hollow-green trap (Day 5 echo):** `-I` + bina-ticket IGNORE + ignore-unfixed-equivalents = har green hollow. **Ignore count = tracked debt (DAST burndown — 3.4).**

---

## 3.4 Metrics & Reporting — DAST Debt Burndown

**Per-pipeline ZAP summary line (report-only phase me bhi print karo):**

```
ZAP SUMMARY | target=http://<lab-host>:30080 | digest=sha256:abc123 | pipeline=#1234
  alerts: HIGH=2 MEDIUM=5 LOW=14 INFO=9 | confidence-high=11 | untriaged=2
  trend: HIGH 3→2 ▼ | debt: 2 tickets open (DAY8-LAB-001, DAY8-LAB-002)
```

- **Tracked over time = DAST debt burndown** — weekly review metric (Day 4 signal-vs-vanity DNA): HIGHs going down = program kaam kar raha; flat HIGHs = triage broken.
- **Compliance narrative (the 360° evidence chain):** ek pipeline pe — GitLab env history (kaun deploy kiya) + **ZAP artifact SHA** + Trivy/Kubescape outputs + Vault audit (kaunse kubeconfig reads) — "ye digest jo prod me hai, ispe ye scans chuke hain, ye evidence artifacts hain." **Ye wo story hai jo CE users usually fake karte** (Day 2/6 echo) — tumhara ab real hai.
- **Digest-coupling ka payoff:** har report digest se tagged — "scan kaunse build ka hai" kabhi ambiguous nahi.

---

## 3.5 Operational Runbook (3 a.m. style)

```
SCAN RED (pipeline fail on zap job)
  │
  ▼ 1. APP ya SCANNER? (pehla question)
  │     • Target reachable tha? (exit 3 = app down/NodePort dead — deploy/smoke logs dekho)
  │     • Warmup complete tha? (pod ready hone se pehle scan shuru — needs wiring check)
  │     • Retarget/config change? (ZAP_TARGET env-scope variable drift)
  │     → scanner-side = re-run job; app-side = aage
  ▼ 2. TRIAGE alert (3.3 flow: risk×confidence, reproduce, fix-vs-ticket)
  ▼ 3. FIX ya TICKETED IGNORE (config file + expiry + owner)
  ▼ 4. RE-SCAN → green verify → triage notes evidence doc me
  ▼ 5. ESCALATE TO STAGE SCAN KAB? (decision rule)
        • dev pe HIGH/High false-positive rate < 20% stable hai
        • triage routine 2 hafte se chal rahi
        • stage cluster ka ZAP_TARGET reachable
        → tabhi stage scan report-only on karo (Day 7 placement policy me already tha)
```

**Baseline-flaky ops notes:** ZAP baseline me **flaky alerts** hote hain (timing-dependent alerts, e.g. redirect chains, cache rules) — weekly review me "ignore candidates" mark karo; scanner version bump ke baad alert set change hota hai — **pinned image + CHANGELOG review** (Day 3 template discipline echo).

---

### ✅ Topic 3 — Key Takeaways

- Placement: **dev = active scan (digest-coupled, report-only→gate); stage = pre-manual-click gate; prod = smoke only** (+ Day 9 Falco runtime).
- DAST contract: digest-deploy tied, git-push nahi — **Phase 2 (sync → smoke → ZAP) me contract survives**.
- Exit codes: 0/1/2/3 (verify exact) — **`-I` flag gate phase me hollow-green karta hai** (gotcha #4).
- Triage: risk × confidence → reproduce → fix ya ticketed-ignore (Day 4 DNA); global rule-ignore = package-family suppression jaisa galat.
- Metrics: per-pipeline summary + trend = DAST debt burndown; 360° evidence chain (env history + artifact SHA + Trivy/Kubescape + Vault audit) = real compliance story.
- Runbook: app-ya-scanner first question → triage → fix/ticket → re-scan → stage escalation criteria.

### ❓ Topic 3 — Interview Questions

1. Dev/stage/prod me DAST placement kya hai aur kyun? Active scan prod pe kyu never?
2. DAST job ko digest se kaise tie karte ho, aur ye Day-10 ArgoCD me kyu survive karega?
3. ZAP exit-code semantics — `-I` flag ka trap kya hai?
4. False-positive suppression ki policy kya honi chahiye (fields, expiry)? Global ignore kyu nahi?
5. "DAST debt burndown" kya hai — kaunsa metric track karte ho aur kyu?
6. 360° evidence chain me kya-kya aata hai ek pipeline ke liye?
7. 3 a.m. scan red — pehla question kya hai? App-vs-scanner kaise decide karte ho?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 8

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **GitLab DAST tier trap** | "GitLab built-in DAST Premium/Ultimate-tier hai — CE me koi toggle nahi; hum open-source ZAP directly CI me chalate hain, digest-coupled deploy ke baad." |
| **2** | **ZAP-in-MR trap** | "DAST MR pipelines pe nahi chalta — koi deployed app nahi hota; DAST digest-deploy ke baad chalta hai (default-branch/tags only), MR pe SAST/SCA kaafi hai." |
| **3** | **Active-scan-vs-prod trap** | "Active scan prod data/state disturb kar sakta hai — prod = smoke only; DAST coverage dev/stage pe + Falco runtime (Day 9) se." |
| **4** | **Exit-code semantics trap** | "ZAP wrappers default me warnings pe bhi non-zero de sakte hain, aur `-I` sab fail off kar deta hai — gate design me exact exit semantics + config-file rules dono wire karna hota hai, warna hollow green." |
| **5** | **False-positive without ticket trap** | "Bina-ticket IGNORE entries = hollow green jaisi hi; har suppression me owner + expiry + ticket — Day 4 allowlist DNA, aur ignore-count = tracked DAST debt." |

---

<a id="lab"></a>
# 🧪 Lab (30-45 min): Wire ZAP, Triage Honestly, Break-It, Evidence Chain

### Part A — Verify endpoints & target (5 min)

1. Deployed dev service pe: `curl -fsS http://<host-gateway>:30080/health` (ya `/` — **verify: python-order-service me `/health` hai?**) aur `curl -fsS .../openapi.json` — OpenAPI spec confirm.
2. `extraPortMappings` verify karo kind-dev config me (2.1) — na ho to add karke cluster recreate (ya `kubectl port-forward` quick test ke liye, CI ke liye mapping hi permanent).

### Part B — Scan target ka faisla (state choice + rationale) (5 min)

3. **Choice (recommended): `bkimminich/juice-shop:18.0.0`** (verify tag) as a **second scan target** alongside apna python-order-service. **Rationale:** tumhara FastAPI service abhi **too clean** hai — Break-It drill me real HIGH milna guaranteed nahi; juice-shop **deliberately vulnerable app** hai — XSS/headers findings guaranteed, triage practice realistic hoti hai. Apna service pe baseline/API scan chalao (clean-ish expected), juice-shop pe triage drill.
4. Juice-shop ko dev cluster me alag namespace/deployment pe deploy karo (`kubectl apply` — Day 7 deploy path reuse, UID 10001 nahi chahiye iske liye — app default config theek).

### Part C — Wire `zap_api_scan` (10 min)

5. Consumer `.gitlab-ci.yml` me `zap_api_scan_dev` add karo (2.2 YAML) — pinned image (`zaproxy/zap-stable:2.15.0`, verify), `needs: [deploy_dev]`, env-scoped `ZAP_TARGET`, report artifacts (`when: always`).
6. `allow_failure: true` (report-only start) — **v1.4.0-candidate** note: consumer-level proof ke baad templates repo me promote (Day 3 playbook).
7. Pipeline run → job **green with report artifact** → HTML report kholo, alerts dekho.

### Part D — Honest triage (10 min)

8. 1-2 findings triage karo (3.3 flow): e.g. **missing security headers** (10035/10038 family) — reproduce curl se → **fix** (FastAPI middleware me headers) ya **ticketed ignore** (`zap-rules.conf` + owner + expiry + ticket `DAY8-LAB-001`).
9. Re-scan → finding gone/green — evidence me triage notes likho.

### Part E — Break-It drill (8 min)

10. Juice-shop pe scan chalao (ya apne service me deliberately vulnerable endpoint add karo — reflected XSS test page) → **real HIGH alert aane ka WATCH karo** (alert list me).
11. **Fix ya ticket:** HIGH ko fix karo (ya `DAY8-LAB-001` ticket ke saath ignore) → re-scan → **clean verify**.

### Part F — Gate decision + evidence (5-7 min)

12. `allow_failure: false` **SIRF tab flip karo** jab: zero untriaged HIGHs + triage complete. Warna **report-only rakho aur document karo why** (dono paths valid — honest gate discipline, 3.2).
13. **Evidence capture (lab doc me):** pipeline #, ZAP artifact link/SHA, triage notes (fix vs ticket), allow_failure decision + rationale, aur digest tag (kaunse build ka scan).

**Lab se seekhne wali 3 cheezein:** (1) DAST digest-coupled hai — deploy ke baad, target reachability path debug karne ka muscle memory; (2) triage = risk × confidence + reproduce + ticketed-suppression (bare ignore kabhi nahi); (3) gate flip = conditions-based, aur evidence chain (pipeline # + artifact SHA + digest) hi compliance story hai.

---

**Commute tip:** Pehla pass — SAST/SCA/DAST triangulation + ZAP modes table; doosra pass — reachability path + API scan config + report flow; teesra pass — placement policy + exit codes + triage/burndown + runbook; last 15 min — Top 5 Gotchas + lab walkthrough. Day 9 pointer: Falco runtime (usi digest ka pod, live watch) + Kubescape operator + admission hardening. All the best! 🎧

---

### 📌 Errata (added 2026-12-15, body verbatim; verified against live sources)

Body kept verbatim as pasted. Verified corrections — this guide is materially better than v1 on placement policy, triage and the burndown loop; these items need fixing before the lab:

1. **`bkimminich/juice-shop:18.0.0` DOES NOT EXIST (Docker Hub 404).** Verified 2026-12-15 against `hub.docker.com/v2/repositories/bkimminich/juice-shop/tags/18.0.0`. Current tags: `v20.5.0` (latest, built 2026-11-28), `v20.4.0`, `v20.3.0`, `latest`. **Use `bkimminich/juice-shop:v20.5.0`** (or another verified tag) — the pin as written pulls nothing.
2. **ghcr.io is NOT "UNKNOWN" from here — two different facts were conflated:**
   - Workspace egress to ghcr **works**: anonymous token flow + manifest fetch for `ghcr.io/zaproxy/zaproxy:2.15.0` → **200** (verified 2026-12-15).
   - But the guide's ghcr image name was **wrong**: `ghcr.io/zaproxy/zap-stable:2.15.0` → **403** (no such repo on ghcr — the ghcr-hosted artifact is `zaproxy/zaproxy`, *not* `zaproxy/zap-stable`).
   - Either way, **runner-side image pull was never executed** — keep the guide's call: Docker Hub `zaproxy/zap-stable:2.15.0` as primary (**verified 200**), ghcr fallback with the corrected repo name.
3. **Exit-code table (§3.2) is wrong vs zaproxy.org baseline-scan docs** (fetched 2026-12-15): actual codes are **0 = success, 1 = ≥1 FAIL, 2 = ≥1 WARN (and no FAILs), 3 = any other failure**. There is no documented "2 = tool error / 3 = target not reachable" mapping — treat 2 as "warnings present" (matters for gating!) and 3 as opaque/other. Tool errors also surface here. Update the runbook accordingly: exit **2** ≠ scanner healthy/broken — it means WARNs exist. (zap-api-scan semantics differ slightly — verify on pinned docs; but the 0/1/2/3 family + `-I` (no failure on warning) holds.)
4. **`/health` exists in the app** (`app/main.py` line 17) — verified in workspace; `/openapi.json` is FastAPI-default-enabled. The lab's Part A premise holds.
5. **`id_tokens: []` in the zap job** — an empty array is not the documented shape for `id_tokens` (it's a map of id_token names → aud). DAST needs no Vault token, so **just omit `id_tokens` entirely**; don't ship the empty-map oddity into the pipeline.
6. **`needs:` missing kaniko_build (same bug as v1):** the job consumes `$KANIKO_DIGEST` but declares only `needs: [deploy_dev (artifacts: false)]`. Add `- job: kaniko_build artifacts: true` (this also fixes where the dotenv comes from — deploy_dev doesn't propagate it). Cross-reference: Day-8-Reading.md Errata #6.
7. **NodePort `30080` vs the Day-7 smoke URL plan (`:31081`)** — same unresolved inconsistency as v1; **pick one now** and use it in both labs (recreate kind dev cluster with both `extraPortMappings` entries, or standardize on 31081 everywhere and update this guide's examples).
8. **Digest coupling is correct but the YAML omits dotenv wiring** — the `KANIKO_DIGEST` gating (`: "${KANIKO_DIGEST:?}"`) belongs to the same fix as #6; without it the job fails even with a green deploy.
9. **Mount-hint:** `entrypoint: [""]` override is a common Docker-executor pattern for ZAP images (the wrappers are invoked via `/zap/zap-*.py`), but the exact wrapper path/ENTRYPOINT for ZAP 2.15.0 should be confirmed on first run (`docker run --rm --entrypoint ls zaproxy/zap-stable:2.15.0 /zap`) before wiring `-t "$ZAP_TARGET"` — don't assume `/zap/` layout from memory.
10. **Cosmetic:** stage-pre-click wiring references a `deploy_stage_prep` job that doesn't exist in the Day-7 design — replace with `deploy_stage`/`smoke_stage` in the actual lab; `-w` markdown flag for zap-api-scan needs docs verification like the rest; `-l` misuse pattern avoided here (good); juice-shop "UID 10001 not needed" is fine.

Verified-live summary (2026-12-15): `zaproxy/zap-stable:2.15.0` (Docker Hub) **200** · `ghcr.io/zaproxy/zaproxy:2.15.0` **200** · `ghcr.io/zaproxy/zap-stable:2.15.0` **403** · `bkimminich/juice-shop:18.0.0` **404 → use v20.5.0**.

None of this touches the architecture; all are implementation-level. Fold fixes into Day-8 lab setup (single kind-cluster recreate with the merged NodePort mappings kills two birds).
