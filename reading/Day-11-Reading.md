# DAY 11 READING — Metrics Foundations, kube-prometheus-stack, Rules & Alertmanager

**Assumed done:** Day 1–10 by name only.  
**Goal in one line:** Day 11 = metrics samajhna, `kube-prometheus-stack` ko lean tareeke se dev-first install karna, aur Alertmanager ko phone-exchange ki tarah discipline se wire karna.

---

## Pins / verify block

Write-time: 2026-12-25. Lab execution se pehle har pin ko verify karo. Unknown values `<placeholders>` rahenge — guess nahi.

| Pin | Rule / value | Verify |
|---|---|---|
| kube-prometheus-stack chart | `prometheus-community/kube-prometheus-stack`, chart version `<chart-version>` | `helm show chart` on lab — verify on docs |
| Prometheus line | Prometheus 3.x line is current; exact image tag chart-pinned | verify on lab |
| Alertmanager | `>= 0.27`; `matchers:` list syntax primary; legacy `match` / `match_re` note-only LEGACY | verify on docs |
| `promtool` / `amtool` | Ship inside Prometheus / Alertmanager images pinned by chart | verify on lab |
| Kubernetes node image | `kindest/node:v1.31.4` unless lab host deliberately refreshed | verify actual cluster version |
| kind / Helm CLI | Versions float; owner re-verifies locally; no floating install in production scripts | verify on lab |
| Chart repo honesty | `kube-prometheus-stack` stays in `prometheus-community`; Loki/Tempo/Grafana charts moved to `grafana-community/helm-charts`; Alloy stays in `grafana` repo | Day-11 installs kube-prometheus-stack only; Loki/Tempo/Alloy hands-on are Day-13 — Day-13 detail |
| Exemplars | `enableFeatures: [exemplar-storage]` is pointer-only today | Full exemplar mechanics are Day-13 — Day-13 detail |
| TSDB caps | dev `48h / 2GB`; stage + prod `24h / 1GB` | enforce time AND size — verify on docs |
| `external_labels` | `cluster: kind-dev` / `kind-stage` / `kind-prod` set Day-11 on all 3 clusters | verify on lab |
| Grafana | 3× per-cluster Grafana; cross-cluster single pane is later, not hands-on | Day-14 detail |
| CPU budget | Prometheus requests `<= 100m`; single replicas | verify on lab |
| Network exposure | No host ports ever; port-forward is the only UI path | Grafana default `:3000` clashes with GitLab web `:3000` → local alt port `3001` |
| kind absent targets | `kubeEtcd`, `kubeScheduler`, `kubeControllerManager`, `kubeProxy` scrapes disabled | this is a fact, not a hedge |
| ServiceMonitor selection | `serviceMonitorSelectorNilUsesHelmValues: false` OR release-label the app ServiceMonitor | verify exact key for `<chart-version>` |
| Retention size | `--storage.tsdb.retention.size` must be enforced; chart maps `retentionSize` | verify on docs |
| Drill target | `python-order-service` is name-only today | Full app instrumentation is Day-12 — Day-12 detail |
| Watchdog / meta-monitoring | Mention-only today | Implementation is Day-14 — Day-14 detail |
| Evidence discipline | Placeholders only; no secrets, hostnames, IPs, tokens, kubeconfigs | reading ≠ execution evidence |

---

## Table of Contents

- [Read-me-first glossary](#glossary)
- [PRE-FLIGHT / CE HONESTY](#preflight)
- [TOPIC 1 — Metrics Foundations](#topic-1)
- [TOPIC 2 — kube-prometheus-stack](#topic-2)
- [TOPIC 3 — Rules & Alertmanager](#topic-3)
- [Top 5 Gotchas for Day 11](#gotchas)
- [Lab Pointer](#lab)
- [Closing Mental Model](#closing)
- [One-page Recap](#recap)

---

## <a id="glossary"></a>Read-me-first glossary

| Term | Plain meaning |
|---|---|
| Metric | Ek number jo time ke saath change hota hai, jaise requests/sec ya memory used |
| Label | Metric ka dimension, jaise `namespace="dev"`, `pod="order-abc"` |
| Series | Metric name + exact label set; Prometheus ki atomic time-line |
| Cardinality | Total active series count; labels jitne zyada, series utni zyada |
| Counter | Sirf badhne wala number; restart pe reset; `_total` naming |
| Gauge | Abhi ka value; badh bhi sakta hai, ghat bhi; jaise memory |
| Histogram | Requests ko buckets mein ginta hai; `_bucket`, `_sum`, `_count` |
| Summary | Client-side quantiles; usually SLO ke liye galat tool |
| Scrape | Prometheus ka target ke `/metrics` pe jaana aur sample lena |
| Pull | Model jisme Prometheus target se data poochta hai |
| Push | Model jisme target data bhejta hai; Day-11 mein limited use |
| Exporter | Woh process jo metrics ko `/metrics` format mein expose karta hai |
| `/metrics` | HTTP endpoint jahan Prometheus text-format samples padhta hai |
| Prometheus | Metrics scraper + store + query engine + alert rule evaluator |
| TSDB | Prometheus ka local time-series database |
| WAL | Write-ahead log; crash se samples bachata hai |
| Head | RAM/mmap ka recent data region; active series yahan rehti hain |
| Block | Compacted on-disk TSDB chunk |
| Compaction | Head samples ko disk blocks mein pack karna |
| Retention | Kitna data rakhna hai: time aur size dono se |
| PromQL | Prometheus ka query language; vectors aur functions |
| `rate()` | Counter ka per-second average over range vector |
| ServiceMonitor | CRD jo batata hai Prometheus ko kaunse Service ko scrape karna hai |
| Alertmanager | Alerts ko group, route, inhibit, silence, send karta hai |
| Grafana | Dashboarding UI; Prometheus ko store nahi karta |

---

## <a id="preflight"></a>PRE-FLIGHT / CE HONESTY

| Lock | What it means | Why |
|---|---|---|
| GitLab CE has no native observability plane | Prometheus / Grafana / Alertmanager self-managed software hain | CE pe “click to enable monitoring” ka illusion mat rakho |
| Day-11 scope | `kube-prometheus-stack` only | Loki / Tempo / Alloy hands-on are Day-13 — Day-13 detail |
| Cluster plan | All 3 clusters get metrics foundation, but Day-11 install dev-first | stage/prod expansion explicit, silent nahi |
| GitOps status | Phase-2 GitOps untouched by Day-11 | Day-13 monitoring stack ko dev-only GitOps karega — Day-13 detail |
| Grafana topology | 3× per-cluster Grafana | ek cluster ka Grafana doosre ka data nahi dekhta unless later design |
| Network exposure | No host ports; port-forward only | GitLab web `:3000` clash avoid; lab UI local alt port `3001` |
| `external_labels` | `cluster: kind-dev|kind-stage|kind-prod` on all 3 | future federation/single-pane ke liye identity lock |
| TSDB caps | dev `48h / 2GB`; stage/prod `24h / 1GB` | shared host pe disk/RAM surprise nahi chahiye |
| CPU / replicas | requests `<= 100m`; single replicas | lean per-env; production HA later, not Day-11 |
| kind absent targets | etcd / scheduler / controller-manager / proxy scrapes disabled | kind nodes pe ye static-targets nahi hain; DOWN noise permanent ban sakta hai |
| ServiceMonitor discovery | `serviceMonitorSelectorNilUsesHelmValues: false` OR release-label app SM | app metrics discover ho, par control clear rahe |
| Falco / Kubescape namespaces | Untouched | Day-9 runtime security plane separate hai |
| Budget honesty | 62 GB / 16-core shared host; `free -g` before install | Prometheus + Grafana + Alertmanager per cluster add cost karte hain |
| Full triad budget | Day-11 = Prometheus / Grafana / Alertmanager only | Loki + Tempo + Alloy incremental budget ≤ 2 GB is Day-13 — Day-13 detail |
| Rollout DNA | report-only → 1-week baseline → hard gate | same curve as Day-4 Sonar / Day-5 Trivy |
| Silencing DNA | permanent silencing forbidden | silences expire; permanent problems get permanent fixes |
| Evidence DNA | placeholders only; evidence-first | reading ≠ execution evidence |

---

## <a id="topic-1"></a>TOPIC 1 — Metrics Foundations: why metrics, the pillar, the math

### 1.1 Why “green on my machine” dies silently

**Analogy / story:**  
Subah 2 baje `python-order-service` ka pod chal raha hai. Logs mein ek error aaya. Koi nahi dekh raha. Metrics nahi the, isliye koi graph nahi gira, koi alert nahi baja. App “green” dikha, par users ke liye 5% requests fail ho rahi thi.

**Plain definition:**  
Metric = ek named number + labels, jo time ke saath collect hota hai. App ko metric expose karna padta hai kyunki Prometheus ko pata chale ki app ke andar kya chal raha hai.

**Exact mechanism / config:**  
App ek HTTP endpoint expose karta hai, usually `/metrics`. Prometheus us endpoint ko periodically scrape karta hai. Example shape:

```text
http_requests_total{method="GET",status="200",endpoint="/orders"} 1042
http_requests_total{method="GET",status="500",endpoint="/orders"} 12
```

**Worked numeric example:**  
Agar 1 minute mein 1,000 requests aayi aur 12 fail hui:

```text
requests/min = 1000
errors/min   = 12
error ratio  = 12 / 1000 = 1.2%
```

Per-second:

```text
1000 / 60 ≈ 16.7 req/s
12 / 60   = 0.2 err/s
```

**Common confusion one-liner:**  
Log batata hai “ek request fail hui”; metric batata hai “1.2% requests fail ho rahi hain”.

**What breaks in prod:**  
Bina metrics ke tum incident ko tab jaante ho jab customer bolta hai. Metrics = first pulse.

---

### 1.2 Metrics vs logs vs traces — Day-11 only metrics

**Analogy:**  
Metrics = doctor ka BP/heartbeat. Logs = patient ka bolna “dar raha hai”. Traces = ek specific request ka pura hospital tour.

**Plain definition:**  
Metrics aggregated numbers hain. Logs events/text hain. Traces ek request ki causal path dikhate hain.

**Table:**

| Pillar | Answer | Cost | Day-11? |
|---|---|---|---|
| Metrics | “Kitni requests, kitni errors, kitni latency?” | cheapest aggregated signal | yes |
| Logs | “Exactly kya hua?” | high volume, text heavy | later |
| Traces | “Ye ek request kyun slow hui?” | sampling/storage complexity | later |

**Worked numeric example:**  
1 million log lines se “kitne errors” nikalna mehnga hai. 10 counter series se error rate turant nikal jaata hai.

**Common confusion one-liner:**  
Metrics se “what changed” pata chalta hai; logs/traces se “why” — logs/traces depth Day-13 — Day-13 detail.

**What breaks in prod:**  
Sirf logs rakho to dashboard har roz re-query karega; sirf metrics rakho to root cause missing; Day-11 metrics plane pehle khada karo.

---

### 1.3 Four golden signals — latency / traffic / errors / saturation

**Analogy:**  
Car dashboard: speed (traffic), engine temp (saturation), check-engine (errors), trip time (latency).

**Plain definition:**  
Golden signals ek quick health frame hain request-driven service ke liye.

**python-order-service one-liners:**

| Signal | Question | Example metric idea |
|---|---|---|
| Latency | Request kitni der mein complete hui? | request duration histogram |
| Traffic | Kitne requests/sec aa rahe hain? | `http_requests_total` rate |
| Errors | Kitne requests fail hue? | status=`5xx` counter rate |
| Saturation | Service kitni stressed hai? | CPU throttle, queue depth, memory pressure |

**Worked numeric example:**

```text
traffic = 16.7 req/s
errors  = 0.2 err/s
error ratio = 0.2 / 16.7 ≈ 1.2%
latency p95 ≈ 0.31s from histogram buckets
saturation = CPU throttling 8% of periods
```

**Common confusion one-liner:**  
Utilization = kitna use ho raha hai; saturation = kitna overflow/wait ho raha hai.

**What breaks in prod:**  
Sirf CPU % dekh ke lagta hai sab theek hai, par queue saturate ho chuka hai aur latency badh rahi hai.

---

### 1.4 RED vs USE — service vs resource

**Analogy:**  
RED = customer counter par line. USE = server room ki transformer health.

**Plain definition:**  
RED request-driven services ke liye hai. USE resources (node, disk, memory) ke liye hai.

| Pattern | Applies to | Components | Day-11 example |
|---|---|---|---|
| RED | `python-order-service` | Rate, Errors, Duration | req/s, 5xx/s, p95 |
| USE | node / pod resources | Utilization, Saturation, Errors | CPU%, memory pressure, disk IO errors |

**Worked numeric example:**  
RED:

```text
rate(requests) = 16.7/s
rate(errors)   = 0.2/s
error ratio    = 1.2%
```

USE:

```text
node CPU utilization = 85%
node load = 18 on 16 cores
=> saturation: load > cores
```

**Common confusion one-liner:**  
RED service ko dekhta hai; USE platform ko. Dono mix mat karo.

**What breaks in prod:**  
App RED green hai, lekin node USE saturated hai — tab requests slow hongi even if app code “fine” hai.

---

### 1.5 Metric types — counter, gauge, histogram, summary

#### Counter

**Analogy:**  
Gaadi ka odometer. Sirf badhta hai. Reset sirf restart pe.

**Plain definition:**  
Counter cumulative events ginti hai. Naming convention: `_total`.

**Exact mechanism / config:**

```text
http_requests_total{method="GET",status="200"} 1042
```

Restart ke baad value 0/low se start ho sakti hai. Prometheus `rate()` resets handle karta hai.

**Worked numeric example:**

```text
t=0s   counter=1042
t=15s  counter=1058
increase = 1058 - 1042 = 16
rate     = 16 / 15 ≈ 1.07/s
```

**Common confusion one-liner:**  
Counter ka raw value kabhi alert mat karo; rate/increase karo.

**What breaks in prod:**  
Pod restart hone par counter reset hota hai; agar tum absolute counter pe alert lagoge, har restart pe galat signal milega.

---

#### Gauge

**Analogy:**  
Bathroom scale. Abhi ka weight. Kal kam, aaj zyada.

**Plain definition:**  
Gauge current value hai; badh/ghat sakta hai.

**Example:**

```text
process_resident_memory_bytes 512000000
node_load1 12.4
kube_deployment_status_replicas 3
```

**Worked numeric example:**

```text
memory t0 = 512 MiB
memory t1 = 780 MiB
delta = 268 MiB
```

**Common confusion one-liner:**  
Events ginne ke liye gauge mat use karo; counter use karo.

**What breaks in prod:**  
Agar errors ko gauge mein rakhoge, restart pe history kho jayegi aur rate calculation galat hogi.

---

#### Histogram

**Analogy:**  
Class mein marks ke buckets: 0–30, 31–50, 51–70, 71–100. Har bucket cumulative hai.

**Plain definition:**  
Histogram observations ko predefined buckets mein ginta hai. Exposed parts:

```text
http_request_duration_seconds_bucket{le="0.3"} 940
http_request_duration_seconds_sum 250
http_request_duration_seconds_count 1000
```

`le` = “less than or equal to”. Bucket cumulative hai.

**Worked numeric example:**

```text
total = 1000
bucket le="0.3" = 940
=> 94% requests under 300 ms
```

Agar:

```text
le="0.3" = 940
le="0.5" = 980
```

to p95 approximately `0.3` aur `0.5` ke beech interpolate hoga. Exact bucket boundaries aur latency SLI math Day-12 — Day-12 detail.

**Common confusion one-liner:**  
Histogram server-side buckets deta hai; summary client-side quantiles.

**What breaks in prod:**  
Agar SLI boundary ke paas bucket hi nahi hai, p95/p99 galat niklega.

---

#### Summary

**Analogy:**  
Har student khud apna average bata de, phir class ka average nikalna mushkil ho jaata hai.

**Plain definition:**  
Summary client-side quantiles precompute karta hai. Usually SLOs ke liye galat choice.

**Why:**  
Pods ke summaries ko accurately aggregate nahi kar sakte. Ek pod ka p95 aur doosre pod ka p95 milakar true fleet p95 nahi banta.

**Worked numeric example:**

```text
pod A p95 = 0.2s
pod B p95 = 0.8s
average = 0.5s, but true combined p95 may be closer to 0.8s if B has more traffic
```

**Common confusion one-liner:**  
Summary “already quantile” deta hai, isliye safe lagta hai — par aggregatable nahi.

**What breaks in prod:**  
Multi-pod service mein summary se SLO galat pass/fail ho sakta hai.

---

#### Staleness and `rate()` across resets

**Analogy:**  
Odometer reset ho gaya, par tumhe pata hai gaadi naya din shuru kar rahi hai.

**Plain definition:**  
`rate()` range vector ke andar counter diffs nikalta hai, resets adjust karta hai, aur missing samples ko stale maanta hai.

**Worked numeric example:**

```text
samples:
t=0    1042
t=15   1058
rate = (1058-1042)/15 = 1.07/s
```

Agar restart:

```text
t=0    1058
t=15   3
```

`rate()` reset ko handle karta hai, par config/behaviour details pinned version pe verify karo — verify on docs.

**Common confusion one-liner:**  
`irate()` last two points ka instantaneous rate hai; spikes ke liye, alerts ke liye usually nahi.

**What breaks in prod:**  
Target scrape nahi ho raha to series stale ho jaati hai; query empty return kar sakti hai, aur `absent()` ka role yahan aata hai.

---

### 1.6 Labels and cardinality — slow teach

**Analogy:**  
Filing cabinet. Metric name = drawer. Labels = dividers. Har unique divider combination ek naya file folder (series) hai.

**Plain definition:**  
Series = metric name + exact label-value set. Cardinality = active series count.

**Mechanism:**

```text
http_requests_total{method="GET",status="200",endpoint="/orders",pod="order-1"}
```

Ye ek series hai. `pod="order-2"` doosri series.

**Worked numeric example:**

```text
method:   4 values
status:   5 values
endpoint: 20 values
pod:      10 values

series = 4 × 5 × 20 × 10 = 4,000
```

Ab ek fatal label add karo:

```text
request_id: 100,000 values

series = 4,000 × 100,000 = 400,000,000
```

Prometheus mar jayega.

**Raw-path footgun:**

```text
bad label: endpoint="/orders/12345"
good label: endpoint="/orders/{id}"
```

Har order ID naya label value banata hai. Cardinality explode.

**Defence mechanisms:**

| Tool | Where | Use |
|---|---|---|
| `relabel_configs` | scrape target labels before scrape | target labels fix/drop karo |
| `metric_relabel_configs` | samples after scrape | bad metric/label ko store hone se pehle drop karo |
| `keep` / `drop` / `replace` / `hashmod` | relabel actions | normalize or shard |
| `sample_limit` | per-scrape guardrail | runaway target ko rokne ki koshish |

Exact YAML keys for chart-pinned Prometheus — verify on docs.

**Worked numeric example:**  
Agar ek target 100k series expose karta hai aur `sample_limit=50k`, scrape fail/block ho sakta hai — diagnosis ke liye better is to fix labels, not just raise limit.

**Common confusion one-liner:**  
Label low-cardinality dimension hona chahiye; unique ID high-cardinality poison hai.

**What breaks in prod:**  
Cardinality explosion = RAM/disk/query latency death. `bytes/sample × active series` ka seedha asar.

**ASCII cardinality tree:**

```text
http_requests_total
  ├─ method      4
  ├─ status      5
  ├─ endpoint   20
  └─ pod        10
       = 4 × 5 × 20 × 10 = 4,000 series

add request_id 100,000
       = 4,000 × 100,000 = 400,000,000 series  ☠
```

---

### 1.7 TSDB internals — WAL, head, blocks, retention

**Analogy:**  
Library: naye books desk par (head), daily register (WAL), raft mein compact bundles (blocks).

**Plain definition:**  
Prometheus local TSDB samples ko pehle WAL/head mein rakhta hai, phir compact karke disk blocks banata hai.

**ASCII lifecycle:**

```text
scrape samples
   │
   ▼
WAL (crash safety)
   │
   ▼
Head (RAM/mmap, recent hours)
   │
   ▼
Compaction
   │
   ▼
Persistent blocks on disk
   │
   ▼
Retention: time AND size
```

**Worked numeric example:**

```text
active series = 4,000
scrape interval = 15s
48h scrapes per series = 48 × 60 × 60 / 15 = 11,520
samples = 4,000 × 11,520 = 46,080,000
```

Illustrative byte math:

```text
if 50 bytes/sample => ~2.3 GB  → size cap 2GB hits first
if 10 bytes/sample => ~460 MB  → time cap 48h hits first
```

Real compression varies; use `/status` and TSDB metrics for diagnosis. Deep TSDB Stats drills are Day-13 — Day-13 detail.

**Common confusion one-liner:**  
Retention sirf time nahi hai; size cap bhi utna hi important hai.

**What breaks in prod:**  
Agar size cap enforce nahi kiya, disk full. Agar cardinality badh gayi, head RAM full.

---

### 1.8 PromQL — tiny vector language

**Analogy:**  
Excel formulas, but columns are time-series and functions slide over windows.

**Plain definition:**  
PromQL queries instant vectors aur range vectors. Range vector example:

```promql
http_requests_total[5m]
```

Ye last 5 minutes ke samples ka set hai. `rate()` us par chalta hai.

**Worked numeric example:**

```promql
rate(http_requests_total[15s])
```

Agar counter 1042 → 1058 in 15s:

```text
rate ≈ 1.07/s
```

`increase(http_requests_total[15s])` ≈ 16.

**`by` / `without`:**  
SQL `GROUP BY` analogy.

```promql
sum by (namespace) (rate(http_requests_total[5m]))
```

Har namespace ka total req/s.

**Binary ops + vector matching:**  
SQL JOIN analogy.

```promql
rate(http_errors_total[5m])
/
rate(http_requests_total[5m])
```

Agar labels match karte hain, ratio nikalta hai. `on(...)`, `ignoring(...)`, `group_left(...)` se matching control karo — exact semantics verify on docs.

Worked:

```text
errors rate = 0.2/s
requests rate = 16.7/s
ratio = 0.2 / 16.7 ≈ 0.012 = 1.2%
```

**`histogram_quantile` — 3 baby steps:**

1. Bucket rates:

```promql
rate(http_request_duration_seconds_bucket[5m])
```

2. Sum by bucket boundary:

```promql
sum by (le) (rate(http_request_duration_seconds_bucket[5m]))
```

3. Quantile:

```promql
histogram_quantile(0.95,
  sum by (le) (rate(http_request_duration_seconds_bucket[5m]))
)
```

Worked intuition:

```text
94% under 0.3s
98% under 0.5s
p95 lies between 0.3 and 0.5
```

**Subquery one-liner:**  
`rate(...[5m:1m])` = rate-of-rate jaisa nested window; advanced, use sparingly.

**`absent()` — silence ≠ absence:**

```promql
absent(up{job="python-order-service"})
```

`1` matlab koi series hi nahi aa rahi. Target down ho sakta hai ya scrape missing. `up == 0` aur `absent()` alag hain.

**Cheatsheet — 12 rows:**

| Query | What it answers | When you’ll use it |
|---|---|---|
| `up == 0` | Kaunsa target down hai | install triage |
| `rate(x[5m])` | Per-second average | traffic/error rate |
| `increase(x[1h])` | 1 hour mein total | capacity review |
| `irate(x[2m])` | Recent spike | debug only |
| `sum by (namespace)(...)` | Grouped rate | multi-tenant view |
| `histogram_quantile(0.95, ...)` | p95 from buckets | latency dashboards |
| `topk(5, ...)` | Hottest series | cardinality debug |
| `absent(up{...})` | No data at all | scrape missing detection |
| `avg_over_time(x[10m])` | Average over window | trend smoothing |
| `x offset 1d` | Yesterday same time | deploy regression compare |
| `x @ <timestamp>` | Anchor to timestamp | reproducible point lookup |
| `rate(x[5m:1m])` | Rate of rate | advanced subquery |

**Common confusion one-liner:**  
Grafana PromQL nahi likhta; Prometheus PromQL evaluate karta hai, Grafana bas dikhata hai.

**What breaks in prod:**  
Expensive queries har dashboard refresh pe Prometheus ko pit sakti hain — recording rules ka reason Topic 2.

**ASCII request flow:**

```text
App exposes /metrics
        │
        │ pull/scrape every 15s
        ▼
Prometheus TSDB
        │
        ├── PromQL queries ──► Grafana dashboards ──► you
        │
        └── rule evaluation ─► Alertmanager ─► receivers
```

---

### Topic 1 — Key Takeaways

1. Metric = named number + labels; app ko `/metrics` expose karna padta hai.
2. Pull = Prometheus scrapes; push = target sends data.
3. Counter cumulative, gauge current, histogram buckets, summary usually SLO ke liye galat.
4. Cardinality = product of label values; unique IDs death.
5. TSDB retention time AND size dono se chalta hai.
6. PromQL rate/increase/histogram_quantile core hain; Grafana sirf visualization layer hai.

### Topic 1 — Interview Questions

**Q1. Prometheus push karta hai ya pull?**  
Pull: Prometheus target ke `/metrics` ko scrape karta hai. Push gateway/batch cases ke liye hota hai, default model nahi.

**Q2. Counter aur gauge mein basic difference?**  
Counter sirf badhta hai aur restart pe reset hota hai; gauge current value hai jo badh/ghat sakti hai.

**Q3. p95 kaise nikalte hain?**  
Histogram buckets se `histogram_quantile()` use karo; summary client-side quantiles aggregatable nahi hote.

**Q4. Cardinality kyun dangerous hai?**  
Har unique label combination ek series hai; series badhne se RAM/disk/query cost badhta hai aur Prometheus crash ho sakta hai.

---

## <a id="topic-2"></a>TOPIC 2 — kube-prometheus-stack: anatomy, the 3-cluster lean install, retention honesty

### 2.1 What the one release installs

**Analogy:**  
Ek city surveillance kit: operator = city planner, Prometheus = record room, Grafana = TV wall, Alertmanager = phone exchange, exporters = sensors.

**Plain definition:**  
`kube-prometheus-stack` ek Helm release hai jo Prometheus ecosystem ke core components ko CRDs + defaults ke saath install karta hai.

| Component | Role | Day-11 note |
|---|---|---|
| Operator | CRDs reconcile karta hai: `Prometheus`, `ServiceMonitor`, `PrometheusRule`, etc. | config-as-code base |
| Prometheus | scrape, store, query, rules | per-cluster |
| Alertmanager | route/group/inhibit/silence alerts | per-cluster |
| Grafana | dashboards | per-cluster; 3× total |
| kube-state-metrics | Kubernetes objects ko metric banata hai | app metrics nahi |
| node-exporter | node CPU/mem/disk metrics | USE pattern |
| kubelet / cAdvisor | container/resource metrics | kind pe verify |
| pushgateway / blackbox | default OFF unless needed | Day-11 lean |

**Worked numeric example:**  
3 clusters × 1 Grafana = 3 Grafana UIs. Port-forward local alt ports se alag alag dekho; host ports mat lagao.

**Common confusion one-liner:**  
Grafana Prometheus ka data store nahi hai; wo sirf query/display karta hai.

**What breaks in prod:**  
Agar Grafana ko “monitoring database” samjho, to data retention/query logic galat jagah dhundoge.

---

### 2.2 Operator vs naked Prometheus — CRDs matter

**Analogy:**  
Naked Prometheus = ek notebook mein sab likhna. Operator = forms/templates jo validated, versioned, Git-able hain.

**Plain definition:**  
Operator CRDs ke through Prometheus config ko Kubernetes objects mein convert karta hai.

| Approach | Pros | Cons |
|---|---|---|
| Naked Prometheus config | direct | less Kubernetes-native, harder review |
| Operator CRDs | versioned, GitOps-able, selectors | learning curve, chart values matter |

CRDs GitOps-able hain; monitoring stack GitOps dev-only Day-13 — Day-13 detail.

**Annotated minimal ServiceMonitor YAML:**

```yaml
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: python-order-service
  namespace: dev
  labels:
    release: kps # verify selector strategy
spec:
  selector:
    matchLabels:
      app: python-order-service # Service labels, not Deployment labels
  endpoints:
    - port: http-metrics # Service port NAME, not number
      path: /metrics
      interval: 15s
```

Verify exact API group/version for installed chart.

**Worked numeric example:**  
Agar 10 pods match hote hain aur har pod ka Service endpoint discover hota hai, target count 10 ho sakta hai — exact discovery Service/endpoints pe depend karta hai.

**Common confusion one-liner:**  
ServiceMonitor Service ko select karta hai, Deployment ko nahi.

**What breaks in prod:**  
Port number daal diya jahan port name chahiye, ya label mismatch — target scrape nahi hoga.

---

**Annotated minimal PrometheusRule YAML:**

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: platform-alerts
  namespace: monitoring
spec:
  groups:
    - name: platform.rules
      rules:
        - record: service:http_requests:rate5m
          expr: sum by (namespace, service) (rate(http_requests_total[5m]))

        - alert: TargetDown
          expr: up == 0
          for: 5m
          labels:
            severity: critical
          annotations:
            summary: "Target down in {{ $labels.cluster }}"
            description: "{{ $labels.job }}/{{ $labels.instance }} has been down for 5m."
            runbook_url: "<runbook-placeholder>"
```

Verify exact CRD fields and label propagation.

**Worked numeric example:**  
`TargetDown` 4m59s pending rahega, 5m pe firing. Agar target 30s down hua aur wapas aa gaya, page nahi aayega.

**Common confusion one-liner:**  
Recording rule alert nahi hai; alert notification rule hai.

**What breaks in prod:**  
Bina `for:` ke har micro-flap page karega; alert fatigue.

---

### 2.3 Recording rules — pre-compute expensive math

**Analogy:**  
Har guest ke aane pe pura khana banana nahi; prep karke rakho.

**Plain definition:**  
Recording rule PromQL expression ko naye metric name mein evaluate karke store karta hai.

Naming convention:

```text
level:metric:operations
service:http_requests:rate5m
```

**Why:**  
Dashboard refresh × expensive query = Prometheus CPU pain. Recording rule fixed interval pe evaluate hoti hai.

**Worked numeric example:**

```text
100 dashboard refreshes/min
each query costs 2s CPU
= 200s CPU/min

recording rule evaluates every 15s
= 4 evaluations/min
```

Exact cost varies; direction clear hai.

**Tooling:**

```bash
promtool check rules <rules-file>
promtool test rules <test-file>
```

`promtool test rules` unit-tests the math; SLO burn math usage is Day-12 — Day-12 detail.

**Common confusion one-liner:**  
Recording rule alert ko silent nahi karti; wo query cost kam karti hai.

**What breaks in prod:**  
Bina recording rules ke same expensive query har panel refresh pe dobara chalti hai.

---

### 2.4 kind-fix lean values block

Plan locks: dev 48h/2GB, stage/prod 24h/1GB, single replicas, CPU ≤100m, external_labels, no host ports, kind absent disabled.

```yaml
# verify exact keys for <chart-version>
kubeEtcd:
  enabled: false

kubeScheduler:
  enabled: false

kubeControllerManager:
  enabled: false

kubeProxy:
  enabled: false

prometheus:
  prometheusSpec:
    replicas: 1
    externalLabels:
      cluster: kind-dev
    retention: "48h"
    retentionSize: "2GB"
    resources:
      requests:
        cpu: 100m
        memory: <memory-request-placeholder>
    serviceMonitorSelectorNilUsesHelmValues: false

alertmanager:
  enabled: true
  alertmanagerSpec:
    replicas: 1

grafana:
  enabled: true
  service:
    type: ClusterIP
```

Stage/prod sample:

```yaml
prometheus:
  prometheusSpec:
    externalLabels:
      cluster: kind-stage # or kind-prod
    retention: "24h"
    retentionSize: "1GB"
```

Comments:

- `retentionSize` maps to `--storage.tsdb.retention.size` — verify on docs.
- `serviceMonitorSelectorNilUsesHelmValues: false` allows broader ServiceMonitor discovery; alternative is release-label strategy.
- Grafana service ClusterIP; no NodePort/hostPort.
- Memory request placeholder: lab pe right-size karo; plan CPU cap lock hai.

**Worked numeric example:**  
3 clusters × Prometheus CPU request 100m = 300m CPU total request, plus Grafana/Alertmanager/exporters. Budget `free -g` se verify karo.

**Common confusion one-liner:**  
Helm values chart version ke saath change ho sakti hain; render before install.

**What breaks in prod:**  
Galat key ya missing disabled kind targets = permanent DOWN noise ya resource surprise.

---

### 2.5 Helm discipline, ordered

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

helm show chart prometheus-community/kube-prometheus-stack \
  --version <chart-version>

helm template kps prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --create-namespace \
  --version <chart-version> \
  -f <values-file> | less

helm install kps prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --create-namespace \
  --version <chart-version> \
  -f <values-file>
```

Why `helm show chart`: artifacthub cached pages stale ho sakti hain — verify on lab.  
Why `helm template`: render before install; CRDs/values surprises dekho.

**Worked numeric example:**  
Agar rendered manifest mein `kubeEtcd` ServiceMonitor abhi bhi hai, values galat lage — install se pehle pakda gaya.

**Common confusion one-liner:**  
`helm install` se pehle `helm template` dekhna shame nahi, discipline hai.

**What breaks in prod:**  
Blind install ke baad DOWN targets, wrong selectors, ya resource caps surprise dete hain.

---

### 2.6 Port-forward only — UI path

No host ports. Grafana default container/service port `3000` GitLab web `3000` se clash karta hai, isliye local alt port `3001`.

```bash
kubectl port-forward -n monitoring svc/<prometheus-svc> 9090:9090
kubectl port-forward -n monitoring svc/<alertmanager-svc> 9093:9093
kubectl port-forward -n monitoring svc/<grafana-svc> 3001:3000
```

Then browse:

```text
Prometheus:     http://<local-loopback>:9090
Alertmanager:   http://<local-loopback>:9093
Grafana:        http://<local-loopback>:3001
```

Service names chart/version pe depend — verify on lab.

**Worked numeric example:**  
Ek terminal mein 3 port-forwards = 3 local URLs; koi NodePort/hostPort nahi.

**Common confusion one-liner:**  
Port-forward session tootne pe UI band; cluster service down nahi hota.

**What breaks in prod:**  
Host ports expose karna lab security boundary tod sakta hai; Day-11 rule no host ports.

---

### 2.7 Targets healthy checklist

Prometheus UI → Status → Targets, or query:

```promql
count(up == 1)
count(up == 0)
```

Checklist:

1. `up == 1` for expected targets.
2. No red from kind-absent slots (`etcd`, `scheduler`, `controller-manager`, `proxy`) — ye disabled hone chahiye.
3. Spot check:

```promql
up{cluster="kind-dev"}
```

4. DOWN triage order:
   - Service exists?
   - ServiceMonitor port name matches Service port name?
   - `/metrics` reachable from Prometheus pod network?
   - NetworkPolicy block?
   - Selector match?

**Worked numeric example:**

```text
expected targets = 30
up == 1 = 30
up == 0 = 0
=> healthy

if up == 0 = 2 and those are kubeEtcd/kubeScheduler, values fix missing
```

**Common confusion one-liner:**  
DOWN target hamesha “broken install” nahi hota; kind absent components ka DOWN expected noise tha, isliye disable kiya.

**What breaks in prod:**  
Permanent DOWN noise alert fatigue paidati hai; trust khatam.

---

### 2.8 Retention honesty — time AND size

Dev:

```text
48h / 2GB
```

Stage/prod:

```text
24h / 1GB
```

Whichever hits first.

Worked mental math:

```text
4,000 series × 15s interval × 48h = 46,080,000 samples
if ~50 bytes/sample => ~2.3GB => size cap hits first
if ~10 bytes/sample => ~460MB => time cap hits first
```

Stage/prod:

```text
4,000 series × 24h = 23,040,000 samples
if ~50 bytes/sample => ~1.15GB => size cap hits first
```

Diagnosis:

```text
Prometheus /status
TSDB metrics
disk usage
```

`sample_limit` glimpse as guardrail is Day-13 drill — Day-13 detail.

**Common confusion one-liner:**  
Retention config do knobs hai: time aur size; dono ka interaction samjho.

**What breaks in prod:**  
Sirf time retention rakho aur cardinality badh jaye → disk full.

---

### 2.9 ASCII stack anatomy

```text
kind cluster
├── monitoring namespace
│   ├── operator
│   ├── prometheus
│   │     ├── scrapes /metrics targets
│   │     ├── TSDB: WAL -> head -> blocks
│   │     └── rule evaluator
│   ├── alertmanager
│   │     └── routes/groups/inhibits/silences
│   ├── grafana
│   │     └── dashboards via Prometheus datasource
│   ├── kube-state-metrics
│   ├── node-exporter
│   └── kubelet/cAdvisor targets
│
└── port-forward only
      Prometheus :9090
      Alertmanager :9093
      Grafana local :3001 -> container :3000
```

### Topic 2 — Key Takeaways

1. kube-prometheus-stack = operator + Prometheus + Alertmanager + Grafana + exporters.
2. CRDs (`ServiceMonitor`, `PrometheusRule`) config ko Kubernetes-native banate hain.
3. kind pe absent control-plane targets disable karna fact hai, optional nahi.
4. Port-forward only; no host ports; Grafana local alt `3001`.
5. Retention time + size both enforced; dev 48h/2GB, stage/prod 24h/1GB.
6. Render Helm before install; verify chart version on lab.

### Topic 2 — Interview Questions

**Q1. Operator kyun chahiye naked Prometheus config ke bajaye?**  
CRDs se config versioned, validated, Kubernetes-native, aur GitOps-able banti hai.

**Q2. ServiceMonitor kya select karta hai?**  
Kubernetes Service ko, uske port name/path/interval ke basis pe; Deployment ko direct nahi.

**Q3. kind cluster pe etcd/scheduler DOWN targets kyun disable karte hain?**  
kind mein wo traditional static targets ke tarah scrape-friendly nahi hain; DOWN noise permanent ban jaata hai.

**Q4. Retention 48h/2GB ka matlab kya hai?**  
Data 48 hour tak rahega, par 2GB size cap pehle hit ho to blocks purge/limit honge — whichever first.

---

## <a id="topic-3"></a>TOPIC 3 — Rules & Alertmanager: the phone, its wiring, its discipline

### 3.1 Alert rule anatomy — expr, for, labels, annotations

**Analogy:**  
Fire alarm: sensor (`expr`), delay to avoid toast-smoke panic (`for:`), label = which floor, annotation = what to do.

**Plain definition:**  
Prometheus alert rule evaluates expression; if true for `for:` duration, alert fires and goes to Alertmanager.

**Example:**

```yaml
- alert: TargetDown
  expr: up == 0
  for: 5m
  labels:
    severity: critical
  annotations:
    summary: "Target down in {{ $labels.cluster }}"
    description: "{{ $labels.job }}/{{ $labels.instance }} down for 5m."
    runbook_url: "<runbook-placeholder>"
```

Annotations 3 AM human ke liye hote hain; `runbook_url` mandatory rakho.

**Worked numeric example:**

```text
t=0m    up=0  pending
t=4m59s up=0  pending
t=5m    up=0  firing
```

**Common confusion one-liner:**  
Labels routing/inheritance ke liye; annotations display/action ke liye.

**What breaks in prod:**  
Non-actionable annotation = alert aaya par kya karein koi nahi jaanta.

---

### 3.2 `for:` semantics — pending → firing

**Analogy:**  
Dost ne 2 baar call kiya, turant panic mat karo; 5 minute lagataar band raha to seriously jaao.

**Plain definition:**  
`for:` alert ko pending rakhta hai jab tak condition continuously true na ho.

**ASCII timeline:**

```text
condition true
   │
   ▼
pending ──(for duration)──► firing ──► Alertmanager
   │                         │
   └─ condition false        └─ resolved after condition false + timing
```

Why exists: flap dampening. Cause-based alerts pe lagao.

> Burn-rate/SLO alerts MUST NOT carry `for:` — the Workbook omits duration there; the short window does the job.

Full SLO burn table lives Day-12 — Day-12 detail.

`keep_firing_for`: condition false hone ke baad bhi kuch der firing rakhta hai; flapping recovery kam karta hai — verify on docs.

`ALERTS` metric: alerts bhi time series ki tarah observable hain, jaise `ALERTS{alertname="TargetDown"}` — one line meta.

**Worked numeric example:**  
Target 20s down, 40s up, 20s down: `for: 5m` ki wajah se firing nahi. 5m lagataar down: firing.

**Common confusion one-liner:**  
`for:` detection delay nahi, false-positive dampener hai — cause-based alerts ke liye.

**What breaks in prod:**  
Bina `for:` ke har blip page; `for:` galat jagah (burn alert) par SLO signal delay kar sakta hai.

---

### 3.3 promtool — check and test rules

**Analogy:**  
Grammar check (`check rules`) + unit test (`test rules`).

**Plain definition:**  
`promtool check rules` syntax/structure verify karta hai. `promtool test rules` input series se expected alerts test karta hai.

Commands:

```bash
promtool check rules <rules-file>
promtool test rules <test-file>
```

Tiny fixture sketch — top-level `rule_files:` + `evaluation_interval:` + `tests:`; values are space-separated literal samples; verify exact schema on docs:

```yaml
# sketch — promtool test needs rule_files + evaluation_interval + tests
rule_files:
  - <rules-file>

evaluation_interval: 15s

tests:
  - interval: 15s
    input_series:
      - series: 'up{job="target-x", cluster="kind-dev"}'
        values: '0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0'
    alert_rule_test:
      - eval_time: 5m
        alertname: TargetDown
        exp_alerts:
          - exp_labels:
              severity: critical
```

Worked numeric example:

```text
interval 15s
20 zero samples
20 × 15s = 300s = 5m
eval_time 5m => TargetDown expected firing
```

**Common confusion one-liner:**  
Rule syntax sahi ho sakta hai par math galat; test rules math pakadta hai.

**What breaks in prod:**  
Jo team rules test nahi karti, wo 2 AM khud ko page karti hai by accident.

---

### 3.4 Alertmanager = routing brain

**Analogy:**  
Phone exchange: alerts incoming calls hain; routing tree decide karti hai kis team ka phone bajega, kitni baar, aur kab mute.

**Plain definition:**  
Alertmanager receives alerts from Prometheus, groups them, routes by matchers, applies inhibition/silence, sends to receivers.

**ASCII routing tree:**

```text
Incoming alerts
      │
      ▼
root receiver: null-default
      │
      ├── matchers: severity="critical"
      │        ▼
      │   team-platform
      │
      └── matchers: severity=~"warning|info"
               ▼
          team-dev
```

Root `null-default` matlab unmatched alerts deliberately swallowed. Ye lab baseline/report-only pattern ho sakta hai, par prod critical ke liye careful review chahiye.

Config sketch — verify exact syntax for Alertmanager `>=0.27`:

```yaml
route:
  receiver: null-default
  group_by: ['alertname', 'cluster', 'namespace']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  routes:
    - matchers:
        - severity="critical"
      receiver: team-platform
    - matchers:
        - severity=~"warning|info"
      receiver: team-dev

receivers:
  - name: null-default
  - name: team-platform
    # webhook_configs: [<receiver-placeholder>]
  - name: team-dev
    # webhook_configs: [<receiver-placeholder>]
```

No real webhook URLs. Placeholders only.

Timing knobs:

| Knob | One line |
|---|---|
| `group_by` | Kaunsi alerts ek group banengi |
| `group_wait` | Initial group notification se pehle kitna wait |
| `group_interval` | Same group mein naye/updated alerts kitni der baad |
| `repeat_interval` | Unresolved alert ko kitni baar repeat karna hai |

**Worked numeric example — Slack noise saved:**

```text
12 PodNotReady warnings same namespace/alertname
group_by: alertname, namespace
group_wait: 30s
=> 1 notification instead of 12
```

**Common confusion one-liner:**  
Alertmanager route matchers alert labels pe chalte hain; annotations pe routing mat karo.

**What breaks in prod:**  
Bad grouping/repeat = notification storm; root null-default careless = alerts disappear.

---

### 3.5 Inhibition — storm preventer

**Analogy:**  
Agar pura building power down hai, har flat ka light switch alert mat bhejo.

**Plain definition:**  
Inhibition rule ek alert ko doosre related alert ko mute kar deta hai jab source condition true ho.

Example:

```yaml
inhibit_rules:
  - source_matchers:
      - alertname="NodeDown"
      - severity="critical"
    target_matchers:
      - alertname="PodNotReady"
      - severity="warning"
    equal: ['node']
```

Verify exact field names for installed Alertmanager.

**Worked numeric example:**

```text
1 NodeDown critical
8 PodNotReady warnings on same node
inhibition equal node
=> 1 page, 8 child warnings suppressed
```

**Common confusion one-liner:**  
Inhibition related alerts ko smartly mute karta hai; silence manually/time-bound hoti hai.

**What breaks in prod:**  
Bina inhibition ke node failure pe 50 alerts ek saath aayenge; incident ka signal drown ho jayega.

---

### 3.6 Silences — expire, never permanent

**Analogy:**  
Maintenance notice: “is phone line pe 2 ghante calls mat karo”.

**Plain definition:**  
Silence Alertmanager ko specific matching alerts bhejne se temporary rokta hai.

UI ya `amtool`:

```bash
amtool silence add \
  --alertmanager.url=http://<local-loopback>:9093 \
  cluster="kind-dev" \
  alertname="TargetDown" \
  --duration=2h \
  --comment="<ticket-placeholder>"
```

Verify exact flags.

**Worked numeric example:**

```text
repeat_interval = 1h
maintenance = 2h
without silence => 2 repeat pages
with silence => 0 pages during window
```

Silences expire. Permanent problems get permanent fixes.

**Common confusion one-liner:**  
Silence alert ko delete nahi karti; notification temporarily rok deti hai.

**What breaks in prod:**  
Permanent silence = incident blindfold. Day-4/5 ticket+expiry DNA yahan bhi.

---

### 3.7 `matchers:` vs legacy `match` / `match_re`

Alertmanager `>=0.27` mein `matchers:` primary hai. Legacy `match` / `match_re` note-only.

| Style | Example | Status | Gotcha |
|---|---|---|---|
| modern matchers | `- severity="critical"` | primary | quoted values YAML mein careful |
| legacy match | `match: severity: critical` | LEGACY | avoid new configs |
| legacy match_re | `match_re: severity: "critical|warning"` | LEGACY | regex quoting traps |
| matcher list | `matchers: [ 'severity=~"warning|info"' ]` | preferred | verify syntax |

YAML gotcha:

```yaml
matchers:
  - severity="critical"
```

Quotes/escaping galat ho to route match nahi karega.

**Worked numeric example:**  
Agar `severity=critical` bina quoting/expected syntax ke likha aur parser ne label alag samjha, route miss ho sakta hai.

**Common confusion one-liner:**  
`matchers:` label matchers hain, PromQL expressions nahi.

**What breaks in prod:**  
Legacy syntax chal bhi sakta hai, par future config drift aur confusion badhata hai.

---

### 3.8 `time_intervals` vs `mute_time_intervals`

**Plain definition:**

| Key | Where | Meaning |
|---|---|---|
| `time_intervals` | top-level definition | reusable time window define karta hai |
| `mute_time_intervals` | route field | us route ko specified windows mein mute karta hai |

Example sketch — verify exact schema:

```yaml
time_intervals:
  - name: deploy-window
    time_intervals:
      - weekdays: ['saturday']
        times:
          - start_time: "02:00"
            end_time: "03:00"

route:
  receiver: null-default
  routes:
    - matchers:
        - severity="warning"
      receiver: team-dev
      mute_time_intervals:
        - deploy-window
```

**Worked numeric example:**

```text
Saturday 02:00–03:00 deploy window
warning alerts route muted for 1h
critical still routes unless separately muted
```

**Common confusion one-liner:**  
Definition aur usage alag keys hain; `time_intervals` khud mute nahi karta.

**What breaks in prod:**  
Galat mute window = real incident maintenance shadow mein kho jayega.

---

### 3.9 amtool toolkit

| Command | Use |
|---|---|
| `amtool check-config <config-file>` | config syntax/route sanity before reload |
| `amtool silence add ...` | create silence |
| `amtool silence query ...` | existing silences inspect |
| `amtool silence expire ...` | silence end/expire |
| routing-tree inspect command | route structure debug — verify exact command on docs |

**Worked numeric example:**  
`check-config` 1 typo pakad leta hai; reload ke baad 12 routes break hone se pehle.

**Common confusion one-liner:**  
`amtool` Alertmanager API se baat karta hai; Prometheus rule testing `promtool` hai.

**What breaks in prod:**  
Untested Alertmanager config reload routing black hole bana sakta hai.

---

### 3.10 Watchdog + meta-monitoring — mention only

Always-firing canary alert hota hai jo prove karta hai Alertmanager pipeline zinda hai. “Who watches Prometheus?” ka answer: `up == 0`, self-scrape, meta rules. Implementation is Day-14 — Day-14 detail.

**Worked numeric example:**  
Agar watchdog 15m se nahi dikha, notification path dead hai.

**Common confusion one-liner:**  
Meta-monitoring = monitoring ka monitoring; Day-11 mein sirf concept.

**What breaks in prod:**  
Bina meta-monitoring ke Alertmanager khud dead ho sakta hai aur koi page nahi aayega.

---

### 3.11 Rollout DNA table

| Phase | Behavior | Alertmanager stance | Rule |
|---|---|---|---|
| Report-only | Alerts generate, but no page | route to `null-default` or dashboard-only receiver | 1-week baseline |
| Baseline | Noise count, flaps, missing targets | silence only time-bound | fix root causes |
| Hard gate | Actionable alerts page correct team | matchers + inhibition + repeat tuned | permanent silencing forbidden |

Same curve as Day-4 Sonar / Day-5 Trivy.

**Worked numeric example:**

```text
Week 1: 42 TargetDown flaps
Root cause: wrong port name
Fix ServiceMonitor
Week 2: 2 real downs
Now page critical only
```

**Common confusion one-liner:**  
Alert hard gate ka matlab “sab page karo” nahi; “sirf act-able page karo”.

**What breaks in prod:**  
Jaldi paging = alert fatigue; der se paging = missed incident. Baseline discipline both avoids.

---

### Topic 3 — Key Takeaways

1. Alert rule = `expr` + `for:` + labels + annotations; annotations act-able hone chahiye.
2. `for:` cause-based alerts ke liye; burn-rate/SLO alerts MUST NOT carry `for:`.
3. Alertmanager routing brain hai: group, route, inhibit, silence, repeat.
4. `matchers:` modern syntax; legacy `match`/`match_re` note-only.
5. Silences expire; permanent problems get permanent fixes.
6. Rollout: report-only → baseline → hard gate.

### Topic 3 — Interview Questions

**Q1. `for:` kya karta hai?**  
Alert ko pending rakhta hai jab tak condition continuously true rahe; flap dampening ke liye.

**Q2. Alertmanager grouping kyun important hai?**  
12 related alerts ko 1 notification mein convert karke noise kam karta hai.

**Q3. Inhibition aur silence mein difference?**  
Inhibition related alerts ko automatically mute karta hai (e.g. NodeDown suppresses PodNotReady); silence manual/time-bound maintenance mute hai.

**Q4. Burn-rate alert pe `for:` kyun nahi lagate?**  
Burn-rate/SLO alerts MUST NOT carry `for:` — the Workbook omits duration there; the short window does the job.

---

## <a id="gotchas"></a>Top 5 Gotchas for Day 11

| # | Beginner question | Wrong answer | Right answer | Why it matters in prod |
|---|---|---|---|---|
| 1 | kind install ke baad etcd/scheduler DOWN hain, broken? | “Helm install fail hua” | kind absent targets disable karo; DOWN noise expected tha if not disabled | Permanent false red alerts trust khatam karte hain |
| 2 | Prometheus app se push karwata hai? | “App Prometheus ko bhejta hai” | Default pull: Prometheus `/metrics` scrape karta hai | Target discovery/auth/network model galat samajhne se scrape fail |
| 3 | p95 directly metric mein milta hai? | “`p95` naam ka metric hota hai” | Histogram buckets + `histogram_quantile()`; summary aggregatable nahi | SLO latency galat pass/fail ho sakti hai |
| 4 | Alertmanager `match` use karoon? | “Legacy syntax sab jagah chalega” | `>=0.27` mein `matchers:` primary; legacy note-only | Future config drift aur routing surprises |
| 5 | Burn alert pe `for: 5m` laga do? | “Har alert pe for: safe hai” | Burn-rate/SLO alerts MUST NOT carry `for:` — the Workbook omits duration there; the short window does the job | SLO burn signal delay ho jayega |

---

## <a id="lab"></a>Lab Pointer

Outline only — execution on lab host required; reading ≠ execution evidence.

1. Preflight ×3: `free -g`, verify contexts `kind-dev` / `kind-stage` / `kind-prod`, confirm no host ports and Day-9 namespaces untouched.
2. Pin verify: `helm repo add prometheus-community ...`, `helm show chart prometheus-community/kube-prometheus-stack --version <chart-version>`.
3. kind-fix values: disable `kubeEtcd|kubeScheduler|kubeControllerManager|kubeProxy`; set `externalLabels.cluster`; dev `48h/2GB`, stage/prod `24h/1GB`; CPU requests `<=100m`; single replicas.
4. Render then install dev: `helm template ... | less`, then `helm install ... --version <chart-version> -f <values-file>`.
5. Port-forward only: Prometheus `9090`, Alertmanager `9093`, Grafana local `3001` → container `3000`; run Targets UP checklist (`up == 1`, no kind-absent DOWN).
6. Stage/prod later: helm-manual installs with same lean pattern and correct `cluster` external label; GitOps monitoring stack dev-only is Day-13 — Day-13 detail.
7. Rule drill: add recording rule `service:http_requests:rate5m`, `TargetDown` alert with `for: 5m`, run `promtool check rules` and `promtool test rules`; drill UI silence + `amtool silence add --duration 2h`.
8. Close: capture evidence with placeholders only; no secrets/IPs/hostnames; permanent silences forbidden.

---

## <a id="closing"></a>Commute Tip + Closing Mental Model

**🎧 Commute Tip — 3 passes:**

1. Pass 1: glossary + topic heads + preflight locks. Objective: vocabulary aur boundaries clear.
2. Pass 2: ASCII diagrams + worked numbers. Objective: TSDB lifecycle, cardinality, rate math, grouping math.
3. Pass 3: gotchas + lab pointer. Objective: production traps aur execution checklist.

**Closing mental model:**

> Day 11 = apna pulse khud expose karwao — Prometheus poochta hai, TSDB yaad rakhta hai, Grafana dikhta hai, Alertmanager phone bajaya hai.

---

## <a id="recap"></a>One-page Recap

| Concept | One line | Yaad rakho |
|---|---|---|
| Metric | Named number + labels over time | app ko `/metrics` expose karna padta hai |
| Pull vs push | Prometheus scrapes; push target bhejta hai | default pull |
| Grafana vs Prometheus | Grafana displays; Prometheus stores/queries | Grafana database nahi hai |
| Counter | Odometer; monotonic | `_total`; rate/increase use karo |
| Gauge | Current value | memory/replicas |
| Histogram | Buckets + sum + count | p95 `histogram_quantile()` se |
| Summary | Client-side quantiles | SLO ke liye usually galat |
| Label | Series dimension | low-cardinality rakho |
| Cardinality | Product of label values | request_id death |
| Raw path label | `/orders/12345` | `/orders/{id}` normalize karo |
| Relabel | Target/metric labels fix/drop | `relabel_configs` vs `metric_relabel_configs` |
| `sample_limit` | Runaway guardrail | fix labels better than raise limit |
| TSDB | WAL → head → blocks | retention time AND size |
| `rate()` | Counter per-second average | resets handle karta hai |
| `increase()` | Range vector counter delta | capacity windows |
| `histogram_quantile()` | Bucket interpolation | boundaries matter |
| `absent()` | No series | silence ≠ absence |
| ServiceMonitor | Service scrape CRD | port name, not number |
| PrometheusRule | Recording/alert rules CRD | Git-able config |
| Recording rule | Expensive query precompute | `level:metric:operations` |
| `promtool` | Rule check/test | math unit-test |
| `for:` | Pending → firing dampener | cause-based only |
| Burn/SLO alert | Short window signal | MUST NOT carry `for:` |
| Alertmanager | Route/group/inhibit/silence | phone exchange |
| Silence | Time-bound mute | expires; no permanent silence |
