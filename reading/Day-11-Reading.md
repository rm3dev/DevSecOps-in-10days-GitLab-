# DAY 11 READING — Metrics Foundations, kube-prometheus-stack, Rules & Alertmanager

> **File target:** `reading/Day-11-Reading.md`  
> **Status:** reading draft — human review before any commit.  
> **Plan-fidelity note:** I cannot inspect `docs/Day-11-14-Observability-Plan.md` from inside this response. If any line below conflicts with that FINAL plan, **the plan wins**.

**Assumed done — reference by name only:** Day 1, Day 2, Day 3, Day 4, Day 5, Day 6, Day 7, Day 8, Day 9, Day 10.  
**Goal in one line:** Day 11 = metrics samajhna, `kube-prometheus-stack` ko lean tareeke se dev-first install karna, aur Alertmanager ko phone-exchange ki tarah discipline se wire karna.

---

## Pins / verify block

Write-time pins, **2026-12-25**. Lab time pe `helm show chart` / docs se re-verify karo.

| Item | Pin / rule | Verify note |
|---|---|---|
| Chart repo | `kube-prometheus-stack` comes from `prometheus-community` (`https://prometheus-community.github.io/helm-charts`) | verify repo index at lab time |
| Chart version | `<chart-version>` — do not invent | verify via `helm search repo` / `helm show chart` |
| Prometheus line | Prometheus **3.x** line is current | verify exact patch on docs |
| Histograms | Native histograms stable; lab stays classic — Day-12 detail. | one-line pointer only |
| Alertmanager | Alertmanager **≥ 0.27** — `matchers:` list syntax primary; legacy `match` / `match_re` = LEGACY note-only | verify installed version |
| CLI tools | `promtool` + `amtool` ship in the images | verify binary presence in lab |
| Kubernetes node image | `kindest/node:v1.31.4` unless lab host deliberately refreshed | verify actual cluster version |
| kind CLI | pinned installed version; no floating install | verify `kind version` |
| kind absent targets | kind has no etcd/scheduler/controller-manager/kube-proxy metric endpoints | set `kubeEtcd.enabled=false`, `kubeScheduler.enabled=false`, `kubeControllerManager.enabled=false`, `kubeProxy.enabled=false` |
| Retention caps | dev: **48h / 2 GB**; stage+prod: **24h / 1 GB** | plan-lock; verify via Prometheus `/status` |
| Replicas | single replicas in lab | plan-lock |
| CPU requests | CPU requests ≤ **100m** | plan-lock; verify values keys |
| Host ports | no host ports; port-forward is the ONLY UI path | plan-lock |
| Cluster labels | `external_labels.cluster=kind-dev|kind-stage|kind-prod` on all 3 clusters | plan-lock |
| Grafana topology | 3× Grafana per-cluster; Thanos = later, not hands-on | plan-lock |
| Stage/prod install | stage/prod installs **helm-manual** | plan-lock |
| Monitoring GitOps | monitoring GitOps on dev = **Day 13**, not now | plan-lock |
| Day-11 scope | Day-11 installs **kube-prometheus-stack ONLY** — no Loki/Tempo/Alloy hands-on | plan-lock |
| Chart repos honesty | Loki/Tempo/Grafana charts moved to `grafana-community` (cutoff 2026-01-30); Alloy stays in `grafana` (GA v1.23.0 / chart ≥1.17.0); `kube-prometheus-stack` stays in `prometheus-community` | Day-11 docs may name both repos once; Day-11 installs only kube-prometheus-stack |
| Evidence redaction | no real hostnames/IPs/registry URLs/tokens; `<placeholders>` everywhere | committed-evidence redaction rule |

**Known exclusions — one line each, no detail:**

- Pyroscope/continuous profiling — excluded today.
- OnCall/PagerDuty/OpsGenie — excluded today.
- tail-sampling hands-on — excluded today.
- Thanos/Mimir hands-on — excluded today.
- Beyla/OBI — excluded today.
- K8s events→Loki (stretch) — excluded today.

---

## Table of Contents

- [Preflight](#preflight)
- [Read-me-first glossary](#read-me-first-glossary)
- [Topic 1 Metrics Foundations](#topic-1-metrics-foundations)
- [Topic 2 kube-prometheus-stack](#topic-2-kube-prometheus-stack)
- [Topic 3 Rules and Alertmanager](#topic-3-rules-and-alertmanager)
- [Top 5 Gotchas](#top-5-gotchas)
- [Lab Pointer](#lab-pointer)
- [Commute Tip](#commute-tip)
- [Closing Mental Model](#closing-mental-model)
- [One-page Recap](#one-page-recap)

---

## Read-me-first glossary

Ye 25 words guide bhar **exactly isi matlab** se use honge.

| Term | One plain Hinglish line |
|---|---|
| metric | ek numbered fact, jaise `http_requests_total = 1042` |
| time series | metric + labels ka timeline, jaise `http_requests_total{method="GET",status="200"}` |
| label | key=value tag jo ek series ko dusri se alag karta hai |
| scrape | Prometheus ka pull visit, jo `/metrics` se samples uthata hai |
| target | woh endpoint jo scrape hota hai, jaise pod IP ka `/metrics` |
| counter | sirf badhne wala number; reset sirf process restart pe |
| gauge | up/down jaane wala number; current value batata hai |
| histogram | `_bucket` + `_sum` + `_count`; server-side quantiles ka raw material |
| summary | client-side quantiles; SLO ke liye usually galat choice |
| TSDB | Prometheus ka time-series database |
| WAL | write-ahead log; crash ke baad recent samples bachane ka journal |
| block/head | head = live recent data; block = disk par compacted chunk |
| retention | kitne time ya size tak data rakhna hai |
| cardinality | active time series ka count; zyada = RAM/IO pressure |
| scrape interval | kitne seconds pe scrape hota hai, jaise 15s |
| recording rule | expensive query ko naye metric name se precompute karna |
| alerting rule | expression jo pending/firing alert banata hai |
| pending vs firing | alert candidate vs confirmed after `for:` |
| route | Alertmanager ka matcher tree jo alert ko receiver bhejta hai |
| receiver | final notification destination, jaise `<team-dev-webhook>` |
| group_by | alerts ko groups me bundle karna, jaise by `alertname` |
| inhibition | ek alert dusre related noisy alerts ko mute karta hai |
| silence | time-bound manual alert suppression |
| SLI/SLO/error budget | SLI = measured level, SLO = target, budget = allowed failure |
| port-forward | local port se cluster service tak temporary tunnel; UI path only |

---

## Preflight

**CE honesty + plan honesty, newcomer wording:**

| # | Reality | Why it matters |
|---|---|---|
| 1 | GitLab CE has no native Prometheus/Alertmanager/Grafana management plane | `kube-prometheus-stack` self-managed software hai; CE toggle expect mat karo |
| 2 | kind clusters mein etcd/scheduler/controller-manager/kube-proxy metric endpoints absent hain | unko disable karo, warna Targets page permanent DOWN noise dega |
| 3 | no host ports in this lab plan | Grafana `:3000` GitLab web `:3000` se clash kar sakta hai; port-forward only |
| 4 | 3× Grafana per-cluster | har cluster apni TV; global UI later — Thanos/Mimir global view — Day-14 detail. |
| 5 | dev-first order | pehle dev install + verify; stage/prod baad mein helm-manual |
| 6 | stage/prod installs helm-manual | monitoring GitOps abhi nahi; Monitoring GitOps ServiceMonitor/PrometheusRule in deploy repo — Day-13 detail. |
| 7 | Day-11 installs kube-prometheus-stack ONLY | no Loki/Tempo/Alloy hands-on today |
| 8 | Falco/Kubescape untouched | Day-9 runtime security plan Day-11 se change nahi hota |
| 9 | Phase-2 GitOps promotion untouched | Day-10 digest-bump contract Day-11 se change nahi hota |
| 10 | reading ≠ execution evidence | lab host pe execute kiye bina Day-11 complete nahi |
| 11 | evidence redaction rule | no secrets, no tokens, no real hostnames; `<placeholders>` only |
| 12 | `free -g` preflight | capacity check first; 62 GB host hai, lekin per-cluster budget sochke baanto |
| 13 | `external_labels.cluster` locked | har alert/dashboard pata chale kaunsa cluster: `kind-dev`, `kind-stage`, `kind-prod` |
| 14 | python-order-service is the drill target by name only | Full python-order-service instrumentation — Day-12 detail. |

---

# Topic 1 Metrics Foundations

> **Analogy:** Dekho, Prometheus ek aadmi ki tarah hai jo har 15 second pe tumhare app ke darwaze (`/metrics`) pe jaake poochta hai — *bhai, kya haal hai?*  
> **Worked number:** agar `http_requests_total` 10:00:00 pe **1042** tha aur 10:00:15 pe **1058**, toh 15 second me 16 requests aayi ⇒ `rate() ≈ 1.07 req/s`.

**Acceptance test:** Topic 1 ke baad tumhe ye chahiye:

- (a) bol sako metric kya hai aur app ko kyun expose karna padta hai
- (b) pull vs push ek sentence me samjha sako
- (c) `app → Prometheus → Grafana → me` diagram bana sako
- (d) Grafana aur Prometheus ko confuse na karo

---

## 1.1 Request flow diagram

```text
             scrape every 15s
        ┌──────────────────────┐
        │                      ▼
   ┌─────────┐           ┌────────────┐
   │ App     │  /metrics │ Prometheus │
   │ python- │◀──────────│  TSDB      │
   │ order-  │           │            │
   │ service │           └─────┬──────┘
   └─────────┘                 │
                               │ queries
                               ▼
                         ┌──────────┐
                         │ Grafana  │ ──▶ human
                         └──────────┘
                               │
                               │ rules
                               ▼
                         ┌──────────────┐
                         │ Alertmanager │ ──▶ receiver
                         └──────────────┘
```

Pull vs push one sentence:

> Prometheus **pull** karta hai: woh target ke `/metrics` pe jaata hai; app ko khud Prometheus pe push karne ki zaroorat nahi (pushgateway later/optional, not Day-11 core).

---

## 1.2 Metric

① **Analogy:** bijli ka meter — har reading ek numeric fact hai.  
② **Definition:** metric = named numeric measurement at a timestamp.  
③ **Mechanism/config:** app exposes text format at `/metrics`; Prometheus scrapes it; stored as `metric_name{labels} value timestamp`.  
④ **Worked number:** `http_requests_total{service="python-order-service"} 1042` at t0.  
⑤ **Common confusion:** metric ek log line nahi hai; metric aggregated numeric series hai.  
⑥ **What breaks in prod:** agar app metric expose nahi karta, dashboard/Alert khali rahega — 2 AM failure silent rahega.

---

## 1.3 Time series

① **Analogy:** har label combination ki alag diary.  
② **Definition:** unique metric + label set ka time-ordered stream.  
③ **Mechanism/config:** `http_requests_total{method="GET",status="200"}` aur `{method="POST",status="500"}` do alag series hain.  
④ **Worked number:** 2 methods × 3 statuses × 2 endpoints = **12 time series**.  
⑤ **Common confusion:** metric name akela series nahi hota; labels milkar series banate hain.  
⑥ **What breaks in prod:** ek hidden high-cardinality label series count ko dhamaka sakta hai.

---

## 1.4 Label

① **Analogy:** file par color sticker.  
② **Definition:** key=value metadata jo series ko distinguish karta hai.  
③ **Mechanism/config:** labels indexed hote hain; PromQL unpar filter/aggregate kar sakta hai.  
④ **Worked number:** `status="200"` par 900 requests, `status="500"` par 10 requests.  
⑤ **Common confusion:** label vs free-text annotation — Prometheus label structured aur indexed hai.  
⑥ **What breaks in prod:** `request_id` jaisa label daal diya to cardinality maut.

---

## 1.5 Scrape

① **Analogy:** doctor har 15 second ward me aake reading leta hai.  
② **Definition:** Prometheus ka pull visit to a target’s metrics endpoint.  
③ **Mechanism/config:** scrape config / ServiceMonitor defines target discovery, port, path, interval, timeout.  
④ **Worked number:** scrape interval 15s ⇒ ek series ke liye **4 samples/min**.  
⑤ **Common confusion:** scrape = log collection nahi; scrape = numeric sample collection.  
⑥ **What breaks in prod:** app `/metrics` nahi de raha ya network block ⇒ target DOWN, alerts blind.

---

## 1.6 Target

① **Analogy:** meter laga hua darwaza.  
② **Definition:** endpoint Prometheus scrape karta hai, jaise `<pod-ip>:<port>/metrics`.  
③ **Mechanism/config:** Kubernetes SD / ServiceMonitor / PodMonitor targets discover karte hain; verify exact chart selectors.  
④ **Worked number:** 12 pods, 1 target each ⇒ 12 targets; 1 DOWN ⇒ `up` series for that target = 0.  
⑤ **Common confusion:** target ≠ time series; ek target kai series expose kar sakta hai.  
⑥ **What breaks in prod:** stale target config ⇒ app metrics missing, lekin pipeline green dikhega.

---

## 1.7 Counter

① **Analogy:** gaadi ka odometer — sirf badhta hai.  
② **Definition:** monotonic cumulative metric; reset only on process restart.  
③ **Mechanism/config:** naming convention `..._total`; PromQL me `rate()`/`increase()` use karo, raw value nahi.  
④ **Worked number:** 1042 → 1058 in 15s ⇒ increase = 16, rate ≈ 16/15 = **1.07/s**.  
⑤ **Common confusion:** counter decrease = error nahi, usually restart reset hai; `rate()` handles resets.  
⑥ **What breaks in prod:** raw counter par alert lagao to restart ke baad false behaviour.

---

## 1.8 Gauge

① **Analogy:** bathroom scale — kabhi up, kabhi down.  
② **Definition:** metric jo current value represent karta hai aur badh/ghat sakta hai.  
③ **Mechanism/config:** memory bytes, temperature, current replicas, queue depth.  
④ **Worked number:** `memory_used_bytes` 184320000 → 173015040.  
⑤ **Common confusion:** gauge par `rate()` ka matlab nahi; gauge current state hai.  
⑥ **What breaks in prod:** counter ki tarah gauge ko cumulative samajh galat alerts dega.

---

## 1.9 Histogram

① **Analogy:** school me height buckets — 120cm, 130cm, 140cm.  
② **Definition:** client-side buckets (`_bucket` with `le`), plus `_sum` and `_count`.  
③ **Mechanism/config:** app observes durations into buckets; Prometheus scrapes bucket counts.  
④ **Worked number:** 1000 requests me `le="0.3"` bucket count **940** ⇒ **94% under 300 ms**.  
⑤ **Common confusion:** histogram exact p95 nahi deta; bucket approximation deta hai.  
⑥ **What breaks in prod:** galat/missing `le` labels se `histogram_quantile()` NaN ya galat.

Native histograms stable; lab stays classic — Day-12 detail.

---

## 1.10 Summary

① **Analogy:** app khud average/quantile nikal kar de deta hai.  
② **Definition:** client-side quantile metric, e.g. `quantile="0.95"`.  
③ **Mechanism/config:** summary exposes precomputed quantiles; aggregation across pods mushkil.  
④ **Worked number:** `request_duration_seconds{quantile="0.95"} 0.42`.  
⑤ **Common confusion:** summary vs histogram — histogram raw buckets deta hai, summary client-side answer deta hai.  
⑥ **What breaks in prod:** SLO ke liye summary usually galat choice, kyunki cross-series aggregation nahi hota.

---

## 1.11 TSDB

① **Analogy:** Prometheus ka library jahan har diary time-wise file hoti hai.  
② **Definition:** Prometheus ka local time-series database.  
③ **Mechanism/config:** samples head me aate hain, WAL me likhe jate hain, phir blocks me compact hote hain.  
④ **Worked number:** 10,000 active series × 4 samples/min × 1440 min/day = **57.6M samples/day**.  
⑤ **Common confusion:** TSDB = Grafana nahi; Grafana sirf dikhta hai, store nahi karta.  
⑥ **What breaks in prod:** disk full, retention galat, cardinality explosion ⇒ TSDB pressure.

---

## 1.12 WAL

① **Analogy:** filing se pehle notebook me likhna.  
② **Definition:** write-ahead log for durability before compaction.  
③ **Mechanism/config:** incoming samples WAL me append hote hain; crash ke baad replay.  
④ **Worked number:** crash ke baad 10,000 recent samples WAL se recover ho sakte hain.  
⑤ **Common confusion:** WAL long-term storage nahi; temporary safety journal hai.  
⑥ **What breaks in prod:** WAL corruption/restart gaps se recent data loss ya recovery delay.

---

## 1.13 Block/head

① **Analogy:** head = whiteboard, block = bound books.  
② **Definition:** head recent live data rakhta hai; blocks compacted disk chunks hain.  
③ **Mechanism/config:** compaction head data ko blocks me convert karta hai; retention blocks delete karta hai.  
④ **Worked number:** last ~2h head me; older data blocks me — verify exact cycle for pinned Prometheus.  
⑤ **Common confusion:** block = alert object nahi; storage chunk hai.  
⑥ **What breaks in prod:** bahut sare blocks / compaction pressure ⇒ IO/CPU spike.

---

## 1.14 Retention

① **Analogy:** CCTV recording — kitne din ka footage rakho.  
② **Definition:** time-based aur size-based data lifetime.  
③ **Mechanism/config:** dev plan: `retention: 48h`, `retentionSize: 2GB`; stage/prod: `24h`, `1GB`.  
④ **Worked number:** agar 2 GB cap 30h pe hit ho gaya, to 48h se pehle oldest data delete hoga.  
⑤ **Common confusion:** retention backup nahi; sirf local Prometheus window hai.  
⑥ **What breaks in prod:** retention chhota ⇒ incident evidence gayab; bada ⇒ disk pressure.

---

## 1.15 Cardinality

① **Analogy:** kitni alag diaries chal rahi hain.  
② **Definition:** number of active time series.  
③ **Mechanism/config:** series count ≈ product of distinct label value counts.  
④ **Worked number:** method 4 × status 5 × endpoint 20 × pod 10 = **4,000 series**; add `request_id` with 100k values ⇒ potential **400M** series.  
⑤ **Common confusion:** metric count zyada ≠ cardinality zyada; labels ka product matter karta hai.  
⑥ **What breaks in prod:** high cardinality = RAM/IO death, scrape timeouts, compaction pain.

---

## 1.16 Scrape interval

① **Analogy:** doctor kitni baar visit kare.  
② **Definition:** frequency of Prometheus scrape.  
③ **Mechanism/config:** global default + per-ServiceMonitor endpoint interval; verify chart keys.  
④ **Worked number:** 15s interval = 4 samples/min; 1m interval = 1 sample/min ⇒ 10k series par 57.6M vs 14.4M samples/day.  
⑤ **Common confusion:** chhota interval hamesha better nahi; overhead badhata hai.  
⑥ **What breaks in prod:** bahut chhota interval ⇒ Prometheus overload; bahut bada ⇒ spike miss.

---

## 1.17 SLI/SLO/error budget

① **Analogy:** paani filter ki purity (SLI), target purity (SLO), aur kitni gandagi allowed hai (budget).  
② **Definition:** SLI measured level, SLO target level, error budget = allowed failure.  
③ **Mechanism/config:** e.g. availability SLI = successful requests / total requests; SLO = 99.9%.  
④ **Worked number:** 1,000,000 requests, SLO 99.9% ⇒ error budget = **1,000 errors**; used 850 ⇒ remaining **150**.  
⑤ **Common confusion:** SLO alert nahi hai; SLO target hai, alert uske burn par based hota hai.  
⑥ **What breaks in prod:** budget ka concept na ho to har blip page karta hai ya slow burn ignore hota hai.

Burn table 14.4×/6×/1× + bucket-ratio SLI — Day-12 detail.

---

## 1.18 Port-forward

① **Analogy:** temporary peephole — darwaza nahi todna, bas ek chhed se dekhna.  
② **Definition:** `kubectl` tunnel from local port to cluster Service/Pod.  
③ **Mechanism/config:** `kubectl port-forward -n <namespace> svc/<service-name> <local-port>:<remote-port>`.  
④ **Worked number:** local `3001` → Grafana remote `80`; host port open = **0**.  
⑤ **Common confusion:** port-forward ingress/loadbalancer nahi; temporary admin path hai.  
⑥ **What breaks in prod:** port-forward ko permanent access plane bana dena operational debt hai.

---

## 1.19 Labels & cardinality defence

### relabel_configs

① **Analogy:** entry gate par sticker check — galat sticker wale series ko andar hi mat aane do.  
② **Definition:** scrape-time label manipulation: keep/drop/replace/hashmod.  
③ **Mechanism/config:** Prometheus scrape config / ServiceMonitor endpoints `relabel_configs`; verify exact CRD fields.  
④ **Worked number:** `request_id` label drop karne se 400M potential series → 4,000 series.  
⑤ **Common confusion:** relabel target discovery ko bhi affect kar sakta hai; sirf metric label nahi.  
⑥ **What breaks in prod:** galat relabel ⇒ needed targets gayab ya cardinality andar aa gayi.

### metric_relabel_configs

① **Analogy:** samples ko TSDB me dalne se pehle clean karna.  
② **Definition:** post-scrape, pre-ingest metric label manipulation.  
③ **Mechanism/config:** `metric_relabel_configs` on scrape endpoint; verify docs.  
④ **Worked number:** `/orders/12345` → `/orders/{id}` replace se endpoint cardinality 10k → 1.  
⑤ **Common confusion:** `relabel_configs` vs `metric_relabel_configs` — pehla target/series level, dusra scraped metric level.  
⑥ **What breaks in prod:** raw path labels (`/orders/12345`) TSDB me ghus gaye to cleanup late.

### sample_limit

① **Analogy:** ek doctor ek ward se max kitni readings le sakta hai.  
② **Definition:** per-scrape sample count guardrail.  
③ **Mechanism/config:** `sample_limit` on scrape config; verify exact field.  
④ **Worked number:** target exposes 15,000 samples, `sample_limit: 10000` ⇒ scrape fails, Prometheus protected.  
⑤ **Common confusion:** sample_limit problem solve nahi karta; blast radius cap karta hai.  
⑥ **What breaks in prod:** ek noisy target poore Prometheus ko gira sakta hai agar limit na ho.

### TSDB Stats diagnosis

TSDB Stats diagnosis and `sample_limit` lab drill — Day-13 detail.

---

## 1.20 Cardinality explosion diagram

```text
http_requests_total
        │
        ├── method        = GET | POST | PUT | DELETE        (4)
        ├── status        = 200 | 201 | 400 | 500 | 503      (5)
        ├── endpoint      = /health | /orders | /pay | ...   (20)
        └── pod           = order-abc | order-def | ...      (10)

Series space = 4 × 5 × 20 × 10 = 4,000

Now add:
        └── request_id    = 100,000 distinct values

Series space = 4 × 5 × 20 × 10 × 100,000 = 400,000,000
                 ^^^^^^^^^^^^^^^^^^^^^^^
                 RAM/IO death zone
```

---

## 1.21 PromQL — tiny vector language

> PromQL SQL jaisa lagega, lekin ye **vector language** hai: series ka set leta hai, series ka set return karta hai.

### Instant vector vs range vector

① **Analogy:** photo vs 5-minute video clip.  
② **Definition:** instant vector = ek sample per series at evaluation time; range vector = samples over a time window.  
③ **Mechanism/config:** `http_requests_total` instant; `http_requests_total[5m]` range.  
④ **Worked number:** t0=1042, t15s=1058; `[1m]` range me dono samples hain.  
⑤ **Common confusion:** range vector directly graph nahi hota; function ka input hai.  
⑥ **What breaks in prod:** `rate(http_requests_total)` bina window ⇒ query error.

### rate / irate / increase

① **Analogy:** speedometer vs odometer difference.  
② **Definition:** `rate()` per-second average over range; `increase()` total over range; `irate()` instantaneous last two samples.  
③ **Mechanism/config:** counters par use karo; range window scrape interval se bada rakho.  
④ **Worked number:** 1042 → 1058 in 15s ⇒ `rate(...) ≈ 1.07/s`, `increase(...[15s]) ≈ 16`.  
⑤ **Common confusion:** `irate()` spiky hai; stable alerts/dashboards ke liye `rate()` preferred.  
⑥ **What breaks in prod:** galat window ⇒ alert too jumpy ya too slow.

### by / without

① **Analogy:** SQL `GROUP BY`.  
② **Definition:** aggregation ke liye labels keep/drop karna.  
③ **Mechanism/config:** `sum by (service) (rate(...))`; `sum without (pod) (rate(...))`.  
④ **Worked number:** 10 pod series → `sum by (service)` → 1 service series.  
⑤ **Common confusion:** `by` listed labels rakhta hai; `without` listed labels hataata hai.  
⑥ **What breaks in prod:** galat aggregation ⇒ per-pod signal lost ya cardinality still high.

### Binary ops & vector matching

① **Analogy:** do sheets ko key par join karna.  
② **Definition:** series sets ko labels ke basis par combine karna.  
③ **Mechanism/config:** `on()`, `ignoring()`, `group_left()`; verify exact PromQL docs.  
④ **Worked number:** errors 5 / total 1000 ⇒ error ratio **0.005 = 0.5%**.  
⑤ **Common confusion:** labels match na ho to result empty ho sakta hai.  
⑥ **What breaks in prod:** error ratio query silently empty ⇒ alert kabhi fire nahi karega.

### histogram_quantile

① **Analogy:** buckets se 95th height estimate karna.  
② **Definition:** histogram buckets se quantile calculate karta hai.  
③ **Mechanism/config:** 3 baby steps:
```promql
# 1) bucket rates
rate(http_request_duration_seconds_bucket[5m])

# 2) keep le label, aggregate others
sum by (le) (rate(http_request_duration_seconds_bucket[5m]))

# 3) quantile
histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket[5m])))
```
④ **Worked number:** 940/1000 under 0.3s, 980/1000 under 0.5s ⇒ p95 0.3–0.5 bucket me hai.  
⑤ **Common confusion:** `le` label kho gaya to quantile NaN.  
⑥ **What breaks in prod:** latency SLO galat ya missing.

### Subquery

① **Analogy:** doctor ko daily readings se weekly max nikalwana.  
② **Definition:** range of instant evaluations.  
③ **Mechanism/config:** `[5m:1m]` — verify exact syntax.  
④ **Worked number:** `max_over_time(rate(...[1m])[5m:1m])` har 1m par rate evaluate karke 5m ka max.  
⑤ **Common confusion:** subquery range vector nahi, nested evaluation hai.  
⑥ **What breaks in prod:** expensive subqueries Prometheus load badha deti hain.

### offset / @

① **Analogy:** kal ki same reading se compare karna.  
② **Definition:** time shift ya anchor.  
③ **Mechanism/config:** `offset 1d`; `@` modifier verify on docs.  
④ **Worked number:** aaj 10 req/s, kal 9.8 req/s ⇒ normal; aaj 10, kal 2 ⇒ anomaly.  
⑤ **Common confusion:** offset timezone nahi; relative time shift hai.  
⑥ **What breaks in prod:** seasonality ignore karke false alerts.

### avg_over_time

① **Analogy:** shaky camera ko smooth karna.  
② **Definition:** range ke samples ka average.  
③ **Mechanism/config:** `avg_over_time(metric[10m])`.  
④ **Worked number:** memory 180MB, 170MB, 190MB ⇒ avg **180MB**.  
⑤ **Common confusion:** counter par direct average usually galat; rate pehle.  
⑥ **What breaks in prod:** noisy dashboards, flapping alerts.

### absent()

① **Analogy:** meter hi gayab — reading zero nahi, reading absent.  
② **Definition:** returns 1 if vector is empty, else no series.  
③ **Mechanism/config:** `absent(up{job="<job-name>"})`.  
④ **Worked number:** target removed ⇒ `absent()` = 1; target down but series exists ⇒ `up=0`.  
⑤ **Common confusion:** silence ≠ absence; `up == 0` aur `absent(up)` alag problems hain.  
⑥ **What breaks in prod:** missing target alert nahi hota agar sirf `up == 0` dekho.

### topk

① **Analogy:** sabse shor machane wale 5 endpoints pakdo.  
② **Definition:** highest K series by value.  
③ **Mechanism/config:** `topk(5, rate(...))`.  
④ **Worked number:** 100 endpoints me top 5 = 80% traffic.  
⑤ **Common confusion:** topk result series count change karta hai; dashboard flicker ho sakta hai.  
⑥ **What breaks in prod:** noisy neighbor endpoints hide ho jate hain agar threshold galat.

---

## 1.22 PromQL cheat table

| Query | What it answers | When you’ll use it |
|---|---|---|
| `up` | target alive? | install sanity |
| `rate(http_requests_total[5m])` | requests/sec | dashboards |
| `increase(http_requests_total[1h])` | last hour total | reports |
| `sum by (service) (rate(...))` | per-service traffic | multi-app view |
| `histogram_quantile(0.95, sum by (le) (rate(...bucket[5m])))` | p95 latency | SLO dashboards |
| `avg_over_time(node_memory_MemAvailable_bytes[10m])` | smoothed free memory | node health |
| `absent(up{job="<job>"})` | target missing? | meta-monitoring |
| `topk(5, rate(...))` | noisiest endpoints | triage |
| `errors / total` | error ratio | availability SLI |
| `irate(...[1m])` | spiky short-term rate | debug only |
| `rate(...[5m]) offset 1d` | yesterday comparison | seasonality |
| `max_over_time(rate(...[1m])[5m:1m])` | rolling max | advanced spike detection |

---

## Topic 1 — Key Takeaways

1. Metric = numeric fact; Prometheus pull/scrape karta hai; TSDB store karta hai; Grafana display karta hai.
2. Counter sirf `rate()`/`increase()` ke saath samjho; gauge current value hai.
3. Histogram buckets se quantile approximate banta hai; summary cross-pod aggregate nahi hota.
4. Cardinality = label product; raw path/request_id killer hain.
5. Retention time + size dono hai; 2 GB cap 48h se pehle hit ho sakta hai.
6. PromQL vector language hai; labels ka matching aur aggregation core skill hai.
7. `absent()` missing series pakadta hai; `up == 0` down series pakadta hai.

## Topic 1 — Interview Questions

**Q1. Prometheus pull karta hai ya app push karta hai?**  
Prometheus pull/scrape karta hai target ke `/metrics` se; push optional/edge case hai.

**Q2. Grafana aur Prometheus mein difference?**  
Prometheus collect/store/query karta hai; Grafana visualize karta hai.

**Q3. p95 kaise nikalte hain?**  
Histogram buckets se `histogram_quantile()` use karte hain; exact nahi, bucket approximation.

**Q4. `up == 0` aur `absent(up)` mein difference?**  
`up == 0` target series hai but down; `absent()` series hi missing hai.

---

# Topic 2 kube-prometheus-stack

> **Analogy:** `kube-prometheus-stack` ek pre-furnished flat hai — operator, Prometheus, Alertmanager, Grafana, exporters ek Helm release me aate hain.  
> **Worked number:** dev plan: 1 release, single replicas, CPU requests ≤100m, retention 48h/2GB, no host ports, port-forward only.

---

## 2.1 Chart reality — one release, many components

| Component | What it does | Day-11 note |
|---|---|---|
| Prometheus Operator | CRDs ko reconcile karke configs banata hai | `Prometheus`, `ServiceMonitor`, `PodMonitor`, `PrometheusRule` |
| Prometheus | metrics collect/store/query karta hai | TSDB, rules, targets |
| Alertmanager | alerts route/group/silence karta hai | phone exchange |
| Grafana | dashboards/TV | per-cluster; 3× total |
| kube-state-metrics | Kubernetes object state metrics | pods/replicas/restarts, NOT app business metrics |
| node-exporter | node USE metrics | CPU/memory/disk/network |
| kubelet/cAdvisor | container/node metrics | verify chart enables what you need |
| pushgateway | optional push endpoint | default OFF here |
| blackbox exporter | probe external endpoints | default OFF here |

---

## 2.2 Operator vs naked Prometheus

| Aspect | naked Prometheus | Operator + CRDs |
|---|---|---|
| config style | static `prometheus.yml` | versioned CRs |
| GitOps-ability | harder | easier — Monitoring GitOps ServiceMonitor/PrometheusRule in deploy repo — Day-13 detail. |
| target discovery | manual/config | ServiceMonitor/PodMonitor |
| rules | file-based | PrometheusRule CR |
| lab choice | not today | Day-11 uses operator pattern |

Plain line:

> Operator ka kaam CRs ko Prometheus ke runtime config me convert karna hai.

---

## 2.3 Minimal annotated ServiceMonitor

```yaml
# verify exact API version/fields for installed chart
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: python-order-service
  namespace: monitoring
  labels:
    release: <helm-release-name> # chart selector verify
spec:
  namespaceSelector:
    matchNames:
      - dev
  selector:
    matchLabels:
      app: python-order-service
  endpoints:
    - port: http          # Service port name, verify
      path: /metrics
      interval: 15s
```

What it means:

- `selector`: which Kubernetes Service ko monitor karna hai
- `namespaceSelector`: us Service ka namespace
- `endpoints.port`: Service port name
- `interval`: scrape interval

Full python-order-service instrumentation — Day-12 detail.

---

## 2.4 Minimal annotated PrometheusRule

```yaml
# verify exact API version/fields
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: day11-rules
  namespace: monitoring
  labels:
    release: <helm-release-name>
spec:
  groups:
    - name: day11.rules
      rules:
        - record: service:http_requests:rate5m
          expr: sum by (service) (rate(http_requests_total[5m]))

        - alert: TargetDown
          expr: up == 0
          for: 5m
          labels:
            severity: warning
          annotations:
            summary: "Target down on {{ $labels.cluster }}/{{ $labels.namespace }}"
            runbook_url: "<runbook-url-placeholder>"
```

---

## 2.5 Recording rule

① **Analogy:** sabzi pehle kaat lo, har guest ke samne nahi kaatoge.  
② **Definition:** rule jo ek expression ko naye metric name se store karta hai.  
③ **Mechanism/config:** `PrometheusRule` me `record:`; naming convention `level:metric:operations`, e.g. `service:http_requests:rate5m`.  
④ **Worked number:** raw query 800ms every dashboard refresh; recorded query 5ms read.  
⑤ **Common confusion:** recording rule alert nahi bhejta; sirf precomputed series banata hai.  
⑥ **What breaks in prod:** expensive PromQL har refresh par Prometheus ko CPU/RAM pressure dega.

---

## 2.6 kind-fix lean values block

```yaml
# verify exact keys for chart <chart-version>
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
    retention: 48h
    retentionSize: 2GB
    externalLabels:
      cluster: kind-dev
    resources:
      requests:
        cpu: 100m

alertmanager:
  alertmanagerSpec:
    replicas: 1
    resources:
      requests:
        cpu: 100m

grafana:
  enabled: true
  replicas: 1
```

Plan comments:

- dev: 48h / 2 GB
- stage/prod: 24h / 1 GB
- no host ports
- port-forward only
- single replicas
- CPU requests ≤100m

---

## 2.7 Helm discipline, ordered

```bash
# 1) repo add
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

# 2) pin verify — never trust stale cached pages blindly
helm show chart prometheus-community/kube-prometheus-stack --version <chart-version>

# 3) values reference
helm show values prometheus-community/kube-prometheus-stack --version <chart-version> > values-reference.yaml

# 4) render BEFORE install
helm template kps prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --create-namespace \
  --version <chart-version> \
  -f values-dev.yaml | less

# 5) install dev only
helm install kps prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --version <chart-version> \
  -f values-dev.yaml
```

Helm schema trap (Day-13 adjacency, say it once):

> kube-prometheus-stack renders fine with plain `helm template`. The Helm/`$ref` schema trap (Argo CD v3.6.6 ships Helm 4.3.3, which refuses external `$ref` resolution) is a **Day-13 GitOps** concern — Day-11 installs with helm CLI directly, so `helm template` IS the pre-flight check. `spec.source.helm.skipSchemaValidation: true` is a Day-13 decision point, not a Day-11 default — verify on docs.

---

## 2.8 Port-forward only

```bash
# verify exact service names after install
kubectl port-forward -n monitoring svc/<prometheus-service> 9090:9090
kubectl port-forward -n monitoring svc/<alertmanager-service> 9093:9093
kubectl port-forward -n monitoring svc/<grafana-service> 3001:80
```

Why local `3001`?

> GitLab web lab port `:3000` clash avoid karne ke liye Grafana local alt port pe. Host port open nahi karna.

---

## 2.9 Targets page healthy checklist

- Prometheus `/targets` kholo
- expected targets ka `up == 1`
- kind-absent components red nahi hone chahiye, kyunki disabled kiye
- spot query:

```promql
up{cluster="kind-dev"}
```

- agar DOWN:
  - Service exists?
  - Service port name matches ServiceMonitor?
  - pod `/metrics` reachable?
  - network policy block?
  - chart selector labels match?

---

## 2.10 Retention honesty — time AND size

```text
dev cap: 48h OR 2GB, whichever hits first
stage/prod cap: 24h OR 1GB, whichever hits first
```

Worked mental math:

```text
10,000 active series
15s scrape interval
= 4 samples/min/series
= 57.6M samples/day

If overhead pushes daily volume near/above 2GB,
2GB cap hits before 48h.
```

Diagnosis:

```text
Prometheus /status
TSDB Stats diagnosis and sample_limit lab drill — Day-13 detail.
```

---

## 2.11 Stack anatomy ASCII

```text
kind-dev cluster
┌──────────────────────────────────────────────┐
│ namespace: monitoring                        │
│                                              │
│  Prometheus Operator                         │
│      │ reconciles                            │
│      ▼                                       │
│  Prometheus CR ──▶ Prometheus pod ──▶ TSDB   │
│      ▲                                       │
│      │ ServiceMonitor / PodMonitor           │
│      │                                       │
│  kube-state-metrics ───▶ K8s object metrics  │
│  node-exporter ────────▶ node USE metrics    │
│  kubelet/cAdvisor ─────▶ container metrics   │
│                                              │
│  Alertmanager pod ──▶ routes/receivers       │
│  Grafana pod ───────▶ dashboards             │
│                                              │
│  disabled in kind:                           │
│   kubeEtcd / kubeScheduler /                 │
│   kubeControllerManager / kubeProxy          │
└──────────────────────────────────────────────┘
          │
          │ port-forward only
          ▼
   local 9090 / 9093 / 3001
```

---

## Topic 2 — Key Takeaways

1. `kube-prometheus-stack` ek release me operator, Prometheus, Alertmanager, Grafana, exporters laya hai.
2. kind mein absent control-plane targets disable karo, warna permanent DOWN noise.
3. ServiceMonitor/PrometheusRule CRDs versioned/GitOps-able pattern hain.
4. Recording rules expensive queries precompute karti hain.
5. dev-first, single replicas, CPU ≤100m, no host ports, port-forward only.
6. retention time aur size dono cap hai; 2GB cap 48h se pehle aa sakta hai.
7. 3× Grafana per-cluster; global view later.

## Topic 2 — Interview Questions

**Q1. kube-prometheus-stack kya install karta hai?**  
Prometheus Operator, Prometheus, Alertmanager, Grafana, kube-state-metrics, node-exporter, kubelet/cAdvisor integrations — chart values ke hisaab se.

**Q2. kind mein Targets DOWN kyun dikhate hain?**  
etcd/scheduler/controller-manager/kube-proxy endpoints absent hain; unko disable karna chahiye.

**Q3. Recording rule kyun use karte hain?**  
Expensive PromQL ko precompute karke dashboards/alerts ko sasta aur stable banane ke liye.

**Q4. Grafana UI lab mein kaise access?**  
port-forward only; host port nahi; local alt port jaise `3001`.

---

# Topic 3 Rules and Alertmanager

> **Analogy:** Alertmanager telephone exchange hai — alerts ko pakadta hai, groups me baandhta hai, right receiver pe bhejta hai, aur storms ko inhibit karta hai.  
> **Worked number:** 12 pod restart alerts same `alertname` se aaye, `group_by: ['alertname']`, `group_wait: 30s` ⇒ 30s baad **1 notification**, 12 nahi.

---

## 3.1 Alert rule anatomy

```yaml
# verify exact PrometheusRule schema
- alert: HighErrorRatio
  expr: |
    sum(rate(http_errors_total[5m]))
    /
    sum(rate(http_requests_total[5m]))
    > 0.05
  for: 5m
  labels:
    severity: critical
  annotations:
    summary: "Error ratio > 5% on {{ $labels.cluster }}/{{ $labels.service }}"
    runbook_url: "<runbook-url-placeholder>"
```

Parts:

| Part | Purpose |
|---|---|
| `expr` | PromQL condition |
| `for` | flap dampening; pending → firing |
| `labels` | routing/severity metadata |
| `annotations` | 3 AM human context; `runbook_url` mandatory for paging alerts |

Voice line:

> Annotation human ke liye hai. Agar 3 AM pe koi use padh ke action nahi le sakta, alert useless hai.

---

## 3.2 `for:` semantics

```text
t=0      expr becomes true
         │
         ▼
       PENDING
         │  for: 5m
         ▼
t=5m    FIRING
```

① **Analogy:** smoke detector — ek chhota smoke sensor blip turant fire nahi, 5 second tak continuously smoke fire.  
② **Definition:** `for` alert ko pending se firing le jaane ka duration hai.  
③ **Mechanism/config:** alert rule me `for: 5m`; evaluation interval ke multiples pe depend.  
④ **Worked number:** expr true at 10:00, `for: 5m` ⇒ 10:00–10:05 pending, 10:05 firing.  
⑤ **Common confusion:** pending usually page nahi karta, lekin routing config pe depend — verify.  
⑥ **What breaks in prod:** bina `for` ke flapping alerts noise tsunami.

`for:` cause-based alerts ke liye hai.

> Burn-rate/SLO alerts MUST NOT carry `for:` — the Workbook omits duration there; the short window does the job.

`keep_firing_for` ek alert ko condition false hone ke baad bhi thodi der firing rakhta hai — verify on docs.

Alerts khud metrics hain: `ALERTS{alertname="...",alertstate="pending|firing"}`.

---

## 3.3 promtool check/test

```bash
promtool check rules day11.rules.yaml
promtool test rules day11.tests.yaml
```

Tiny test fixture idea:

```yaml
# verify exact promtool test syntax
rule_files:
  - day11.rules.yaml
evaluation_interval: 15s
tests:
  - interval: 15s
    input_series:
      - series: 'up{cluster="kind-dev",namespace="dev"}'
        values: '1 1 0 0 0 0 0'
    alert_rule_test:
      - eval_time: 5m
        alertname: TargetDown
        exp_alerts:
          - exp_labels:
              severity: warning
```

Why test rules?

> Jo team rules test karti hai, woh 2 AM me khud ko accident se page nahi karti.

---

## 3.4 Alertmanager routing brain

```text
Alerts from Prometheus
        │
        ▼
Root route: receiver=null-default
        │
        ├── matchers: severity="critical"
        │        ▼
        │   receiver=team-platform
        │
        ├── matchers: severity=~"warning|info"
        │        ▼
        │   receiver=team-dev
        │
        └── unmatched
                 ▼
           null-default (swallowed, deliberate)
```

Config sketch:

```yaml
# verify exact Alertmanager ≥0.27 syntax
route:
  receiver: null-default
  group_by: ['alertname', 'cluster']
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
    webhook_configs:
      - url: "<team-platform-webhook-placeholder>"
  - name: team-dev
    webhook_configs:
      - url: "<team-dev-webhook-placeholder>"

inhibit_rules:
  - source_matchers:
      - severity="critical"
    target_matchers:
      - severity="warning"
    equal: ['cluster', 'namespace']
```

---

## 3.5 Alerting rule

① **Analogy:** smoke detector ka threshold.  
② **Definition:** PromQL expression jo alert state banata hai.  
③ **Mechanism/config:** `PrometheusRule`, `alert:`, `expr:`, `for:`, labels, annotations.  
④ **Worked number:** error ratio 5% se upar 5m tak ⇒ firing.  
⑤ **Common confusion:** alerting rule metric precompute nahi karta; alert banata hai.  
⑥ **What breaks in prod:** galat annotation ⇒ on-call ko pata nahi kahan dekhna.

---

## 3.6 Pending vs firing

① **Analogy:** suspect vs confirmed accused.  
② **Definition:** pending = condition true but `for` not elapsed; firing = confirmed.  
③ **Mechanism/config:** `for:` duration; `ALERTS` metric me state dikhta hai.  
④ **Worked number:** t0 true, `for: 5m` ⇒ 5m pending, then firing.  
⑤ **Common confusion:** pending ko fire samajh kar early page noise.  
⑥ **What breaks in prod:** no `for` on cause-based alert = flap storm.

---

## 3.7 Route

① **Analogy:** postal sorting office.  
② **Definition:** matcher tree jo alert ko receiver bhejta hai.  
③ **Mechanism/config:** `route.routes`, `matchers:` primary on AM ≥0.27.  
④ **Worked number:** 3 critical → team-platform; 9 warning → team-dev.  
⑤ **Common confusion:** ArgoCD/K8s route se unrelated; ye Alertmanager route hai.  
⑥ **What breaks in prod:** galat route = critical alert info channel me gaya ya swallowed.

---

## 3.8 Receiver

① **Analogy:** phone number / mailbox.  
② **Definition:** final notification destination.  
③ **Mechanism/config:** `receivers:` list; webhook/email/etc placeholders.  
④ **Worked number:** 12 grouped alerts → 1 receiver notification.  
⑤ **Common confusion:** receiver Prometheus target nahi hai.  
⑥ **What breaks in prod:** receiver typo = alerts void me gaye.

---

## 3.9 group_by

① **Analogy:** letters ko bundle bana ke bhejna.  
② **Definition:** alerts ko labels ke basis par group karna.  
③ **Mechanism/config:** `group_by: ['alertname','cluster']`.  
④ **Worked number:** 12 alerts same alertname/cluster ⇒ 1 group.  
⑤ **Common confusion:** group_by events kam nahi karta; notifications bundle karta hai.  
⑥ **What breaks in prod:** too granular group_by = spam; too broad = context loss.

### group timing knobs

| Knob | One line | Worked story |
|---|---|---|
| `group_wait` | pehla notification bhejne se pehle group ko settle hone ka time | 12 alerts 20s me aaye, `group_wait: 30s` ⇒ 30s baad 1 notification |
| `group_interval` | same group me naye/updated alerts ke liye minimum gap | new alert same group me 5m baad update |
| `repeat_interval` | unchanged alert ko dobara yaad dilane ka gap | 4h baad repeat |

Slack-noise saved story:

> Bina `group_wait` ke 12 alerts = 12 DMs. With `group_wait: 30s` = 1 DM. Channel bach gaya.

---

## 3.10 Inhibition

① **Analogy:** fire alarm baj gaya to doorbell alerts mute.  
② **Definition:** source alert target alerts ko suppress karta hai.  
③ **Mechanism/config:** `inhibit_rules` with `source_matchers`, `target_matchers`, `equal`.  
④ **Worked number:** `NodeDown` critical inhibits 8 `PodNotReady` warnings ⇒ 1 page instead of 9.  
⑤ **Common confusion:** inhibition silence nahi; rule-based auto-mute hai.  
⑥ **What breaks in prod:** no inhibition = alert storm; wrong inhibition = real signal muted.

---

## 3.11 Silence

① **Analogy:** do-not-disturb timer.  
② **Definition:** time-bound manual alert suppression.  
③ **Mechanism/config:** Alertmanager UI ya `amtool silence add --duration 2h <matchers>`.  
④ **Worked number:** 2h maintenance silence 37 alerts suppress karta hai; 2h baad expire.  
⑤ **Common confusion:** silence fix nahi hai; permanent problems get permanent fixes.  
⑥ **What breaks in prod:** permanent silence = Day-4/5 ticket+expiry DNA todna.

---

## 3.12 `matchers:` vs legacy

| Syntax | Status | Use | Note |
|---|---|---|---|
| `matchers:` | PRIMARY on Alertmanager ≥0.27 | routes/inhibit rules | list syntax preferred |
| `match:` | LEGACY | note-only | avoid new config |
| `match_re:` | LEGACY | note-only | avoid new config |
| quoted values | required when spaces | e.g. `severity="critical"` | YAML quoting gotcha |

---

## 3.13 time_intervals vs mute_time_intervals

| Concept | Meaning |
|---|---|
| `time_intervals` | reusable time window definition |
| `mute_time_intervals` | route field that mutes alerts during those windows |

YAML quoting gotcha:

> Values with spaces need quotes; verify exact Alertmanager config schema.

---

## 3.14 amtool toolkit

| Command | What it answers |
|---|---|
| `amtool check-config <config-file>` | config syntactically valid? |
| `amtool silence add --duration 2h <matchers>` | temporary silence create |
| `amtool silence query` | current silences |
| `amtool silence expire <silence-id>` | silence band karna |
| `amtool config routes` | routing tree inspect — verify exact subcommand |

---

## 3.15 Watchdog + meta-monitoring

Always-firing Watchdog canary aur “who watches Prometheus?” scrape-failure drills abhi implement mat karo.

Who watches Prometheus? scrape-failure alerts and Watchdog drill — Day-14 detail.

---

## 3.16 Rollout DNA

| Stage | Receiver | Purpose |
|---|---|---|
| report-only | `null-default` | data collect, no page |
| baseline | non-paging team channel | 1 week data, tune |
| hard gate | critical receiver | page only real signal |

Permanent silencing forbidden.

Day-12 Grafana alerting will not replace Alertmanager as the single routing plane — Day-12 detail.

---

## Topic 3 — Key Takeaways

1. Alert rule = expr + `for:` + labels + useful annotations.
2. `for:` cause-based alerts ke liye hai; burn-rate/SLO alerts par prohibition hai.
3. Alertmanager root `null-default` unmatched alerts swallow karta hai — deliberate.
4. `group_by` + timing knobs notification noise kam karte hain.
5. Inhibition alert storm prevent karta hai; silence time-bound hona chahiye.
6. AM ≥0.27 me `matchers:` primary; legacy `match`/`match_re` note-only.
7. `promtool` rules syntax/test karta hai; `amtool` config/silence/route inspect karta hai.

## Topic 3 — Interview Questions

**Q1. Pending aur firing mein difference?**  
Pending condition true hai but `for` elapsed nahi; firing confirmed alert hai.

**Q2. Alertmanager root receiver `null-default` kyun rakhte hain?**  
Unmatched alerts deliberately swallow hote hain; important alerts ko explicit matchers se route karna chahiye.

**Q3. Inhibition aur silence mein difference?**  
Inhibition rule-based auto-mute hai; silence manual time-bound suppression hai.

**Q4. SLO burn alert par `for:` kyun nahi?**  
Burn-rate/SLO alerts MUST NOT carry `for:` — the Workbook omits duration there; the short window does the job.

---

# Top 5 Gotchas

| # | Beginner confusion | Wrong answer | Right answer | Why it matters in prod |
|---|---|---|---|---|
| 1 | “kind mein DOWN targets = broken?” | Haan, sab fix karo | kind absent targets disable karo; expected targets hi `up==1` hone chahiye | DOWN noise se real signal dab jata hai |
| 2 | “Prometheus push karta hai?” | App Prometheus ko data push kare | Prometheus scrape/pull karta hai `/metrics` se | app endpoint missing = blind monitoring |
| 3 | “p95 directly mil jayega?” | histogram exact p95 deta hai | bucket approximation; `le` preserve karo | SLO galat estimate = false confidence |
| 4 | “AM 0.27+ pe `match` use kar lo” | legacy syntax primary | `matchers:` primary; `match`/`match_re` LEGACY note-only | config rejection/confusion/routing surprise |
| 5 | “SLO burn alert pe bhi `for: 5m` lagao” | zyada stable | burn alerts MUST NOT carry `for:` | burn window already short; `for` delay karega |

---

# Lab Pointer

1. Preflight ×3 clusters: `free -g`, context, Day-9/10 state — no install.
2. Pin verify: `helm show chart prometheus-community/kube-prometheus-stack --version <chart-version>` — verify on docs.
3. kind-fix + lean values: disable absent targets, replicas=1, CPU≤100m, external_labels, dev 48h/2GB.
4. Helm install dev only: `helm template` first, then `helm install` with pinned chart.
5. Port-forward + Targets UP checklist: Prometheus/Alertmanager/Grafana local alt ports; `up{cluster="kind-dev"}`.
6. Stage/prod helm-manual later: 24h/1GB caps; no GitOps yet — Monitoring GitOps ServiceMonitor/PrometheusRule in deploy repo — Day-13 detail.
7. Recording rule + `promtool check rules` / `promtool test rules` + TargetDown drill with UI silence and `amtool silence add --duration 2h`.
8. Cardinality `sample_limit` glimpse only; evidence to `lab/day-11/Day-11-Lab.md`; Reading ≠ execution evidence.

---

# Commute Tip

**Pass 1 (20–25 min):** glossary + topic headings + Preflight table. Sirf words aur boundaries pack karo.  
**Pass 2 (40–50 min):** ASCII diagrams + worked numbers. Counter 1042→1058, histogram 940/1000, cardinality 4×5×20×10, retention 48h/2GB.  
**Pass 3 (20–30 min):** Top 5 gotchas + lab pointer. Interview voice aur execution honesty fix karo.

---

# Closing Mental Model

**Day 11 = apna pulse khud expose karwao — Prometheus poochta hai, TSDB yaad rakhta hai, Grafana dikhta hai, Alertmanager phone bajaya hai.**

---

# One-page Recap

| Concept | One line | Yaad rakho |
|---|---|---|
| metric | numeric fact at time | app ko `/metrics` dena padta hai |
| time series | metric + labels ka stream | label product = series count |
| label | key=value discriminator | high-cardinality label = danger |
| scrape | Prometheus pull visit | 15s interval = 4 samples/min |
| target | scraped endpoint | `up==1` expected targets only |
| counter | odometer | `rate()` use karo, raw nahi |
| gauge | bathroom scale | current value, up/down |
| histogram | buckets + sum + count | p95 approximation from `le` |
| summary | client-side quantiles | cross-pod aggregation weak |
| TSDB | Prometheus storage | head/WAL/blocks lifecycle |
| WAL | crash safety journal | recent samples protect |
| block/head | disk chunk vs live head | compaction/retention matter |
| retention | time + size cap | 2GB can hit before 48h |
| cardinality | active series count | request_id/raw path killer |
| scrape interval | visit frequency | shorter = more samples/cost |
| recording rule | precomputed metric | expensive query sasta banao |
| alerting rule | pending/firing expression | annotation 3 AM human ke liye |
| pending vs firing | candidate vs confirmed | `for:` cause-based only |
| route | Alertmanager tree | root null-default deliberate |
| receiver | notification destination | typo = alert void |
| group_by | alert bundling | 12 alerts → 1 notification |
| inhibition | critical mutes warnings | storm preventer |
| silence | time-bound mute | expire hona chahiye |
| SLI/SLO/error budget | measured/target/allowed failure | burn alerts no `for:` |
| port-forward | temporary UI tunnel | no host ports in lab |
