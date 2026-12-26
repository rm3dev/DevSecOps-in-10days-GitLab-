# DAY 11 READING — Metrics Foundations, kube-prometheus-stack, Rules & Alertmanager

> **Assumed done (name-only, kabhi re-explain nahi):** Day 1 (Git internals, Omnibus 19.x, Runner executors, Docker networking) · Day 2 (CI/CD core, `needs`, artifacts, dotenv) · Day 3 (`include`/`extends`/`!reference`, DAG, central templates v1.3.0) · Day 4 (Gitleaks + SonarQube gates) · Day 5 (Kaniko, Trivy gate, Kubescape NSA 95%) · Day 6 (Vault 2.2.2, JWT/OIDC, kind RBAC, kubeconfigs in KV) · Day 7 (Build Once/Promote Anywhere, digest handoff, manual gates, 3 kind clusters) · Day 8 (ZAP digest-tied, non-prod) · Day 9 (Falco modern-eBPF, admission Ignore) · Day 10 (Phase-2 GitOps — digest bump = promotion, selfHeal revert).

> **Goal in one line:** Day 11 = metrics samajhna, `kube-prometheus-stack` ko lean tareeke se dev-first install karna, aur Alertmanager ko phone-exchange ki tarah discipline se wire karna.

> **Plan-wins:** ye guide embedded Day-11→14 Plan v1.0 (FINAL) ke locks follow karti hai — koi conflict ho to plan wins, guide nahi.

---

## 🔐 PINS & VERIFICATION (write-time: 2026-12-25 — har pin lab-time pe re-verify)

| Pin | Value | Status |
|---|---|---|
| Chart repo | `prometheus-community` (`https://prometheus-community.github.io/helm-charts`) | verify on lab |
| kube-prometheus-stack chart/app version | `<chart-version>` **placeholder** — lab pe `helm show chart` se pin, kabhi invent nahi | verify on lab |
| Prometheus | 3.x line current; **lab classic histograms pe rahega** (native stable; `enableFeatures: [exemplar-storage]` aaj nahi — Day-13 detail.) | verify on docs |
| Alertmanager | ≥ 0.27 — `matchers:` list syntax **primary**; `match`/`match_re` = LEGACY, note-only | verify on docs |
| `promtool` / `amtool` | Prometheus/Alertmanager images ke andar shipped (chart-pinned) | verify on lab |
| kind node | `kindest/node:v1.31.4` | verify on lab |
| kind/helm CLI | versions float — owner locally re-verify | verify on lab |
| Chart-repo honesty (sirf naam, aaj install NAHI) | Loki/Tempo/Grafana charts → **`grafana-community/helm-charts`** (cutoff 2026-01-30; Loki GEL-only `grafana/loki` me since 2026-03-16; Tempo migrated 2026-01-30); **Alloy `grafana` repo me hi** (GA v1.23.0 / chart ≥1.17.0); **kube-prometheus-stack `prometheus-community` me hi** | verify on lab |

**Legend:** jahan "verify on docs/lab" likha hai — flag/value/field write-time pe 100% verified nahi tha, **guess nahi kiya**. Hostnames/IPs/registry URLs/tokens **kabhi print nahi** — `<placeholders>` only; committed evidence me redaction rule (Day-4/5 DNA) hamesha.

---

## 📑 Table of Contents

- Read-Me-First Glossary
- Pre-Flight / CE Honesty
- Topic 1 — Metrics Foundations: Zero se
- Topic 2 — kube-prometheus-stack: Anatomy & 3-Cluster Lean Install
- Topic 3 — Rules & Alertmanager: the Phone, its Wiring, its Discipline
- Top 5 Gotchas for Day 11
- Lab Pointer
- 🎧 Commute Tip + Closing Mental Model
- 📚 One-Page Recap

---

<a id="glossary"></a>
## 📖 READ-ME-FIRST GLOSSARY (25 words — poori guide inhi ke exact meanings me)

| # | Word | Ek line, Hinglish |
|---|---|---|
| 1 | **metric** | Named number jo app **khud expose** karta hai, jaise `http_requests_total`. |
| 2 | **time series** | Ek metric + uske labels ka unique combo, jiska time ke saath samples ka record. |
| 3 | **label** | Series alag karne wala `key=value` tag — multiplication ka main culprit. |
| 4 | **scrape** | Prometheus ka app ke `/metrics` pe jaakar numbers **padhna** — pull. |
| 5 | **target** | Wo address jise Prometheus scrape karta hai — Targets page ki ek row. |
| 6 | **counter** | Sirf badhne wala number, odometer — reset sirf restart pe. |
| 7 | **gauge** | Kam-zyada dono ho sakta hai — bathroom scale, memory, temperature. |
| 8 | **histogram** | Observations ko time-buckets me ginne wala metric — p95 isi se. |
| 9 | **summary** | Client-side pre-computed quantiles — SLOs ke liye usually galat choice. |
| 10 | **TSDB** | Time Series Database — Prometheus ka disk+RAM storage. |
| 11 | **WAL** | Write-Ahead Log — crash ke baad recent data wapas laane wala pehle-likho-log. |
| 12 | **block/head** | `head` = recent ~2h ka mutable RAM/mmap data; `block` = compact hoke disk pe gaya immutable chunk. |
| 13 | **retention** | Data kitni der (time) / kitne GB (size) tak rakhna hai — **dono caps**. |
| 14 | **cardinality** | Kitni unique time series ban rahi hain — RAM khane wala number. |
| 15 | **scrape interval** | Kitni der me ek scrape (15s/30s tier). |
| 16 | **recording rule** | Expensive PromQL ka pre-computed answer jo naye metric ke roop me wapas TSDB me likha jaata hai. |
| 17 | **alerting rule** | PromQL condition jo threshold cross hone pe Alert janam deti hai. |
| 18 | **pending vs firing** | `for:` window ka intezaar = pending; window paar = firing. |
| 19 | **route** | Alertmanager decision-tree ka node — kaunsa alert kahan jaayega. |
| 20 | **receiver** | Route ka destination — Slack/email/webhook `<placeholder>`. |
| 21 | **group_by** | Ek jaise alerts ko ek notification me jodna — 12 pages ki jagah 1. |
| 22 | **inhibition** | Badi alert apni related chhoti alerts ko mute kar deti hai. |
| 23 | **silence** | Known issue ke dauraan time-bound chup karna — **expire hota hai, permanent nahi.** |
| 24 | **SLI/SLO/error budget** | SLI = measured signal, SLO = target, budget = allowed failure — Day-12 detail. |
| 25 | **port-forward** | Cluster service ko `localhost` pe tunnel karna — **humari ONLY UI path.** |

---

<a id="preflight"></a>
## PRE-FLIGHT / CE HONESTY (skip nahi karna)

| # | Honest point | Implication |
|---|---|---|
| 1 | **kind me etcd/scheduler/controller-manager/kube-proxy ke metric endpoints EXIST nahi karte** — fact, hedge nahi | Fix mandatory: `kubeEtcd.enabled=false`, `kubeScheduler.enabled=false`, `kubeControllerManager.enabled=false`, `kubeProxy.enabled=false` — warna Targets page = **permanent DOWN noise** |
| 2 | **No host ports, kabhi** | Grafana ka default :3000 tumhare **GitLab web :3000** (Day-1 pin) se clash karta hai → local alt port **3001** pe port-forward |
| 3 | **Port-forward is the ONLY UI path** | Koi NodePort/Ingress monitoring UIs ke liye nahi — intranet discipline (Day-1) ka continuation |
| 4 | **3× Grafana — per-cluster** | Dev/stage/prod teeno me apna Grafana (TV model). Single-pane = Thanos = later, is series me hands-on kabhi nahi |
| 5 | **external_labels `cluster: kind-dev|kind-stage|kind-prod` — teeno pe LOCKED** | Bina iske teeno clusters ka data ek hi bucket me girega; "ye metric kis cluster ka hai" kabhi answer nahi hoga |
| 6 | **Dev-first install; stage/prod = helm-manual** | Dev pe install→verify, phir stage/prod manually. Monitoring ka GitOps **sirf dev pe** — Day-13 detail. |
| 7 | **Day-11 = kube-prometheus-stack ONLY** | Loki/Tempo/Alloy hands-on aaj nahi (Day-13+) · stage/prod me Prom+Grafana only · Falco/Kubescape namespaces untouched · Phase-2 GitOps untouched |
| 8 | **TSDB caps plan-lock** | dev **48h / 2 GB**, stage+prod **24h / 1 GB** · single replicas · CPU requests **≤100m** |
| 9 | **Shared host = 62 GB / 16-core, par shared** | Har install se pehle `free -g` + per-cluster budget honesty — GitLab + SonarQube + Vault + 3× Falco/Kubescape already wahan hain |
| 10 | **Reading ≠ execution evidence** | Guide valid rahegi chahe labs kabhi run na hue (Day-6/7 prereqs), par lab file ke bina evidence nahi |
| 11 | **Evidence redaction** | Screenshot/values/status dumps me real hostnames/tokens redact — placeholders only |

**Out of scope today (one line each):** Pyroscope/continuous profiling — plan se EXCLUDED · OnCall/PagerDuty/OpsGenie — excluded · tail-sampling hands-on — excluded · Thanos/Mimir hands-on — excluded · Beyla/OBI — excluded · K8s events→Loki — optional stretch.

---

<a id="topic-1"></a>
# TOPIC 1: Metrics Foundations — Zero se why, the pillar, the math

## 1.1 Why "green on my machine" dies silently

**① Analogy:** Deploy ke waqt sab green tha — pods Running, `/health` 200, ZAP pass, Falco shaant. Raat 2 baje complaint: "orders slow hain." Sab green, par **koi nahi bata sakta ki pichle 4 ghante me latency dheere-dheere 200ms se 900ms chadhi** — kyunki **koi yaad nahi rakh raha tha.** Green check = *abhi ki photo*. Metric = *hamesha chalti video*.

**② Definition:** Metric = named number jo app **khud expose** karta hai (`http_requests_total` = "ab tak kitne requests"). Prometheus har 15 second padhta hai; har padha hua number + timestamp = **sample**; samples ka history = **time series**.

**③ Mechanism:** App HTTP text endpoint pe numbers deta hai:

```
# TYPE http_requests_total counter
http_requests_total{method="POST",status="200"} 1042
```

Prometheus ise **pull** karta hai, TSDB me likhta hai. Isliye **app ko expose karna hi padta hai** — Prometheus andar ghus ke nahi nikaal sakta. order-service (FastAPI) me ye ek instrumentation layer hai — poora setup aaj nahi — Day-12 detail.

**④ Worked numeric example (metrics vs logs ka bill):**

```
1M requests/day, ek counter series, 15s scrape:
  scrapes/day = 86,400 s ÷ 15 s = 5,760 scrapes → 1 series → ~5,760 samples
  ≈ ~10 KB compressed (order-of-magnitude; verify via /status)
Wahi 1M requests ki INFO logs ≈ GBs of text.
COUNTERS COMPRESS. LOGS DON'T. Isliye metrics = cheapest aggregated signal.
```

**⑤ Common confusion:** "Health check green = sab theek?" — Nahi. Health = *abhi saans le raha hai*; metrics = *BP/pulse ka 4-mahine ka chart*.

**⑥ What breaks in prod:** App expose nahi karta → `up == 0` (atleast ye dikhta hai). Zyada khatarnak: app **galat cheez** expose karta hai (sirf process metrics, business metrics zero) — green panel, andhera asli data.

## 1.2 The pillars, in order — metrics → logs → traces

- **Metrics pehle:** sabse **sasta, sabse aggregate** signal — dashboard, alert, trend, capacity sab isi pe. Isliye Day-11 metrics-only.
- **Logs doosre:** metrics batati hai *WHERE it hurts* (p95 chadha, endpoint X pe); log wahan jaake *kya hua* batata hai. Mehenga — metrics se **narrow** karke jaao, ulta nahi.
- **Traces teesre:** ek request ki 4-services-cross karti poori timeline. Sabse detailed, sabse mehenga. Metrics ne **shehar** bataya, logs ne **gali**, trace **ghar ka darwaza** — Loki/Tempo correlation drill — Day-13 detail.

**Order ka logic = cost ka ladder:** aggregate (sasta) → events (medium) → per-request journey (mehnga). Pehle sasta signal se filter karo, phir mehnga kholo.

## 1.3 Four Golden Signals + RED vs USE + saturation taxonomy

| Signal | Order-service one-liner |
|---|---|
| **Latency** | "POST /orders 300ms me complete hui ya 900ms?" — **errors ki latency bhi gini jaati hai** |
| **Traffic** | "Per-second kitne requests aa rahe hain?" |
| **Errors** | "5xx + failed business outcomes (payment declined) ka ratio?" |
| **Saturation** | "Event loop / connection pool kitna bhara — kab full hoga?" |

| Framework | Full form | Kis cheez ke liye | Humara example |
|---|---|---|---|
| **RED** | Rate, Errors, Duration | **Request-driven services** | `python-order-service` |
| **USE** | Utilization, Saturation, Errors | **Resources** | node-exporter wale node metrics |

Rule: **service se RED poocho, jis box pe wo chal rahi hai us box se USE poocho** — dono ek doosre ko replace nahi karte.

| Saturation concept | Analogy | Order-service flavor |
|---|---|---|
| **Utilization** | Highway pe kitni cars (60% bhara) | CPU 60% busy |
| **Saturation** | Toll plaza ki queue — jitna bhaago, line badhti hai | Connection pool ke liye requests wait kar rahi hain |
| **Errors** | Toll booth hi band hai | Dependent service connection refuse kar rahi hai |

**Common confusion:** utilization high = saturation high? Nahi — disk 95% utilized ho sakta hai aur queue zero (hot path). **Saturation = queue/lag, utilization = busy-ness.**

## 1.4 Metric types — counter, gauge, histogram, summary

### Counter — odometer

**① Analogy:** Gaadi ka odometer — **sirf badhta hai.** Reset **sirf restart pe** (process naya = 0 se shuru).

**②/③:** Monotonic cumulative count, naming convention **`_total`** suffix. Raw cumulative value milti hai — **rate Prometheus nikaalta hai, app nahi.**

**④ Worked (yahi numbers guide bhar bhar use hogi):**

```
t=0s:  http_requests_total = 1042
t=15s: http_requests_total = 1058
rate()  = (1058-1042)/15 = 16/15 ≈ 1.07 requests/sec
increase() = 16 requests (whole-number friendly)
```

**⑤ Common confusion:** "Counter 0 hua — data loss?" — Restart hua. `rate()` **reset-aware** hai (neeche 1.4-end me math).

**⑥ What breaks in prod:** Raw counter ka line-chart dashboard — staircase + restart pe cliff, koi matlab nahi. **Hamesha `rate()`.**

### Gauge — bathroom scale

**① Analogy:** Scale — kal 70kg, aaj 68kg. **Kam-zyada dono** legal.

**②/③:** Point-in-time value — memory, temperature, in-flight requests, replicas.

**④ Worked:**

```
container_memory_working_set_bytes{pod="order-service-7d9f"} = 412 MB (abhi)
avg_over_time(...[1h]) = 388 MB     # 1h average
max_over_time(...[1h]) = 455 MB     # 1h peak
```

**⑤ Common confusion:** Gauge pe `rate()` — "MB per second of memory" nonsense. **Counter pe `rate`, gauge pe `*_over_time`.**

**⑥ What breaks in prod:** Gauge me per-request label (har request apna gauge) — cardinality bomb (1.5).

### Histogram — buckets + sum + count

**① Analogy:** Toll plaza jo gaadiyon ko speed-category me gin raha hai — exact time yaad nahi, sirf **bucket counts**.

**②/③ Mechanism:** Har observation predefined bucket (`le=` = less-than-or-equal **cumulative** upper bound) me count; saath me `_sum` aur `_count` bhi:

```
http_request_duration_seconds_bucket{le="0.1"}   620
http_request_duration_seconds_bucket{le="0.3"}   940
http_request_duration_seconds_bucket{le="1.2"}   995
http_request_duration_seconds_bucket{le="+Inf"} 1000
http_request_duration_seconds_sum               148.2
http_request_duration_seconds_count             1000
```

**④ Worked (p95 kahan se "girta" hai):**

```
1000 requests total; le="0.3" me 940 counted
⇒ 94% requests 300 ms ke andar
p95 → wo bucket jahan cumulative count pehli baar 950 (95%) cross kare
→ le="1.2" (995 ≥ 950) ⇒ p95 between 0.3s aur 1.2s (bucket-width se bounded estimate)
```

**⑤ Common confusion:** "p95 exact value milti hai?" — Nahi, **bucket-width ke andar ka estimate.** Isliye SLO boundary ke paas bucket boundary honi chahiye — Day-12 detail.

**⑥ What breaks in prod:** Default buckets jisme SLO boundary hi nahi hai — p95 answer hi nahi dega jo tumhe chahiye.

**Classic vs native:** native histograms compact storage dete hain (Prometheus 3.x me stable) — **lab classic pe; native = Day-11 3.x awareness (theory).**

### Summary — usually the wrong choice for SLOs

**① Analogy:** Histogram bahar counter pe gin raha hai; summary **rasoi ke andar hi** "95% orders 10 min me" ka slip print karta hai.

**②/③:** Client-side pre-computed quantiles — app khud p95 expose karta hai.

**④ Worked (kyun wrong):**

```
Pod-A p95 = 200ms, Pod-B p95 = 800ms
"(200+800)/2 = 500ms" — GALAT, meaningless number
Histogram ke bucket COUNTS to aggregate ho jaate hain (counts + counts),
isliye multi-pod p95 histogram se sahi aata hai, summary se kabhi nahi.
```

**⑤ Common confusion:** "Summary ne p95 ready-made de diya, histogram kyun?" — Kyunki tumhe **multi-pod/federation** pe confidence chahiye; summary wahan toot jaata hai.

**⑥ What breaks in prod:** Per-pod summary-p95 ko average karke "service p95" bole gaya — mathematically galat number jo decisions drive karta hai.

### Staleness & `rate()` across resets — worked

**Staleness:** series 5 min tak scrape me nahi mili (pod delete) → Prometheus usse **stale** mark karta hai — instant queries me wo series **gayab** dikhti hai, last-value freeze nahi. Isliye `absent()` ka role hai (1.7).

**Reset math:**

```
t=0s:  1042
t=15s: 1058        → rate ≈ 1.07/s
t=30s: 0003        ← RESTART!
naive diff = (3-1058)/15 → negative nonsense
rate() samajhta hai: reset detected ⇒ us interval ka increase sirf 3 ⇒ ≈ 0.2/s naye process ka — negative kabhi report nahi hota
```

**Yehi wajah: `rate()` pe bharosa, raw diff pe kabhi nahi.**

## 1.5 Labels & cardinality — taught SLOWLY

**① Analogy:** Label = Excel columns. Har column ke unique values **multiply** hote hain; har unique combination = ek **independent time series** jo RAM + disk + query cost khud le jaata hai.

**② Definition:** series count = **∏(har label ke distinct values)**.

**③/④ Worked explosion (plan ke numbers):**

```
http_requests_total{method, status, endpoint, pod}

method   = GET, POST, PUT, DELETE          → 4
status   = 200, 201, 400, 404, 500        → 5
endpoint = /health, /orders, /orders/{id}, … (20 routes) → 20
pod      = 10 replicas                    → 10

N = 4 × 5 × 20 × 10 = 4,000 series     ← healthy, manageable

AB GENIUS ne add kiya:  request_id="abc-123"  (per-request UUID, ~100k distinct)
N = 4,000 × 100,000 = 400,000,000 series  ← DEATH.
RAM churn, head bloat, scrape slow, TSDB size cap 2 GB ghanton me.
```

**The raw-path footgun:**

```
GALAT: endpoint="/orders/12345"    # har URL ek label value — unbounded
SAHI:  endpoint="/orders/{id}"     # route template — finite set
1000 orders = 1000 extra series sirf ek label se. Template hi label hota hai.
```

**Cardinality defence (theory aaj; TSDB Stats lab drill — Day-13 detail.):**

| Tool | Layer | Kya karta hai |
|---|---|---|
| `relabel_configs` | **Scrape se pehle** (target-level) | Targets/target-labels filter — `keep`/`drop`/`replace`/`hashmod` |
| `metric_relabel_configs` | **Scrape ke baad, storage se pehle** | Samples drop/label rewrite — last resort, scrape cost already paid |
| `sample_limit` | Prometheus per-target guardrail | Ek target se max kitne samples — blast-radius cap |
| TSDB Stats (`/status/tsdb` / `/api/v1/status/tsdb`) | Diagnosis | Kaunsa metric/label-value sabse zyada series banata hai |

`hashmod` ek line: label ko hash karke N buckets me baant do (sharding ke liye), cardinality **kam nahi** karta — target distribute karta hai.

**⑤ Common confusion:** "Labels to free metadata hain?" — Nahi: **har label-value combo ek permanent series hai** with lifetime cost.

**⑥ What breaks in prod:** Ek debug label release me nikal gaya, 3 din me Prometheus OOM. Cardinality ka review **code-review me hota hai**, post-mortem me nahi.

## 1.6 TSDB internals + retention honesty

```
PROMETHEUS TSDB LIFECYCLE
─────────────────────────
 scrape (every 15s)
     │
     ▼
┌─────────┐  crash?  ┌────────────────────────────┐
│   WAL   │─────────▶│ replay WAL → head recover  │  (crash safety:
│ (disk)  │          └────────────────────────────┘   recent data bach gaya)
└─────────┘
     │ samples buffer
     ▼
┌───────────────────────┐
│ HEAD BLOCK (~2h)      │  RAM + mmap, MUTABLE, queries FAST
└───────────────────────┘
     │ har ~2h (compaction)
     ▼
┌───────────────────────┐
│ PERSISTENT BLOCKS     │  disk pe IMMUTABLE, sorted
│ (2h → merge → bade)   │
└───────────────────────┘
     │
     ▼
┌───────────────────────┐
│ RETENTION ENFORCE     │  time cap (48h dev) YA size cap (2GB dev)
│ purane blocks delete  │  jo PEHLE hit ho — dono parallel
└───────────────────────┘
```

**Retention — "which cap hits first" ka math (dev: 48h / 2 GB):**

```
BASELINE: 4,000 active series, 15s scrape
  4,000/15 ≈ 267 samples/s → ~23M samples/day
  ~1-2 bytes/sample compressed (order-of-magnitude; verify via /status)
  ⇒ ~25-50 MB/day ⇒ 48h pe ~50-100 MB
  ⇒ TIME CAP (48h) pehle hit. Size cap kabhi touch nahi hota. ✓

CARDINALITY BUG (1.5 wala, ~500k series ban gayi):
  ~33,000 samples/s → ~2.9B samples/day ⇒ ~3-6 GB/DAY
  ⇒ SIZE CAP (2 GB) 12-24 ghante me HIT!
  ⇒ "48h retention" ka promise kagaz pe reh gaya — TSDB ab ~1 din rakh pa raha hai
```

**"Why cardinality kills" one-liner:** **bytes-per-sample (~1-2 compressed) × active series × samples/day = disk+RAM bill**; labels us multiplication ka input hain.

**⑤ Common confusion:** "48h set hai to 48h ka data guarantee?" — Nahi: **size cap pehle hit hua to retention silently chhota.** `/status` hi sach bolta hai.

**⑥ What breaks in prod:** Cardinality spike → size cap early hit → **haadsa se pehle ka data gayab** — exactly jab 3 din purana graph chahiye.

## 1.7 PromQL — ek chhota vector language

**Mindset:** PromQL spreadsheet nahi, **vector math** hai:

```
http_requests_total         → INSTANT vector (har series ka latest sample)
http_requests_total[5m]     → RANGE vector (last 5 min ke saare samples per series)
```

**`rate`/`irate`/`increase`** (wahi 1042→1058 over 15s):

```
rate(http_requests_total[5m])     ≈ 1.07/s   (5m window ka avg per-second — dashboards/alerts)
increase(http_requests_total[5m]) ≈ 16       (rate × window — reporting numbers)
irate(...)                        = last 2 samples ka slope — spike detection only
```

**`by`/`without` — GROUP BY analogy:**

```
sum by (status) (rate(http_requests_total[5m]))   # SQL: GROUP BY status
sum without (pod) (rate(...))                     # sab group karo, pod chhod ke
```

**Binary ops & vector matching — SQL JOIN analogy:**

```
sum(rate(http_requests_total{status=~"5.."}[5m]))
/
sum(rate(http_requests_total[5m]))          # error ratio

# multi-label joins: on(...) = "is key pe join", ignoring(...) = "is key ko chhod",
# group_left(...) = "left side ke duplicates rakhna" — verify on docs
# ⚠ mismatched labels pe join SILENTLY EMPTY result de sakta hai
```

**`histogram_quantile` — 3 baby steps:**

```
STEP 1: bucket counts bhi counters hain → rate nikaalo
        rate(http_request_duration_seconds_bucket[5m])
STEP 2: multi-pod aggregate → sum by (le)
        sum by (le) (rate(...))
STEP 3: quantile + interpolation
        histogram_quantile(0.95, sum by (le) (rate(...)))
```

**Bache hue tools — ek-ek line:**

- `offset 1h` — "1 ghanta pehle wali value" (now-vs-then compare)
- `@ timestamp` — fixed timestamp pe evaluate (verify on docs)
- `avg_over_time(up[1h])` — range vector pe per-series average
- Subquery `[5m:1m]` — range function ke andar step — advanced; Day-11 syllabus ka hissa.
- `absent(up{job="order-service"})` — series **exist hi nahi karti** to 1. **Silence ≠ absence:** `up == 0` tab kaam karta hai jab target **configured** hai par down; jab target **scrape config se hi gayab** (ServiceMonitor delete, label mismatch) — koi `up == 0` bhi nahi bachta. **Khamoshi ko bhi detect karna padta hai.**
- `topk(3, rate(http_requests_total[5m]))` — top-3 noisy series.

**Cheat table (12 rows):**

| # | Query | Kya answer deta hai | Kab use |
|---|---|---|---|
| 1 | `up` | Kaunse targets zinda (1) / mare (0) | Pehla sanity check |
| 2 | `rate(http_requests_total[5m])` | Per-second rate | RED ka R |
| 3 | `sum by (status) (rate(...[5m]))` | Status-wise rates | Error breakdown |
| 4 | `sum(rate(...{status=~"5.."}[5m])) / sum(rate(...[5m]))` | Error ratio | RED ka E, alerting |
| 5 | `increase(http_requests_total[1h])` | Last hour ka total | Reporting/capacity |
| 6 | `histogram_quantile(0.95, sum by (le) (rate(..._bucket[5m])))` | p95 estimate | RED ka D, SLO prep |
| 7 | `avg_over_time(up[1h])` | 1h availability fraction | "kitna down tha" |
| 8 | `absent(up{job="order-service"})` | Target gayab? | Config-drift detection |
| 9 | `topk(3, rate(...[5m]))` | Top-3 busiest | Noise/capacity hunting |
| 10 | `container_memory_working_set_bytes{pod=~"order-service.*"}` | Pod memory | USE saturation |
| 11 | `http_requests_total offset 1h` | 1h pehle ka value | Before/after |
| 12 | `max_over_time(rate(...[5m])[1h:1m])` | Last hour ka peak RPS | Peak vs average |

## 1.8 Do diagrams

```
REQUEST FLOW — PULL MODEL
─────────────────────────
                                     ┌────────────────────┐
 ┌──────────────────┐   scrape       │    PROMETHEUS      │
 │ python-order-    │◀───────────────│  (har 15s poochta) │
 │ service :8080    │   /metrics     │        │           │
 └──────────────────┘ "bhai, haal?"  │        ▼           │
          ▲                          │      TSDB          │
          │ ServiceMonitor           │ (WAL→head→blocks)  │
          │ (kis-ko scrape karna)    └──────┬──────┬──────┘
                                     │      │      │
                               queries │      │ rules eval
                                 ▼     │      ▼
                          ┌──────────┐ │  ALERTING RULE (expr + for:)
                          │ GRAFANA  │ │  pending → firing
                          │ (TV/paint│ │        ▼
                          │  job)    │ │  ┌─────────────┐
                          └──────────┘ │  │ALERTMANAGER │
                                       │  │route/group/ │
                                       │  │inhibit→     │
                                       │  │ <receiver>  │
                                       │  └─────────────┘
 EK LINE: Prometheus = poochne-wala + yaad-rakhne-wala.
 Grafana = dikhane-wala. Alertmanager = phone-bajane-wala. TEEN ALAG CHEEZEIN.
```

```
CARDINALITY EXPLOSION — label-space tree
────────────────────────────────────────
 http_requests_total
   ├── method:   GET POST PUT DELETE              (4)
   │      ├── status: 200 201 400 404 500         (×5 = 20)
   │             ├── endpoint: 20 routes          (×20 = 400)
   │                    ├── pod: 10 replicas      (×10 = 4,000) ✓
   │
   └── + request_id = abc-123 (per-request unique, ~100k values)
          └── 4,000 × 100,000 = 400,000,000 series ✗ RAM DEATH

 RULE: har branch FINITE. Unique-per-request values (IDs, timestamps,
 raw paths) = KABHI label nahi.
```

## 1.9 Key Takeaways / Interview Questions

**Takeaways:** (1) Metric app **khud expose** karta hai; green check photo hai, metric video. (2) Counter pe `rate()`, gauge pe `*_over_time`, histogram se quantile, summary multi-pod pe toot-ta hai. (3) Cardinality = label-values ka product; `request_id`-type label = death. (4) Retention me do caps — jo pehle hit ho, winner wahi.

**Interview Questions (beginner-phrased):**
1. *Prometheus app ke andar ghus ke metrics nikaalta hai?* — Nahi. Pull model: app `/metrics` expose karta hai, Prometheus scrape karta hai; isliye instrumentation app-side ka kaam hai.
2. *Counter 0 pe aa gaya — data loss?* — Restart. `rate()` reset-aware hai; raw diff lene wala code hi galat hai.
3. *Do pods ke summary-p95 ka average kyun galat?* — Quantiles aggregate nahi hote; histogram ke buckets hote hain — SLOs histogram pe.
4. *48h retention set hai, phir bhi 1 din ka data kyun?* — Size cap pehle hit hua (cardinality); caps parallel hote hain, jo pehle cross ho winner.

---

<a id="topic-2"></a>
# TOPIC 2: kube-prometheus-stack — Anatomy, the 3-cluster lean install, retention honesty

## 2.1 Chart reality — ek Helm release, kya-kya

**① Analogy:** Plumbing kit — ek box me pump (Prometheus), siren (Alertmanager), TV (Grafana), do chhote meter-wale (kube-state-metrics, node-exporter) — pehle se aapas me wired.

| # | Component | Karta kya hai | App metrics ya infra? |
|---|---|---|---|
| 1 | **Prometheus Operator** | CRDs dekh ke Prometheus/AM configs **reconcile** | Control-plane, data nahi |
| 2 | **Prometheus** | Collects (scrape) + stores (TSDB) | Heart |
| 3 | **Alertmanager** | Route/group/dedupe/inhibit | Phone system |
| 4 | **Grafana** | Dashboards (TV) — **per-cluster, 3× total** | Sirf paint job, data iska NAHI |
| 5 | **kube-state-metrics** | **K8s OBJECTS** ka state — pods/replicas/restarts | K8s objects — app ka internal behavior NAHI |
| 6 | **node-exporter** | Node CPU/disk/net/mem (USE) | Node-level |
| 7 | **kubelet/cAdvisor** | Container metrics (per-pod CPU/mem) | Container runtime |
| 8 | **pushgateway/blackbox** | Push path + synthetic probes | **Humare lean install me default OFF** |

**⑤ Common confusion:** "Grafana metrics store karta hai?" — Nahi. **Grafana sirf query+drawing karta hai** — uska apna data nahi; wo Prometheus ko poochta hai.

**⑥ What breaks in prod:** kube-state-metrics ko "app metrics" samajh ke alerts uspe lagana — wo pod *objects* ka sach hai, request latency ka nahi.

## 2.2 Operator vs naked Prometheus — CRDs kyun

**① Analogy:** Naked Prometheus ka config ek badha `prometheus.yml` — har change = manual edit + reload, koi history nahi. Operator ne config ko **Kubernetes object** bana diya.

**②/③:** CRDs — `Prometheus`, `ServiceMonitor`, `PodMonitor`, `PrometheusRule`. Versioned, review-able, **Git-able** — Day-13 me monitoring dev pe ArgoCD se deploy hoga — Day-13 detail.

**④ Minimal annotated ServiceMonitor:**

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: order-service
  labels:
    release: <release>        # ← kps ka default selector (ya niche wala values flag)
spec:
  namespaceSelector:
    matchNames: ["<app-namespace>"]
  selector:
    matchLabels:
      app: order-service      # kaunsi Service
  endpoints:
    - port: http              # Service port ka NAME (number nahi!)
      interval: 15s
      path: /metrics
```

**Minimal annotated PrometheusRule (ek recording + ek cause-based TargetDown):**

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: order-service-rules
  labels:
    release: <release>        # same selector discipline
spec:
  groups:
    - name: order-service.recording
      rules:
        - record: service:http_requests:rate5m
          expr: sum by (service) (rate(http_requests_total[5m]))
    - name: order-service.alerting
      rules:
        - alert: TargetDown
          expr: up{job="order-service"} == 0    # ← up{} = scrape succeeded? 1/0
          for: 5m                               # cause-based dampener — YAHAN allowed
          labels:
            severity: warning
          annotations:
            summary: "target down: {{ $labels.instance }}"
            runbook_url: "https://<runbook-host>/<path>"   # paging alerts pe MANDATORY
```

**⑤ Common confusion:** "ServiceMonitor banaya, target kyun nahi aaya?" — 90% cases: **`release:` label selector mismatch.** Fix dono taraf se: values me `serviceMonitorSelectorNilUsesHelmValues: false` (sab SMs uthao), **ya** app SM pe `release: <release>` label. `up{}` yaad rakho — scrape succeed hua to 1, warna 0.

**⑥ What breaks in prod:** `port: http` galat naam = **silent zero targets** — koi error nahi, khaali Targets page.

## 2.3 Recording rules — why pre-compute

**① Analogy:** Har dashboard refresh pe shaadi ka khana dobara pakana. Recording rule = subzi subah kaat ke rakhi — **ek baar mehnga, har query sasti.**

**②/③:** PromQL expression jo har evaluation interval pe chalti hai, result **naye metric** ke roop me TSDB me wapas. Naming **`level:metric:operations`**:

```
service:http_requests:rate5m
   │          │          │
 level     metric    operation     # colons = recording-rule convention
```

**④ Worked:** `histogram_quantile(0.95, sum by (le) (rate(...[5m])))` — 3 dashboards × 4 panels × har refresh = wahi heavy query baar-baar. Recording rule `service:http_request_duration:p95_5m` ne ise ek cheap read banaya; alert bhi isi pe.

**⑤ Common confusion:** "Recording rule alert deti hai?" — Nahi. **Recording = pre-computed number; alerting = condition.** Dono PrometheusRule me, kaam alag.

**⑥ What breaks in prod:** Rule ka expression galat, dashboard "green" — kisi ne rule-ka-output ko source se validate nahi kiya. Isliye `promtool` (Topic 3): `check rules` = syntax; `test rules` = math ka unit test — Day-12 isse SLO burn math test karega — Day-12 detail.

## 2.4 kind-fix lean values block (dev sample, plan-lock)

```yaml
# values-kind-dev.yaml — write-time 2026-12-25; keys verify on docs / helm show values
# ── kind reality fix (FACT: in 4 ke metric endpoints kind me exist NAHI karte) ──
kubeEtcd:
  enabled: false
kubeScheduler:
  enabled: false
kubeControllerManager:
  enabled: false
kubeProxy:
  enabled: false

# ── lean sizing (plan-lock: single replicas, CPU ≤100m) ──
prometheus:
  prometheusSpec:
    replicas: 1
    retention: 48h              # PLAN-LOCK dev (time cap)
    retentionSize: 2GB          # PLAN-LOCK dev (size cap) → --storage.tsdb.retention.size
    externalLabels:
      cluster: kind-dev         # ← PLAN-LOCK: teeno clusters, har install
    resources:
      requests:
        cpu: 100m               # plan-lock ceiling
        memory: <placeholder>
    # sampleLimit: <per-target-cap>  # blast-radius guardrail — value Day-13 drill me set; guess NAHI
    serviceMonitorSelectorNilUsesHelmValues: false   # ya app SM pe release: <release> label
alertmanager:
  alertmanagerSpec:
    replicas: 1
    resources:
      requests:
        cpu: 100m
grafana:
  defaultDashboardsEnabled: true
  adminPassword: "<set-in-VAULT-not-git>"   # placeholder; secret Day-6 pattern
  service:
    type: ClusterIP             # NO NodePort, NO hostPort — port-forward only
```

**Stage/prod copy:** same skeleton; `cluster: kind-stage|kind-prod`, `retention: 24h`, `retentionSize: 1GB`.

## 2.5 Helm discipline — ORDERED

**① Analogy:** Day-10 ka lesson yahan bhi — **pehle render, phir install.** Bina dekhe `helm install` = blind kharedi.

```bash
# 1. Repo add — aaj ke hands-on ke liye SIRF ye repo
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

# 2. Show chart — exact <chart-version> pin + values inventory
helm show chart prometheus-community/kube-prometheus-stack
helm show values prometheus-community/kube-prometheus-stack | less
#    → ArtifactHub cached pages stale ho sakte hain — repo/chart hi source of truth

# 3. TEMPLATE render BEFORE install — Day-13 ka Loki lesson aaj se:
#    selector, retention flags, externalLabels kahan land rahe — dekh ke hi install
helm template <release> prometheus-community/kube-prometheus-stack \
  -f values-kind-dev.yaml --version <chart-version> | less

# 4. Install — PINNED, floating kabhi nahi
helm install <release> prometheus-community/kube-prometheus-stack \
  -n monitoring --create-namespace \
  -f values-kind-dev.yaml --version <chart-version>
```

**⑤ Common confusion:** "`helm template` vs `--dry-run`?" — `template` pure offline render hai; `--dry-run` kuch lookups cluster se karta hai — verify on docs.

**⑥ What breaks in prod:** Step 2 skip → `retentionSize` key ka naam galat → **cap silently apply hi nahi** → 2 GB wall kagaz pe. Keys `helm show values` se verify hoti hain, is guide se nahi.

## 2.6 Port-forward only + Targets healthy checklist

```bash
# Prometheus UI → http://localhost:9090
kubectl --context kind-dev -n monitoring port-forward \
  svc/<release>-kube-prometheus-stack-prometheus 9090:9090

# Alertmanager UI → http://localhost:9093
kubectl --context kind-dev -n monitoring port-forward \
  svc/<release>-kube-prometheus-stack-alertmanager 9093:9093

# Grafana UI → http://localhost:3001   ← local ALT port; :3000 = GitLab web clash
kubectl --context kind-dev -n monitoring port-forward \
  svc/<release>-grafana 3001:3000

# Grafana password — evidence me PRINT nahi (redaction):
kubectl -n monitoring get secret <release>-grafana \
  -o jsonpath='{.data.admin-password}' | base64 -d
```

**Targets healthy checklist (`http://localhost:9090/targets`):**

1. Har **expected** target pe **`up == 1`** — spot check: `up{cluster="kind-dev"}`.
2. **Kind-absent slots se koi red NAHI** — etcd/scheduler/controller-manager/kube-proxy rows **exist hi nahi karni chahiye** (dikhi = values fix apply nahi hua).
3. **Only expected targets** — mystery target = stale ServiceMonitor.

**DOWN triage order (ek-ek step, isi sequence me):** (1) Service exist karti hai? (2) port **NAME** SM se match karta hai? (3) pod ke andar `/metrics` reachable hai (`kubectl exec … wget`)? (4) NetworkPolicy block? (5) ServiceMonitor `selector`/`release` label match?

## 2.7 Retention honesty — time AND size

- **"48h" = ceiling, promise nahi.** Size cap (2 GB) pehle hit hua to effective retention chhota (1.6 ka math).
- **Bursty app 2 GB pehle hit kar sakta hai** — defence: kam series (cardinality discipline), interval badhana = kam samples, `sampleLimit` guardrail (glimpse aaj; drills — Day-13 detail.).
- **`--storage.tsdb.retention.size` hi real ceiling hai** — time cap fat data ke saamne haar maan leta hai.
- **Verify via `/status`:** Prometheus UI → **Status → TSDB** — head stats, series count, WAL size. Stage/prod: 24h/1GB, same honesty.

## 2.8 Anatomy diagram

```
KIND-DEV CLUSTER (aaj ka install)                  LOCAL LAPTOP
─────────────────────────────────                 ──────────────
 namespace: monitoring
 ┌──────────────────────────────────────────┐
 │  kube-prometheus-stack (<chart-version>) │
 │                                          │
 │  Prometheus ──scrape──▶ order-service    │   port-forward
 │      │  (TSDB: WAL→head→blocks,          │◀──────────── 9090:9090
 │      │   48h/2GB caps)                   │   Prometheus UI
 │      │                                   │
 │      ├──▶ Alertmanager (routing)         │◀──────────── 9093:9093
 │      │         │                         │   AM UI
 │      │         ▼                         │
 │      │    <receiver: placeholder>        │
 │      │                                   │
 │      └──▶ Grafana (TV — dashboards)      │◀──────────── 3001:3000
 │                                          │   Grafana UI (local ALT port!)
 │  kube-state-metrics (K8s objects)        │
 │  node-exporter (node USE)                │   NO NodePort. NO hostPort.
 │  kubelet/cAdvisor (containers)           │   Port-forward = ONLY path.
 │  Prometheus Operator (CRDs→configs)      │
 └──────────────────────────────────────────┘
 externalLabels: { cluster: kind-dev }  ← har sample pe chipka
 (kind-stage / kind-prod: SAME anatomy, 24h/1GB, HELM-MANUAL)
```

## 2.9 Key Takeaways / Interview Questions

**Takeaways:** (1) Ek release = 8 components; **Grafana data store nahi** — dashboard layer. (2) Operator+CRDs = scrape config Git-able (`ServiceMonitor`/`PrometheusRule`), `prometheus.yml` manual edit nahi. (3) ServiceMonitor debug ka 90% answer = selector/`release` label mismatch. (4) kind me 4 control-plane endpoints exist nahi karte — disable karna **correct install** hai, broken nahi.

**Interview Questions (beginner-phrased):**
1. *Prometheus aur Grafana me farak?* — Prometheus scrape+store+query (TSDB); Grafana sirf visualize — uska apna data nahi, wo Prometheus ko query karta hai.
2. *Targets DOWN — install toota?* — Pehle poochho kaunse: kind ke absent slots (galat config) ya app target (asli problem) — phir triage order (2.6).
3. *Retention 48h ki guarantee?* — Kuch nahi, jab tak `/status` pe size-cap usage verify nahi kiya.
4. *Naya app scrape karna hai — kya edit karoge?* — App ki Service ke against ServiceMonitor (selector discipline ke saath); `prometheus.yml` ko haath nahi.

---

<a id="topic-3"></a>
# TOPIC 3: Rules & Alertmanager — the phone, its wiring, its discipline

## 3.1 Alert rule anatomy — har hissa 3 AM ke liye

```yaml
- alert: OrderServiceHigh5xxRate
  expr: |                                  # ← MATH: kab janam
    sum(rate(http_requests_total{status=~"5.."}[5m]))
      / sum(rate(http_requests_total[5m])) > 0.05
  for: 5m                                  # ← DAMPENER: kitni der tikna zaroori
  labels:                                  # ← MACHINE: routing isi se
    severity: warning
    service: order-service
  annotations:                             # ← INSAAN: 3 AM pe jo padha jaayega
    summary: "order-service 5xx {{ $value | humanizePercentage }}"
    description: "5xx ratio {{ $value | humanizePercentage }} on {{ $labels.instance }}"
    runbook_url: "https://<runbook-host>/<path>"   # paging alerts pe MANDATORY
```

**Rule of thumb:** `labels` = robot ke liye, `annotations` = insaan ke liye. 3 AM wale ko chahiye: **kya toota, kitna bura, ab kya karna hai** (runbook). Agar annotation sirf alert-ka-naam repeat kare — wo annotation nahi hai.

## 3.2 `for:` semantics — honestly

**① Analogy:** Doctor: "bukhar 24 ghante se upar hai to phone karo" — ek jhatke ka bukhar nahi, **tikta hua bukhar**. `for:` wahi tikta window.

**②/③ Definition + timeline:**

```
 5xx-ratio
    ▲
 6% │            ╭──────────────────────  ← FIRING (for: 5m paar)
    │            │
    │      ╭─────╯─────╮   ╭──╮         ← chhote spikes: pending me hi
 5% │──────╯            ╰───╯  ╰──────    mar gaye, kabhi firing NAHI
    └────┬─────────────┬─────────┬────▶ time
       pending       pending    firing
       shuru         4m pe end  (5m CONTINUOUS true ke baad)
```

**④ Worked:** `for: 5m` + 15s evaluation (chart default — verify on docs) = lagbhag **20 consecutive true evaluations** chahiye firing se pehle. 30-second spike = 2 evaluations = pending me khatam. **Flap dampening yahin hota hai.**

**⑤ Common confusion:** "`for:` laga diya to alert kabhi nahi aayega?" — Aayega; **sirf flaps nahi aayenge.** Tika hua problem 5m baad waise hi fire karega.

**⑥ What breaks in prod:** Har jagah `for: 0` = har micro-spike ka page; har jagah `for: 1h` = 1h outage ka pehla page 1:05 AM pe. **`for:` ka size = problem ki nature se, default habit se nahi.**

> ### 🟥 RED BOX — verbatim, ek hi baar
> **"Burn-rate/SLO alerts MUST NOT carry `for:` — the Workbook omits duration there; the short window does the job."**
>
> (Burn-rate me short query window **khud** dampening hai; uske upar `for:` = double-dampening = SLO violation ka page dhere. Full burn table + bucket-ratio latency SLI wahan — Day-12 detail.)

**Chhote cousins, ek-ek line:**
- `keep_firing_for:` — firing hua to halki halchal pe chup nahi hota, flutter band.
- `ALERTS` metric — **har alert khud ek time series hai** (`ALERTS{alertname=…,alertstate=…}`) — "kitne alerts firing hain" bhi query hoti hai. Meta!

## 3.3 `promtool check` + `promtool test` — rules ka QA

**Check = syntax. Test = math.**

```bash
promtool check rules order-service-rules.yaml   # syntax, naming, duplicate alerts
promtool test rules order-service-rules-test.yaml  # fixture → expected alerts
```

**Tiny fixture sketch (exact schema verify on docs):**

```yaml
rule_files: [order-service-rules.yaml]
evaluation_interval: 1m
tests:
  - interval: 1m
    input_series:
      - series: 'http_requests_total{status="500",service="order"}'
        values: "0+10x20"                 # 0,10,…,200 — har minute +10 (20 intervals)
    alert_rule_test:
      - eval_time: 20m                    # expr true + for: 5m paar ⇒ FIRING?
        alertname: OrderServiceHigh5xxRate
        exp_alerts:
          - exp_labels: { severity: warning, service: order-service }
```

**Kaun jeet-ta hai 2 AM:** teams jo rules unit-test karti hain, wo **accident se khud ko page nahi karti** — threshold ka off-by-ten bug test me pakda jaata hai, raat me nahi.

## 3.4 Alertmanager — routing brain

**① Analogy:** Hospital ka triage desk — sab alerts ek gate se; desk decide karta hai kaunse doctor (receiver) ko, kitne patients **ek pagdi me** (grouping), aur senior ward me pahunch chuka to uski chhoti notes (warnings) rok do (inhibition).

**②/③ Routing tree:**

```
                 ALERTS (from Prometheus rules)
                              │
                              ▼
              ┌───────────────────────────┐
              │       ALERTMANAGER        │
              │  (dedupe → route tree)    │
              └────────────┬──────────────┘
                           ▼
             ROOT route: receiver = "null-default"
             ┌────────────────────────────────────────┐
             │ ⚠ UNMATCHED = SWALLOWED. DELIBERATE.    │
             │ Naya severity aaya, routing nahi likhi  │
             │ → chup-chaap drop. Isliye rollout DNA   │
             │   (3.7) me pehle null receiver hi       │
             └───────┬───────────────────┬────────────┘
                     │ matchers: child   │ matchers: child
       severity =~ "info|warning"     severity = "critical"
                     ▼                   ▼
            ┌────────────────┐  ┌────────────────────┐
            │  team-dev      │  │  team-platform     │
            │ receiver:      │  │ receiver:          │
            │ <slack-webhook-dev-placeholder>   │
            └────────────────┘  └────────────────────┘
             (ALL receiver URLs = <placeholders> — koi real
              webhook URL/token is doc me NAHI, kabhi nahi)
```

**④ Grouping — ek line each + "Slack-noise saved" story:**

| Setting | Ek line | Default-ish (verify on docs) |
|---|---|---|
| `group_by` | Same-label-value alerts **ek notification me** | `['alertname','cluster','service']` |
| `group_wait` | Pehle alert ke baad **kitni der aur ruke** taaki batch bane | 30s |
| `group_interval` | Us group ki **agli batch kab** | 5m |
| `repeat_interval` | Firing ka **repeat reminder** kitni der me | 4h |

**Story:** Deploy night pe config bug → 12 pods ek saath restart → 12 alerts. Bina grouping = 12 pings = phone silent = asli critical miss. `group_by` + `group_wait: 30s` = **12 alerts → 1 notification**: "12 instances affected." Noise saved, signal zinda.

**Inhibition — storm preventer:**

```
Inhibition rule (shape):
  source_matchers: [ alertname = "NodeDown", severity = "critical" ]
  target_matchers: [ severity = "warning" ]
  equal: [ 'node' ]

MATLAB: 1 node down (critical NodeDown) → usi node ke
8 × PodNotReady warnings MUTE. Root cause pehle se bol raha hai
"yahan hai" — 8 child alerts phone pe sim-sim bajane ki zaroorat nahi.
```

**Silences — time-bound, permanent kabhi nahi:**

```bash
# UI se bhi, CLI se bhi:
amtool silence add --duration 2h \
  -c "Known-issue <TICKET-ID>: maintenance window, 2h expiry" \
  'service="order-service"'
amtool silence query 'service="order-service"'   # kya silent hai
amtool silence expire <silence-id>               # jaldi khatam
```

**DNA connection (Day-4/5 ticket+expiry):** silences **expire hote hain** — permanent problem ko permanent **fix** chahiye, permanent silence nahi. "Bas mute kar do" 2 hafte baad ek aur unseen outage. **Silence = ticket wale ke liye; mute = escape nahi.**

## 3.5 `matchers:` (0.27+, PRIMARY) vs legacy `match`/`match_re` (LEGACY)

| # | Syntax | Status | Example | Note |
|---|---|---|---|---|
| 1 | `matchers:` (list) | **PRIMARY — AM ≥0.27 ka standard** | `matchers: [ severity = "critical" ]` | Operators: `=`, `!=`, `=~`, `!~` |
| 2 | `match:` (map) | **LEGACY — note-only, naya config isme NAHI** | `match: { severity: critical }` | Equality only; deprecation path — verify on docs |
| 3 | `match_re:` (map) | **LEGACY — note-only** | `match_re: { service: "order-.*" }` | Regex; `=~` same kaam list syntax me |
| 4 | `time_intervals` / `mute_time_intervals` | Current | dekho neeche | Naya scheduling |

**`time_intervals` vs `mute_time_intervals`:** `time_intervals` = **global named windows** define karne ka block ("weekends", "nights"); `mute_time_intervals` = **route-level field** — us route ke notifications un windows me **suppress** (team-dev route weekend mute).

**YAML quoting gotcha (spaces!):**

```yaml
# GALAT — spaces ke saath unquoted toot jaata hai:
matchers: [ team = platform oncall ]
# SAHI — quoted:
matchers: [ 'severity = "critical"', 'team = "platform oncall"' ]
```

## 3.6 `amtool` toolkit — ek line each

| Command | Kya answer deta hai |
|---|---|
| `amtool check-config <file>` | Config valid? Routes/matchers me typo? (CI-me daalne layak) |
| `amtool silence add/query/expire` | Kya silent hai, kitni der, kaise jaldi khatam |
| `amtool config routes` | **Decision-tree dry-run:** "severity=critical kis receiver ko jaayega?" — bina fire kiye routing test |

## 3.7 Watchdog + meta-monitoring (mention-only)

- **Watchdog:** ek **always-firing** canary jo Alertmanager se `<heartbeat-receiver-placeholder>` tak constantly jaata hai — "koi alert nahi aaya" vs "pipeline dead hai" ka farak yahi banata hai. **Aaj implement NAHI — Day-14 detail.**
- **"Who watches Prometheus?"** — Prometheus khud apna target: **`up == 0`** uske scrape-failure alert ke liye. Concept aaj, drills — Day-14 detail.
- **Grafana note (ek line):** Alertmanager hi **single routing plane** rahega — Day-12 ka Grafana alerting usse replace nahi karega — Day-12 detail.

## 3.8 Rollout DNA (series continuity)

| Stage | Kya hota hai | Humari series me |
|---|---|---|
| **Report-only** | Alerts fire, receiver = `null-default` (swallowed) — sirf evidence | Day-4 Sonar report-only, Day-5 Trivy report-only |
| **Baseline** | ~1 hafta data — normal noise vs asli signal | Ticket+expiry noise suppression |
| **Hard gate** | Real receiver, real page — **permanent silencing FORBIDDEN** | Day-4 Gitleaks hard gate, Day-5 Trivy consumer gate |

Naye receivers ka intro bhi isi curve pe: pehle null, ek hafta, phir route. **Pehli raat hi page = tuning data ke bina decision** — wahi galti jo Day-4 me report-only stage ne bachayi thi.

## 3.9 Key Takeaways / Interview Questions

**Takeaways:** (1) `expr` = math, `labels` = routing, `annotations` = 3 AM wala insaan, `runbook_url` = paging pe mandatory. (2) `for:` = flap dampener, cause-based; **burn/SLO pe prohibited** (3.2 RED BOX). (3) Root receiver `null-default` **deliberately swallowed** — `amtool config routes` se dry-run. (4) Silence = ticket + expiry; permanent silencing forbidden.

**Interview Questions (beginner-phrased):**
1. *Pending vs firing?* — Expression true par `for:` window adhoora = pending; window paar = firing; sirf firing Alertmanager tak jaata hai.
2. *`match` ya `matchers`?* — AM ≥0.27 pe **`matchers:` list syntax**; `match`/`match_re` legacy — naye config me nahi.
3. *Alert aaya hi nahi — pipeline dead tha ya sach me problem nahi?* — Bina Watchdog canary ke ye bata nahi sakte; isliye always-firing canary exist karta hai.
4. *12 alerts ek saath — kya hota hai?* — `group_by`+`group_wait` batch karta hai (1 notification); parent critical ho to inhibition child warnings mute kar deta hai.

---

<a id="gotchas"></a>
# TOP 5 GOTCHAS FOR DAY 11

| # | Confusion | ❌ Wrong answer | ✅ Right answer | Kyun matter karta hai prod me |
|---|---|---|---|---|
| 1 | "kind me Targets DOWN dikh rahe — install toota?" | "Sab reinstall karo." | **Pehle poochho kaunse targets.** etcd/scheduler/controller-manager/kube-proxy endpoints kind me **exist hi nahi karte** — unhe `enabled=false` karna hi correct install hai. Sirf **app target** ka DOWN = asli problem. | False-red pe panic debugging ke ghante waste; isi liye checklist "only expected targets" bolti hai. |
| 2 | "Prometheus metrics **push** karta hai na, agent jaisa?" | "Haan, agent install karke data bhejta hai." | **Pull model** — app `/metrics` **expose**, Prometheus **scrape**. Push ka ek edge case (pushgateway, batch jobs) — humare lean install me OFF. | Push/pull = debugging ka farak: pull me `up{}` target-level health deta hai; push me "data nahi aaya" ka diagnosis andhera. |
| 3 | "p95 kaise — direct `p95()` likh du?" | "PromQL me `p95(<metric>)` hota hai." | **Aisa function nahi.** p95 = `histogram_quantile(0.95, sum by (le) (rate(<metric>_bucket[5m])))` — 3 steps (rate → sum by le → quantile), aur result **bucket-width estimate**, exact nahi. | Direct-p95 sochne wala summary metrics likh deta hai jo multi-pod aggregate nahi hota — SLO math upar se toot jaata hai. |
| 4 | "AM ≥0.27 pe `match:` ya `matchers:`?" | "Dono same, jo easy ho." | **`matchers:` list syntax PRIMARY**; `match`/`match_re` **LEGACY** — sirf purane configs me dikhega, naye me kabhi nahi. | Mixed-syntax configs deprecation warnings + review friction; `match_re` ka regex sochna mushkil. |
| 5 | "SLO burn alert me bhi `for:` — safety ke liye?" | "Haan, har alert pe `for: 5m` standard." | **NAHI.** Burn-rate/SLO alerts pe `for:` **prohibited** (Topic 3.2 ka verbatim RED BOX) — short window khud dampening hai; double-dampening SLO violation ka page dhere karta hai. | SLO alerting ka purpose "jaldi pakdo" hai; `for:` usi ko defeat karta hai. (Burn table — Day-12 detail.) |

---

<a id="lab"></a>
# LAB POINTER — `lab/day-11/Day-11-Lab.md` (outline ONLY)

1. **Preflight ×3** — `free -g` + contexts (`kind-dev|stage|prod`) + Day-7 clusters zinda (`kubectl get nodes` per cluster).
2. **Pin verify** — `helm repo update` + `helm show chart prometheus-community/kube-prometheus-stack` → `<chart-version>` note (never floating).
3. **kind-fix + lean values** — `values-kind-dev.yaml` (4× `enabled=false`, replicas 1, cpu 100m, `cluster: kind-dev`, `retention: 48h` / `retentionSize: 2GB`, `serviceMonitorSelectorNilUsesHelmValues: false`).
4. **Helm discipline full run** — repo add → show chart → `helm template | less` → `helm install --version <chart-version>` (dev).
5. **Port-forward + Targets UP checklist** — 9090 / 9093 / **3001**; `up{cluster="kind-dev"}` spot check; kind-absent rows ABSENT confirm.
6. **Stage/prod helm-manual** — same skeleton, `kind-stage`/`kind-prod` labels, **24h/1GB** caps.
7. **Recording rule + promtool + TargetDown drill** — `promtool check rules` + `promtool test rules`; TargetDown trigger karke **UI silence + `amtool silence add --duration`** dono.
8. **Cardinality glimpse** — `sampleLimit` behavior dekho (theory 1.5; drills — Day-13 detail.).

> **Reading ≠ execution evidence.** Ye outline `lab/day-11/Day-11-Lab.md` ka map hai — lab file hi evidence hai.

---

<a id="closing"></a>
# 🎧 COMMUTE TIP

- **Pass 1 (30-40 min):** Glossary (25 words) + teeno topic KEVAL headings + preflight table. Sirf vocabulary aur "kya-kya hai" ka map. Har word ka apna ek-line version — apne shabdon me.
- **Pass 2 (60-90 min):** Diagrams + worked numbers. 4 ASCII diagrams **redraw** karo (flow, TSDB lifecycle, cardinality tree, anatomy + routing tree) — phir bina dekhe recompute: 1042→1058 over 15s ⇒ rate ≈ 1.07/s; 940/1000 ⇒ 94% under 300ms; 4×5×20×10 = 4,000 → `request_id` ⇒ 400M = death; 4,000 vs 500k series ka retention math.
- **Pass 3 (30-40 min):** Gotchas (5) + lab outline (8 steps) + recap. Har gotcha "wrong answer pehle bolo, phir correct" format me — interview me yahi format kaam aata hai.

## Closing mental model

> **"Day 11 = apna pulse khud expose karwao — Prometheus poochta hai, TSDB yaad rakhta hai, Grafana dikhta hai, Alertmanager phone bajaya hai."**

---

<a id="recap"></a>
# 📚 ONE-PAGE RECAP

| # | Concept | One line | "Yaad rakho" one-liner |
|---|---|---|---|
| 1 | Metric | Named number jo app expose karta hai | "Apna pulse khud expose karwao" |
| 2 | Time series | Metric+labels ka unique combo ka history | "Naam + tags + video" |
| 3 | Label | `key=value` tag, series multiply | "Har unique combo = ek series" |
| 4 | Scrape | Prometheus ka pull | "Woh poochta hai, tum push nahi karte" |
| 5 | Target | Scrape address | "Targets page ki ek row" |
| 6 | Counter | Odometer — sirf badhta hai | "Rate lagao, raw nahi" |
| 7 | Gauge | Bathroom scale | "over_time functions, rate nahi" |
| 8 | Histogram | Buckets + sum + count | "le = cumulative; p95 isi se" |
| 9 | Summary | Client-side quantiles | "Multi-pod pe toot-ta — SLOs histogram" |
| 10 | TSDB | Time-series database | "WAL→head→blocks, crash-safe" |
| 11 | WAL | Crash-safety log | "Pehle likho, phir RAM me rakho" |
| 12 | Block/head | 2h RAM chunk vs disk chunks | "Head mutable, block immutable" |
| 13 | Retention | Time + size caps, parallel | "Jo pehle hit ho — winner wahi" |
| 14 | Cardinality | Label-values ka product | "request_id label = RAM death" |
| 15 | Scrape interval | Kitni der me ek pull | "15s default; zyada = mehnga" |
| 16 | Recording rule | Pre-computed PromQL as metric | "Shaadi ka khana pehle se pakao" |
| 17 | Alerting rule | Condition → Alert | "expr + for + labels + annotations" |
| 18 | Pending vs firing | `for:` window wait vs trigger | "Bukhar tikhna zaroori" |
| 19 | Route/Receiver | Decision tree / destination | "Unmatched = null-default swallow" |
| 20 | group_by | Ek jaise alerts ek notification | "1 message > 12 pings" |
| 21 | Inhibition | Critical child warnings mute | "Root cause bol chuka hai" |
| 22 | Silence | Time-bound mute | "Ticket hai, escape nahi — expire hota hai" |
| 23 | SLI/SLO/error budget | Signal / target / allowed failure | "Budget pe alerting — Day-12 detail." |
| 24 | port-forward | Localhost tunnel — ONLY UI path | "Grafana :3001, GitLab :3000 — clash avoided" |

---

*Day-11 Reading v2 — pads liya, ab evidence: `lab/day-11/Day-11-Lab.md`. Agla stop: Day-12 — SLOs, burn table, app instrumentation, Grafana-as-code — Day-12 detail.*
