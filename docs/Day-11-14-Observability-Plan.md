# Day 11–14 Plan — Observability Zero → Deep Drill (Prometheus + Grafana + Loki + Tempo)

**Status:** PLAN v1.0 — FINAL (signed off by review 2026-12-25; consolidated from working notes v3.1/v3.2, research rounds R1–R3; scope locked 2026-12-22). **Plan-first gate intact: FINAL ≠ `go`. Execution starts only on explicit user `go`.**
**Clusters:** kind-dev + kind-stage + kind-prod — per-cluster lean stacks; dev monitored via GitOps from Day 13; stage/prod helm-manual (Day-10 promotion model intact).
**Scope locks (user, 2026-12-22):** Prometheus + Alertmanager + Grafana + Loki + Tempo (full triad). No external paging/cloud. **Profiles (Pyroscope) deliberately excluded.**
**Folder map:** `lab/day-11|12|13|14/` · `reading/Day-1[1-4]-Reading-v2.md` · `docs/Day-11-14-Observability-Plan.md`.
**Provenance:** written in three passes — R1 independent review (13 gaps + 3 factual fixes — Promtail EOL, burn pair, matchers), R2 review-of-review (burn-rate table, `for:` caveat, latency SLI bucket-ratio, exemplar preflight, P0/P1/P2), R3 deep research vs primary sources (chart repo moves, Tempo 3.0, Alloy/Grafana lifecycle, client_python source) → this plan. All claims in the appendix are source-backed; every pin is re-verified live at exec time (`helm show chart`), never from memory.

---

## Why (real gap)

App is detectable (Falco), policy-scored (Kubescape), promotable (digest), CD-managed (ArgoCD) — **not observable**: no SLI/SLO, no golden signals, no logs/traces pipeline, no time-trending.

**Outcome:** metrics + logs + traces end-to-end on python-order-service; all 3 clusters instrumented; dashboards-as-code; monitoring GitOps-deployed on dev; full correlation drill (metric → exemplar → trace → logs) demonstrated live.

---

## Learning outcomes

1. Metrics model; correct type choice; `rate`/`irate`/`increase`; `histogram_quantile`; vector matching; PromQL extras (subqueries `[5m:1m]`, `offset`, `@`, `predict_linear`, `label_replace`, `*_over_time`).
2. Low-cardinality labels; live TSDB Stats-based explosion diagnosis/fix (incl. `sample_limit` guardrails).
3. Scrape via `kubernetes_sd` + relabeling; `ServiceMonitor`/`PodMonitor`; recording/alerting rules; **`promtool check rules` + `promtool test rules`**.
4. Alertmanager routing tree / inhibition / silences with **`matchers` syntax**; `amtool`; Watchdog meta-monitoring.
5. `prometheus_client` RED instrumentation incl. `http.route` templating (no raw path in histograms); SLI/SLO + correct multi-window multi-burn-rate alerts.
6. Grafana-as-code (provisioning/sidecar), RED/USE, variables, annotations, exemplars + derived fields (trace→logs).
7. **Loki 3.x**: Monolithic mode; structured metadata (trace_id lives here, NOT in labels); TSDB index + schema v13; native OTLP ingest (`allow_structured_metadata`); LogQL; multiline (Python tracebacks); retention (compactor-enforced); **ruler** (log-based alerts → Alertmanager); **logcli**.
8. **Tempo 3.x**: TraceQL (metrics GA); **metrics-generator** (span metrics + service graphs via remote_write to Prometheus — closes the **trace→metrics** edge); span_name_sanitization.
9. **App-side trace_id/span_id injection** via OTEL logging (JSON logs); **W3C `traceparent` propagation** order-service → auth-service (httpx) — one trace across two services.
10. **Alloy as single collection gateway** (logs + traces; OTLP receiver) — pinned, no Promtail (EOL 2026-03-02).
11. GitOps-deploy the stack on dev (selfHeal); capacity math; Pushgateway/blackbox/Prometheus-3.x awareness (theory); Docker-side smoke used as synthetic probe baseline.
12. Per-cluster parity install discipline (lean values, retention caps); no host ports; stage/prod helm-manual.

---

## Theoretical syllabus

### Day 11 — Metrics plane + alerting plumbing + 3-cluster foundation
- Observability pillars; why metrics → logs → traces ordering.
- Four golden signals; RED vs USE; saturation taxonomy.
- Metric types (counter/gauge/histogram/summary); counter resets; `_total` naming; histogram buckets vs summaries; staleness; exemplars (bounded storage).
- Labels & cardinality math; relabeling (`replace/keep/drop/hashmod`); `metric_relabel_configs`; **`sample_limit` guardrail**.
- PromQL deep + extras: instant/range; `rate/irate/increase`; `by/without`; `topk`; binary ops + vector matching (`on/ignoring/group_left`); `histogram_quantile`; subqueries `[5m:1m]`; `offset`/`@`; `predict_linear`; `label_replace`; `avg/max_over_time`; `absent()`.
- TSDB: blocks/chunks/WAL/retention (time & size)/compaction; head mmap; why cardinality kills.
- Scrape: `kubernetes_sd` roles; intervals/timeout; `honor_labels`; relabel; target health.
- kube-prometheus-stack anatomy: Operator, `ServiceMonitor/PodMonitor/PrometheusRule` CRDs, kube-state-metrics, node-exporter, kubelet/cAdvisor; **kind absent targets** (etcd/scheduler/controller-manager — disabled in lean values).
- **`external_labels: cluster: kind-dev|stage|prod`** — set Day-11; prerequisite for any future dedup/central view. **Central-pane decision stays: 3× per-cluster Grafana** (single pane = Thanos-later, not now). Pair with Loki ≥18 `monitoring.multiCluster.clusterName`.
- Recording rules: naming convention `level:metric:operations` (e.g. `service:http_requests:rate5m`); **`promtool check rules`** + **`promtool test rules`** (unit-test the burn-rate math).
- Alert rule mechanics: `for`, `pending` vs `firing`, `keep_firing_for` — **`for:` applies to cause-based alerts only; burn-rate/SLO alerts MUST NOT carry `for:`** (Workbook deliberately omits duration there; the short window does its job) — `ALERTS` metric, Go-template annotations (`{{ $labels.instance }}`), `runbook_url`.
- Alertmanager 0.27+: **`matchers`** syntax; **`time_intervals` / `mute_time_intervals`** (modern; legacy `match`/`match_re` = note only); routing tree, grouping, inhibition, silences; `amtool` (check-config/alert/silence); **Watchdog** always-firing + `up == 0` + scrape-failure alerts (meta-monitoring: "who watches Prometheus?").
- **Pushgateway** theory (batch/cron only; anti-pattern for long-running services) — theory only.
- **Blackbox exporter** theory (outside-in probes vs inside-out `up`); optional small install (Day-11 stretch).
- **Prometheus 3.x awareness** (theory): native histograms, OTLP receiver, remote-write 2.0, UTF-8 names, agent mode; lab stays classic-histogram/2.x-compatible config.
- Alert fatigue; symptom-based vs cause-based; on-call hygiene basics.

### Day 12 — Grafana, app instrumentation, SLOs (+ app-side logging; collection pipeline is Day-13)
- Grafana model: datasources (Prometheus/Loki/Tempo), provisioning-as-code (YAML + sidecar) vs click-ops (banned); dashboard schema; variables (cluster/namespace/app); annotations (deploy markers).
- RED/USE dashboards for: cluster, node, app, argocd, falco (5-panel taxonomy).
- SLIs: availability (error ratio) and **latency as bucket-ratio good/total** — e.g. `sum(rate(http_request_duration_seconds_bucket{le="0.3"}[w])) / sum(rate(http_request_duration_seconds_count[w]))` for "99% requests < 300 ms"; **histogram buckets MUST include the SLI boundary (use `[0.05, 0.1, 0.2, 0.3, 0.5, 1, 2, 5]` — and the promtool test fixtures use the same list; a missing `le="0.3"` bucket → empty/NaN ratio → burn alert never fires)** — SLO math on the ratio, never on `histogram_quantile` (`histogram_quantile(0.95,…)` = dashboards only). SLO + error budget; **correct SRE Workbook table:**

| Alert | Burn rate | Long window | Short window | Budget consumed | Action |
|---|---|---|---|---|---|
| Fast burn | 14.4× | 1h | 5m | 2% | page |
| Slow burn | 6× | 6h | 30m | 5% | page |
| Ticket | 1× | 3d | 6h | 10% | ticket |

  Short = long/12 (SRE Workbook: a good **guideline**, not a law — but use it as the default here).
  **SLO window = 30d rolling** (the burn table derives from this budget). **Per-SLO multipliers** — threshold = burn × (1 − SLO): availability 99.9% → `14.4×0.001` / `6×0.001` / `1×0.001`; latency 99% → `14.4×0.01` / `6×0.01` / `1×0.01`. Same burn table, different constants — do NOT copy one SLO's alert constants into the other.

  **No `for:` on burn-rate alerts** — Workbook deliberately omits duration clauses for SLO alerts (the short window does that job); `for: 10m` there would double detection time. **promtool test rules** these alerts (unit test = SLO math proof).
- **App-side JSON logging + trace/span ID injection** (OTEL logging bridge) — instrumentation, not a Grafana trick: `order-service` emits JSON with `trace_id`/`span_id`/`level`; no secrets/PII (auth headers, password fields never logged).
- **`http.route` everywhere**: histogram labels + span names use route templates (`/orders/{id}`), never raw path — #1 cardinality bug class of this exact app.
- **Steady load generator**: k6/vegeta (pin at exec; fallback = python loop) — constant baseline traffic (else error-ratio burn-rate alerts never fire); local-noise note on shared host.
- **Local webhook alert sink** (tiny in-lab HTTP receiver, e.g. python one-shot): observe grouping/inhibition/silence live; no paging anywhere.
- SLO doc in evidence; Grafana admin bootstrap → **delete initial secret** post-first-login (ArgoCD pattern).
- Grafana alerting vs Alertmanager: Alertmanager is the single routing/notification plane (incl. Day-13/14 Loki ruler).
- Parity installs: Prom+Grafana on stage+prod (lean); dashboards identical via git.

### Day 13 — Logs, traces, correlation, deep drills
- **Loki 3.x**: architecture (**Monolithic** mode (renamed from SingleBinary, community chart ≥12.0.0; alias still works — use new name); SimpleScalable/Distributed path at scale); filesystem lab storage; **TSDB index + schema v13** (required for structured metadata/OTLP; fresh install = one past-dated period OK); **blooms experimental → OFF in lab**; **structured metadata** — `trace_id` lives here, **never** a label; boltdb-shipper is legacy (never for new installs); **native OTLP ingestion** (`allow_structured_metadata=true`, default in 3.x); retention enforced **only** with compactor + `delete_request_store` (filesystem); drill uses lowered `retention_delete_delay` (default 2h hides deletions in short drills); **ruler** (log-alert `order_error_burst` → Alertmanager — single routing plane extended to logs); **logcli** parity with amtool; multiline stage in Alloy for Python tracebacks; app JSON logs carry `trace_id` (Day-12) → drill query `{app="order-service"} | json | trace_id="…"`.
- **Alloy (pinned, GA v1.23.0 / chart 1.17.0 — `grafana` repo, NOT community; v1.23 = HTTP server component breaking changes — read release notes at exec)**: DaemonSet; `loki.source.file` + `local.file_match` on `/var/log/pods` (cheapest for kind; `loki.source.kubernetes` = kubelet-API alternative, more CPU/network); relabel pod→job; drop-noise pipeline stage; multiline stage; **collector-side PII redaction** (attributes processor) as defense-in-depth. **Alloy = OTLP gateway** (pinned decision): app → Alloy (OTLP receiver) → Tempo (traces) + Loki (logs); Alloy does container log tail natively (no promtail) — one agent, one config, git-versioned.
- **Tempo 3.x**: architecture (**Monolithic** mode; live-store for recent data — ingester/compactor **removed** in 3.0; monolithic = no Kafka — Kafka buffer only in microservices mode); OTLP receiver; sampling (head `TraceIdRatioBased(1.0)` lab-only); retention knob `tempo.retention: 24h` (renders scheduler+worker; precedence tenant > worker > scheduler > `tempo.retention`); values audit — NO `ingester` (→ `liveStore`), NO `memBallastSizeMbs`, NO `metricsGenerator.traces_storage`, NO local-blocks processors; **TraceQL** (attribute scopes `{ span.http.status_code >= 500 }`, `||`/`&&`, `| rate()`, structural operators `>>`/`<<`, `trace:rootService`); **metrics-generator** (span metrics + **service graph** order-service → auth-service — closes the **trace→metrics** edge; enable **both** chart `metricsGenerator.enabled` **and** `overrides.defaults.metrics_generator.processors`; remote_write to **local Prom with `enableRemoteWriteReceiver: true`**; verify `tempo_metrics_generator_registry_active_series > 0`).
- **Exemplar pre-flight checklist (MANDATORY before correlation drill):** see dedicated section below.
- **Deep drills (metrics-body-focused):**
  1. Cardinality explosion (bad label → TSDB Stats → fix via relabel drop → re-measure; **`sample_limit`** at end).
  2. **GitOps the stack** (Prom+Loki+Tempo+Alloy+rules+dashboards) in deploy-manifests (`platform/monitoring/dev`); selfHeal observed; rollback = git revert.
  3. Alertmanager routing tree (dev/stage/prod receivers) + **amtool** check-config + silence lifecycle + inhibition demo.
  4. Retention/disk honesty: `--storage.tsdb.retention.size`; `kubectl exec` TSDB /status UI; size-cap verified or dry-run documented.
- **Correlation drill (payoff):** latency injection → **latency-SLI bucket-ratio burn alert** → exemplar jump → span w/ slow DB call → `trace_id` → logs jump (derived field) → real error line. Full triad in ~10 min.
- **Cross-service propagation verify:** order → auth request carries `traceparent` (httpx instrumentation) — **one trace spanning both services** in Tempo.
- **Stage/prod parity:** Prom+Grafana only; Loki/Tempo **off** unless user flips (decision recorded).
- Postmortem of Day-12 drill; **capacity worksheet**; **“deltas to real prod”** (Thanos/Mimir/LTM, HA pairs, tail sampling, OTEL gateway per cluster, Loki multi-tenancy, Pyroscope) — written, not deployed.

### Day 14 — P1 depth (locked, ~90–150 min)
- **TraceQL deep**: attribute scopes (`{ span.http.status_code >= 500 }`), boolean `&&`/`||`, aggregate operators (`| rate()`, `| count_over_time()` etc.), structural operators (`>>`, `<<`, `&&`), `trace:rootService` / resource attributes; **TraceQL metrics = GA** (alerting on them experimental — note only); use Tempo 3.0's live-store path for recent-data queries.
- **`span_name_sanitization`** (DRAIN): enable on Tempo → compare cardinality vs app-side `http.route` fix (server-side vs client-side arm of the same problem). Also exercise **`span_multiplier`** + per-label cardinality limiting as sampling/cardinality link (theory-hands-on hybrid).
- **metrics-generator / service graphs** verification on graphs created Day 13 (RED-from-spans + order→auth graph): drill failure alerts (`traces_service_graph_request_failed_total{server="auth-service"}`), confirm exemplar link-through from span metrics.
- **Loki ruler** hands-on: `order_error_burst` log-alert (e.g. `rate({app="order-service"} | json | level="error"[5m]) > threshold`) → Alertmanager → webhook sink payload observed; **logcli** parity demo (query, tail, labels, stats).
- **Multiline** verification: Python traceback renders as ONE entry in Grafana (multiline stage proof); `tempo-cli redact` on an exported trace/log sample as PII-scrub drill.
- **Watchdog / meta-monitoring rules**: always-firing Watchdog alert + `up{job="prometheus"} == 0` self-check + scrape-failure alerts → amtool/UI proof.
- **Multi-cluster single-pane decision**: evaluate Loki `monitoring.multiCluster.enabled + clusterName` + Prom remote_write to a shared (non-HA) store concept; write **decision memo**: per-cluster Grafana (current) vs central Grafana + 3 datasources vs Thanos-later. Decision → docs. Also feed `external_labels` + `app_instance` observations.
- **Capacity worksheet completion + prod-deltas final section** (HA pairs, tail sampling, OTEL gateway per cluster, Loki multi-tenancy/GEL, LTM) — the "deltas to real prod" doc closed out.
- Optional stretch: K8s events → Loki (`loki.source.kubernetes_events`).
- Final evidence index + status pages ×4.

---

## Exemplar pre-flight (Day 13, blocking)

```
□ 1. Prometheus exemplar storage **Operator-side**: `prometheusSpec.enableFeatures: [exemplar-storage]`
□ 2. Client emits exemplars: `Histogram.observe(x, exemplar={'trace_id': ...})`
     (Counters/Histograms only; Gauges/Summaries cannot)
     — **128-rune combined key+value limit is spec/server-side** (OpenMetrics 1.0 + Prometheus scrape):
       client does NO length validation; trace_id = 32 hex chars is always safe; keep exemplar labels tiny
     — **the one client ValueError** (type-mismatch: "has exemplars, but is not a histogram bucket or counter")
       fires at **exposition time → whole /metrics 500s → `up == 0`** — check scrape after deploy
     — client pin ≥ 0.27.0; serve OpenMetrics via `choose_encoder`/`make_asgi_app`
       (**never** root `prometheus_client.generate_latest` — emits text/plain, exemplars silently vanish)
□ 3. **Accept-header trap check**: plain `curl /metrics` → `text/plain` → exemplars invisible (false alarm);
     verify: `curl -H 'Accept: application/openmetrics-text; version=1.0.0' <pod>/metrics` — expect # EOF marker;
     Prometheus 3.x scrapes OpenMetrics by default. If client can't emit → degrade to trace_id-in-logs lookup,
     drop exemplar step, document honestly
□ 4. Grafana datasource: Exemplars ON + `jsonData.exemplarTraceIdDestinations` → Tempo datasource uid (metric→trace deep-link)
□ 5. histogram buckets tuned (request buckets fit app's latency range)
```

---

## Practical lab map (execution order)

### Day 11 (≈100–130 min)

> RAM honesty: full triad + Alloy + metrics-generator + Grafana on kind-dev shares one host — measure before install (`free -g`, target ≤ 2 GB incremental) and count it in the Day-13/14 capacity worksheet (drafted Day-13, finalized Day-14).

1. Preflight ×3 (Ready nodes; dev smoke 200; helm repos; `free -g` ≥ 8 GB free; ≥ 5 GB disk).
2. **Pin verification (mandatory):** `helm show chart` ×4 — kube-prometheus-stack (`prometheus-community`), **`grafana-community/loki`**, **`grafana-community/tempo`**, **`grafana/alloy`** (**Alloy stays in `grafana` repo** — only Loki/Tempo/**Grafana** moved; community cutoff 2026-01-30) — record exact versions; **no guessing**; **two repos mandatory**: `https://grafana-community.github.io/helm-charts` + `https://grafana.github.io/helm-charts`; expected floors: loki ≥22.6.1 (Loki 3.7.11) · tempo ≥**3.2.2** (Tempo 3.1.2) · alloy ≥1.17.0 (v1.23.0).
3. Lean per-env values: dev 48h/2 GB TSDB, 30s interval; stage/prod 24h/1 GB; single replicas; ≤100m requests; **`external_labels.cluster` per env**; **disable kind-absent control-plane scrapes** (`kubeEtcd.enabled=false`, `kubeScheduler.enabled=false`, `kubeControllerManager.enabled=false`) else targets stuck DOWN; `serviceMonitorSelectorNilUsesHelmValues: false` (or release-label the app SM); → helm install ×3 into `monitoring`.
4. Verify: pods; laptop **port-forward Prometheus UI**; Targets UP (dev full; stage/prod quick); `up{cluster=…}`.
5. Recording rule `service:http_requests:rate5m`-style + **`promtool check rules`**.
6. `TargetDown` PrometheusRule drill: scale target → 0 → alert fires → AM UI → silence (UI) + **`amtool silence add`** (in-pod) → resolved; evidence.
7. Optional stretch: blackbox exporter probe against dev smoke URL.
8. **GitLab/Vault telemetry — decision memo (retained from original plan):** both ship opt-in telemetry (Vault `telemetry { prometheus_retention_time = … }` + internal metrics path; GitLab `/-/metrics` on the monitor port) — **decision: note-only for this series; do NOT enable/scrape on the shared lab host without explicit user go**; rationale: shared host noise + tokens/secrets exposure risk; revisit after Day-14 capacity worksheet.
9. Errata + Day-11 evidence.

### Day 12 (≈100–140 min)
1. Code: `prometheus_client` middleware (latency histogram **with `route` label = route template**, `_total` counters, in-flight gauge) + **JSON logging + `trace_id`/`span_id` injection** + **httpx propagation to auth-service** (`traceparent`) + pytest (`/metrics` contains expected series).
2. CI green → **deploy-manifests digest bump** (same Day-10 app-change loop — never commit app tags by hand) → ArgoCD auto-sync observed (dev); this is also the mechanism for the Day-13 OTEL-middleware rollout.
3. ServiceMonitor; target UP; burn-rate alerts (fast+slow) as `PrometheusRule` + **`promtool test rules`** (fixture: fake series → alert fires exactly at budget 2%).
4. Steady load generator (k6/vegeta or python loop) running during drills.
5. Grafana: provisioned datasources (dev local Prom/Loki/Tempo; stage/prod optional) + **repo-provisioned dashboards**: `app-red`, `cluster-use`, `argocd-apps`, `falco-events`; admin secret deleted post-login.
6. **Local webhook sink** receiving AM notifications during drill.
7. Latency drill: env-patch toggle in deploy-manifests → auto-sync → latency-SLI bad/total ratio rises → **fast burn-rate alert fires** → revert → clears; evidence (alert payload JSON + sink log + Grafana graphs).
8. Errata + Day-12 evidence.

### Day 13 (≈140–180 min)
1. Loki (kind-dev; **grafana-community/loki** — NOT grafana/loki (Enterprise/GEL-only since 2026-03-16; `helm repo add` still succeeds but yields the GEL chart); **values written against chart ≥22.x strict schema** (unknown top-level keys → `helm template` FAIL; MinIO removed); **`helm template` rendered BEFORE install**; `deploymentMode: Monolithic`; filesystem; 24h retention (compactor + `delete_request_store: filesystem`; **`retention_delete_delay` lowered for drills**); schema **tsdb + v13** (fresh install: single past-dated period OK); `allow_structured_metadata: true` (3.x default); ≥18 monitoring refactor: label **`cluster` → `app_instance`**; enable **`monitoring.multiCluster.enabled` + `clusterName: kind-dev`**) — values **verified 3.x**, then Grafana Alloy DaemonSet (**pin verified**) with multiline stage + PII redaction → relabel pod→job → verify: `{app="order-service"}` lines; **auth-service parsed line shows zero tokens/passwords**; drills use `kubectl port-forward` (Loki 22.x gateway no longer serves /config /ring /flush).
2. Loki **ruler**: (Day 13 only if time — else Day-14) `order_error_burst` → Alertmanager → webhook sink; **logcli** parity demo.
3. Tempo (kind-dev; **grafana-community/tempo** — NOT grafana/tempo (migrated 2026-01-30); chart pin **≥3.2.2** (Tempo 3.1.2; 3.0–3.1 charts had the silent 14d worker-retention bug); monolithic mode; live-store + backend scheduler/worker; retention knob `tempo.retention: 24h`; values audit — NO ingester/ballast/traces_storage/local-blocks; local disk blocks) + OTEL middleware (env-gated `OTEL_ENABLED`, default **false** in stage/prod values) → digest bump → auto-sync → trace tree visible.
4. **Metrics-generator**: enable **both** — chart `metricsGenerator.enabled: true` **AND** `overrides.defaults.metrics_generator.processors: [span-metrics, service-graphs]` (chart toggle alone → no metrics, classic miss) → `remote_write` → local Prom **with remote-write receiver enabled** (`prometheusSpec.enableRemoteWriteReceiver: true`; Operator-side) → verify Prom: `tempo_metrics_generator_registry_active_series > 0`, `traces_spanmetrics_*`, `traces_service_graph_*`; render **service graph** (order → auth) in Grafana.
5. **Exemplar pre-flight checklist** (above) → **correlation drill** — screenshots/evidence.
6. **GitOps:** stack manifests (Prom+Loki+Tempo+Alloy+Grafana+rules) → deploy-manifests `platform/monitoring/dev` → ArgoCD Application → Synced/Healthy; out-of-band Grafana scale-out → **selfHeal revert observed**.
7. Stage/prod parity: Prom+Grafana helm installs (documented); Loki/Tempo off (unless user flips).
8. **Cardinality drill** + **amtool routing-tree check** + retention size check + **postmortem + capacity worksheet + prod-deltas**.
9. Final evidence index + status pages ×4.

### Day 14 (≈90–150 min) — P1 depth
1. **TraceQL deep lab** (queries listed in syllabus; include one metrics-API query + note that alerting on TraceQL metrics is experimental).
2. Enable **`span_name_sanitization`** (DRAIN) on Tempo; re-run cardinality drill — compare before/after vs Day-13 app-side `http.route` fix; document both arms.
3. **Loki ruler** `order_error_burst` → Alertmanager → webhook sink; **logcli** tour (query/tail/labels/stats).
4. Multiline traceback renders as one entry (Grafana screenshot); **`tempo-cli redact`** demo on exported trace sample (PII check).
5. **Watchdog** + self-scrape rules live (amtool/UI proof).
6. **Multi-cluster decision memo** (per-cluster Grafana vs central datasources vs Thanos-later) written to `docs/`; wire `monitoring.multiCluster.clusterName` observations.
7. **Capacity worksheet final** + **“deltas to real prod”** doc closed.
8. Final evidence index + status pages.

---

## Acceptance criteria (binary)

**Day 11:** Targets UP ×3 clusters; TargetDown fired + silenced via UI **and** amtool; `external_labels.cluster` visible on metrics; promtool test green; evidence complete.
**Day 12:** `/metrics` shows `http_route`-labeled histogram; **alert fired during latency drill, cleared post-revert**; JSON log line with `trace_id` present; dashboards provisioned from git; load generator ran during drill.
**Day 13:** logs queryable `{app=…} | json | trace_id="…"`; **one full cross-service trace**; exemplar metric→trace **and** derived-field trace→logs jumps both work; service graph rendered; ruler alert reached webhook sink (or Day-14 scheduled, documented); **selfHeal reverted** out-of-band change; cardinality before/after numbers; capacity worksheet drafted.
**Day 14:** TraceQL ≥3 scoped queries saved as evidence; span_name_sanitization before/after documented; ruler payload in sink log; Watchdog firing proof; **multi-cluster decision memo merged**; "deltas to real prod" complete.

---

## Guardrails

kind-dev full stack; stage/prod Prom+Grafana (manual) — **no stage/prod Loki/Tempo unless user flips**; **no host ports ever**; TSDB ≤ 2 GB dev / 1 GB stage+prod; Loki ≤ 1 GB; Tempo ≤ 1 GB; single replicas; ≤100m requests; Falco/Kubescape untouched; **no secrets/PII in evidence, logs, or spans**; stage/prod GitOps stays decision-gated; evidence-first rule unchanged; feature-gate/exemplar preflights documented.

## Non-goals (annotated, not built)

Paging (OnCall/PagerDuty); Thanos/Mimir/LTM hands-on; HA operator pairs; OTEL collector gateway per cluster; **continuous profiling (Pyroscope)**; Loki multi-tenancy at scale / GEL; K8s events→Loki (optional stretch); Beyla/OBI; tail-sampling hands-on.

## Known exclusions (explicit, documented — not hidden)

- **Pyroscope / continuous profiling** — 4th signal in 2026 Grafana stack; triad lock stands by choice; profiles by design excluded.
- **Grafana OnCall/IRM, PagerDuty/OpsGenie** — excluded.
- **Tail-sampling hands-on, Thanos/Mimir hands-on, Alertmanager gossip HA** — theory only.
- **eBPF auto-instrumentation (Beyla/OBI)**, **Grafana RBAC hardening** — note-only for kind lab.
- **K8s events → Loki** — optional stretch (`loki.source.kubernetes_events`), not default.
- **TraceQL-metrics alerting** — experimental; noted, not alerted on.

## Risks & mitigations

| Risk | Mitigation |
|---|---|
| ×3 stack on shared host (62 GB/16c) | lean values, `free -g` pre-check, stage/prod Prom+Grafana only; TSDB/object caps |
| kube-prometheus-stack footprint | `helm show values` diff vs lean set; single replicas everywhere |
| Loki values rejected (strict schema ≥20) | write values against chart ≥22.x schema; **`helm template` first**; no MinIO/legacy keys |
| Loki/Tempo retention silent no-op | Loki: compactor + `delete_request_store`; Tempo: chart ≥3.2.2 (3.0–3.1 worker stuck at 336h); drill with lowered `retention_delete_delay` |
| Tempo 3.x crash on 2.x config | `liveStore` not `ingester`; drop ballast/traces_storage/local-blocks; monolithic (Kafka only in microservices) |
| Alloy chart repo confusion | Alloy stays in `grafana` repo; community = Loki/Tempo(/Grafana) only; two repos pinned in docs |
| Loki dashboards/queries on `cluster` label | chart ≥18 renamed to `app_instance`; use `monitoring.multiCluster.clusterName` |
| Kind absent control-plane targets DOWN | lean values disable etcd/scheduler/controller-manager scrapes |
| OTEL app surface in prod-promotable image | `OTEL_ENABLED` env gate; default false; stage/prod values keep it off |
| Exemplar drill silently fails (pre-flight miss) | blocking checklist; Accept-header curl verify; degrade-to-trace_id documented if client can't emit |
| Burn-rate thresholds miscalibrated | SRE table values; promtool unit tests prove math; errata log any tuning |
| Day-13 density (logs+traces+GitOps+drills) | P0 only on Day-13 (140–180 min); P1 → Day-14 locked; slip → correlation drill protected, remainder rebalances |
| Load generator noise on shared host | low-RPS (5–10 rps); short drill windows |

## Prioritization — P0/P1/P2

| Priority | Items | Lands in |
|---|---|---|
| **P0 — drill-blockers** (~3–4 h) | 3 factual fixes (burn table, matchers, Alloy lock) · latency SLI = bucket-ratio · `for:` exclusion · trace_id JSON logs · `http.route` + `sample_limit` · exemplar preflight (Accept-header + `observe(exemplar=…)` + client ≥0.27 + datasource toggle) · load generator · webhook sink · propagation (order→auth) · promtool rule tests · external_labels | **Days 11–13** |
| **P1 — depth** (~4–6 h) | TraceQL deep · metrics-generator/service graphs verification · Loki ruler (`order_error_burst`) · logcli · multiline stage verify · Watchdog/meta-monitoring · multi-cluster decision (Loki `multiCluster.clusterName` vs Thanos) · **`span_name_sanitization`** (DRAIN — server-side cardinality arm) · **`span_multiplier`** · **TraceQL metrics (GA)** · **`tempo-cli redact`** (PII hands-on) | **Day 14 (locked — user, 2026-12-22)** |
| **P2 — theory only** | Pushgateway · blackbox exporter · Prom/Loki/Tempo 3.x awareness · PromQL extras · AM `time_intervals` · blooms OFF · K8s events→Loki · Pyroscope exclusion line · RAM budget line | Reading docs / syllabus notes |

## Deliverables

`lab/day-11|12|13|14/Day-1x-Lab.md` (runbook + evidence + errata) · `reading/Day-1[1-4]-Reading-v2.md` + `.html` · `lab/day-1[1-4]/day-1[1-4]-status.html` · monitoring manifests in deploy-manifests (`platform/monitoring/dev|stage|prod`) · this plan.

## Decisions locked (user, 2026-12-22)

1. Scope: **Prom + AM + Grafana + Loki + Tempo** (full triad; profiles excluded).
2. Clusters: **all three**, lean per-env; stage/prod helm-manual.
3. Day-13: monitoring stack **GitOps-deployed on kind-dev** (ArgoCD Application, selfHeal); stage/prod GitOps remains decision-gated.
4. **Plan-first** discipline; every pin verified live at exec; **Promtail EOL → Alloy only**.
5. `external_labels: cluster=` on all 3 clusters from Day-11.
6. Latency SLI = **bucket-ratio good/total**; `histogram_quantile` = dashboards only.
7. **No `for:` on burn-rate alerts** (short window does the job — Workbook guidance).
8. Exemplar preflight = blocking 5 steps incl. Accept-header curl + `observe(exemplar=...)` + client ≥0.27.0 + datasource toggle.
9. **P0 → Days 11–13; P1 → Day 14 — locked.**
10. Known exclusions stay: Pyroscope; OnCall; tail-sampling/Thanos hands-on.
11. Chart sourcing: **Loki/Tempo/Grafana → `grafana-community` repo; Alloy + kube-prometheus-stack stay in their current repos** (`grafana`, `prometheus-community`); both repos mandatory in docs.
12. Chart floors at exec: loki ≥22.6.1 · tempo ≥**3.2.2** · alloy ≥1.17.0 — re-verified live, never from memory.

---

## Appendix — Deep-research verification (2026-12-22, source-backed)

| # | Fact | Source |
|---|---|---|
| 1 | `grafana/loki` chart Enterprise-only since 2026-03-16 → OSS: **grafana-community/loki** (fork @6.55.0 → chart 22.x, Loki 3.7.x) | github.com/grafana/helm-charts + grafana-community README; Loki install-monolithic docs |
| 2 | `SingleBinary` → **`deploymentMode: Monolithic`** (community chart ≥12.0.0; alias deprecated-but-accepted) | grafana.com/docs/loki/latest/setup/install/helm/install-monolithic |
| 3 | Loki structured metadata + native OTLP require **tsdb + schema v13**; `allow_structured_metadata` default true in 3.x; retention needs compactor + `delete_request_store` | grafana.com/docs/loki/latest/operations/storage/schema |
| 4 | **Tempo 3.0** (2026-05-28): ingester/compactor removed; **live-store** + backend scheduler/worker; **local-blocks removed**; TraceQL metrics GA; `tempo.retention` → scheduler+worker render (3.2.0+) | grafana.com/docs/tempo/latest/metrics-from-traces/metrics-generator; builddaily.io/resources/tempo |
| 5 | `grafana/tempo` migrated → **grafana-community/tempo** (chart 3.2.1+, Tempo 3.1.x); grafana/ chart deprecated 2026-01-30 | artifacthub.io (tempo 3.2.x); github.com/grafana/helm-charts/tempo |
| 6 | kube-prometheus-stack: exemplars = Operator `prometheusSpec.enableFeatures: [exemplar-storage]`; Tempo remote_write needs `enableRemoteWriteReceiver: true`; native histograms stable in Prom 3.x | k8s.guide/ecosystem/prometheus; learnixo.io/blog/platform-engineering-observability |
| 7 | Metrics-generator: `metricsGenerator.enabled` **and** processors in `overrides.defaults...processors` (chart toggle alone → no metrics); remote_write `/api/v1/write`; verify `tempo_metrics_generator_registry_active_series` | grafana.com/docs/tempo/latest/metrics-from-traces/metrics-generator/configuration-examples |
| 8 | Alloy GA **v1.23.0** (2026-12-14) / chart **1.17.0**, **`grafana` repo** (did NOT move); v1.23 = HTTP server component breaking changes; Grafana Agent EOL 2025-11-01; Promtail EOL 2026-03-02; `loki.source.file` cheapest | grafana.com/docs/alloy release notes + chart 1.17.0 changelog; builddaily.io/resources/grafana-alloy |
| 9 | prometheus_client: exemplars **Counters/Histograms only**, OpenMetrics-only; `observe(..., exemplar={'trace_id':...})`; **128-rune combined key+value limit is server-side** (OpenMetrics spec + Prometheus scrape) — client does NO length validation; the only client ValueError (type-mismatch) fires at **exposition time → whole /metrics 500 → `up == 0`**; ASGI/WSGI apps negotiate OpenMetrics for Prometheus; plain curl → text/plain → exemplars invisible; root `generate_latest` trap | prometheus.github.io/client_python source (samples.py / metrics_core.py / openmetrics/exposition.py — verified 2026-12-22); OpenMetrics 1.0 spec |
| 10 | Grafana datasource deep-link: `jsonData.exemplarTraceIdDestinations` (name trace_id, datasourceUid=tempo) | learnixo.io/blog/platform-engineering-observability |
| 11 | **Loki chart ≥20: strict values schema** — unknown top-level keys → `helm template` FAIL; MinIO removed; ≥18: monitoring refactor (`cluster` → `app_instance`; **`monitoring.multiCluster.enabled` + `clusterName`**); gateway drops /config /ring /flush (use port-forward); `retention_delete_delay` (default 2h) hides short-drill deletions | grafana-community/loki chart changelogs (≥18.0.0, ≥20.0.0, 22.x); grafana.com/docs/loki install-monolithic |
| 12 | **Tempo chart 3.0–3.1 retention silent no-op** (worker kept 336h; `tempo.retention` hit scheduler only) — fixed 3.2.0; pin **≥3.2.2**; monolithic = no Kafka (microservices requires Kafka buffer); precedence: tenant > worker > scheduler > `tempo.retention`; SingleBinary alias supported though deprecated | grafana-community/tempo changelog (3.2.0/3.2.2); artifacthub.io; Tempo 3.0 release notes |
| 13 | SRE Workbook (Ch.5, Table 5-8): fast 14.4× (1h/5m, 2%) · slow 6× (6h/30m, 5%) · ticket 1× (3d/6h, 10%); short=long/12 is a guideline; **no `for:` on SLO burn alerts** | SRE Workbook ch.5 |
| 14 | kind: control-plane scrapes (etcd/scheduler/controller-manager) absent → disable in lean values else targets DOWN | (operational knowledge, to verify at exec) |

**Any pin older than this table at exec time must be re-verified live (`helm show chart`) before install — non-negotiable.**
