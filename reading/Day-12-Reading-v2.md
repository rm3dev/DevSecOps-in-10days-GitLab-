# DAY 12 READING v2 — The absent() Problem Class, Alertmanager Internals, Notification Wiring (In-Cluster, Honest)

> **Corrections applied while saving (2026-12-26, validated against live kind-dev state):** pins filled with verified facts (AM **`quay.io/prometheus/alertmanager:v0.35.1-distroless`** — chart 96.10.0 default dump; pod `alertmanager-kps-kube-prometheus-stack-alertmanager-0`; host helm **v3.22.2**; `amtool cluster show` **verified** → `Cluster Status: disabled`); staleness-timing explanation corrected (instant queries treat SD-removed series as gone on the following eval cycles; the ~5m lookback bounds last-sample/range reads — measure in the drill, don't assert); Gotcha #1 now states the **verified stock null route** verbatim (not "almost certainly"); Gotcha #5 absorbs the Day-12 live finding (**helm REVISION 3 recorded the sink config, AM still loaded stock** — recording ≠ loading; `amtool config show` is the only truth); sink section points at the **applied** artifact (`python:3.12-alpine` stdlib sink via ConfigMap — **no Kaniko build**, no registry push) with real resource names; at save time AM delivery was unverified; **same day resolved**: after `rollout restart`, `amtool config show` → sink route; drills A/B delivered live (13:47:40Z/13:52:40Z firing/resolved; 14:04:45Z→14:10:45Z grouped firing/resolve) — see `lab/day-12/Day-12-Lab.md`.

> **Assumed done (name-only, re-explain nahi):** Day 1 (GitLab/Runner/intranet) · Day 2 (CI core) · Day 3 (central templates) · Day 4 (Gitleaks/SonarQube) · Day 5 (Kaniko/Trivy/Kubescape CLI) · Day 6 (Vault/JWT/RBAC) · Day 7 (digest promotion) · Day 8 (ZAP) · Day 9 (Falco/Kubescape Operator) · Day 10 (ArgoCD GitOps, digest bump drill) · Day 11 (kps 96.10.0 lean install, TargetDown drill, external-labels proof, absent() gap found + deferred, AM receiver gap found).

> **Goal in one line:** Day 12 = Day-11 ke do open gaps band karna — **absent() wali andheri-khamoshi** (TargetAbsent rule se) aur **AM receiver ka khaali route** (in-cluster webhook sink se) — bina Day-11 ke kisi decision ko chhuve.

> **Carry-forward verified facts (Day-11 se, dobara verify nahi karna):** promtool CR → rulefmt extraction kaam karta hai · amtool ko **queries ke liye bhi `--alertmanager.url` chahiye** · shipped amtool me `--active` **unsupported** hai · silence hygiene = create → use → **expire** (empty final query = closing proof).

> **Pins (write-time 2026-12-26):**

| Pin | Value | Status |
|---|---|---|
| kube-prometheus-stack | chart **96.10.0** | verify on lab |
| Prometheus image | `prom/prometheus:v3.17.0` | verify on lab |
| Alertmanager app image | **`quay.io/prometheus/alertmanager:v0.35.1-distroless`** | ✅ verified (chart default dump, 2026-12-26) |
| AM pod/sts | `alertmanager-kps-kube-prometheus-stack-alertmanager-0` (sts, replicas 1) | ✅ verified |
| helm (shared server) | **v3.22.2** | ✅ verified |
| amtool cluster show | prints `Cluster Status: disabled` (single node) | ✅ verified on lab |
| kps stock AM config | root `receiver: "null"`, `group_by: [namespace]`, 30s / 5m / **12h**, Watchdog → null, receivers `["null"]`, stock inhibit rules `[namespace, alertname]` | ✅ verified as-found 2026-12-26 (block in §2.3) |
| Day-12 rules CR | `day12-lab-rules` — group `day12.alerts`, `TargetAbsent` `absent(up{job="kube-state-metrics"})`, `for: 5m` — **applied 2026-12-26** (07:26:58Z reload, `SUCCESS: 1 rules found`); severity **info → warning** (bumped 2026-12-26 — info suppressed by stock chart InfoInhibitor; live drill evidence in journal) | ✅ verified |
| Day-12 sink | `day12-webhook-sink` Deployment/Service, ClusterIP, `python:3.12-alpine` stdlib sink | ✅ deployed 1/1 Running 2026-12-26; **delivery LIVE-VERIFIED 2026-12-26** (firing 13:47:40Z / 14:04:45Z; resolved 13:52:40Z / 14:10:45Z grouped alerts=2) |
| kind node | `kindest/node:v1.31.4` | verify on lab |
| Release / namespace | `kps` / `monitoring` (Day-11 lock) | locked |
| Rule selector | `ruleSelector` needs `release: kps` (matchLabels) — **har PrometheusRule MUST carry it** | locked |

**Legend:** jahan "verify on docs" hai — flag/path/CR field/subcommand write-time pe 100% verified nahi tha, **guess nahi kiya**. Evidence redaction: raw IPs/hostnames nahi (`<instance>` placeholders); AM silence IDs ephemeral hain (log OK); AM config me webhook URLs aa sakte hain — **summary table commit hota hai, raw config kabhi nahi.**

---

## 📑 Table of Contents

- Topic 1 — The absent() Problem Class: Why `up == 0` Is Not Enough
- Topic 2 — Alertmanager Internals: Routing, Grouping, Inhibition, Silencing
- Topic 3 — Notification Wiring (In-Cluster, Honest) + Day-12 Operational Model
- Top 5 Interview Gotchas for Day 12
- Lab (30-45 min): TargetAbsent + Sink, Dev-First

---

<a id="topic-1"></a>
# TOPIC 1: The absent() Problem Class — Why `up == 0` Is Not Enough

## 1.1 `up` semantics — precisely

**① Analogy:** `up` doorbell jaisa hai — **dabaya ja sakta hai tabhi jab ghar ka pata address-book me ho.** Address-book se ghar hi hat gaya, to na bell bajegi na "bell broken" ka signal milega. **Khamoshi ka apna alarm chahiye.**

**② Definition:** `up` ek **synthetic series** hai jo **scrape engine** har scrape cycle me likhta hai: scrape se valid response mila → `1`, fail (refused/timeout/non-2xx) → `0`. Ye app ka metric nahi — **Prometheus khud likhta hai.**

**③ Mechanism — char alag situations, char alag behaviors:**

| Situation | `up` series | Query dikhega |
|---|---|---|
| Target healthy | present, `up == 1` | ✅ |
| Target SD me hai, par **scrape refused** (Day-11 ka 9999 drill) | present, `up == 0` | `up == 0` ✓ fire |
| Target **SD se gayab** (ServiceMonitor delete, label mismatch) | **staleness markers likhe jaate hain** | instant query turant empty — `up == 0` bhi nahi |
| **Scale-to-0** (Day-11 experiment) | **series hi nahi bani** | **NO up series** — `up == 0` **kabhi fire nahi hoga** |

- **Staleness markers:** jab target Service-Discovery se nikal jaata hai (ya metrics expiry ho jaati hai), Prometheus uski series ko stale mark karta hai. Uske baad **instant queries** wo series nahi dikhateen — last value "freeze" nahi hoti. Jo ~5m number tum sunoge woh **lookback window** ka hai (last-sample/range reads ke liye), staleness propagation ka nahi. **Don't hard-assert minute-precision — drill me measure karo.**
- Isliye `absent()` ka timing depends on "series kab gayab hui" + `for:` dampener — dono ko incident timeline me alag alag mark karo (T0 scale → T series-gone → T pending → T firing).

**④ Worked numeric example (Day-11 ka asli evidence, dono drills):**

```
DRILL 1 (9999 injection = refused scrape):
  Service targetPort me 9999 inject → scrape har 30s pe FAIL
  → up{job="kube-state-metrics"} = 0 ki series ZINDA rehti hai
  → TargetDown (up == 0) fire kar sakta hai ✓   (firing 06:55:05Z)

DRILL 2 (scale-to-0):
  kubectl scale deploy/kps-kube-state-metrics --replicas=0
  → pod gaya → Endpoints khaali → scrape kiski? KISI KI NAHI
  → up{job="kube-state-metrics"} series BANI HI NAHI
  → TargetDown (up == 0) = inactive. HAMESHA.
  → isi janam se absent() ka gap mila → Day-12 me TargetAbsent.
```

**⑤ Common confusion:** "`up == 0` matlab target down hai." — Nahi: **`up == 0` matlab "SD mujhe target bhej raha tha aur scrape fail hua."** SD se gayab target ke liye `up == 0` kehna hi jhooth hai — wahan `up` ka koi wajood hi nahi.

**⑥ What breaks in prod:** Deployment ka ServiceMonitor label-drift se unmatch ho gaya → **zero targets, zero `up` series, zero alerts, zero errors.** Poora monitoring us app ke liye chup-chaap mar gaya.

## 1.2 The three queries — what each fires on, and the label trap

| Query | Kab fire hota hai | Label set | `for:` behavior |
|---|---|---|---|
| `up{job="X"} == 0` | **Scraped but refused** | **Rich** — `job`, `instance`, `cluster` sab aate hain | Normal dampener |
| `absent(up{job="X"})` | **Koi matching series hi nahi** | ⚠ equality-selector labels only (`{job="X"}` — live-verified); no metric/name/instance/namespace; `=~` no pass | Normal (dampener rule me) |
| `absent_over_time(up{job="X"}[5m])` | **Poori window me empty** | ⚠ same — equality-selector labels only | Same |

**The absent() label trap (nuance live-verified 2026-12-26):**

```yaml
# GALAT soch: absent() alert me {{ $labels.job }} kaam karega
- alert: TargetAbsent
  expr: absent(up{job="kube-state-metrics"})
  annotations:
    summary: "job {{ $labels.job }} absent"   # ← job render hoga (equality matcher), par instance/namespace empty rahenge

# SAHI: labels EXPLICITLY set karo — sirf equality-selector (job) flow hota hai; instance/namespace/etc. nahi
- alert: TargetAbsent
  expr: absent(up{job="kube-state-metrics"})
  labels:
    job: kube-state-metrics        # ← khud likho
    cluster: kind-dev              # ← khud likho
    severity: info
  annotations:
    summary: "TargetAbsent: kube-state-metrics (absent-path)"
```

**As applied (2026-12-26, live drill):** applied at 07:26:58Z with **`severity: info`** → **stock chart `InfoInhibitor` suppressed the alert in AM (12:20:30Z → ~76 min of silence)** → bumped to **`severity: warning`** (~13:43Z, CR generation 4) → **firing POST 13:47:40Z** → restore ksm → **resolved POST 13:52:40Z**. `send_resolved: true` also proven (13:39:46Z, info fingerprint endsAt expiry). Explicit `job`/`cluster`/`namespace` labels still pending revision; annotations deliberately carry no `{{ }}` vars.

**`for:` interaction (Day-11 lesson restated):** dampener **rule ke `for:`** me rehta hai, expr ke andar nahi. `absent_over_time(...[5m])` pe `for: 5m` lagana = **double delay**. Ek chuno.

**Day-11 empirical timeline:**

```
PEHLA WINDOW  06:46:13Z  — pre-dampener; kuch fire NAHI hua (lesson: for: miss = drift)
DRILL T0      06:49:16Z  → FIRING 06:55:05Z   (≈ 5m49s = for: 5m + eval granularity)
SCALE-TO-0    — NO up series produced — absent() requirement ka janm
RULES vs AM   — rules page pe labels = Prometheus-side; AM ko jaate waqt
                external labels (cluster: kind-dev) EGRESS pe judte hain
```

## 1.3 Recording-rule hygiene — record vs alert

**① Analogy:** Recording rule = subzi subah kaat ke rakhna; alert rule = "subzi khatam ho gayi to mujhe bulana."

| Sawal | Recording rule | Alerting rule |
|---|---|---|
| Mehangi expr, dashboards + alerts dono use karte hain? | ✓ record | — |
| Condition jiska crossing pe batana hai? | — | ✓ alert |
| Sirf ek dashboard, sasti query? | inline chalne do | — |

- **Naming `level:metric:operation`:** `service:http_requests:rate5m` — colons = convention.
- **Interval alignment:** scrape 30s (Day-11 plan-lock); rule group eval aligned — Day-12's `day12.alerts` is explicit `interval: 30s`. Range window (`rate5m`) ≥ 10× scrape ✓ (300s ≥ 10×30s) — warna 30s gaps me rate jhoolta hai. Eval vs scrape misalignment sirf **freshness jitter** deta hai, galat math nahi.
- Day-11 as-applied: `sum by (service) (rate(http_requests_total[5m]))` — richer `by (namespace, service)` next revision me consider karo; decide, don't drift.

**⑤ Common confusion:** "Recording rule hi alert karti hai?" — Nahi: **record = number, alert = condition.**

**⑥ What breaks in prod:** Range window == scrape interval (`rate30s`) — 1–2 samples window me, ek missed scrape = rate gap = phantom alert.

## 1.4 Alert design checklist — har stack me chahe app kuch bhi ho

| # | Alert | Kab | Severity |
|---|---|---|---|
| 1 | **TargetDown** (`up == 0`) | scraped-but-refused | **warning** (as applied; critical sirf pager path ho to) |
| 2 | **TargetAbsent** (`absent(up{...})`) | SD-absent / scale-to-0 | **info** (dev) — monitoring ka monitoring; prod me warning+ |
| 3 | **Watchdog-alive** (always-firing) | HAMESHA firing | n/a — pipeline-alive proof |

**Severity taxonomy — honestly:** info = "note kar lo" (dev meta-signals) · warning = "Aaj dekh lo" · critical = **"AB utho" — sirf jab human-pager path EXIST karta hai**, warna critical = jhooth + severity inflation. Severity **environment × impact** ka function hai.

- **`runbook_url` mandatory** — placeholder aaj (`https://<runbook-host>/day-12-target-absent`); real page jab runbooks exist karein.
- **`for:` har non-canary alert pe soch ke** — dampener rule me.
- **Ticket discipline:** suppression chahiye to `DAY12-LAB-001`-style ticket + expiry (Day-4/5 DNA). **In drills me koi suppression nahi — expect zero tickets.**

**⑤ Common confusion:** "Absent-path critical kyun nahi?" — Dev me absent = **drill signal**; prod me same alert warning+ hona chahiye. Environment × impact.

**⑥ What breaks in prod:** Har alert `critical` → logon ne mute kiya → asli critical bhi mute. Severity inflation = alerting ki maut.

## 1.5 Key Takeaways / Interview Questions (Topic 1)

**Takeaways:** (1) `up == 0` = "SD me tha, scrape fail" — SD-absent ke liye `absent()`. (2) `absent()` equality-selector labels laata hai (`{job=…}`) — dynamic labels missing; routing explicit `labels:` pe. (3) Dampener `for:` me — 06:49:16Z→06:55:05Z isi ka proof. (4) Teen minimums: TargetDown + TargetAbsent + Watchdog.

**Interview Questions (beginner-phrased):**
1. *Pod delete — `up == 0` fire?* Nahi. Series banti hi nahi; `absent()` hi pakadta hai (Day-11 empirical).
2. *Absent alert me `{{ $labels.job }}`?* Render hoga (equality matcher live-verified) — par `{{ $labels.instance }}` missing; routing explicit `labels:` pe.
3. *`absent` vs `absent_over_time`?* Instant empty vs window empty; flappy SD churn pe `absent_over_time` kam noise.
4. *Staleness marker?* Target SD se nikla → series "ab mara hua" mark — instant queries me gayab; last value freeze nahi.

---

<a id="topic-2"></a>
# TOPIC 2: Alertmanager Internals — Routing, Grouping, Inhibition, Silencing

## 2.1 AM lifecycle in-pod — amtool toolkit (verified 2026-12-26)

**① Analogy:** AM ek **telephone exchange** hai; amtool uski **repair-line** — andar se poochta hai "abhi kaun kahan connected hai?"

**②/③ Commands (in-pod; pod `alertmanager-kps-kube-prometheus-stack-alertmanager-0`, container `alertmanager` — ✅ verified):**

```bash
AM="kubectl -n monitoring exec -i alertmanager-kps-kube-prometheus-stack-alertmanager-0 -c alertmanager --"

# Live (loaded) config — assume NAHI:
$AM amtool config show --alertmanager.url=http://127.0.0.1:9093

# Silences — query (no-filter bhi chalega); --active UNSUPPORTED:
$AM amtool silence query --alertmanager.url=http://127.0.0.1:9093 'alertname="TargetDown"'

# Silence add / expire:
$AM amtool silence add --alertmanager.url=http://127.0.0.1:9093 \
  --duration 30m --author "<you>" --comment "DAY12-DRILL-<n>" 'alertname="TargetDown"'
$AM amtool silence expire --alertmanager.url=http://127.0.0.1:9093 <silence-id>

# Cluster status — ✅ VERIFIED (prints: Cluster Status: disabled):
$AM amtool cluster show --alertmanager.url=http://127.0.0.1:9093

# AM version:
$AM amtool --version
```

**④ Worked (query syntax):** `amtool silence query 'alertname="TargetDown"'` matcher **server ko** bhejta hai — client-side filter nahi. Isliye `--alertmanager.url` ke bina command fail karta hai chahe pod ke andar ho (verified: `required flag --alertmanager.url not provided`).

**⑤ Common confusion:** "`amtool config show` git-wala config dikhata hai?" — Nahi — **running instance ka live view**. Ye hi iski value hai: **as-found truth**.

**⑥ What breaks in prod:** Laptop se amtool chalake "AM theek hai" — par in-pod view alag (purana config loaded). **Jis AM se poochhna hai, usi ke andar se poochho.**

## 2.2 Reload mechanics — values → operator → secret → AM (+ the Day-12 REVISION-3 lesson)

**① Analogy:** Chart values = **naksha**; operator = **thekedar** (naksha → secret me wiring render); AM pod = **ghar** (secret change → apni wiring khud reload).

**②/③ Flow (verify names/paths on docs):**

```
helm values (alertmanager.config)          # ← SOURCE OF TRUTH — Git me
        │  helm upgrade kps
        ▼
Prometheus Operator (reconcile)
        │  renders
        ▼
Secret (AM config)                          # exact name verify: get secrets | grep -i alertmanager
        │  AM watches (atomic reload — verify semantics on docs)
        ▼
AM pod → naya routing tree live
```

**⚠ The Day-12 live finding (REVISION 3, 2026-12-26) — RESOLVED same-day:** overlay release values me record hua, **par AM process ne load nahi kiya** (chart Secret in-place update karta hai; long-lived AM kabhi re-read nahi karta). Root cause confirmed by fix: `rollout restart sts/alertmanager-kps-kube-prometheus-stack-alertmanager` → `amtool config show` → **`receiver: webhook-sink`**, clean boot in logs. **Recording ≠ loading. Har upgrade ke baad: rollout status → amtool config show → logs — teen checkpoint, tabhi "config applied" maanenge.**

- **AM CR** operator-managed — **`kubectl edit` forbidden** (reconcile overwrite = drift + silent loss).
- **Reload:** secret change → config re-read → routing tree atomically swap (verify semantics on docs). Stuck lage to pod restart = clean fallback — pehle operator logs.
- **Validation:** `amtool check-config` — availability verify on docs; hai to rendered config pe chala ke catch karo.

**⑤ Common confusion:** "AM config kahan hai?" — **Dono: values = source, secret = rendered instance.** Values Git me, secret kabhi haath nahi.

**⑥ What breaks in prod:** `kubectl edit secret` se urgent route → kaam kar gaya → agle `helm upgrade` ne overwrite → alerting chup-chaap null pe wapas. **Config drift = chupchaap alerting loss.**

## 2.3 Routing tree anatomy — aur verified stock route

**① Analogy:** Exchange ki **switchboard** — alert top se neeche traverse; pehla matching child pakadta hai (jab tak `continue: true`).

**VERIFIED STOCK (`amtool config show`, 2026-12-26) — fresh kps install ka as-found:**

```yaml
route:
  receiver: "null"                 # ← ROOT IS A BLACKHOLE
  group_by: [namespace]
  continue: false
  routes:
    - receiver: "null"
      matchers:
        - alertname="Watchdog"     # ← Watchdog ALSO swallowed
      continue: false
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 12h
inhibit_rules:
  - source_matchers: [severity="critical"]
    target_matchers: [severity=~"warning|info"]
    equal: [namespace, alertname]
  - source_matchers: [severity="warning"]
    target_matchers: [severity="info"]
    equal: [namespace, alertname]
  - source_matchers: [alertname="InfoInhibitor"]
    target_matchers: [severity="info"]
    equal: [namespace]
  - target_matchers: [alertname="InfoInhibitor"]
receivers:
  - name: "null"
    labels:
      name: "null"
templates:
  - /etc/alertmanager/config/*.tmpl
```

**Plainly:** fresh kps = **kuch bhi kisi ko notify nahi hota.** Alerts fire karte hain, root swallow karta hai. Report-only baseline — `critical` ke liye kabhi acceptable nahi.

**Child route semantics:** root = defaults for the whole tree; child unset fields parent se inherit; `matchers:` (v0.21+) primary, `match` legacy; `continue: true` = match ke baad bhi siblings evaluate.

**④ Worked (traverse):** `severity=info` → root → child 1 (`critical`) no match → child 2 (`info`) match → dev receiver → (`continue: true` ho to aage bhi) done. `critical` → child 1, ruk jata hai.

**⑤ Common confusion:** "Root receiver = default sab wahan — safe hai na?" — **Nahi** — null root = poora tree ka silent void.

**⑥ What breaks in prod:** Naya severity introduce, koi route nahi → alerts root (null) me swallow → "kuch fire hi nahi hua."

## 2.4 Grouping — latency vs storm protection

**① Analogy:** Bus stop — pehla passenger thoda wait karta hai; bus bhari to chal diye (`group_interval`); destination wahi to `repeat_interval` pe dobara announce.

| Setting | Ek line | Latency | Storm |
|---|---|---|---|
| `group_by: [namespace]` (**observed stock**) | namespace ke alerts = 1 notif | fast | ns-storms collapse |
| `group_by: [alertname, cluster, service]` | alert-identity grouping | thoda slow | cross-alert storms alag |
| `group_wait` | pehle alert ke baad batch window | +30s first notif | micro-bursts collapse |
| `group_interval` | same group ka next batch | 5m gaps | sequential bursts batch |
| `repeat_interval` | firing ka re-reminder | quiet ke baad repeat | long-outage spam roko |

**Day-12 overlay** (`values-day12.yaml`): 10s / 1m / 1h — drill ke liye tighter; close-out pe chart defaults (30s/5m/12h) restore karna hai ya nahi — journal me decide.

Go-templates (webhook body) — sketch only, variables **verify on docs** (AM v0.35): `.GroupLabels` (group_by wale labels) · `.CommonLabels` (sab alerts me common) · `.Alerts` (list: `.Status`, `.Labels`, `.Annotations`) · `.Status` · `.Receiver`. Default webhook payload JSON me sab kuch hota hai — Day-12 sink exactly yehi parse karta hai.

**⑤ Common confusion:** "`group_by` me sab kuch daal doon?" — Har extra key = zyada notifications; grouping = dedup. Jitni zyada keys, utna kam dedup.

**⑥ What breaks in prod:** `group_by: []` — har instance alag ping → 50-alert storm = phone silent.

## 2.5 Inhibition — storm preventer (≠ silence)

**① Analogy:** Root-cause report aa gaya → symptoms ki chhoti chitthiyan ruk jaati hain. Report band → chitthiyan phir chalti hain — **state-based, symmetric, koi record nahi.**

```yaml
inhibit_rules:
  - source_matchers: [ 'alertname = "NodeDown", severity = "critical"' ]
    target_matchers:  [ 'severity = "warning"' ]
    equal: ['node']          # ← same-thing definition
```

- **Source** firing ⇒ **target** suppress; **`equal:`** isi label/labels par match — **khaali/galat equal = too broad (warning plane gayab) ya too narrow (kabhi fire nahi).**
- **Absent vs up==0:** dono **disjoint** failure modes — dono ke beech inhibition ki zaroorat nahi; inhibition **same-entity related** alerts ke liye (NodeDown ⊃ PodNotReady).
- **Stock kps** (verified, 2.3): critical→(warn|info) aur warning→info, `equal: [namespace, alertname]`; InfoInhibitor pair `[namespace]`.

| Property | Inhibition | Silence |
|---|---|---|
| Kya hai | State-based rule | Time-bound manual mute + record |
| Kaun banata hai | Config (Git) | Operator |
| Dikh-ta hai? | **Nahi** | Haan — `silence query` |
| Symmetric failure | **Aam** — wrong source = targets silently gayab | Nahi — expiry + audit trail |
| Use | Standing relationship | One-off drill/issue |

**⑤ Common confusion:** "Inhibition = silence ka batch?" — Nahi — inhibition invisible rule; silence visible manual record. "Alert kahan gaya?" ka jawab silence se milta hai, inhibition se nahi.

**⑥ What breaks in prod:** `equal:` label jo source me hota hi nahi → inhibition kabhi fire hi nahi karta (harmless side), ya `equal` khaali → **sab warnings gayab.**

## 2.6 Silencing discipline (Day-11 standard) + decision matrix

Matchers **exact** · **expiry mandatory** · comment = **drill/incident + ticket** (`DAY12-DRILL-<n>`) · `author` · drill ke baad **`amtool silence expire`** · **empty final query = closing proof** (Day-11 signature).

| Scenario | Right tool |
|---|---|
| One-off drill / known issue, aaj | **Silence** (expiry + ticket) |
| Standing critical⊃warning | **Inhibition** |
| Scheduled window (weekend mute) | **`mute_time_intervals`** |
| "Hamesha ke liye chup" | **KUCH NAHI — permanent suppression forbidden** |

**⑤ Common confusion:** "Silence extend kar leta hoon har hafte" — Wo permanent suppression ka disguise hai. Har extend = naya ticket + expiry; trend pe post-mortem.

**⑥ What breaks in prod:** 6-mahine purana "temporary" silence → asli outage unseen.

## 2.7 Watchdog / dead-man's switch

**① Analogy:** Watchman har ghante clock karta hai — **tum clock ki awaaz sun rahe ho ya nahi, ye hi check hai.**

Watchdog = **hamesha-firing** canary = pipeline-alive proof. **Day-11 empirical fact:** Watchdog firing tha — **jab kuch bhi wired nahi tha** (root `null`). Matlab proof-of-life generate ho raha tha aur **kisi ke paas nahi ja raha tha.** Yahi honesty thesis — metrics exist ≠ human knew.

**Design question for the lab:** "Agar poora alerting chup-chaap mar jaaye — kise pata kaise chalega?" — Aaj se: sink logs + weekly Watchdog observation. **External dead-man's-switch wiring = follow-up day** (is guide me mention-only; date-lock claim nahi karenge).

**⑤ Common confusion:** "Watchdog firing = problem!" — **Ulta** — firing rehna normal; problem jab Watchdog **band** ho jaye aur kisi ko notification na mil e.

**⑥ What breaks in prod:** AM receiver config galat → sab (Watchdog bhi) void → dashboards green, rules page FIRING, **duniya ko kuch nahi pata.**

## 2.8 Config hygiene + anti-pattern list

- **Chart values me hi raho** — `alertmanager.config` (verify path on docs) — `helm upgrade kps` flow.
- **`kubectl edit` (secret/CR) forbidden** — drift (2.2).
- **`amtool check-config`** — availability verify on docs; hai to rendered config pe pre-apply check.

| Anti-pattern | Kyun nahi |
|---|---|
| Inline webhook URLs Git me | Redaction; review noise |
| Per-edit drift (kubectl edit) | Next upgrade overwrite = silent loss |
| **Grafana unified alerting as parallel plane** | Do routing brains = double-paging + split-brain — REJECT |
| Root receiver pe "chalne do" | Null = void (2.3, verified) |
| Silences ka koi audit nahi | 6-month silence story (2.6) |
| **helm upgrade = done** | **REVISION 3: recorded ≠ loaded — verify `amtool config show`** |
| install-time `--set` secrets "private hain" | `helm get values` echoes them — adminPassword printed 2026-12-26; rotate if echoed |

## 2.9 Key Takeaways / Interview Questions (Topic 2)

**Takeaways:** (1) amtool = **as-found live truth**; `--alertmanager.url` mandatory; `--active` unsupported; `cluster show` verified (`disabled`). (2) **values → operator → secret → AM reload**; kubectl edit = drift; **upgrade "deployed" ≠ loaded — `amtool config show` must pass** (REVISION 3, 2026-12-26). (3) Inhibition invisible/state-based; silence visible/time-bound. (4) Watchdog firing ≠ anyone notified — stock root is `null` (verified).

**Interview Questions (beginner-phrased):**
1. *Alert FIRING, notification nahi gayi — kahan atki?* — 4 checkpoints: rules page → AM tree (match? null root?) → grouping (wait/interval) → receiver (alive? URL?). `amtool config show` se dekho.
2. *`continue: true`?* — Match ke baad siblings bhi evaluate; ek alert → multiple receivers.
3. *Inhibition vs silence — debugging me farak?* — Silence query-able (record); inhibition invisible — "alert kahan gaya" ka jawab silence se.
4. *AM config ka source of truth?* — Chart values → helm upgrade → operator secret → AM reload. CR/secret direct edit = drift.
5. *REVISION 3 kya seekh mili?* — `helm get values` recorded dikhata hai, AM loaded nahi — **recording ≠ loading**; post-upgrade verify block do.

---

<a id="topic-3"></a>
# TOPIC 3: Notification Wiring (In-Cluster, Honest) + Day-12 Operational Model

## 3.1 Decision matrix — THIS lab, THIS constraint (intranet, no outside wire)

**① Analogy:** Exchange ready hai; receiver ki baari — par **intranet-only** rule: **phone kahin bahar nahi jayega.** Andar ek kaan (ear) khada karte hain.

| Option | Verdict | Kyun / kaise |
|---|---|---|
| **(a) In-cluster webhook sink** | ✅ **CHOSEN 2026-12-26** (user decision) | Deployed: `lab/day-12/webhook-sink.yaml` — ConfigMap-run stdlib python echo-receiver (`python:3.12-alpine`, `runAsUser 65534`, read-only FS, drop caps), Deployment 1/1 + **ClusterIP** `:8080` — **no host ports, no creds, no external egress**. Evidence = `kubectl logs`. |
| **(b) GitLab CE Operations → Alerts** | 🟡 verify on docs | Ticket-adjacent intranet sink — CE availability Project/Admin level verify on docs; phir bhi intranet-only. Not chosen today. |
| **(c) Grafana unified alerting** | ❌ REJECTED | Parallel brain — double-paging/split-brain; sirf tab agar AM retire ho |
| **(d) External SaaS (Slack/PagerDuty/webhook.site/email)** | ❌ REJECTED | Intranet + payload (cluster internals bahar) — never |
| **(e) Not wired, documented** | 🟡 fallback | Honest "notification path does NOT exist" documentation if wiring declined |

> **Honesty note (2026-12-26, superseded same-day):** at save time, sink deployed & serving 1/1, route recorded (REVISION 3), but AM still served stock config. **Same day fix verified: rollout restart → `amtool config show` → `receiver: webhook-sink`; drills A/B delivered live to the sink.** Full evidence: `lab/day-12/Day-12-Lab.md`.

**④ Worked (as-built sink — no Kaniko needed):**

```yaml
# lab/day-12/webhook-sink.yaml — trimmed essentials
ConfigMap: sink.py  # stdlib http.server; do_POST → json parse → stdout print → 200 'ok'
Deployment day12-webhook-sink (ns monitoring): 1 replica, runAsUser 65534,
  readOnlyRootFilesystem: true, drop ALL caps, 5–50m CPU / 32–64Mi,
  image: docker.io/library/python:3.12-alpine, args ["python", "/cfg/sink.py"]
Service day12-webhook-sink: ClusterIP, :8080 (NO NodePort / hostPort)
```

```yaml
# AM side — lab/day-12/values-day12.yaml (overlay on lab/day-11/values-kind-dev.yaml)
alertmanager:
  config:
    route:
      receiver: "webhook-sink"      # was "null"
      group_by: [namespace]
      group_wait: 10s
      group_interval: 1m
      repeat_interval: 1h
      routes:
        - receiver: "null"          # Watchdog stays quiet
          matchers: [alertname="Watchdog"]
          continue: false
    receivers:
      - name: "null"                # retained — Watchdog child depends on it
      - name: "webhook-sink"
        webhook_configs:
          - url: "http://day12-webhook-sink.monitoring.svc:8080/alert"
            send_resolved: true
```

**Apply:** `helm upgrade kps … --version 96.10.0 -f day-11/values-kind-dev.yaml -f day-12/values-day12.yaml --reuse-values` → then **rollout status + `amtool config show`** (see 2.2). **`--reuse-values` keeps install-time Grafana password from rotating — but remember "don't pass --set again"; and never echo that password (it leaked via `helm get values`, 2026-12-26).**

**⑤ Common confusion:** "Sink ClusterIP hai — AM use kaise pakdega?" — Pod-to-pod in-cluster networking; ClusterIP service tak seedha route; host ports ki zaroorat nahi.

**⑥ What breaks in prod:** Sink `:latest` pe — cluster restart pe naya behavior → evidence untrustworthy. **Pinned image, hamesha** — yahan alpine python public image pinned by tag; stricter purists digest-pin karein.

## 3.2 `send_resolved` semantics — dono phases capture

- Webhook receiver pe `send_resolved` **default true (verify on docs)** — resolve hone pe **dusra POST** (`.Status = resolved`).
- **Har drill me dono phases:** firing POST (start) + resolved POST (clear) — timestamps dono ke. Sirf firing capture karna aadha evidence; resolved = "apne aap theek hone pe bhi bolta hai".
- Day-11 me sink tha hi nahi — **resolved-path ka evidence aaj pehli baar banega.**

## 3.3 Alert → ticket narrative

- `runbook_url` placeholder aaj bhi placeholder — real page runbooks exist hone pe; **rename = close-out note**, silent edit nahi.
- Suppression/exception → **`DAY12-LAB-001`** + expiry + owner — expected **zero**; Drill B me **NO silences** (notification path, suppression path nahi).
- Day-4/5 DNA: **ticket + expiry, ya kuch nahi.**

## 3.4 Operational model going forward

| Cheez | Dev (aaj) | Stage (baad) | Prod (baad) |
|---|---|---|---|
| Severity mix | **info + warning, NO paging** | audit + burndown | **paging path MUST exist — warna alerts decoration** |
| Receiver | in-cluster sink | intranet-adjacent sink | human path |
| AM config | values + helm upgrade | same | same + review-then-apply |

- **Silence governance:** ticket + expiry + author; weekly `silence query` review; extend = new ticket.
- **Weekly "what fired and why":** firing list → noise audit — 3 hafte se firing, kisi ne nahi dekha = **noise tha, alert nahi.**
- **AM self-monitoring:** 2.1 amtool checks + Watchdog observation; full dead-man's switch follow-up day.

## 3.5 360° evidence chain — last mile

```
commit → digest → Trivy/Kubescape → deploy (push→GitOps) → AM NOTIFICATION RECEIVED
```

- 1 commit → pipeline · 2 digest pinned (Day-5/7) · 3 scan gates (Day-5) · 4 GitOps digest bump (Day-10) · **5 aaj: alert → AM → sink POST logs = "a human knew" ka proof.** Bina 5 ke chain = dead TV.
- **ArgoCD parallel (ek line):** Day-10 ArgoCD = chart/manifest-managed, rendered, review-then-apply — wahi discipline AM config pe (values → helm upgrade → verify loaded). kubectl-edit dono jagah anti-pattern.

## 3.6 Key Takeaways / Interview Questions (Topic 3)

**Takeaways:** (1) Receiver = in-cluster sink — intranet-only, no host ports, removable; (b)/(e) verify/fallback; (c)/(d) REJECTED. (2) `send_resolved: true` — **firing + resolved dono**. (3) Prod critical ⇒ pager path, warna decoration. (4) Chain ab 5-link — **AM notification = last mile**. (5) **Upgrade success ≠ delivered — verify `amtool config show` after every helm upgrade.**

**Interview Questions (beginner-phrased):**
1. *Intranet-only me Slack kyun nahi?* — Payload internals bahar; in-cluster sink logs = evidence, wire zero.
2. *Sink down ho to?* — Route fail ≠ rule fail: alert fire hota rehta hai; isliye sink health + Watchdog samasya ka jawab.
3. *Resolved POST kya bolta hai?* — "Jo toota tha wo theek" — MTTR isi timestamp-pair se.
4. *ArgoCD model se match?* — Declarative source → render → review → apply (AM = values; app = digest bump) — kubectl-edit anti-pattern dono jagah.

---

<a id="gotchas"></a>
# TOP 5 INTERVIEW GOTCHAS FOR DAY 12

| # | Confusion | ❌ Wrong answer | ✅ Right answer | Kyun matter karta hai |
|---|---|---|---|---|
| 1 | **Null-receiver trap** | "Rules page pe FIRING dikhta hai, sab set." | **kps stock root = `receiver: "null"`** (verified 2026-12-26) — unmatched alert = void. `amtool config show` se **as-found verify** — assume nahi. Delivery ka proof **sink logs** hain, rules page nahi. | Day-11 ka exact gap — "everyone believes alerting works". |
| 2 | **absent() label trap** | "`{{ $labels.job }}` kaam karega, `{{ $labels.instance }}` bhi." | **Equality-selector labels pass hote hain** (`{job="…"}` — live-verified); **metric name, instance/namespace/pod, `=~` — kuch nahi pass hota.** Routing explicit `labels:` pe; annotations dynamic labels pe kabhi nahi. | Route/annotations ne jo labels matchers diye nahi — silently empty. |
| 3 | **Silence-as-permanent-suppression** | "Alert noise hai — silence chhodo." | **create → use → expire** (empty query = proof). Har silence = ticket + expiry + author. "Hamesha" = inhibition/route ya **fix it**. | 6-month silence = asli outage unseen. |
| 4 | **Double alert-plane double-paging** | "Grafana alerting bhi on kar do, backup." | **Ek brain.** Grafana unified = parallel plane = double-paging + split-brain. AM sole plane. | Do brains = do half-truths. |
| 5 | **Upgrade ≠ loaded** (+ in-pod amtool) | "`helm upgrade` deployed bola, aur `kubectl edit secret` se jaldi fix; amtool bina URL chalega." | **REVISION 3 (2026-12-26): overlay recorded, AM still stock.** (a) kubectl edit = drift; next upgrade overwrite. (b) amtool ko **`--alertmanager.url=http://127.0.0.1:9093` queries ke liye bhi chahiye** (verified). (c) **Post-upgrade trio: rollout status → `amtool config show` → logs — tabhi "applied" bolo.** | Alerting silently unchanged = detached smoke detector that "beeped" on paper. |

---

<a id="lab"></a>
# LAB (30-45 min): TargetAbsent + Sink, Dev-First — `lab/day-12/Day-12-Lab.md`

> **Rule pehle:** journal **execution ke BAAD**. Day-11 journal Day-12 batch me commit hoga; **host untouched; commit pending explicit go.**

1. **Preflight** — `kubectl config current-context` = `kind-dev` · Targets **22/22** · `day11-rules.yaml` + `day12-rules.yaml` (applied 2026-12-26) loaded · AM Running · port-forwards (9090/9093/3001). **Backup:** `kubectl -n monitoring get prometheuses,alertmanagers,prometheusrules -o yaml > /tmp/day12-pre.yaml` (✅ exists, 191 KB, 2026-12-26 12:56 IST).
2. **`day12-rules.yaml`** — group `day12.alerts`, **TargetAbsent** `absent(up{job="kube-state-metrics"})`, `for: 5m`, annotations bina template-vars. **promtool CR→rulefmt** → `SUCCESS: 1 rules found` (✅ 2026-12-26) → `kubectl apply` (✅ 07:26:58Z reload) → ℹ️ **stock `InfoInhibitor` suppressed the `severity: info` alert at AM** (live: 12:20:30Z firing, silence until reload-driven un-inhibit at 13:36:46Z) → bumped to **`severity: warning`** (generation 4) → clean firing (13:47:40Z) + resolved (13:52:40Z) POSTs. *(Explicit job/cluster/namespace labels **applied + verified live 2026-12-28** — journal Follow-ups #1.)*
3. **AM audit (READ-ONLY, as-found — ✅ done 2026-12-26):** `amtool config show` → **root `null`, stock** (§2.3 block) · `silence query 'alertname="TargetDown"'` → **EMPTY** (Day-11 silences expired) · `cluster show` → **`disabled`**. Receivers/routes as-found table journal me (no URLs).
4. **Wire (decision MADE — in-cluster sink, 2026-12-26):** `kubectl apply -f lab/day-12/webhook-sink.yaml` (**created, 1/1 Running**) → `/tmp/day12-values-pre.yaml` backup (✅ 627 B) → `helm upgrade kps … -f day-11/values-kind-dev.yaml -f day-12/values-day12.yaml --reuse-values` → **REVISION 3 deployed** → **⚠ `amtool config show` STILL STOCK** — **secret render vs reload diagnostic pending; DO NOT drill until `receiver: webhook-sink` shows.**
5. **Drill A — absent path:** `kubectl -n monitoring scale deploy/kps-kube-state-metrics --replicas=0` (**deliberate, reversible, dev-only — "break" nahi**; no netpol angle — kindnet) → confirm **NO `up{job="kube-state-metrics"}` series** → TargetDown **inactive** → **TargetAbsent pending → firing** (record **T0 / series-gone / T_fire**, dual-base timestamps) → sink logs POST (after step-4 fix) → **`--replicas=1`** → `up == 1` → **TargetAbsent resolves → resolved POST** (send_resolved — 3.2).
6. **Drill B — notification path:** `kubectl patch svc kps-kube-state-metrics --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":9999}]'` → **TargetDown fires** → sink POST → restore `"http"` (✅ Day-11 pattern proven) → resolve POST. **NO silences this time** — notification path prove hota hai.
7. **Teardown or keep-sink** — documented either way (keep: ClusterIP, zero creds, note in journal; delete: `kubectl -n monitoring delete -f webhook-sink.yaml` + values revert + `helm upgrade`).
8. **Evidence — `lab/day-12/Day-12-Lab.md`:** redacted instance IPs · AM config summary table (raw config nahi) · timestamps dual-base · silence IDs (ephemeral OK) · **dono firing+resolved phases, dono drills** · README Day-12 row flip at close-out · **commit pending explicit go.**

> **Reading ≠ execution evidence.** Ye guide `lab/day-12/Day-12-Lab.md` ka map hai — lab file hi evidence hai. Aaj ka lab in-flight hai: rules ✅, wiring ⚠ pending verify, drills ⏳ blocked on step 4.

---

**Closing mental model:** *"Day 12 = khamoshi ka alarm (TargetAbsent) + phone ka receiver (in-cluster sink) — Day 11 ne metric-plane banaya tha, aaj usne bolna shuru kiya, sab kuch intranet ke andar — aur 'deployed' ko 'loaded' ka matlab kabhi mat samajhna."*
