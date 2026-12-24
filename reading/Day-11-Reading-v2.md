# 🎧 DevSecOps Deep-Dive Study Guide — DAY 11
### Observability Series Kickoff • Metrics Plane: kube-prometheus-stack + PromQL + TSDB Internals + Alertmanager 0.27+ + Rules • 3 kind Clusters (dev/stage/prod), Lean per-Env

> **Assumed done (Days 1-10, referenced by NAME only — content NOT re-explained):** Day 2 (apps/tests/artifacts), Day 3 (central templates v1.3.0, thin consumers), Day 4 (Gitleaks/SonarQube gates), Day 5 (Kaniko, Trivy digest scan, Kubescape CLI gate), Day 6 (Vault server mode, `id_tokens`→Vault JWT, TokenRequest kubeconfigs), Day 7 (Build Once/Promote Anywhere — digest `sha256:…` handoff, dev auto → stage/prod manual), Day 8 (ZAP digest-tied DAST, NodePorts 31081/31082/31083), Day 9 (Falco modern-eBPF, Kubescape Operator vs CLI, admission disabled/Ignore), Day 10 (Phase 2 pull — ArgoCD, digest bump in deploy-repo = promotion, selfHeal revert demo).

> **Day-11 goal in one line:** Metrics plane teeno kind clusters (dev/stage/prod) pe **lean per-env** install karo — kube-prometheus-stack (Prometheus 3.x line + Alertmanager 0.27+ + Grafana) — aur uski foundation samjho (TSDB internals, PromQL, rules) jo Day-12→14 series (SLOs, logs/traces, TraceQL) ka base hai. **Aaj sirf Prometheus + Alertmanager + Grafana install hota hai — Loki/Tempo nahi (Day 13).**

> **Pins / verification status (write-time: 2026-12-25 — VERIFY AT LAB TIME):**
> - **kube-prometheus-stack:** chart **prometheus-community** repo se (`https://prometheus-community.github.io/helm-charts`). Chart/app version numbers = write-time pins from the FINAL plan appendix (R1-R3) — **lab time pe live re-verify karo: `helm show chart prometheus-community/kube-prometheus-stack`** — ArtifactHub cached pages stale ho sakte hain (Day-10 warning yaad hai).
> - **Prometheus:** 3.x line current (native histograms stable; **classic histograms still default in the lab** — Day-12 SLI decision isi pe tiki hai)
> - **Alertmanager:** **≥ 0.27** — new matchers parser; legacy `match`/`match_re` = note only; `time_intervals` / `mute_time_intervals` = modern knobs
> - **promtool + amtool:** Prometheus/Alertmanager binaries ke andar hi ship hote hain (image chart se pinned — alag se install nahi karna)
> - **Exemplars:** Operator-side `prometheusSpec.enableFeatures: [exemplar-storage]` (raw CLI flag in values NAHI hai) — **Day-12/13 topic, aaj mention-only**
> - **kind node:** `kindest/node:v1.31.4` (verify at lab); **helm/kind CLI versions float nahi karte — locally installed version verify karo, no floating install**
> - **external_labels (LOCKED decision, Day-11 pe hi set):** `cluster: kind-dev` / `kind-stage` / `kind-prod` — har future dedup/central-view ka prerequisite; retrofit painful hai

> **Chart-repo facts (R3-verified — dono repos ka naam aaj EK baar; Day-11 sirf kube-prometheus-stack install karta hai):**

| Chart | Repo status (write-time 2026-12-25) | Lab relevance |
|---|---|---|
| **kube-prometheus-stack** | **prometheus-community/helm-charts me hi hai** (shift NAHI hua) | ✅ Day-11 install |
| Grafana / Loki / Tempo charts | **grafana-community/helm-charts** me move ho gaye (Grafana-chart cutoff 2026-01-30; Loki GEL-only in `grafana/loki` since 2026-03-16; tempo migrated 2026-01-30) | ⏩ Day-13 pointer only |
| **Alloy** | **grafana/helm-charts me hi hai** (GA v1.23.0, chart 1.17.0) | ⏩ Day-13 pointer only |

> **"verify on docs" legend:** jahan bhi ye marker hai — flag, values key, CRD field, matcher syntax, default interval write-time pe 100% verified nahi tha. **Guess nahi kiya — lab time pe confirm karo.** Host names/IPs/registries/tokens = placeholders only. **No secrets, tokens, PATs, kubeconfigs anywhere.** Ye reading execution evidence nahi hai — `Day-11-Lab.md` alag cheez hai.

---

## 📑 Table of Contents

- [Pre-Flight / Lean-Plane Honesty](#preflight)
- [Topic 1 — Metrics Plane Topology & kube-prometheus-stack Anatomy](#topic-1)
- [Topic 2 — PromQL + TSDB Internals (Cost, Cardinality, Query Path)](#topic-2)
- [Topic 3 — Alertmanager 0.27+, Rules, aur Per-Env Lean Operations](#topic-3)
- [Top 5 Interview Gotchas for Day 11](#gotchas)
- [Lab Pointer (NOT the lab)](#lab)
- [Commute Tip + Closing Mental Model](#closing)

---

<a id="preflight"></a>
# PRE-FLIGHT / LEAN-PLANE HONESTY

**Ye section skip nahi karna — Day 11 ka tone yahin set hota hai:**

| Honest point | Implication |
|---|---|
| **kind clusters me etcd/scheduler/controller-manager ke metrics endpoints EXIST NAHI karte** (kind control-plane ek node hai, k8s components alag se expose nahi hote jaise managed k8s me hote hain) | kube-prometheus-stack values me **`kubeEtcd.enabled=false`, `kubeScheduler.enabled=false`, `kubeControllerManager.enabled=false`** karna **mandatory** hai — warna Targets page pe permanent DOWN noise (gotcha #1). cAdvisor, kubelet, node-exporter, kube-state-metrics sab **kaam karte hain** |
| **kube-proxy scrape bhi kind me unreliable** | `kubeProxy.enabled=false` in values (verify at lab) — DOWN noise ka doosra source |
| **No host ports. Ever.** | Grafana ka default 3000 host machine ke **GitLab :3000 se clash** karta hai (Day-1 stack). Access = `kubectl port-forward` se **3xxx-alt local port** pe (lab me exact port). Host-port mapping "temporarily bhi nahi" |
| **TSDB disk caps locked:** dev **2 GB**, stage+prod **1 GB** | `retention` + `retentionSize` dono set honge (2.4 me). Cap hit hone pe Prometheus purane blocks drop karta hai — honesty: **single-replica metrics plane best-effort hai; Day-12 SLO burn alerts isi plane pe chalenge, iska fragility Day-12 me explicitly address hoga** |
| **Single replicas everywhere** | HA (2× Prometheus/Alertmanager) abhi nahi — RAM honesty (neeche) aur lean-per-env decision. Trade-off: alert evaluation ka single point of failure. **Mention-only, aaj change nahi karte** |
| **CPU requests ≤ 100m per component** | Shared host pe GitLab + SonarQube + Vault + ArgoCD + Falco + Kubescape already chal rahe hain — observability ka footprint **invisible rehna chahiye**, doosri platform compete nahi kare |
| **falco/ kubescape namespaces TOUCHED NAHI** | Monitoring apne `monitoring` namespace me rehta hai — Day-9 runtime stack ka RBAC/scrape surface disturb nahi hota (continuity, 3.4) |
| **stage/prod installs HELB-MANUAL hain** | Day-10 ArgoCD un clusters ko manage karta hai lekin monitoring-stack ka Application **aaj nahi banate** — stage/prod me `helm install` manual (Day-7 manual-promotion discipline). Auto-sync monitoring ke liye = deliberate later decision |
| **No stage/prod Loki/Tempo until you flip** | Day-13 decision. Day-11 teeno clusters me sirf Prom + Alertmanager + Grafana. Full triad (metrics+logs+traces) ka incremental RAM **≤ 2 GB** estimate hai — **lekin Day-11 install usse bahut kam use karta hai** |
| **Shared-host RAM honesty:** `free -g` install se pehle | 62 GB / 16 cores (Day-7 errata ke baad ka server) pe comfortable hai, lekin **check pehle karo, assume nahi** |
| **GitLab CE honesty (series DNA):** CE me native metrics/dashboard product NAHI hai | Observability **self-managed** hai — Day-9 (Falco/Kubescape) aur Day-10 (ArgoCD) wala hi ownership pattern: hum install, upgrade-cadence, config, aur alerts khud own karte hain |
| **4-signal framing:** metrics (aaj) → logs (Day 13) → traces (Day 13/14) → **profiling = EXCLUDED by choice** (Pyroscope nahi lena) | Ye "we'll add everything" nahi hai — Day-11→14 plan me deliberate scope hai. Baaki exclusions 3.4 me ek table me |
| **Reading ≠ execution evidence** | `Day-11-Lab.md` ke bina Day-11 complete nahi hua. Ye doc padhne ka material hai |

---

<a id="topic-1"></a>
# TOPIC 1: Metrics Plane Topology & kube-prometheus-stack Anatomy

---

## 1.1 Teen Clusters, Lean per-Env — Topology aur LOCKED Decisions

```
HOST MACHINE (62 GB / 16 cores — Day-7 errata ke baad)
│
├── kind-dev  (API :6443)          ├── kind-stage (API :6444)      ├── kind-prod (API :6445)
│   ┌───────────────────────┐     │   ┌───────────────────────┐    │   ┌───────────────────────┐
│   │ ns: monitoring        │     │   │ ns: monitoring        │    │   │ ns: monitoring        │
│   │  Prometheus (1×, 2GB) │     │   │  Prometheus (1×, 1GB) │    │   │  Prometheus (1×, 1GB) │
│   │  Alertmanager (1×)    │     │   │  Alertmanager (1×)    │    │   │  Alertmanager (1×)    │
│   │  Grafana (1×)         │     │   │  Grafana (1×)         │    │   │  Grafana (1×)         │
│   │  node-exporter (DS)   │     │   │  node-exporter (DS)   │    │   │  node-exporter (DS)   │
│   │  kube-state-metrics   │     │   │  kube-state-metrics   │    │   │  kube-state-metrics   │
│   └───────────────────────┘     │   └───────────────────────┘    │   └───────────────────────┘
│   external_labels:              │   external_labels:             │   external_labels:
│     cluster: kind-dev           │     cluster: kind-stage        │     cluster: kind-prod
│
└── Access: kubectl port-forward → local 3xxx-alt ports. NO host ports. NO Ingress (intranet, port-forward kaafi hai).

★ LOCKED DECISION 1 — external_labels aaj hi set: har Prometheus apne series me `cluster: kind-<env>`
  label bake karta hai. Day-13/14 ka dedup + multi-cluster view isi pe khada hai. Baad me add karna =
  har rule/recording rule dobara likhna. Retrofit pain > aaj ka 5 min.
★ LOCKED DECISION 2 — Central pane = 3× per-cluster Grafana (har cluster me apna). SINGLE-pane
  federation/central-query = "Thanos-later" — aaj nahi, hands-on bhi nahi (excluded). Honest framing:
  teen dashboards switch karna abhi thoda annoying hai, lekin ye complexity jo humne ABHI avoid kiya
  (Thanos = object storage, compactor, query-frontend — poora alag plane).
```

**Kyun per-env lean?** Ek central Prometheus jo teen clusters scrape karta = pull plane cross-cluster network coupling + ek hi blast radius + pehle hi din Thanos-adjacent complexity. Per-cluster = har env ka plane uske saath jeeta-marta hai, aur dev me tootte (jaan-boojh kar) prod ko touch nahi karte — wahi dev-first discipline jo Day-9 (runtime stack) aur Day-10 (ArgoCD) me use ki.

## 1.2 kube-prometheus-stack Kya Cheez Hai — Operator Pattern

**Ek chart, par uske andar do alag patterns hain — interview me confuse hote hain:**

1. **Operator pattern (core):** `prometheus-operator` Deployment + ek set of **CRDs**. Tum `Prometheus`, `Alertmanager`, `ServiceMonitor`, `PodMonitor`, `PrometheusRule`, `Probe` jaise CR objects likhte ho; operator unhe dekh ke real StatefulSets, ConfigMaps, scrape-configs **generate** karta hai. Kubectl/`values.yaml` se directly Prometheus config edit nahi karte — **CR object edit karte ho**, operator reconcile karta hai (ArgoCD-style loop, par config-plane pe).
2. **Bundled exporters (chart defaults):** node-exporter (DaemonSet, host metrics), kube-state-metrics (K8s object state metrics), kubelet/cAdvisor scrapes, CoreDNS scrape, default recording/alerting rules (kubernetes-system rules), aur Grafana + pre-loaded dashboards (sidecar ConfigMap labels se).

| Component | Run shape | Kya deta hai | kind me status |
|---|---|---|---|
| **prometheus-operator** | Deployment | CRDs reconcile, StatefulSet/config generation | ✅ kaam karta hai |
| **Prometheus** | StatefulSet (1×, TSDB on PVC) | scrape + store + evaluate rules + `/api/v1` | ✅ |
| **Alertmanager** | StatefulSet (1×) | dedup, route, silence, notify | ✅ (0.27+, 3.1) |
| **node-exporter** | DaemonSet | CPU/mem/disk/network per node | ✅ |
| **kube-state-metrics** | Deployment | Deployment/pod/job object state → metrics | ✅ |
| **kubelet + cAdvisor** | kubelet endpoints | container CPU/mem, `container_*` series | ✅ |
| **etcd/scheduler/controller-manager scrapes** | (managed-k8s mein hote) | control-plane internals | ❌ **kind me endpoints hi nahi — DISABLE** |
| **Grafana** | Deployment | dashboards (aaj viewer; Day-12 me as-code) | ✅ |

**Cadence/values honesty:** scrape interval, rule eval interval, retention defaults chart version se badal sakte hain — **`helm show values prometheus-community/kube-prometheus-stack` se live padho, memory se nahi** (verify on docs).

## 1.3 The kind Fix — Disabled Scrapes (Values Snippet)

```yaml
# values-dev.yaml  (per-env skeleton — dev; stage/prod me caps alag, 3.3 me)
prometheus:
  prometheusSpec:
    retention: "48h"                 # ★ dev = 2d (plan-locked) — verify default on docs
    retentionSize: 2GB               # ★ LOCKED cap (pre-flight table)
    replicas: 1
    resources:
      requests: { cpu: 100m, memory: 256Mi }   # ≤100m CPU request — guardrail
      limits:   { memory: 512Mi }              # limit hona chahiye, par CPU limit
                                               # throttling kara sakta hai — decide at lab
    externalLabels:                    # ★ LOCKED DECISION — aaj hi
      cluster: kind-dev
    serviceMonitorSelectorNilUsesHelmValues: false   # ★ tumhara ServiceMonitor
    #   bhi discover ho (chart labels ke peeche mat chhupo) — verify key on docs
  # (scrape interval / eval interval — chart defaults verify karo, values
  #  keys naam-and-path ke liye `helm show values` — guess nahi)

alertmanager:
  alertmanagerSpec:
    replicas: 1
    retention: 72h                     # silences/notification log — verify default
    resources:
      requests: { cpu: 50m, memory: 64Mi }

grafana:
  defaultDashboardsEnabled: true       # bundled dashboards (sidecar ConfigMaps) — handy,
                                       # par Day-12 me Grafana-as-code unhe override/replace karega
  admin:
    existingSecret: "<grafana-admin-secret-placeholder>"   # ★ password Git me NAHI —
                                       # Secret pehle se banao (Day-6 placement DNA)
  # NO hostPort, NO nodePort, NO Ingress — port-forward only (pre-flight)

# ★★★ THE KIND FIX — bina iske Targets page DOWN-noise se bhara hoga ★★★
kubeEtcd:
  enabled: false
kubeScheduler:
  enabled: false
kubeControllerManager:
  enabled: false
kubeProxy:
  enabled: false                       # kind me iska endpoint bhi unreliable — verify at lab
```

**Ye snippet "values dump" nahi hai — har key ka reason samjho:** retention/caps = lean contract; `externalLabels` = locked topology decision; disabled control-plane scrapes = kind reality (deny nahi kiya, honestly scoped kiya); `existingSecret` = Day-6 se chali aa rahi "no secrets in Git/plaintext values" discipline ka metrics-plane version.

## 1.4 Install Shape (3 Commands, 3 Clusters) — Shape Only

```bash
# context switch per cluster (Day-1 kubeconfig layout), phir har cluster me:
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update
helm show chart prometheus-community/kube-prometheus-stack   # ★ PIN RE-VERIFY YAHIN
helm install kube-prom-stack prometheus-community/kube-prometheus-stack \
  -n monitoring --create-namespace \
  --version <verified-chart-version> \
  -f values-dev.yaml
kubectl -n monitoring get pods          # sab Running/Ready hone tak wait
kubectl -n monitoring get servicemonitors   # kaunse scrape configs live hain
```

- **stage/prod:** same commands, `values-stage.yaml` / `values-prod.yaml` (caps/caps-lower, 3.3 matrix). **Manual helm install — ArgoCD Application for monitoring aaj NAHI** (pre-flight honesty row).
- **Install ke baad pehla sanity:** Targets page (`kubectl -n monitoring port-forward svc/kube-prom-stack-kube-prometheus-prometheus 31900:9090` → `http://localhost:31900/targets`) — **DOWN zero hona chahiye** (kind fix kaam kar gaya), `up == 1` for: kubelet, cAdvisor, node-exporter, kube-state-metrics, CoreDNS.
- **Grafana access:** port-forward se 3xxx-alt port (e.g. 31901), admin creds Secret se — placeholder discipline.

## 1.5 ServiceMonitor — Scrape-Discovery ka Asli Mechanism

**Operator pattern ka sabse frequently-used piece — isko saaf samjho, kyunki Day-12 (app instrumentation) isi pe khadi hai:**

```
Tum likhte ho:  ServiceMonitor CR (labels match karne chahiye)
                     │
                     ▼
prometheus-operator dekhta hai:  prometheusSpec.serviceMonitorSelector
                     │            (aur serviceMonitorSelectorNilUsesHelmValues)
                     ▼
Operator PROMETHEUS STATEFULSET KE scrape-config me entry INJECT karta hai:
  "job <name> → in endpoints ke labels wali Service ke pods pe /metrics scrape karo"
                     │
                     ▼
Prometheus us Service ke endpoints ko (K8s API se, role-based discovery) scrape karta hai
```

```yaml
# Mechanics example — HONESTY: python-order-service abhi /metrics EMIT nahi karta
# (instrumentation = Day-12). Ye ServiceMonitor abhi banaya to target bane aur
# connection-refused/404 hoga — isliye lab me ye DEV ka example hai, apply step Day-12 me.
apiVersion: monitoring.coreos.com/v1
kind: ServiceMonitor
metadata:
  name: python-order-service
  namespace: dev                        # service jahan hai wahin
  labels:
    release: kube-prom-stack            # ★ operator ke selector se match — common trap
spec:                                   #   (exact selector keys verify on docs)
  namespaceSelector:
    matchNames: [dev]
  selector:
    matchLabels:
      app: python-order-service         # Service ke labels
  endpoints:
  - port: http                          # Service port NAME, number nahi
    interval: 30s                       # (override; default verify on docs)
    path: /metrics
```

| Trap | Detail |
|---|---|
| **Selector-label mismatch** | ServiceMonitor ke `metadata.labels` operator ke `serviceMonitorSelector` se match hone chahiye (isliye 1.3 me `serviceMonitorSelectorNilUsesHelmValues: false` — warna sirf chart-release-labeled monitors discover hote hain). *Ye chart-versions ke beech behavior me badla hai — verify at lab* |
| **`port:` = port NAME** | Service spec ka port name (e.g. `http`), port number nahi — number likha to monitor silently kuch scrape nahi karta |
| **Namespaces** | `namespaceSelector` se decide hota hai kaunse namespaces ke Services dekhe jaayein; cross-namespace = explicit matchNames |
| **App instrumentation abhi NAHI** | Day-12 me apps apne `/metrics` emit karenge (client-libraries). Aaj plane-ready hona hi kaafi hai — "wire ready, instrument nahi" |

## 1.6 Exemplars — Mention-Only (Day 12/13)

`prometheusSpec.enableFeatures: [exemplar-storage]` **Operator-side values flag hai, raw Prometheus CLI flag values me nahi likhte** (common confusion). Iska kaam: metrics → trace exemplar links store karna, taaki Day-13 me Grafana panel se seedha Tempo trace pe jump ho sake. **Aaj enable nahi karte** — jab tak Tempo nahi hai (Day 13), exemplars store karne ka point nahi. One-line pointer: **exemplar enablement Day-12/13 ke instrumentation step ke saath aayega.**

---

<a id="topic-2"></a>
# TOPIC 2: PromQL + TSDB Internals (Cost, Cardinality, Query Path)

---

## 2.1 TSDB Internals — WAL, Head, Blocks, Compaction, Retention

**Prometheus disk pe kya rakhta hai — ye samajhna lean-cap decisions (2 GB / 1 GB) ka base hai:**

```
WRITE PATH                                STORAGE LAYOUT
──────────                                ──────────────
scrape (samples, ~per 30s/series)         data/
   │                                        ├── wal/            ← WAL segments (fsync'd)
   ▼                                        │                     (head ka crash-recovery journal)
WAL append ──────────────┐                  ├── chunks_head/     ← head block ka raw chunks
   │                     ▼                  └── 01XXXXXX/        ← compacted BLOCKS (2h default
HEAD BLOCK (in-memory          head                      01YYYYYY/      block range; verify default)
  + recent chunks)        ◀── crash ho to WAL se replay
   │
   │  har ~2h (default block duration, verify)
   ▼
COMPACTION: head → block-1 (2h) → block-2 (merge, 6h) → block-3 (…) → …
   │        (compaction levels merge adjacent blocks; query fast = block index)
   ▼
RETENTION: block whose max-time older than retention / retentionSize cap → DELETED
```

| Concept | Kya hai | Day-11 relevance |
|---|---|---|
| **WAL (Write-Ahead Log)** | Har incoming sample pehle WAL me append hota hai (fsync), phir head memory me | Crash → head WAL se replay hota hai. Isliye **WAL disk ki reliability = metrics durability**; single replica me WAL corrupt/lost = recent data lost (best-effort honesty, pre-flight) |
| **Head block** | In-memory + recent-chunks area; yahi queries pe sabse zyada load hota hai | Restart pe WAL replay = startup time ∝ head size. Lean plane pe restart frequent hoga (host shared hai) — normal hai |
| **Blocks (2h default)** | Immutable, index + chunks; compaction inhe merge karta hai | `retentionSize` cap **block granularity pe** kaam karta hai — 2 GB cap ka matlab roughly "last N blocks jitna fits", exact bytes pe control nahi |
| **Compaction** | chhote blocks → bade, dedup/downsample (lab me default, advanced tuning excluded) | CPU/disk chhota sa kharcha — shared host pe yahi chupchaap cost hai |
| **Retention (time/size dono)** | `retention` AND `retentionSize` — jo pehle hit ho | Dev 48h/2GB, stage/prod 24h/1GB (3.3). **Size cap lagana zaroori hai** — warna series churn (pod restarts) disk le jaayega |
| **Cardinality** | Distinct active series count = TSDB ka ASLI cost driver (memory ∝ series, not samples) | lean plane ka sabse bada risk: ek hi app level me high-cardinality label (user_id, pod hash, request_id as label) daal do = head memory explosion. **Rules: pod/UID-type labels scrape-time drop/relabel karo; cardinality dashboard Day-12 me** |

**One-line honesty:** TSDB tuning (out-of-order window, min-block-duration, sampling) aaj excluded hai — lab me defaults, docs se verify karke.

**Query path — ek PromQL query andar se kaise chalti hai (interview favourite):**

```
query: sum by (namespace) (rate(http_requests_total[5m]))
  │
  ├─ 1. PARSE → AST (selectors, functions, aggregations)
  ├─ 2. INDEX LOOKUP → label-matchers se POSTINGS (kaunsi series match karti hain)
  ├─ 3. SERIES FETCH → har matching series ke [now-5m, now] chunks (head se ya blocks se)
  ├─ 4. EVALUATE (bottom-up): rate() per series → sum by (namespace) across series
  └─ 5. RESULT → instant vector (ya range vector, agar /query_range pe tha)
```

| Query-type | Kab kaunsa |
|---|---|
| **Instant query** (`/api/v1/query`) | Ek timestamp pe evaluate — dashboards ka current panel, alert `expr` evaluation isi se |
| **Range query** (`/api/v1/query_range`) | Step interval pe instant query repeat — graph lines. **Cost ∝ steps × series** — isliye bade ranges + chhote steps + high cardinality = TSDB ka sabse mehnga combination |
| **Rule evaluation** | Prometheus khud har rule `interval` pe instant query chalata hai (2.3) — recording rules isi se feed hoti hain |

**Lean implication (interview-level honesty):** single replica + shared host pe **query concurrency khud ko hi DDoS kar sakta hai** — heavy range query chalao aur scrape/rule-eval slow ho jaata hai. Defence: recording rules se heavy queries precompute (2.3), aur caps/limits realistic rakho. Cheap wins > hero queries.

## 2.2 PromQL — Fundamentals jo Day-12 me Directly Use Honge

**Vector types (30-second refresher, phir traps):**

```promql
# Instant vector: har series ka LATEST sample ek given time pe
container_memory_usage_bytes{namespace="dev"}

# Range vector: har series ki sample WINDOW (range fn ke saath hi useful)
rate(http_requests_total[5m])            # per-second avg over 5m

# Selectors: label matchers; = != =~ !~ ; unlabeled = sab
up{cluster="kind-dev", job=~"kubelet|node-exporter"}
```

**Counter functions — teeno, aur kab kaunsa:**

| Fn | Kya karta hai | Kab use |
|---|---|---|
| `rate(m[5m])` | per-second avg, **counter resets detect karke** extrapolate karta hai | Standard — dashboards, alerts (Day-12 SLI isi se banegi) |
| `irate(m[5m])` | last 2 samples se instant rate | Spike dekhne ke liye; alert me NOT recommended (noisy) |
| `increase(m[1h])` | rate × window (counter delta, extrapolated) | "last hour me kitne errors" type questions |

**Gotcha preview (gotcha #4):** `increase()` extrapolation karta hai — 5m window me "exactly 42 errors" milega guarantee nahi; exact-count chahiye to counter ki value diff karo ya window adjust karo.

**Aggregation — pehle rate, phir sum (ORDER MATTERS):**

```promql
# ✅ CORRECT: per-series rate lo, phir aggregate
sum by (le) (rate(http_request_duration_seconds_bucket[5m]))

# ❌ WRONG: pehle sum karke rate — counter resets pe galat + multiple instances
#    ke buckets align nahi hote
rate(sum(http_request_duration_seconds_bucket)[5m])   # not even valid most of the time
```

**histogram_quantile — Day-12 ka SLI decision yahan se judta hai:**

```promql
# p95 from histogram (classic, jo lab me default hai):
histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket[5m])))
# ★ yaad rakho: (a) pehle rate per series, (b) sum by (le), (c) tab histogram_quantile.
#   Directly histogram_quantile(sum(...)) ya average-of-quantiles — DONO galat (gotcha #3).
```

**Honesty / forward pointer (ek line):** Day-12 ka SLI = **bucket-ratio good/total** (latency SLI ke liye p95 NAHI — error-budget math bucket-ratio pe clean hota hai, quantiles pe nahi). Aaj sirf itna: classic histograms ke `le` buckets hi wo ratio dete hain; SLI boundary bucket exist karna chahiye (Day-12 fixtures: `[0.05, 0.1, 0.2, 0.3, 0.5, 1, 2, 5]`). Native histograms stable hain 3.x me, **par lab classic default use karta hai** — Day-12 me migration decision hoga.

**Baaki jo Day-12 me turant lagega:**

```promql
absent(kube_pod_info{namespace="dev"})                    # "metric gayab" alert
avg_over_time(up[1h])                                     # availability over window
sum(rate(x[5m])) / sum(rate(y[5m]))                       # ratio SLI ka shape
offset 1w ...                                             # week-over-week compare (debugging)
```

**Subqueries / nested ranges / `label_replace` advanced tricks = excluded aaj** (Day-12/14 depth tak kaam nahi aayengi — mention-only, scope discipline).

**Apne hi apps pe PromQL (kube-state-metrics se, aaj hi chalenge — no instrumentation needed):**

```promql
# Order-service (dev) ke pods restart ho rahe? (CrashLoop smell)
increase(kube_pod_container_status_restarts_total{namespace="dev",
  container=~"python-order-service|java-payment-service|go-inventory-service"}[1h])

# Deployments ke available vs desired replicas (Day-10 ArgoCD sync ke baad ka sanity)
kube_deployment_status_replicas_available{namespace="dev"}
  / kube_deployment_status_replicas_desired{namespace="dev"}

# Node pe memory pressure (node-exporter)
1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)

# Koi target down to nahi? (plane ki apni health)
count(up == 0)                                    # >0 = kuch DOWN hai
absent(kube_pod_info{namespace="monitoring"})     # kube-state-metrics khud gayab?
```

**`for:` timeline — pending vs firing ka exact behavior (alert anatomy ka sabse misread piece):**

```
expr TRUE  expr TRUE  expr TRUE  expr TRUE   expr TRUE
    │         │         │         │            │
    ▼         ▼         ▼         ▼            ▼
  ┌─────────────────────────────────────────────────┐
  │  t=0        t=1m      t=2m      t=4m     t=5m   │   (for: 5m)
  │  pending   pending   pending   pending   FIRING │
  └─────────────────────────────────────────────────┘
                     ▲
                     │  expr FALSE ho gaya beech me (t=3m)?
                        → pending timer RESET; next TRUE se dobara t=0
    FIRING ke BAAD expr FALSE → resolved (Alertmanager ko notification jaata hai)
```

| State | Matlab |
|---|---|
| **inactive** | expr false |
| **pending** | expr true, `for:` abhi poora nahi hua — Alertmanager ko abhi bheja NAHI gaya |
| **firing** | `for:` poora — Alertmanager ko bheja gaya (wahan 3.1 ka routing/grouping lagta hai) |

**Honesty:** `for:` ka timer har rule-evaluation pe check hota hai — eval interval (e.g. 30s/1m) hi resolution hai; "for: 30s + eval 1m" = effectively 1-2 min. Day-12 burn alerts isi liye `for:` drop karte hain — pointer already diya.

## 2.3 Recording Rules — Kyun, Kab, Kaise

```yaml
# PrometheusRule CR (operator isse rule-file bana ke Prometheus me inject karta hai)
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: order-service-baseline
  namespace: monitoring
  labels:                                # ★ release-label matching matters —
    release: kube-prom-stack             #   operator ke ruleSelector se match hona chahiye
spec:                                    #   (selector keys/values verify on docs — common trap)
  groups:
  - name: order-service-baseline
    interval: 30s                        # eval interval (group-level; default verify)
    rules:
    # RECORDING rule: precomputed series — dashboard fast + PromQL DRY + cost control
    - record: job:http_requests:rate5m
      expr: sum by (job) (rate(http_requests_total[5m]))
    - record: job:http_error_ratio:rate5m
      expr: |
        sum by (job) (rate(http_requests_total{status=~"5.."}[5m]))
        /
        sum by (job) (rate(http_requests_total[5m]))
    # ALERTING rule: condition + duration + labels + human annotations
    - alert: OrderServiceErrorRatioHigh
      expr: job:http_error_ratio:rate5m > 0.05
      for: 5m                            # ★ sustained condition — Day-12 BURN ALERTS me
      labels:                            #   for: EXPLICITLY NAHI hoga (fast-burn seedha
        severity: warning                #   page karta hai — pointer, abhi nahi)
      annotations:
        summary: "Error ratio {{ $labels.job }} > 5% for 5m"
        description: "Current: {{ $value | humanizePercentage }} on {{ $labels.job }}"
```

| Point | Detail |
|---|---|
| **Kyun recording rules** | (1) dashboard queries fast (heavy PromQL precompute), (2) same expr reuse (DRY), (3) **cardinality control** — high-cardinality expr ka result low-cardinality series me store, (4) alert rules simple & readable rehte hain |
| **Naming convention** | `level:metric:operations` (e.g. `job:http_error_ratio:rate5m`) — Prometheus community convention (verify on docs); colons = convention ka signal, syntax requirement nahi |
| **Alert anatomy** | `expr` (condition) + `for` (sustain duration) + `labels` (routing/severity) + `annotations` (human text; `{{ $value }}`, `{{ $labels.x }}` templating) |
| **`for:` default = 0** | Agar likha nahi, condition true hote hi firing — flapping guaranteed. **Aaj baseline alerts me `for:` use karte hain; Day-12 burn alerts = exception (no for:) — series plan ka deliberate divergence** |
| **promtool** | `promtool check rules <file>` + `promtool check config` — **CI me daalne wali cheez (Day-3 central-templates DNA); lab me locally run karke verify karo, promtool chart image ke andar hi hai** |
| **Report-only DNA** | Day-4/5 wala pattern yahan bhi: pehle rules as **informational** chalao (severity: none/info, koi paging receiver nahi), 1 week data dekho, phir baseline hard karo. Metrics plane pe bhi rollout discipline same hai |

## 2.4 3.x / Day-12 One-Line Pointers (Yahin Ruk Kar Aage Nahi Jaana)

- SLI latency = **bucket-ratio good/total**, NOT p95 (2.2 me honest karan de diya).
- **Burn alerts: NO `for:`**; burn-rate table = **fast 14.4× / slow 6× / ticket 1×** — Day-12.
- Grafana-as-code (dashboards in Git, sidecar config) — Day-12; aaj bundled dashboards viewer-only.

---

<a id="topic-3"></a>
# TOPIC 3: Alertmanager 0.27+, Rules, aur Per-Env Lean Operations

---

## 3.1 Alertmanager — Routing Tree, Grouping, Inhibition (0.27+ Syntax)

```
PROMETHEUS (alert rule fires, sending=true) ──▶ ALERTMANAGER
                                                  │
                              ┌───────────────────┴────────────────────┐
                              │  ROUTE TREE (root → matchers → child)  │
                              │  group_by, group_wait, group_interval, │
                              │  repeat_interval  — HAR LEVEL PE       │
                              └───────────────────┬────────────────────┘
                                                  │
                     ┌────────────────────────────┼──────────────────────────┐
                     ▼                            ▼                          ▼
              receiver: team-dev          receiver: team-platform         receiver: null
              (severity=warning,          (severity=critical,             (severity=info —
               cluster=kind-dev)           cluster=kind-prod)              report-only DNA)
                                                  │
                              ┌───────────────────┴──────────────────┐
                              │ inhibit: critical → warning mute     │
                              │ silence: manual, time-boxed          │
                              └──────────────────────────────────────┘
```

**Config skeleton (0.27+ modern syntax):**

```yaml
route:
  receiver: null-default                 # ★ default receiver = "kuch mat karo" —
  group_by: [alertname, cluster]         #   paging by accident kabhi nahi
  group_wait: 30s                        # notifications ko batch karne ka wait (verify default)
  group_interval: 5m                     # same group ki naye alerts ka interval (verify)
  repeat_interval: 4h                    # same alert re-notify gap (verify)
  matchers:
    - severity =~ "warning|critical"
  routes:
  - matchers:                            # ★ 0.27+ = NEW MATCHERS PARSER (list syntax)
      - alertname =~ "OrderService.*"
      - cluster = "kind-dev"
    receiver: team-dev
  - matchers:
      - severity = "critical"
    receiver: team-platform
  # LEGACY (note only, 0.27 me still accepted par modern nahi):
  #   match: {severity: critical}          ← old map syntax
  #   match_re: {cluster: "kind-.*"}       ← old regex map
  #   New parser: `=`, `!=`, `=~`, `!~` in a matchers LIST. YAML quoting dhyan se:
  #   - alertname = "X Y"     ← spaces wale values double-quoted (gotcha #5)

inhibit_rules:
- source_matchers: [ severity = "critical" ]     # critical fire
  target_matchers:  [ severity = "warning" ]     #   → warning usi scope me mute
  equal: [cluster, namespace]                    #   (scope matching = equal labels)

time_intervals:                          # ★ MODERN knob (mute_time_intervals = older
- name: weekend-quiet                    #   naming — route field ke naam se confuse
  time_intervals:                        #   mat hona; deprecation status verify on docs)
  - weekdays: ['saturday', 'sunday']     #   lowercase day names
# route me use:  routes: [ { receiver: team-dev, mute_time_intervals: [weekend-quiet], ... } ]
```

| Concept | Ek line |
|---|---|
| **Dedup** | Same labels wale alerts (n Prometheus instances se bhi) ek group me collapse — single-replica plane me kam visible, par concept Day-14 multi-cluster memo ka base |
| **grouping** | `group_by` se related alerts ek notification me — noise control |
| **inhibition** | "Cluster down" critical aane pe uske child warnings mute — alert storm nahi |
| **silences** | Manual mute, matcher-based, time-boxed — maintenance windows |
| **`null-default` discipline** | Root receiver hamesha `null`/dead-letter — jo route explicitly match nahi hua wo page nahi karega. Report-only→baseline→hard-gate ka alerting version |
| **amtool** | `amtool check-config alertmanager.yml`, silences CLI se — **binary Alertmanager image ke andar hai** (pins block). CI-lint idea = Day-3 central-templates extension (one-liner, not today's build) |

**Receivers — aaj kya realistic hai (lean honesty):**

```yaml
receivers:
- name: null-default          # root route ka receiver — kuch NAHI karta (by design)
- name: team-dev
  webhook_configs:            # ★ aaj ka realistic receiver: apna webhook endpoint
  - url: http://<notification-relay-placeholder>/alert   # (relay = abhi placeholder;
    send_resolved: true       #  Slack/email integration = Day-14 notifications item)
- name: team-platform
  webhook_configs:
  - url: http://<notification-relay-placeholder>/alert
    send_resolved: true
```

| Receiver option | Aaj / Baad me |
|---|---|
| `webhook_configs` | ✅ aaj — kisi bhi HTTP endpoint ko alert JSON POST (relay placeholder). **URL me token kabhi inline nahi — Secret, Day-6 placement DNA** |
| Email/Slack/PagerDuty configs | Excluded aaj (OnCall/PagerDuty plan se hi out; email/Slack = later item) |
| `send_resolved` | On rakho — resolved notification ke bina tumhe pata hi nahi chalega ki cheez theek hui |

**Silence/amtool — command shape (lab me verify karo):**

```bash
# promtool pehle — rule/config lint (CI-ready habit):
promtool check rules order-service-baseline.yaml
promtool check config alertmanager.yaml        # (config path per setup — verify)

# amtool — silences CLI se (binary Alertmanager image ke andar):
amtool silence add cluster="kind-dev" alertname=~"OrderService.*" \
  --duration 2h --comment "DAY11-LAB maintenance"     # ★ time-boxed = ticket+expiry DNA
amtool silence query                                    # live silences dekho
amtool silence expire <silence-id-placeholder>          # early-expire
```

**Silence ≠ fix (series DNA, ek baar phir):** har silence ka expiry hota hai; permanent silence allowed hi nahi — permanent problem ka permanent fix hi rasta hai. Ye Day-4 (SonarQube suppressions) aur Day-9 (Falco rule tune) wale ticket+expiry discipline ka alerting-plane version hai.

## 3.2 Watchdog (Mention-Only) — Alert Pipeline ka Self-Check

Prometheus ka built-in `Watchdog` alert **hamesha firing** rehta hai; Alertmanager route me usko "heartbeat" receiver pe bhejo, aur wahan "heartbeat missing" check lagao — tab pata chalta hai ki **alert pipeline hi mar gayi** (jisse tumhe pata chalna chahiye tha, wahi fail ho gaya). **Day-14 me Watchdog drill hai — aaj mention-only, implement nahi.** Ye paper-trail honesty ka metrics-plane version hai: "alerts aa rahe hain" ≠ "alerting system zinda hai".

## 3.3 Per-Env Lean Matrix — The Whole Contract in One Table

| Dim | dev | stage | prod | Kyun |
|---|---|---|---|---|
| Install mode | helm, dev-first | helm **manual** | helm **manual** | Day-7 manual-promotion + Day-10 monitoring-Application-NAHI decisions |
| TSDB cap | **2 GB** | **1 GB** | **1 GB** | Dev = playground (zayada data, experiments); stage/prod = lean |
| Retention (time) | 48h | 24h | 24h | (values, verify defaults; caps pehle hi hit ho jaate) |
| Replicas | 1 | 1 | 1 | Single-replica honesty (pre-flight); HA = later deliberate item |
| CPU request / pod | ≤100m | ≤100m | ≤100m | Shared-host guardrail |
| Grafana access | port-forward 3xxx-alt | port-forward | port-forward | **No host ports — GitLab :3000 clash** |
| external_labels | kind-dev | kind-stage | kind-prod | **LOCKED — aaj set, non-negotiable** |
| Loki/Tempo | ❌ (Day 13) | ❌ (sirf agar user flip kare) | ❌ (sirf agar user flip kare) | Day-13 decision, aaj nahi |
| Alerts ka receiver | team-dev (info/warning) | info/warning | critical-ready, par **report-only start** | Report-only → baseline → hard-gate rollout, har plane pe |
| Install se pehle | `free -g` | `free -g` | `free -g` | Shared-host RAM honesty — assume nahi, check |

**Stage/prod values diff — dev se sirf kya badalta hai (poora file nahi, diff socho):**

```yaml
# values-stage.yaml / values-prod.yaml — DEV SE DIFFS (baaki skeleton same as 1.3)
prometheus:
  prometheusSpec:
    retention: "24h"                   # dev "48h" se kam (plan-locked)
    retentionSize: 1GB                 # dev 2GB se kam — LOCKED cap
    externalLabels:
      cluster: kind-stage              # ★ prod me kind-prod — copy-paste ka #1 victim,
                                       #   verify karo install ke baad (TSDB API se)
alertmanager:
  alertmanagerSpec:
    resources:
      requests: { cpu: 50m, memory: 64Mi }
# routes: stage/prod me severity=critical routes PRESENT hain, par receivers aaj
#   report-only (null/webhook-relay) — paging sirf baseline ke baad (3.1 DNA)
```

## 3.4 Continuity — Day-1→10 DNA, Metrics-Plane Version

| Series DNA | Day-11 version |
|---|---|
| **Digest identity contract** (Day 5/7/10) | Metrics plane abhi image-digest ko queryable NAHI banata — wo Day-13/14 (metrics-generator/TraceQL) ka kaam hai. Aaj tak ka proof sirf pipeline+Git me hai; **metrics cross-check aane wala item hai, ho chuka nahi — honest framing** |
| **Report-only → baseline → hard-gate** (Day 4/5) | Alert rules pehle severity=info + null receiver; 1 week data; phir baseline; paging sirf baseline ke baad (3.1 `null-default`) |
| **Ticket + expiry suppression** (Day 4/5/9 refs) | Alertmanager silences = time-boxed, matcher-based — "permanent silence" nahi banta; permanent fix hi rasta hai |
| **Thin consumers + central config** (Day 3) | PrometheusRule/alert configs central templates repo me versioned — consumers thin reference karte hain; `promtool check` CI me (idea, ek line) |
| **Least-privilege / no secrets** (Day 6) | `monitoring` namespace me dedicated resources; Grafana admin Secret pre-created (placeholder in values), Git me plaintext password kabhi nahi |
| **Dev-first expansion cadence** (Day 9/10) | Monitoring bhi dev-first install hua; stage/prod expansion manual + deliberate, silent nahi |
| **Touch nahi kiya** | `falco`, `kubescape`, app namespaces untouched; ArgoCD apps for monitoring aaj nahi banaye |

**Excluded-by-choice table (ek baar, poora — smuggling nahi):**

| Item | Status |
|---|---|
| Pyroscope / continuous profiling (4th signal) | Excluded by choice (plan) |
| OnCall / PagerDuty | Excluded |
| Tail-sampling hands-on | Excluded (Day 14 TraceQL depth hai, sampling lab nahi) |
| Thanos / Mimir hands-on | Excluded (single-pane = "Thanos-later" memo only) |
| Beyla / OBI (auto-instrumentation) | Excluded |
| K8s events → Loki | Optional (Day 13) |
| Native histograms migration | Day-12 decision point (lab = classic default) |

---

<a id="gotchas"></a>
# Top 5 Interview Gotchas for Day 11

| # | Gotcha | Sahi answer ka core |
|---|---|---|
| 1 | **"kind me kube-prometheus-stack install kiya, Targets page aadha DOWN dikha raha hai — k8s toota hai?"** | Nahi. kind me **etcd/scheduler/controller-manager/kube-proxy ke metrics endpoints exist hi nahi karte** (managed-k8s concept). Fix = values me `kubeEtcd/kubeScheduler/kubeControllerManager/kubeProxy .enabled=false`. DOWN noise = misconfiguration, not cluster failure |
| 2 | **"Grafana ko host port 3000 pe expose kar diya — kya hoga?"** | **GitLab web :3000 (Day-1 stack) se clash** — aur rule hai **no host ports ever**. Access = `kubectl port-forward` se 3xxx-alt local port. Ye "temporary convenience" nahi, standing guardrail hai |
| 3 | **`histogram_quantile` ka galat istemal** | (a) Directly `histogram_quantile(rate(..._bucket))` — nahi; pehle per-series `rate`, phir `sum by (le)`, phir quantile. (b) Do pods ke p95 ka **average** lena — mathematically meaningless. (c) Day-12 framing: SLI ke liye quantile nahi, **bucket-ratio good/total** |
| 4 | **`rate` vs `irate` vs `increase`** | `rate` = window-avg, counter-resets handle, extrapolation karta hai; `irate` = last-2-samples instant (graphs ke liye, alerts ke liye noisy); `increase` = rate×window, **exact count nahi deta** (extrapolated). Aur hamesha **pehle rate, phir sum** — ulta order counter-reset bug hai |
| 5 | **Alertmanager 0.27+ matcher syntax mix-up** | New = `matchers:` LIST (`=`, `!=`, `=~`, `!~`); legacy `match`/`match_re` maps = note-only. YAML quoting trap: values with spaces/special chars double-quoted. `time_intervals` (definition object) vs `mute_time_intervals` (route field) — naam similar, roles different (deprecation status verify on docs) |

**Bonus (cardinality, kyunki lean plane pe ye #1 operational risk hai):** ek high-cardinality label (request_id, user_id, pod-UID as label) scrape config me ghus gaya = head memory explosion aur 2 GB cap ke andar retention ghata ke seconds ho jaata hai. Scrape-time relabeling/drop + cardinality visibility (Day-12 dashboard) hi defence hai.

---

<a id="lab"></a>
# Lab Pointer (NOT the lab)

**Lab = `Day-11-Lab.md`** (alag deliverable — ye reading uska pre-work hai). Lab ka shape, one-line me:

1. `free -g` + preflight (contexts, Day-10 state, placeholders) → 2. pinned chart version **re-verify via `helm show chart`** → 3. kind-fix values (disabled control-plane scrapes) + external_labels + caps → 4. dev install + Targets page **DOWN-zero proof** → 5. Grafana port-forward (3xxx-alt) + bundled dashboard sanity → 6. promtool-checked baseline PrometheusRule (report-only) → 7. Alertmanager 0.27+ route config (`null-default` + matchers) → 8. stage/prod **manual** helm installs (24h/1GB caps) → 9. **Break-It:** high-cardinality label experiment (memory/cap impact observe) + bad matcher YAML (amtool/config reject observe) → 10. hold/revert decision (`helm uninstall` semantics verify) → 11. evidence checklist (**no secrets/kubeconfigs anywhere — double-check**).

Timing ~30-45 min. Reading ke bina lab karne ki koshish = Targets DOWN noise + quoting traps me phasega — isliye pehle ye pass.

---

<a id="closing"></a>
# 🎧 Commute Tip + Closing Mental Model

**Commute tip:** Pehla pass — pre-flight honesty table + 3-cluster topology (locked decisions: external_labels, 3× Grafana, no host ports); doosra pass — kube-prometheus-stack anatomy + values snippet (har key ka reason) + TSDB lifecycle diagram (WAL→head→blocks→retention); teesra pass — PromQL order rules (rate→sum→quantile), recording/alerting rule anatomy, Alertmanager routing tree + matchers syntax; last 15 min — Top 5 Gotchas + per-env lean matrix + lab shape walkthrough.

**Closing mental model (one line):**

> **"Day 11 puts a lean, per-cluster metrics plane under every kind cluster — same digest-built apps now emit, scrape, store, and alert on their own behavior: WAL for crashes, blocks for history, labels for identity, rules for judgment."**

**Series note (honest):** Ye Day-11→14 observability series ka pehla reading hai — **metrics plane ke bina Day-12 ke SLOs (bucket-ratio SLIs, burn alerts), Day-13 ke correlation drills, aur Day-14 ke TraceQL depth ke data hi nahi honge.** Day-12 = Grafana-as-code + app instrumentation + SLOs; Day-13 = Loki 3.x (Monolithic) + Alloy + Tempo 3.x + correlation drill (Loki `monitoring.multiCluster.clusterName` ≥18 — external_labels ka sibling, wahan ek baar detail me); Day-14 = TraceQL deep + metrics-generator verification + ruler + Watchdog + multi-cluster memo. **Reading ≠ execution evidence — `Day-11-Lab.md` complete karo, tab Day-11 close hua.**
