# Day 11 Reading — Metrics Plane on Kubernetes: kube-prometheus-stack, PromQL, TSDB, Alertmanager, Rules

> **Assumed done / reference-only:** Day 1, Day 2, Day 3, Day 4, Day 5, Day 6, Day 7, Day 8, Day 9, Day 10.  
> This guide does **not** re-teach them. It only names them where the Day-11 contract depends on them.

**Goal-in-one-line:**  
Day 11 lays the **metrics plane** across three kind clusters — lean per-env Prometheus + Alertmanager + Grafana, with `cluster` external labels, honest kind limitations, PromQL/TSDB literacy, and Alertmanager 0.27+ routing — so Days 12–14 can build SLOs, logs, traces, and correlation on top without re-architecting.

---

## Pins / verify block

> **Legend:** “verify on docs” matlab execution se pehle official chart/docs/release/index check karo. Write-time pin hai, gospel nahi.

| Item | Day-11 rule / pin | Verification note |
|---|---|---|
| Series map | Day 11 = metrics plane; Day 12 = Grafana-as-code/app instrumentation/SLOs (bucket-ratio good/total; no `for:` on burn alerts); Day 13 = Loki/Alloy/Tempo (Monolithic); Day 14 = TraceQL/metrics-generator/ruler/Watchdog-verify/multi-cluster memo | Authoritative plan: `docs/Day-11-14-Observability-Plan.md` (FINAL, 2026-12-25) |
| kube-prometheus-stack chart repo | `prometheus-community` repo: `https://prometheus-community.github.io/helm-charts` | verify live via `helm show chart` at lab time |
| Chart/app version | write-time pin only; re-verify chart version and appVersion before install | do not trust cached pages |
| Prometheus line | Prometheus 3.x current; native histograms stable; classic histograms still default in this lab | verify installed Prometheus version and defaults |
| Alertmanager | `>= 0.27` expected; new `matchers` parser; legacy `match` / `match_re` = note only, not new-config pattern | verify Alertmanager version and config syntax |
| `time_intervals` / `mute_time_intervals` | modern Alertmanager knobs for maintenance windows | verify exact schema (weekdays = YAML list of lowercase day names; interval cannot cross midnight) |
| KPS default Watchdog | kube-prometheus-stack ships an always-firing `Watchdog` alert by default | verify it fires on install; if absent, add one |
| `promtool` / `amtool` | ship inside Prometheus/Alertmanager binaries; image-pinned by chart | verify binary paths in running containers |
| Exemplars | Operator-side `prometheusSpec.enableFeatures: [exemplar-storage]` (NOT a raw CLI flag in values) | Day-12/13 forward pointer only; mention, do not configure deeply |
| kind node image | `kindest/node:v1.31.4` unless host deliberately refreshed | verify actual node version |
| kind CLI / Helm CLI | float locally; no floating install in scripts | verify `kind version`, `helm version` |
| External labels | `cluster: kind-dev` / `kind-stage` / `kind-prod` set on Day-11 | prerequisite for future dedup/central view |
| Central pane decision | 3× per-cluster Grafana for now; single pane = Thanos-later | do not build central pane Day-11 |
| Loki pairing note | Loki `>=18` `monitoring.multiCluster.clusterName` pairs with cluster label | Day-13 mention once only |
| Chart repo facts | Loki/Tempo/Grafana charts moved to `grafana-community/helm-charts`; Alloy stays in `grafana/helm-charts`; kube-prometheus-stack stays in `prometheus-community` | Day-11 installs ONLY kube-prometheus-stack |
| kind scrape reality | kind has no etcd/scheduler/controller-manager metrics endpoints | disable `kubeEtcd`, `kubeScheduler`, `kubeControllerManager` scrapes |
| Working scrapes | cAdvisor/kubelet/node-exporter/kube-state-metrics work in kind | verify targets after install |
| Host ports | no new host ports for metrics plane; Grafana default port clashes with existing web plane | use port-forward to `<local-alt-port>` placeholders |
| TSDB caps | dev `2Gi`, stage/prod `1Gi` | verify PVC/storage fields in chart |
| Replicas | single replicas for all metrics-plane components | lean lab |
| CPU requests | `<=100m` per major component where supported | verify resource keys |
| Falco/Kubescape | untouched by Day-11 install | do not co-tune them here |
| Stage/prod installs | helm-manual, same-day as dev (explicit operator action, NOT deferred) | per plan scope lock: all 3 clusters |
| Loki/Tempo on stage/prod | not installed unless user explicitly flips plan | Day-11 is metrics only |
| Shared-host RAM | run `free -g` before install; full triad `<=2GB` incremental when lean; Day-11 installs metrics plane only | measure actual usage, do not assume |

---

## 📑 Table of Contents

- [PRE-FLIGHT / CE HONESTY](#preflight)
- [TOPIC 1 — Observability Model & Metrics Plane Architecture on kind](#topic-1)
- [TOPIC 2 — Labels, Cardinality, PromQL, TSDB Internals, Recording & Alerting Rules](#topic-2)
- [TOPIC 3 — Alertmanager 0.27+, Multi-Cluster Labels, Meta-Monitoring](#topic-3)
- [TOPIC 4 — Theory Slots (Pushgateway, Blackbox, Prometheus 3.x, On-call Hygiene)](#topic-4)
- [Top 5 Interview Gotchas for Day 11](#gotchas)
- [Lab Pointer](#lab-pointer)
- [🎧 Commute Tip + Closing Mental Model](#commute)

---

<a id="preflight"></a>
# PRE-FLIGHT / CE HONESTY

Seedhi baat:

> **GitLab CE has no native Kubernetes metrics plane.**  
> No “click to enable Prometheus”.  
> No bundled Alertmanager control plane.  
> No runtime SLO dashboard assumed.

Day 11 is **self-managed observability infrastructure** inside the kind clusters.

### Day 11 kya reopen nahi karta

Day 11 ye decisions dobara nahi kholta:

- Day 6 Vault re-init / Shamir / KV v2 policy model
- Day 7 digest promotion contract
- Day 8 ZAP non-prod policy
- Day 9 Falco modern-eBPF stance and kind visibility limits
- Day 9 Kubescape admission disabled/Ignore stance
- Day 10 ArgoCD pull-based promotion model

Day 11 adds a **metrics plane beside** those systems.

```text
Security plane:     Falco / Kubescape / Trivy / ZAP
Delivery plane:     GitLab CI / Vault / ArgoCD
Metrics plane:      Prometheus / Alertmanager / Grafana   ← Day 11
Logs plane:         Loki / Alloy                           ← Day 13
Traces plane:       Tempo / TraceQL                        ← Day 13/14
```

### Chart-repo honesty

Plan facts, cite carefully:

- `kube-prometheus-stack` stays in `prometheus-community`.
- Grafana/Loki/Tempo charts have moved to `grafana-community/helm-charts` per plan notes.
- Alloy stays in `grafana/helm-charts` per plan notes.
- Day 11 installs **only** `kube-prometheus-stack`.

Do not add Loki/Tempo/Alloy repos “just in case”.  
Do not mix chart sources unless the installed chart explicitly requires it.  
Verify chart dependencies at lab time.

### kind honesty

kind clusters are containers pretending to be nodes.

Consequences:

```text
✅ kubelet / cAdvisor / node-exporter / kube-state-metrics can work
❌ etcd metrics endpoint may not exist in the usual way
❌ scheduler metrics endpoint may not exist
❌ controller-manager metrics endpoint may not exist
```

So kube-prometheus-stack values must disable those scrapes:

```yaml
# verify exact keys for chart version at lab time
kubeEtcd:
  enabled: false
kubeScheduler:
  enabled: false
kubeControllerManager:
  enabled: false
```

Agar disable nahi kiya, Targets page me `DOWN` noise milega.  
Wo noise operational trust todta hai.

### Host-port honesty

No new host ports for metrics plane.

Reason:

- existing lab web plane may already own common ports
- Grafana default port can clash
- NodePort/hostPort proliferation = audit mess

Pattern:

```text
kubectl port-forward -n <monitoring-ns> svc/<grafana-service> <local-alt-port>:<grafana-container-port>
```

Use placeholders in evidence.  
Never bind metrics components to host ports for convenience.

### Resource honesty

Shared host pe Day-11 install karna hai, but lean.

Rules:

| Component | Day-11 constraint |
|---|---|
| Prometheus | single replica, TSDB cap dev `2Gi`, stage/prod `1Gi`, CPU request `<=100m` where supported |
| Alertmanager | single replica, lean storage/emptyDir as appropriate, verify chart defaults |
| Grafana | single replica, no ingress/hostPort, port-forward only |
| kube-state-metrics / node-exporter | chart defaults, but verify resource requests |
| Falco / Kubescape | untouched |

Before install:

```bash
free -g
df -h
kubectl describe node <node-name-placeholder>
```

RAM budget bolta hai:

> Plan treats eventual full observability triad as `<=2GB` incremental per cluster when lean.  
> Day-11 only provisions metrics plane, but measure actual usage anyway.

Reading ≠ execution evidence.

---

<a id="topic-1"></a>
# TOPIC 1 — Observability Model & Metrics Plane Architecture on kind

---

## 1.1 Observability pillars — why metrics first

Observable systems ke teen traditional pillars:

```text
METRICS  — numeric time series, cheap to aggregate, cheap to retain,
           pre-aggregated by design ("system 200 OK hai?")
LOGS     — discrete events with payload, expensive to index,
           "exactly kya hua is specific request me?"
TRACES   — per-request causal path across services,
           "slow kis service/span me hua?"
```

Order matter kyun karta hai:

1. **Metrics first** — detection sabse sasti; trends, alerts, SLOs yahi banti hain.
2. **Logs second** — metrics batate hain *ki* problem hai; logs batate hain *kya* hua.
3. **Traces third** — distributed path pinpoint karne ke liye.

Bundles me socho:

```text
Golden signals → dashboard → alert → runbook → (Day 12+) SLI/SLO → error budget
                                     ↑
                            Day 11 yahi foundation banata hai
```

Day-11 ka contract: metrics plane green, alerts wired, evidence honest.

## 1.2 Golden signals, RED vs USE, saturation

**Four Golden Signals** (SRE canon):

| Signal | Question | Example series (verify names) |
|---|---|---|
| Latency | kitna late? | `<app>_request_duration_seconds` |
| Traffic | kitna load? | `<app>_requests_total` |
| Errors | kitna fail? | ratio of 5xx in `<app>_requests_total{status=~"5.."}` |
| Saturation | kitna full? | queue depth, memory/cpu headroom |

**RED** (service-facing) vs **USE** (resource-facing):

```text
RED = Rate, Errors, Duration     → services/APIs pe lagao
USE = Utilization, Saturation, Errors → resources (cpu/mem/disk/net/queue) pe lagao
```

Rule of thumb: **service ke liye RED, infra ke liye USE**. Golden signals dono ko cover karte hain — RED ka bada hissa golden signals hai; USE ka "Saturation" overlap karta hai. Galti ye nahi hoti ki log ek na use karein — galti ye hoti hai ki dono ek hi dashboard pe mix ho jayein bina label ke.

**Saturation taxonomy** (sabse zaroori + least used):

```text
utilization  — resource kitna used hai (avg %)     ← easy, often sufficient
saturation   — kaam-queue backlog / pending demand ← the one alerts should fire on
errors       — resource/request failures
headroom     — utilization ka inverse; capacity planning input
```

Memory pressure, CPU throttling, disk iowait, queue backlog — ye sab saturation signals hain. `container_cpu_cfs_throttled_periods_total` jaise counters (verify on docs) USE-analysis me aate hain.

## 1.3 Metric types — counter, gauge, histogram, summary

| Type | Behaviour | Naming | Query use |
|---|---|---|---|
| **Counter** | monotonically increasing; resets on restart | `_total` suffix | `rate()` / `increase()` |
| **Gauge** | up/down any direction | plain name | `avg_over_time` / `max_over_time` / direct |
| **Histogram** | cumulative buckets + `_sum` + `_count` | `_bucket`/`_sum`/`_count` families | `histogram_quantile()` (dashboards), bucket-ratio math (Day-12 SLI) |
| **Summary** | client-side quantiles (not aggregatable) | `_count`/`_sum` | avoid for aggregated alerts; Day-11 lab ignores |

Hard rules:

- **Counter resets** — Prometheus auto-handles via `rate()` (assumes resets between samples).
- **`_total` naming** — counters must end with `_total` convention; `rate(http_requests_total[5m])`.
- **Staleness** — target disappears → series gets staleness marker (~5 min stale); `absent()` queries are the alert tool for "metric vanished" (see 2.6).
- **Exemplars** — bounded-storage attachments (trace_id on observations) — *concept only here; full story Day-12/13*.
- **Summaries are client-side quantiles** — cannot be aggregated across instances; prefer histograms.

## 1.4 Day-11 ka scope: metrics only, no logs/traces

Day 11 ka kaam hai:

```text
collect Kubernetes + workload metrics
store them efficiently
query them with PromQL
evaluate recording/alerting rules
route alerts via Alertmanager
visualize per-cluster in Grafana
```

Day 11 ka kaam **nahi** hai:

```text
distributed tracing
log correlation
SLO burn-rate alerts
Grafana-as-code
Thanos/Mimir centralization
```

Forward pointers, one line each:

- Bucket-ratio SLO burn alerts = Day-12.
- Loki/Alloy/Tempo correlation = Day-13.
- TraceQL/metrics-generator/ruler/Watchdog-verify/multi-cluster memo = Day-14.

## 1.5 kube-prometheus-stack component map

`kube-prometheus-stack` is not one binary. It is a chart that typically brings:

| Component | Role | Day-11 stance |
|---|---|---|
| Prometheus Operator | manages Prometheus/Alertmanager/ServiceMonitor/PodMonitor/Rule CRDs | core control plane |
| Prometheus | scrape/store/query metrics | per-cluster, lean |
| Alertmanager | dedup/group/route/notify alerts | per-cluster, lean |
| Grafana | dashboards | per-cluster, port-forward only |
| kube-state-metrics | Kubernetes object → metrics | enable |
| node-exporter | node/host metrics inside kind node | enable, understand limits |
| cAdvisor/kubelet scrapes | container/node runtime metrics | enable via chart defaults |
| ServiceMonitor/PodMonitor CRDs | declarative scrape targets | use for app metrics later |

Exact subchart names/resources verify after install.

ASCII:

```text
kind cluster
┌──────────────────────────────────────────────┐
│                                              │
│  exporters / APIs                            │
│  kubelet ──┐                                 │
│  cAdvisor ─┤                                 │
│  node-exporter ─┤                            │
│  kube-state-metrics ─┤                       │
│                  │                           │
│                  ▼                           │
│          Prometheus                          │
│          (TSDB + PromQL)                     │
│                  │                           │
│          ┌───────┴────────┐                  │
│          ▼                ▼                  │
│     Recording Rules   Alerting Rules         │
│          │                │                  │
│          │                ▼                  │
│          │          Alertmanager             │
│          │                │                  │
│          ▼                ▼                  │
│        Grafana        Receivers              │
│                                              │
└──────────────────────────────────────────────┘
```

## 1.6 Three-cluster lean model

Day-11 decision:

```text
dev:   metrics plane installed, lean     (TSDB 2Gi, 30s scrape/eval)
stage: metrics plane installed manually, leaner  (TSDB 1Gi)
prod:  metrics plane installed manually, leanest (TSDB 1Gi)
```

External labels locked:

```yaml
# verify exact values path for chart version
prometheus:
  prometheusSpec:
    externalLabels:
      cluster: kind-dev
```

Similarly:

```text
kind-stage
kind-prod
```

Why set this on Day-11?

> Future dedup/central view bina `cluster` label ke ambiguous ho jata hai.  
> Same alertname in three clusters without label = “kaunsa cluster gira?”.

Central pane decision:

```text
3× per-cluster Grafana now.
Single pane later only if Thanos/Mimir-style architecture is deliberately introduced.
```

ASCII:

```text
dev cluster          stage cluster          prod cluster
┌────────────┐      ┌────────────┐        ┌────────────┐
│ Prometheus │      │ Prometheus │        │ Prometheus │
│ AL:kind-dev│      │ AL:kind-stage│      │ AL:kind-prod│
│ Alertmgr   │      │ Alertmgr   │        │ Alertmgr   │
│ Grafana    │      │ Grafana    │        │ Grafana    │
└────────────┘      └────────────┘        └────────────┘
      │                   │                     │
      └── port-forward ───┴── port-forward ─────┘
                 no host ports, no central pane yet
```

## 1.7 kind-specific scrape disables

kind me etcd/scheduler/controller-manager endpoints generally available nahi hote in the way kube-prometheus-stack expects.

Disable:

```yaml
# verify exact keys
kubeEtcd:
  enabled: false
kubeScheduler:
  enabled: false
kubeControllerManager:
  enabled: false
```

Keep:

```text
kubelet
cAdvisor
node-exporter
kube-state-metrics
```

Target health after install:

```bash
# conceptual; verify service names/namespace
kubectl port-forward -n <monitoring-ns> svc/<prometheus-service> <local-alt-port>:<prometheus-port>
# open targets page, check DOWN count
```

Honest expectation:

```text
Some targets may still be missing if components are not deployed in kind.
Day-11 goal: no known-NaN noise from disabled scrapes.
```

## 1.8 Values skeleton — conceptual, not gospel

Neche diya gaya skeleton reading ke liye hai.  
Lab me `helm show values` se exact keys verify karo.

```yaml
# Day-11 lean values skeleton — verify every key at lab time

fullnameOverride: "<optional-placeholder>"

kubeEtcd:
  enabled: false
kubeScheduler:
  enabled: false
kubeControllerManager:
  enabled: false

prometheus:
  prometheusSpec:
    replicas: 1
    externalLabels:
      cluster: "kind-dev"   # kind-stage / kind-prod for other clusters
    retention: "<verify-supported-retention-field>"
    retentionSize: "<verify-supported-retention-size-field>"
    resources:
      requests:
        cpu: 100m
        memory: 512Mi   # placeholder; verify actual need
      limits:
        memory: 1Gi     # placeholder; enforce lab cap carefully
    storageSpec:
      volumeClaimTemplate:
        spec:
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 2Gi  # dev; stage/prod 1Gi
    serviceMonitorSelectorNilUsesHelmValues: false
    # (or release-label the app ServiceMonitor instead; pick ONE and document)

alertmanager:
  alertmanagerSpec:
    replicas: 1
    resources:
      requests:
        cpu: 100m
        memory: 128Mi # placeholder
    storage:
      volumeClaimTemplate:
        spec:
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 1Gi # verify need; Alertmanager may not need large storage

grafana:
  enabled: true
  replicas: 1
  admin:
    user: "<placeholder-admin-user>"
    password: "<do-not-put-plaintext-secret-here>"
    existingSecret: "<placeholder-secret-name>"
    existingSecretKey: "<placeholder-key>"
  resources:
    requests:
      cpu: 100m
      memory: 128Mi # placeholder
  ingress:
    enabled: false
  service:
    type: ClusterIP
```

Rules:

- plaintext admin password in values = bad.
- existing secret pattern preferred; verify chart support/key names for the pinned chart version.
- no hostPort, no NodePort for Grafana.
- storage class in kind usually `local-path`; verify PVC binds.
- `serviceMonitorSelectorNilUsesHelmValues: false` → Prometheus matches ALL ServiceMonitors (simplest for lab); alternative = release-label app SMs; pick one, document it.

## 1.9 Install hygiene per environment

Dev:

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm show chart prometheus-community/kube-prometheus-stack --version <verified-chart-version>
helm install monitoring prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --create-namespace \
  --version <verified-chart-version> \
  --values <dev-values-file> \
  --wait
```

Stage/prod:

```text
same chart version
same values pattern
different externalLabels
different storage caps (1Gi)
manual helm action
explicit operator approval
```

Do not copy dev values blindly.  
At minimum change:

```text
cluster label
storage size
resource caps
alert routing expectations
```

Post-install verification (all three clusters):

```bash
kubectl get pods -n monitoring
kubectl get pvc -n monitoring
kubectl get servicemonitor -A
kubectl get prometheusrule -A  # CRD name verify
kubectl get alertmanager -n monitoring
```

Exact CRD names verify.

## Topic 1 — Key Takeaways

1. Day-11 is metrics plane only; logs/traces/SLOs are later.
2. Pillars order: metrics → logs → traces; metrics cheapest, alert-first.
3. Golden signals = latency/traffic/errors/saturation; RED for services, USE for resources; saturation is the one alerts should fire on.
4. Metric types drive query functions: counters → `rate()`, gauges → `*_over_time`; histograms → `histogram_quantile` (dashboards) / bucket-ratio (Day-12 SLI).
5. kube-prometheus-stack brings Operator, Prometheus, Alertmanager, Grafana, exporters.
6. kind requires disabling etcd/scheduler/controller-manager scrapes.
7. `cluster` external labels are set Day-11 for future dedup.
8. Central pane is not Day-11; 3× per-cluster Grafana is the decision.
9. No new host ports; port-forward only (Grafana :3000 clashes with GitLab).
10. Lean resources: single replicas, small TSDB caps, `<=100m` CPU requests where supported; **all three clusters installed Day-11 (manual helm for stage/prod — approval, not deferral)**.

## Topic 1 — Interview Questions

**Q1. kind pe kube-prometheus-stack install karne se pehle kya disable karna chahiye?**  
etcd, scheduler, controller-manager scrapes, kyunki kind me wo endpoints usually available nahi hote; warna Targets DOWN noise.

**Q2. External labels Day-11 me kyun set kare?**  
Future central/dedup view ke liye cluster identity chahiye; bina label ke alerts ambiguous hote hain.

**Q3. Day-11 me single pane Grafana kyun nahi banate?**  
Plan decision hai: 3× per-cluster Grafana; single pane Thanos/Mimir-style centralization ke baad, deliberately.

**Q4. Grafana ko host port pe kyun nahi expose karte?**  
Host port proliferation audit/network risk badhata hai; lab me port-forward preferred.

**Q5. kube-state-metrics aur node-exporter kind me kya dete hain?**  
kube-state-metrics Kubernetes object state; node-exporter kind node container ke andar node-level metrics; limits document karo.

**Q6. Golden signals aur RED/USE ka relation kya hai?**  
Golden signals = SRE-facing rollup (latency/traffic/errors/saturation); RED = service-level subset (rate/errors/duration), USE = resource-level (utilization/saturation/errors). Dashboard: services pe RED panels, nodes pe USE panels, dono me saturation as headroom watch.

**Q7. Counter aur gauge query functions alag kyun hain?**  
Counter monotonic hai — `rate()` resets handle karta hai; gauge bebas hai — `avg_over_time`/`max_over_time`/direct reading; galat function = misleading alert.

---

<a id="topic-2"></a>
# TOPIC 2 — Labels, Cardinality, PromQL, TSDB Internals, Recording & Alerting Rules

## 2.1 Prometheus data model: time series, labels, samples

Prometheus stores time series:

```text
metric_name{label="value", ...} -> [(timestamp, value), ...]
```

Important concepts:

| Concept | Meaning |
|---|---|
| metric name | coarse identity, e.g. `container_cpu_usage_seconds_total` |
| labels | dimensions: `namespace`, `pod`, `container`, `job`, `instance`, `cluster` |
| sample | timestamp + float value |
| series | unique label set for a metric |
| cardinality | number of active series; dangerous if unbounded |

Day-11 lab rule:

> Cardinality ko casually badhao mat.  
> Har new label dimension = more series = more memory/index pressure.

Metric names vary by exporter version.  
Verify actual metric names in your cluster before writing dashboards/alerts.

## 2.2 Cardinality math — the explosion worked example

Active series ≈ **product of distinct label values** per metric:

```text
http_requests_total{method, path, status, namespace, pod}
  methods: 4  ×  paths: unbounded (!)  ×  statuses: 8  ×  namespaces: 3  ×  pods: ~12
```

Raw-path instrumentation (`path="/orders/12345"`) = **unbounded growth per unique order ID**.
The same histogram then duplicates those series per bucket — 10× multiplier.
This is the #1 cardinality bug class for `python-order-service`, and the direct enemy of Day-11 TSDB caps.

Fixes (all deliberate, none magical):

```text
1. instrument `http.route` (template: /orders/{id}) — app change, Day-12
2. drop/replace bad labels at scrape: metric_relabel_configs / relabeling
3. sample_limit guardrail (below)
4. TSDB Stats visibility + re-measure
```

Budget intuition (lean lab): **≤ 10k active series per cluster** is comfortable; **≥ 100k** is where queries/compaction start hurting.

## 2.3 Cardinality controls: relabeling, metric_relabel_configs, sample_limit

### Relabeling pipeline (`relabel_configs`)

Applied to **targets before scrape** (k8s SD labels → target labels):

| Action | Meaning |
|---|---|
| `replace` | set/change a label (with regex capture) |
| `keep` | keep targets matching regex (rest dropped) |
| `drop` | drop targets matching regex |
| `keep/drop` on labels | filter which series/targets are kept |
| `hashmod` | shard targets for multi-replica scraping |
| `labelmap` | copy label set by regex (advanced) |

Canonical kind patterns:

```yaml
# rename __meta_kubernetes_pod_label_app -> job (conceptual)
- action: replace
  source_labels: [__meta_kubernetes_pod_label_app]
  target_label: job
# relabel pods to drop noise series at ingest:
metric_relabel_configs:
  - action: drop
    source_labels: [path]
    regex: '/orders/[0-9]+'   # emergency patch; real fix = route templates
```

### `metric_relabel_configs`

Applied **after scrape, per series** — last-mile filter (drop noisy series, hashmod shard).
Use for cardinality emergencies; prefer fixing instrumentation for permanent cures.

### `sample_limit`

```yaml
# per-scrape cap; exceeding targets get dropped (scrape fails loudly, not silently)
sample_limit: 5000
```

Lab rule: set `sample_limit` on the app ServiceMonitor in Day 12 drill end — after observing explosion, after fix, as guardrail. Alert on `prometheus_target_scrapes_sample_limit_exceeded_total > 0` if available (verify on docs).

### TSDB Stats

`/tsdb-status` (Prometheus UI) → top series/labels by cardinality.  
Use in drill: inject bad label → screenshot top offenders → apply drop → re-open → series count down.

## 2.4 TSDB internals: head, WAL, blocks, compaction

Prometheus TSDB ka mental model:

```text
scrape sample
   │
   ▼
Head block (in-memory; latest ~2h)
   │
   ├── WAL (crash recovery, replay on restart)
   │
   ▼
Periodic compaction
   │
   ▼
Persistent blocks on disk (immutable 2h+ chunks)
   ├── chunks
   ├── index
   ├── meta
   │
   ▼
Retention / deletion
   ├── retention time (e.g., 48h dev)
   ├── retentionSize (2Gi dev / 1Gi stage+prod)
   └── tombstones for deleted series ranges
```

Read path:

```text
PromQL ──► head + blocks ──► index lookup ──► chunk decompress ──► result
```

Operational implications:

| TSDB behavior | Day-11 consequence |
|---|---|
| head in memory | RAM cap matters |
| WAL on disk | storage sizing matters |
| blocks compacted | old data becomes immutable chunks |
| retention deletes blocks | short lab retention is okay; time AND size caps both work |
| tombstones | deletions don't instantly shrink everything |
| index | high cardinality hurts memory and query speed |

Do not treat Prometheus as unlimited historical store.  
Lab me retention short, storage capped.

## 2.5 PromQL: instant vector, range vector, selectors

PromQL ke do basic vector types:

| Type | Syntax | Meaning |
|---|---|---|
| instant vector | `up` | latest sample per series |
| range vector | `up[5m]` | samples over time window |

Selectors:

```promql
up{job="<job-placeholder>"}
container_cpu_usage_seconds_total{namespace="dev"}
kube_deployment_status_replicas_available{namespace="<ns-placeholder>"}
```

Label matchers:

```promql
{namespace=~"dev|stage|prod"}
{cluster="kind-dev"}
{pod!~"kube-.*"}
```

Aggregation:

```promql
sum(rate(container_cpu_usage_seconds_total{namespace="dev"}[5m])) by (pod)
```

Functions:

```promql
rate(<counter>[5m])
increase(<counter>[1h])
avg_over_time(<gauge>[5m])
max_over_time(<gauge>[5m])
```

Honest note:

- `rate()` counters pe use hota hai.
- gauges ke liye `avg_over_time`, `max_over_time`, etc.
- metric type verify karo; galat function = galat alert.

## 2.6 PromQL power-tools — Day-11 cheat table

| Tool | Syntax | Use |
|---|---|---|
| Subquery | `max_over_time(rate(m[5m])[1h:1m])` | range-over-expression; SLO windows |
| Offset | `up offset 1h` | compare vs past |
| @ modifier | `up @ 1735689600` | pin query to timestamp |
| predict_linear | `predict_linear(disk_available[6h], 4*3600)` | disk full ETA |
| label_replace | `label_replace(up, "env", "$1", "cluster", "(.*)")` | normalize labels |
| avg/max_over_time | `max_over_time(metric[1h])` | extremes over window |
| absent | `absent(up{job="..."}) == 1` | metric vanished alert (pairs with staleness) |
| topk | `topk(5, expr)` | top offenders |
| Vector matching | `rate(a[5m]) / on(pod) rate(b[5m])` | binary ops across series |
| on() / ignoring() | `metric1 * on(ns, pod) group_left(team) metric2` | join semantics (many→1) |
| group_left / group_right | one-to-many joins | enrichment with metadata series |
| histogram_quantile | `histogram_quantile(0.99, sum(rate(b[5m])) by (le))` | percentile estimate — dashboards only |

`absence of target` story (classic kind trap):

```promql
# alert when scrape completely absent (not just 0/1)
alert: TargetAbsent
expr: absent(up{job="<app-job-placeholder>", cluster="kind-dev"})
for: 10m
```

Subqueries are powerful but expensive — re-evaluated per outer step; use sparingly (dashboard/alert windows, not wide ranges). `offset`/`@` make regression comparisons readable. `predict_linear` needs enough points and a roughly linear trend — do not use for bursty saturation.

## 2.7 Kubernetes metrics examples — verify names

Common metric families, but exact names/labels depend on exporter versions:

```promql
up

container_cpu_usage_seconds_total
container_memory_working_set_bytes

kube_pod_container_status_waiting_reason
kube_pod_container_status_restarts_total

kube_deployment_status_replicas_available
kube_deployment_spec_replicas

kube_node_status_condition
```

Example: deployment unavailable replicas:

```promql
kube_deployment_spec_replicas{namespace="dev"}
  -
kube_deployment_status_replicas_available{namespace="dev"}
```

Example: pod restart spike:

```promql
increase(kube_pod_container_status_restarts_total{namespace="dev"}[15m]) > 0
```

Verify metric existence before alerting.

## 2.8 Histograms: classic vs native

Prometheus 3.x line me native histograms stable hain, but lab default classic rahega unless deliberately changed.

### Classic histogram

Metric family:

```text
<name>_bucket
<name>_sum
<name>_count
```

Example conceptual:

```promql
histogram_quantile(
  0.99,
  sum(rate(<app>_request_duration_seconds_bucket[5m])) by (le)
)
```

Classic histogram caveats:

- bucket boundaries fixed at instrumentation time — **SLI boundary must exist as a bucket** (Day-12: fixtures use `[0.05, 0.1, 0.2, 0.3, 0.5, 1, 2, 5]`)
- high cardinality if many labels (route templates fix this)
- quantile approximation depends on buckets
- `le` label crucial

### Native histogram

Native histograms use exponential buckets and different query functions.  
Exact syntax/features verify on Prometheus docs.

Day-11 stance:

```text
classic default in lab.
native awareness only.
do not rewrite app instrumentation Day-11.
```

Forward pointer:

> Bucket-ratio good/total SLO SLI = Day-12, not p95-only thinking.

## 2.9 Recording rules: precompute expensive expressions

Recording rule = PromQL expression ko naya time series bana ke store karna.

Use cases:

- repeated expensive queries
- dashboard simplification
- alert stability
- aggregation layer

Conceptual rule file:

```yaml
# verify exact PrometheusRule CRD schema for installed Operator
groups:
  - name: day11-recording
    interval: 30s
    rules:
      - record: service:http_requests:rate5m
        expr: |
          sum(rate(container_cpu_usage_seconds_total[5m])) by (job)

      - record: namespace:memory_working_set_bytes:max5m
        expr: |
          max_over_time(container_memory_working_set_bytes[5m])
```

Naming convention (locked in plan):

```text
level:metric:operations
```

Examples:

```text
service:http_requests:rate5m
namespace:container_memory_working_set_bytes:max5m
job:container_cpu_usage_seconds_total:rate5m
```

(Convention in practice: **level** = aggregation level, **metric** = slim metric family, **operations** = function+window. Keep metric part short; units usually dropped.)

Pitfalls:

- recording rules increase cardinality if labels are broad
- bad aggregation can hide per-pod detail
- rule evaluation lag affects alerts
- verify `interval` and evaluation timeouts

## 2.10 Alerting rules: thresholds, `for`, labels, annotations

Alerting rule = PromQL expression jo active alert banata hai.

Conceptual:

```yaml
groups:
  - name: day11-alerting
    rules:
      - alert: Day11TargetDownExample
        expr: up{cluster="kind-dev"} == 0
        for: 5m
        labels:
          severity: warning
          team: platform
        annotations:
          summary: "Target down in cluster {{ $labels.cluster }}"
          description: "{{ $labels.job }}/{{ $labels.instance }} has been down for 5m."
          runbook_url: "https://<runbook-host-placeholder>/day11-targetdown"
```

Important (this is the part the original draft under-covered — the distinction matters):

| Field | Behaviour |
|---|---|
| `for` | pending period; alert stays **pending**, fires only after duration held |
| `pending` vs `firing` | pending = condition true but `for` unmet (invisible to AM); firing = `for` met, AM routes |
| `keep_firing_for` | extend firing after condition clears (useful for flapping/majority-vote alerts) |
| `ALERTS` metric | in-process gauge (`ALERTS{alertstate="firing"}`) — drive dashboards/meta-monitoring off it |
| annotations | human context; **never secrets**; `runbook_url` = where to act; Go templating `{{ $labels.* }}` works |
| labels | routing/inhibition keys — `severity`, `team`, `cluster` |

Hard prohibition (plan-locked, Day-12 critical):

> **Burn-rate / SLO alerts MUST NOT carry `for:`** — Workbook deliberately omits duration clauses there; the short window in the burn-rate pair does the debouncing job. A `for: 10m` on a 5m-short-window burn alert doubles detection time and silently breaks the math validated by `promtool test rules`.

Cause-based alerts (`up == 0`) want `for:`. Symptom-based SLO burn alerts don't.

Example deployment drift alert:

```yaml
- alert: Day11DeploymentNotAvailableExample
  expr: |
    kube_deployment_spec_replicas{namespace="dev"}
      -
    kube_deployment_status_replicas_available{namespace="dev"}
      > 0
  for: 10m
  labels:
    severity: warning
  annotations:
    summary: "Deployment replicas unavailable in {{ $labels.namespace }}"
```

Verify metric names.

## 2.11 `promtool` for rule hygiene

`promtool` ships inside Prometheus binary/image.

Conceptual checks:

```bash
# exec into Prometheus pod or use pinned image; verify binary path
promtool check config <prometheus-config>
promtool check rules <rules-file>
promtool test rules <test-file>
```

`promtool test rules` — the underrated one:

```yaml
# conceptual fixture (Day-12 will use this against burn-rate math)
rule_files:
  - day11-rules.yml
evaluation_interval: 1m
tests:
  - interval: 1m
    input_series:
      - series: 'up{job="<svc>", cluster="kind-dev"}'
        values: '0 0 0 0 0'
    alert_rule_test:
      - eval_time: 5m
        alertname: Day11TargetDownExample
        exp_alerts:
          - exp_labels:
              severity: warning
```

Day-11 floor: `promtool check rules` must pass before applying rules (lab step).  
`promtool test rules` yahan concept introduce hai; Day-12 me burn-rate fixtures ke liye full hands-on.

## Topic 2 — Key Takeaways

1. Prometheus stores labeled time series; cardinality is the enemy — it comes from label combinations, not from a single metric.
2. Cardinality math = product of distinct label values; raw paths = unbounded.
3. Relabel (`replace/keep/drop/hashmod`) for targets, `metric_relabel_configs` for series, `sample_limit` as guardrail, TSDB Stats for diagnosis.
4. TSDB = head + WAL + compacted blocks + retention/tombstones.
5. PromQL instant vs range vectors are core; `rate()` for counters, `*_over_time` for gauges.
6. Day-11 power-tools: subqueries, `offset`/`@`, `predict_linear`, `label_replace`, `absent()`, `topk`, vector matching — know them; dashboards/SLOs (Day-12) lean on them.
7. Classic histograms remain lab default; native histograms are stable but not required Day-11; SLI boundary must be a bucket (Day-12).
8. Recording rules precompute expensive queries but can add cardinality — name them `level:metric:operations`.
9. Alerting rules need `for` **only for cause-based alerts**; SLO/burn alerts must NOT carry `for:`.
10. `promtool check rules` before apply; `promtool test rules` concept introduced (Day-12 hands-on).

## Topic 2 — Interview Questions

**Q1. Prometheus head block kya hai?**  
In-memory latest data; WAL ke saath crash recovery; compaction ke baad disk blocks banta hai.

**Q2. High cardinality kyun dangerous hai?**  
Zyada unique label sets = zyada series = memory/index/query pressure; raw-path example product rule se explode hota hai.

**Q3. `rate()` aur `avg_over_time()` mein difference?**  
`rate()` counter derivative ke liye; `avg_over_time()` gauge/window average ke liye.

**Q4. Recording rule kab use karoge?**  
Jab same expensive query baar baar dashboard/alert me use ho, ya aggregation layer chahiye.

**Q5. Classic histogram ka limitation?**  
Buckets fixed; quantile approximation bucket-dependent; SLO boundary missing bucket = bad query; high label cardinality can hurt.

**Q6. `absent()` kab use karte hain?**  
Jab series completely vanish ho jaye (target unparseable/absent) — staleness ke saath; `up == 0` sirf "scrape returned down" pakadta hai.

**Q7. Burn-rate alert pe `for:` kyun nahi lagate?**  
Short window khud debouncer hai; `for:` double detection time; Workbook explicitly omit karta hai; `promtool test rules` fixtures math verify karte hain.

**Q8. Vector matching me `on()` vs `ignoring()`?**  
`on()` = sirf listed labels match; `ignoring()` = listed labels ignore; join (`group_left/group_right`) jab one-to-many relation ho (e.g., metadata series → metrics).

---

<a id="topic-3"></a>
# TOPIC 3 — Alertmanager 0.27+, Multi-Cluster Labels, Meta-Monitoring

## 3.1 Alertmanager kya hai, kya nahi

Alertmanager:

```text
dedup
group
route
inhibit
silence
notify
```

Alertmanager **nahi**:

```text
metric store
PromQL engine
long-term history
dashboarding plane
```

Flow:

```text
Prometheus alert rule fires
   │
   ▼
Alertmanager receives alert
   │
   ├── group by alertname/cluster/namespace
   ├── deduplicate repeat alerts
   ├── route by matchers
   ├── inhibit lower severity if higher exists
   ├── mute during time_interval
   ▼
Receiver (webhook/email/pager placeholder)
```

## 3.2 Alertmanager 0.27+: `matchers` parser

Alertmanager `>=0.27` me modern `matchers` syntax use karo.  
Legacy `match` / `match_re` note only; naye config me pattern mat banao.

Conceptual route:

```yaml
# verify exact Alertmanager 0.27+ schema
route:
  receiver: default
  group_by: ["alertname", "cluster", "namespace"]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  matchers:
    - severity =~ "warning|critical"
  routes:
    - receiver: platform-warning
      matchers:
        - severity = "warning"
        - cluster = "kind-dev"
    - receiver: prod-critical
      matchers:
        - severity = "critical"
        - cluster = "kind-prod"

receivers:
  - name: default
  - name: platform-warning
  - name: prod-critical
```

Exact matcher string syntax verify.  
Do not mix legacy `match` and modern `matchers` casually — 0.27+ has a new matcher parser; older examples in blogs/docs will mislead (legacy still read for backwards compat — verify on docs).

`matchers` vs legacy, quick table:

| Legacy (note only) | Modern (use this) |
|---|---|
| `match: {severity: "critical"}` | `matchers: [severity = "critical"]` |
| `match_re: {severity: "warning\|critical"}` | `matchers: [severity =~ "warning\|critical"]` |
| `match_re` negated: `severity!~` | `matchers: [severity != "critical"]` / `severity !~ "..."` |

For maintenance windows, pair `matchers` with the modern `time_intervals` (next section) — and know the difference between **mute** and **silence**.

## 3.3 `time_intervals` and `mute_time_intervals`

Maintenance windows modern tarike se:

```yaml
# verify exact schema on docs
time_intervals:
  - name: dev-maintenance-window
    time_intervals:
      - weekdays: ['saturday', 'sunday']   # YAML list of lowercase day names
        times:
          - start_time: '02:00'
            end_time: '04:00'              # interval must NOT cross midnight

mute_time_intervals:
  - name: dev-maintenance-window
    time_intervals: ["dev-maintenance-window"]
```

Route me mute attach karo:

```yaml
routes:
  - receiver: platform-warning
    matchers:
      - cluster = "kind-dev"
    mute_time_intervals:
      - dev-maintenance-window
```

Honest use:

- dev experiments pe noise mute kar sakte ho
- prod maintenance mute documented hona chahiye
- mute = alert suppressed, not resolved — matlab notifications nahi jati, alert state Firing rahta hai
- NOTE: fields/names case-insensitive nahi hote strictly; weekday names lowercase; verify on docs

## 3.4 Inhibition rules

Inhibition lower-severity alerts ko suppress karta hai jab higher-severity active ho.

Conceptual:

```yaml
inhibit_rules:
  - source_matchers:
      - severity = "critical"
    target_matchers:
      - severity = "warning"
    equal: ["alertname", "cluster", "namespace"]
```

Meaning:

```text
Agar same alertname/cluster/namespace pe critical hai, warning notify mat karo.
```

Pitfall:

- `equal` labels galat ho to unrelated alerts suppress ho sakte hain
- inhibition debugging tricky hai
- `amtool` config check use karo
- `source_matchers` / `target_matchers` = modern keys (0.27+); legacy `source_match`/`target_match` note only

## 3.5 Silences and `amtool`

Silence = operational suppression with expiry.

Conceptual:

```bash
amtool silence add alertname=Day11TargetDownExample cluster=kind-dev --duration=1h --comment="lab maintenance"
amtool silence ls
amtool silence expire <silence-id-placeholder>
```

Verify exact `amtool` flags.

Rules:

- silence me secret/context sensitive data mat daalo
- expiry mandatory
- prod silence = incident record
- dev silence = lab hygiene, still ticketed if shared

## 3.6 Watchdog / meta-monitoring — "who watches Prometheus?"

Agar Prometheus khud mar jaye, toh kabhi pata nahi chalega ("silence = success" illusion).

Three layers:

```text
1. Always-firing Watchdog alert — kube-prometheus-stack ships "Watchdog" by default
   (verify on install; if missing, add one). Its job: fire ALWAYS.
   External dead-man's switch (or manual eyeball in lab) proves "pipeline alive".

2. up == 0 alerts — targets gone silent. Standard TargetDown rule (Day-11 drill).

3. Scrape-failure / rule-failure alerts — Prometheus self-metrics:
   - prometheus_rule_evaluation_failures_total
   - prometheus_target_sync_length_seconds / scrape failures
   - prometheus_tsdb_head_series (cardinality visibility)
   - ALERTS{alertstate="firing"} vs pending
   (verify exact metric names on installed version)
```

Meta-monitoring principle:

> Watchdog kabhi "resolved" nahi hota — agar kabhi nahi aata, pipeline dead hai.  
> Yeh synthetic isliye zaroori hai kyunki natural silence differentiate nahi hota success vs blindness se.

Lab: Targets page + AM UI me Watchdog firing confirm karo (evidence).

## 3.7 Multi-cluster labels and central view

Day-11 external labels:

```text
cluster=kind-dev
cluster=kind-stage
cluster=kind-prod
```

Ye labels alerts me propagate hote hain.

Future central dedup ke liye prerequisite:

```text
same alertname + same cluster label = identity
```

Current decision:

```text
3× per-cluster Alertmanager + Grafana.
No central Alertmanager.
No Thanos/Mimir.
No global silence plane.
```

Single pane later = deliberate architecture change, not Day-11 default.

Loki pairing forward pointer:

> Day-13 Loki `>=18` `monitoring.multiCluster.clusterName` ko isi `cluster` label family se align karo; mention only.

## 3.8 Operational evidence model

Day-11 evidence should be command-output snippets with placeholders, not secrets.

Checks:

```bash
# verify service names/namespace
kubectl port-forward -n monitoring svc/<prometheus-service> <local-alt-port>:<prometheus-port>
kubectl port-forward -n monitoring svc/<alertmanager-service> <local-alt-port>:<alertmanager-port>
kubectl port-forward -n monitoring svc/<grafana-service> <local-alt-port>:<grafana-port>
```

Prometheus:

```text
targets healthy?
rule evaluation errors?
TSDB storage usage?
scrape duration reasonable?
Watchdog firing?
```

Alertmanager:

```text
config valid?
routes matching expected alerts?
silences expiring?
receiver test safe?
```

Grafana:

```text
datasource points to local Prometheus?
dashboards load?
no admin password printed?
```

Validation commands:

```bash
promtool check rules <rules-file>
amtool check-config <alertmanager-config>
```

Verify binary paths.

## 3.9 GitLab CE / CI boundary

Day-11 metrics plane cluster ke andar hai.

GitLab CE can:

- store deploy repo manifests
- run CI jobs
- show pipeline artifacts

GitLab CE does not:

- natively manage Prometheus
- natively manage Alertmanager
- provide runtime SLO dashboard assumed

CI may later query metrics endpoints for canary evidence, but Day-11 does not build that gate.

## 3.10 Forward pointers — one line each

- Day-12: Grafana-as-code, app instrumentation, SLOs with bucket-ratio good/total, burn alerts without naive `for:` misuse.
- Day-13: Loki 3.x monolithic + Alloy + Tempo 3.x + correlation drill; `clusterName` alignment with Day-11 labels.
- Day-14: TraceQL deep, metrics-generator verification, ruler (log alerts → this same Alertmanager — single routing plane extended to logs), Watchdog verification, multi-cluster memo.

Known exclusions (by decision, not by accident): Pyroscope/continuous profiling, OnCall/PagerDuty, tail-sampling hands-on, Thanos/Mimir hands-on, Beyla/OBI.

## Topic 3 — Key Takeaways

1. Alertmanager routes/dedups/groups/inhibits/silences; it is not a metric store.
2. Alertmanager `>=0.27` uses modern `matchers`; legacy `match`/`match_re` note only.
3. `time_intervals` / `mute_time_intervals` are the maintenance-window pattern (weekdays = YAML lowercase list; no midnight-crossing).
4. Inhibition must use precise `equal` labels; `source_matchers`/`target_matchers` are the modern keys.
5. Silences need expiry and comment discipline.
6. **Watchdog** (KPS default) + `up == 0` + scrape-failure rules = meta-monitoring; confirm it fires.
7. `cluster` external labels are Day-11 prerequisite for future central views.
8. Day-11 stays 3× per-cluster; no Thanos/Mimir/single pane.
9. `promtool` / `amtool` validate rules/config before trust.
10. Burn-rate/SLO alerts MUST NOT carry `for:` (short window does the job) — Day-12 will wire that math.

## Topic 3 — Interview Questions

**Q1. Alertmanager ka role kya hai Prometheus se alag?**  
Prometheus alerts generate karta hai; Alertmanager dedup/group/route/inhibit/silence/notify karta hai.

**Q2. `matchers` aur legacy `match`/`match_re` mein kya karna chahiye?**  
0.27+ me modern `matchers` use karo; legacy ko sirf note karo, naye config pattern mat banao.

**Q3. Mute time interval aur silence mein difference?**  
Mute time interval config-driven recurring suppression hai; silence ad-hoc operational suppression with expiry.

**Q4. Inhibition rule kyun dangerous ho sakta hai?**  
Galat `equal` labels unrelated alerts suppress kar sakte hain.

**Q5. Day-11 me central Alertmanager kyun nahi?**  
Plan decision: per-cluster lean; central dedup/single pane future deliberate architecture, not default.

**Q6. Prometheus khud mar jata hai toh alert kaun bhejta hai?**  
Watchdog always-firing (KPS default) + external eyeball/dead-man's switch; plus `up == 0` and self-metrics (`prometheus_rule_evaluation_failures_total`) for partial blindness.

---

<a id="topic-4"></a>
# TOPIC 4 — Theory Slots (Pushgateway, Blackbox, Prometheus 3.x, On-call Hygiene)

*Short, honest, theory-only — no lab installs in this topic except the optional blackbox stretch.*

## 4.1 Pushgateway — when (rarely)

```text
Pushgateway = short-lived/batch jobs ke liye metrics push karna.
Long-running services ke liye ANTI-PATTERN hai:
  - batch never exits → stale metrics linger (no natural reset)
  - no per-instance series; loses target identity (instance label lost)
  - masks target-down reality (series stays up after job died)
```

Use only: cron/batch/one-off jobs jo scrape-window se bahar hote hain.  
Lab me: **not used** — python-order-service is a long-running service; Prometheus scrapes it directly.

## 4.2 Blackbox exporter — outside-in probes

```text
Prometheus `up`        = "did the scrape work?"     (inside-out)
Blackbox probe_success = "can a client reach it?"   (outside-in, synthetic)
```

Same chain as ZAP/smoke: blackbox = synthetic probing (HTTP 2xx, TLS expiry, DNS/TCP).  
Optional Day-11 stretch install (one small deployment, one ServiceMonitor) against dev smoke URL (`<dev-smoke-url-placeholder>`) — verify exporter version at lab time; skip if host pressure.

## 4.3 Prometheus 3.x awareness (lab stays 2.x-compatible)

| Feature | Status (2026) | Lab stance |
|---|---|---|
| Native histograms | stable in 3.x | classic default; awareness only |
| OTLP receiver | built-in (no collector needed for OTLP push) | not used Day-11 |
| Remote-write 2.0 | current spec | Day-13 Tempo metrics-generator → RW receiver uses it |
| UTF-8 metric names | allowed (`http.server.requests` style) | naming stays classic; no migration |
| Agent mode | `--agent` (remote-write-only, no local TSDB) | not used; mention for edge collection |
| UTF-8 escaping / flags | verify on docs | — |

Verify installed version + feature defaults at lab time; do not blend 2.x muscle memory with 3.x defaults blindly.

## 4.4 Alert fatigue, symptom vs cause, on-call hygiene

- **Signal vs noise budget** — agar alert fire hota hai aur koi act nahi karta, alert delete ya route fix karo; paging is expensive (even in-lab: shared attention budget).
- **Symptom-based** ("users can't check out", "error ratio high") > **cause-based** ("pod restarted") — causes are dashboards; symptoms are alerts.
- **On-call hygiene:** runbook per alert (`runbook_url`), silence discipline (expiry + comment), postmortem of every false-positive (tune or delete the rule — never silence-forever), alert annotation = human next-step (not raw PromQL).
- **Error budget framing (Day-12):** SLO breach → burn alert → action = revert/mitigate first, root-cause later.

## Topic 4 — Key Takeaways

1. Pushgateway = batch-only; long-running services → direct scrape, always.
2. Blackbox = outside-in synthetic; complements (not replaces) `up`.
3. Prometheus 3.x: native histograms/OTLP/RW2.0/UTF-8/agent exist; lab stays classic-compatible.
4. Alerts = symptoms; causes = dashboards; fatigue kills more labs than bad queries.
5. Known exclusions: Pyroscope, OnCall, tail-sampling, Thanos hands-on — by decision.

---

<a id="gotchas"></a>
# Top 5 Interview Gotchas for Day 11

| # | Gotcha | Wrong assumption | Correct answer |
|---|---|---|---|
| 1 | kind etcd/scheduler trap | “kube-prometheus-stack defaults will work everywhere” | kind me etcd/scheduler/controller-manager endpoints missing ho sakte hain; disable scrapes |
| 2 | cardinality trap | “zyada labels = better debugging” | unbounded labels explode TSDB memory/index; cardinality math = product of label values; `sample_limit` + route templates fix |
| 3 | histogram/p95 trap | “p95 always = SLI” | Day-12 SLO uses bucket-ratio good/total; Day-11 only introduces histogram mechanics |
| 4 | Alertmanager legacy syntax trap | “`match_re` is fine for new configs” | Alertmanager `>=0.27` modern `matchers` parser; legacy note only, verify docs; `time_intervals` for maintenance windows |
| 5 | central pane trap | “3 clusters = immediately Thanos/single Grafana” | Day-11 decision is 3× per-cluster; central view later, with `cluster` labels as prerequisite; Watchdog needed to even know pipelines live |

---

<a id="lab-pointer"></a>
# Lab Pointer

> Ye lab pointer hai, full lab nahi.  
> Execution `lab/day-11/Day-11-Lab.md` me capture karo.  
> Reading ≠ execution evidence.

## Lab objective (plan-locked)

**Install lean metrics plane on ALL THREE clusters (dev/stage/prod)** — stage/prod helm-manual = explicit operator approval (not deferral, not "walkthrough only").

## Lab constraints

- all three clusters get the stack (dev live verified first; stage/prod same-day manual install)
- no new host ports
- no secrets printed
- no Loki/Tempo/Alloy
- Falco/Kubescape untouched
- verify chart values at lab time

## Lab checklist

1. Preflight ×3:
   - `free -g`
   - `df -h`
   - `kubectl config use-context <context-placeholder>` (×3 contexts)
   - verify kind node version
   - verify Helm/kind CLI versions
   - dev smoke `<dev-smoke-url-placeholder>` reachable

2. Chart verification:
   - add `prometheus-community` repo
   - `helm show chart`
   - `helm show values`
   - record chart/appVersion, not guessed values

3. Install dev metrics plane:
   - disable etcd/scheduler/controller-manager scrapes
   - set `externalLabels.cluster=kind-dev`
   - TSDB storage `2Gi`
   - single replicas
   - CPU requests `<=100m`
   - Grafana via existing-secret pattern, no plaintext password

4. Verify (dev):
   - pods Running
   - PVCs Bound
   - Prometheus targets no known disabled-scrape noise
   - Alertmanager config valid
   - Grafana reachable via port-forward placeholder
   - **Watchdog firing**
   - admin password not printed

5. PromQL smoke:
   - query `up`
   - query container CPU/memory
   - query kube-state-metrics deployment availability
   - verify metric names exist

6. Rules:
   - add one recording rule (`service:http_requests:rate5m`-style)
   - add one alerting rule
   - run `promtool check rules`
   - apply via PrometheusRule CRD placeholder
   - verify rule evaluation page

7. Alertmanager:
   - validate config with `amtool check-config`
   - demonstrate route matcher using `cluster=kind-dev`
   - create expiring silence placeholder (UI **and** `amtool silence add`)
   - do not configure real receiver secrets

8. Stage/prod installs (same day):
   - same chart version
   - `cluster=kind-stage` / `kind-prod`
   - TSDB `1Gi`
   - manual helm install with approval notes
   - verify targets + port-forward quickly

9. Evidence (all 3 clusters):
   - commands
   - sanitized outputs
   - chart versions
   - target health summary
   - rule check result
   - decisions/holds

10. Hold decision:
   - all three stay on (lean)
   - stage/prod hardening (retention, auth, network policy) = follow-up
   - no logs/traces yet (Day-13)

---

<a id="commute"></a>
# 🎧 Commute Tip + Closing Mental Model

Commute pe ye frame pakdo:

```text
Day 1–8: build/scan/deploy evidence
Day 9: runtime security watch
Day 10: GitOps actor change
Day 11: metrics plane so runtime behavior becomes queryable
```

Agar koi bole:

> “Prometheus bas dashboard ke liye hai.”

Tum bolo:

> “Nahi. Prometheus TSDB + PromQL + rules = operational memory.  
> Alertmanager us memory se derived alerts ko route karta hai (modern matchers).  
> kind pe defaults blind trust mat karo; etcd/scheduler scrapes disable karo.  
> Central pane se pehle `cluster` external labels chahiye, warna multi-cluster dedup ambiguous hai.  
> Watchdog ke bina pipeline-dead silence success jaisi dikhti hai.”

Agar koi bole:

> “SLO p95 pe bana lo.”

Tum bolo:

> “Day-11 sirf metrics plane hai.  
> Day-12 me bucket-ratio good/total SLI aur burn alerts aayenge (no `for:` on SLO alerts).  
> p95-only thinking Day-12 ka topic nahi banega.”

---

## Closing Mental Model

> **Day 11 gives the three kind clusters a lean, honest metrics memory: Prometheus scrapes what kind can actually expose, PromQL queries it, rules derive alerts, Alertmanager routes them with modern matchers, and `cluster` labels keep the three environments distinguishable before any central-pane fantasy begins.**

---

## Final Honesty Note

Day-11 reading complete hone ka matlab Day-11 lab complete nahi.  
Lab host pe execute karo — teeno clusters — chart values verify karo, targets check karo, rules `promtool` se validate karo, Alertmanager config `amtool` se check karo, Watchdog firing confirm karo, aur evidence me placeholders rakho — real hostnames, IPs, tokens, passwords, kubeconfigs kabhi commit mat karo.
