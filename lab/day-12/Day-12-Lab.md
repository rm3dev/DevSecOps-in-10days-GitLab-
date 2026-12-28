# Day 12 — `absent()` Problem Class, Alertmanager REVISION-3 Fix & In-Cluster Notification Wiring (kindest dev): Drill A/B Evidence

**Cluster:** kind-dev only (lean `kube-prometheus-stack`, release `kps`) — stage/prod EXPLICITLY out of scope.
**Pinned (verified 2026-12-26):** chart **96.10.0**; Prometheus **v3.17.0-distroless**; Alertmanager **v0.35.1-distroless** (`cc2a702…`, built 2026-11-24); amtool same. External egress from Prom is egress-only (`externalLabels cluster=kind-dev` stamps on the Prom→AM hop only).
**Time base:** all UTC below is from pasted UI/log output. Host shell local time != UTC.
**Scope discipline:** no external SaaS, no permanent silence, no double alert plane. **No silences were created in Day 12.** Day-11 decisions not reopened; Day-12 augments.

## Locked decisions carried into Day 12

1. Day-11 + Day-12 work **committed and pushed 2026-12-28** (`c9a186e`, `93aa9cb`, workspace-only pushes to `main`; host git untouched).
2. `absent()` = the guard for **SD-absent** (scale-to-0 / removed target); `up == 0` covers **refused-but-discoverable** only.
3. Sink is an in-cluster ClusterIP Service (`day12-webhook-sink.monitoring.svc:8080`) — no NodePort/hostPort; sink image is the lab's own `lab/day-12/webhook-sink.yaml`.
4. Root route → `webhook-sink` (10s/1m/1h group_by, `send_resolved: true`), `Watchdog → null`; chart `inhibit_rules` **unchanged** (deliberately — stock behavior was to be observed, not pre-empted).

## Parts — status

- **Step 1: AM REVISION-3 erratum RESOLVED ✅** — `helm upgrade --revision 3` updated the AM Secret but **did not reload the long-lived AM process**; the pod (created 05:17:45Z) kept the stock root route and 30m of logs were silent. Fix: `kubectl rollout restart sts/alertmanager-kps-kube-prometheus-stack-alertmanager` → new pod start **12:13:59Z** (clean v0.35.1 boot, `alertmanager.env.yaml` loaded, zero errors) → `amtool --alertmanager.url=http://127.0.0.1:9093 config show` prints **`route: receiver: webhook-sink`** (10s/1m/1h), receivers `[null, webhook-sink]`, Watchdog → null, inhibit_rules = chart defaults. **Runbook gate from now on: `helm upgrade` → `rollout restart` → `amtool config show` → logs.**
- **Step 2: `absent()` semantics — LIVE-VERIFIED, docs corrected ✅** — `absent(up{job="kube-state-metrics"})` with zero matching series → **`{job="kube-state-metrics"}`** (equality-selector labels DO carry; metric name, `instance`/`pod`/`namespace`, and `=~` matchers do NOT). Both reading docs updated (v1 line ~159, v2 Topic-1 trap + §9 gotcha + "as applied" notes); absent() annotations contain **no template vars** (Jobs render; instance/namespace would render empty).
- **Step 3: Drill A — scale-to-0 (TargetAbsent) ✅ PASS (end-to-end, incl. a stock-chart suppression saga).**
- **Step 4: Drill B — Service `targetPort` down-injection (TargetDown) ✅ PASS (incl. grouped alerts + grouped resolve).**
- **Step 5: close-out** — this journal; commits pushed 2026-12-28 (`93aa9cb`); Grafana adminPassword rotation **still pending explicit go** (exposed 2026-12-26 by `helm get values --revision 3`; `kps-grafana` secret must NOT be deleted).

## Drill A — timeline (UTC; from pasted UI/API/sink evidence)

| Time | Event |
|---|---|
| 07:26:58Z | `day12-lab-rules` CR loaded (reload OK; `SUCCESS: 1 rules found`; group `day12.alerts`; TargetAbsent `absent(up{job="kube-state-metrics"})`, `for: 5m`, severity **info** — as originally applied) |
| ~12:1xZ | KSM scaled to 0 (absent() anger: `up` series gone; `absent()` true). Exact wall-clock unrecorded — the firing timestamp anchors the dampener |
| **12:20:30Z** | **TargetAbsent FIRING** (startsAt; info). Prometheus `ALERTS` shows firing; Rules page `day12.alerts` firing (1) |
| 12:2x–13:3xZ | **SILENCE at the sink.** `amtool alert query` shows only Watchdog. `/api/v2/alerts` (laptop, port-forward) reveals the real chain: **Watchdog (active, receiver `null`) — inhibited nothing — InfoInhibitor (severity none, receiver webhook-sink) suppressed-by Watchdog (`inhibitedBy … 663c…`) — and TargetAbsent (info, receiver webhook-sink) suppressed-by InfoInhibitor (`inhibitedBy … 4090…`).** Prometheus leg healthy: `prometheus_notifications_sent_total{alertmanager="http://10.244.1.73:9093/api/v2/alerts"}=109`, **errors=0, dropped=0**, `alertmanagers_discovered=1` (endpoints SD, apiVersion **v2**, port `http-web`); `sd_discovered_targets{name="notify"}=25` (candidates) vs 1 real endpoint |
| ~13:36Z | Rule apply (purpose: severity change) — reload drops the info alert → **InfoInhibitor exits** (no info alerts remain) → **suppression lifted** |
| **13:36:46Z** | Sink POST #1: `alertname=TargetAbsent severity=info status=firing … instance=None ns=None` — delivered via the un-inhibition side door |
| **13:39:46Z** | Sink POST #2: `status=resolved` — info fingerprint hit AM `endsAt` and was expired; **`send_resolved: true` proven (v1)** |
| ~13:42–13:45Z | Host-side severity edits, **self-corrected twice in the open**: first `warnning` (double-n), then literal `severity: severity` — both applied verbatim; cluster ended at **generation 4, `severity: warning`** after the workspace copy was re-applied (`unchanged` on re-apply ⇒ cluster already held the heredoc content) |
| 13:47:30Z | **TargetAbsent FIRING** (warning, generation 4; dampener re-armed by the label flip) |
| **13:47:40Z** | Sink POST #3: `alertname=TargetAbsent severity=warning status=firing cluster=kind-dev … instance=None ns=None` — **clean drill proof** |
| ~13:48Z | KSM restored: `kubectl scale deploy/kps-kube-state-metrics --replicas=1` → rollout OK |
| **13:52:40Z** | Sink POST #4: `status=resolved` (warning) — **clean drill proof (v1)**; AM empty; Rules page clear; `up{job="kube-state-metrics"}=1` |

**Why the info version never paged (root cause, stock chart, live):** kube-prometheus-stack ships an **InfoInhibitor** Prometheus rule (`group by (namespace) (ALERTS{severity="info"} == 1) unless on (namespace) … severity=~"warning|critical" … firing == 1`) routed to **webhook-sink**; its paired `inhibit_rules` entry suppresses every `severity="info"` alert in namespaces without a firing warning/critical. It is **not** a bug and not our overlay — `values-day12.yaml` explicitly leaves chart inhibit_rules intact. **Severity `info` = silently ignored unless a warning/critical coexists in the same namespace.** This is the stock chart working as designed — and exactly the class of "deployed ≠ loaded / defaults bite" finding Day-12 exists to surface.

## Drill B — timeline (UTC; from pasted UI/API/sink evidence)

| Time | Event |
|---|---|
| ~13:5xZ | Break: `kubectl patch svc kps-kube-state-metrics --type='json' -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":9999}]'` — EndpointSlice republishes; `up{instance="<ksm-instance>:9999"}=0` (pod Running, scrape refused). One earlier attempt was pasted mangled (patch never ran; service still `http`) — **no drill started until verified by query** |
| 13:59:05Z | `up{job="kube-state-metrics"}` still reads **1** on `<ksm-instance>:8080` (pre-update); after patch: **0** on `:9999` |
| ~14:04Z | **TargetDown FIRING** (day11 rule `up == 0`, `for: 5m`, severity warning) — annotations `{{ $labels.job }}/{{ $labels.instance }}` render (`target down: kube-state-metrics/<ksm-instance>:9999`) |
| **14:04:45Z** | Sink POST #1: `alerts=1 … alertname=TargetDown severity=warning status=firing … instance=<ksm-instance>:9999 ns=monitoring` |
| 14:08–14:09Z | **ALERTS double-series**: `firing` with full labels (endpoint/instance/pod) **and `pending`→`firing`** sparse-labels series (`job`, `namespace`, `service`; `instance=None`) — both observed in the same instant query, documented as anomaly, origin not fully identified (likely a second scrape-path/config surface); **not** a rule or wiring error |
| **14:09:45Z** | Sink POST #2: **`alerts=2`** — grouped delivery of both firing series in **one** POST (group_by works; one line per group, batching honored) |
| ~14:09Z | Restore: `targetPort: 9999 → "http"` (`kubectl patch`) — `get svc` prints `http`; `up{instance="<ksm-instance>:8080"}=1` again (stale `:9999`=0 series drains on its own — standard staleness) |
| **14:10:45Z** | Sink POST #3: **`alerts=2`, both `status=resolved`** — grouped resolve; `send_resolved: true` proven (v3); ALERTS → `[]`; amtool table empty |

## What the day proved (vs what it did not)

**Proven live:**
1. Prometheus → AM delivery: endpoints SD (role=endpoints), apiVersion **v2**, port name `http-web`; `notifications_sent_total` counter incl. post-restart pod (10.244.1.73); **zero** dropped/errors across the whole drill sequence.
2. AM → sink: **firing POST ×3** (two drills), **resolved POST ×3** (one via info-fingerprint endsAt expiry, two via restore/expiry), grouped (`alerts=2`) notify **and** grouped resolve — `send_resolved: true` holds for the webhook receiver as configured.
3. Route wiring: root → `webhook-sink` (all non-Watchdog), `Watchdog → null` — verified by amtool dump post-restart and by live delivery of exactly the drilled alerts.
4. `absent()` label semantics: equality-selector matchers DO pass (`job`), everything else doesn't — annotations carry **no** template vars; rule labels only for routing.
5. **InfoInhibitor suppression is real, total, and silent** — an info-severity alert fired for 76 minutes while the sink stayed empty, with every component individually "healthy." Drill A only paged the sink after the severity bump to `warning` (generation 4).
6. External labels appear on the wire (cluster=kind-dev in sink payloads) — and are NOT in PromQL (`up{cluster=...}` empty) / Rules page (by design).
7. Stale TSDB series (`instance … :9999 = 0`) survive for ~5 min post-restore; they do not notify twice, and they drain on their own.
8. AM **does not** reload on `helm upgrade` — pods hold config for lifetime; restart required; verify with `amtool config show`, not Secret presence.
9. Alert fingerprint changes on any label edit → `for:` dampener re-arms → every label flip during a drill costs ~5 minutes of pending. Plan drill iterations accordingly.
10. `send_resolved: true` gives the full lifecycle; `false` would leave the sink with orphaned firing POSTs forever.

**Not proven / explicitly out of scope (honest list):**
- No end-to-end delivery to a real on-call channel (webhook sink is the lab terminus by design).
- Prometheus app image tag in situ (chart ships v3.17.0 — stated, not re-pulled).
- The sparse-labels TargetDown double-series origin (observed transiently during Drill B; post-drill live checks — no matching `up` series, empty `ALERTS`/`ALERTS_FOR_STATE` for TargetDown, and no range data since `ALERTS` state is not persisted. Disposition: likely for-state/restore artifact after config reloads + KSM pod churn; unreproducible retroactively — honest disposition in Follow-ups #2).
- Day-11 journal's "reload-log grep never produced output" item — still open, low impact.
- Grafana adminPassword rotation — pending explicit go.
- Day-11 + Day-12 commits — done 2026-12-28 (`c9a186e`, `93aa9cb`).

## Discovery log / dead ends (honest)

1. **REVISION-3 mystery (solved):** `helm get manifest kps -n monitoring --revision 3 | grep webhook-sink` → 0 (**false negative** — config is stored as base64 `alertmanager.yaml` in Secret `alertmanager-kps-kube-prometheus-stack-alertmanager`). Decoded render *contains* the merged webhook-sink config (line 145 of `helm template` output). Secret presence ≠ process loaded. `rollout restart` was the missing step.
2. **`kubectl get alertmanager` needs the full CRD name** (`alertmanagers.monitoring.coreos.com`) — ambiguous otherwise.
3. **`helm get manifest` requires `--namespace monitoring`** — without it: "release: not found".
4. **Plaintext grep is blind against base64 Secrets** — decode keys first (`… -o jsonpath='{.data.alertmanager\.yaml}' | base64 -d`).
5. **`absent()` is NOT unlabeled** — it carries equality (`=`) selector labels only (`{job="kube-state-metrics"}` live). Dynamic labels (`instance`/`namespace`/`pod`) and `=~` matchers do not pass; `{{ $labels.job }}` renders, `{{ $labels.instance }}` renders empty — annotations must not reference them; routing must not lean on them. (Reading docs originally claimed fully unlabeled — corrected.)
6. **InfoInhibitor bites** — severity=info alerts are inhibited by design; `warning` is the minimum to page the sink. Two host-side label typos (`warnning`, then literal `severity: severity`) self-corrected openly; each cost a dampener re-arm.
7. **`/api/v2/alertmanagers` does not exist on Prometheus** (it is `/api/v1/alertmanagers`); Prometheus IS `/api/v1/*` only. AM IS `/api/v2/*`. Port-forward to `svc/kps-kube-prometheus-stack-alertmanager` (not the pod) survives pod restarts.
8. **`amtool` needs `--alertmanager.url=http://127.0.0.1:9093`** (in-pod `amtool` has no default), and this amtool build has **no `alerts` top-level command** → `amtool alert query` (not `alerts`).
9. **Distroless containers have no `cat`** — read config from the Secret, not the container.
10. **Stale port-forwards** die silently at pod restart — `curl` returned empty JSON ("Expecting value: line 1 column 1"); restart the forward to the **Service**.
11. **Rule label edits re-arm the dampener** — three re-arms in one session (info → `warnning` → `severity` → warning); each pushed firing ~5 minutes out and cost sink-time.
12. **kindnet still does not enforce NetworkPolicy** — unchanged from Day-11; drills here used scale-to-0 and targetPort patch only.
13. **No silences used, at any point, in Day 12.**

## Follow-ups — status after 2026-12-28 close-out pass

1. **Explicit `job`/`namespace`/`cluster` labels on TargetAbsent — DONE + VERIFIED LIVE (2026-12-28).** Workspace `day12-rules.yaml` updated (`job: kube-state-metrics`, `namespace: monitoring`, `cluster: kind-dev`; `release: kps` retained); `kubectl apply` → `prometheusrule ... configured`; Prometheus ground-truth query (`/api/v1/rules?type=alert`) shows the loaded rule with all four labels, `duration: 300`, state `inactive`. Operator reconciled generation 5 at `2026-12-28T05:05:21Z` (`status.bindings` now `observedGeneration=5`). Note for next time: rulefile renders to **ConfigMap** `prometheus-kps-kube-prometheus-stack-prometheus-rulefiles-0` (not a Secret); the distroless reloader logged nothing in its 10m window — the loaded-rule API query is the verification that matters.
2. **Sparse-labels TargetDown double-series — DISPOSITIONED (honest, unreproduced).** Observed transiently during Drill B (14:04–14:10Z window; sparse entry keyed `job/namespace/service` with no `instance`). Post-drill checks (2026-12-28): every live `up{job="kube-state-metrics"}` series carries full labels (3 endpoint pods visible pre-cleanup: `10.244.1.65:8080`, `10.244.1.68:8080`, `10.244.1.74:8080`, plus `:9999` sidecar series on `.68`/`.74`); `ALERTS`/`ALERTS_FOR_STATE{alertname="TargetDown"}` both return empty vectors; `query_range` over the last 90 min returns nothing — `ALERTS` state is rule-manager state, **not persisted metrics**, so retroactive reconstruction is impossible by design. No podmonitors exist; only one ServiceMonitor (`monitoring/kps-kube-state-metrics`); KSM is currently a single pod (`…-842rj`, 39h) with one EndpointSlice entry (`10.244.1.74:8080`). Leading hypothesis (unproven): a transient for-state/restore entry minted during the InfoInhibitor-era label-flip reloads + KSM pod churn, not a duplicate scrape path. **If it ever recurs, capture `ALERTS_FOR_STATE` live while the alert is pending** — that is the only durable evidence surface. Do not cite as a chart defect; do not treat as proof of missed delivery.
3. **Watchdog → sink — OPEN, decision pending.** Recommendation stands: keep `Watchdog → null` (stock chart behavior; firing forever would emit ~1,440 sink POSTs/day of pure noise; the dead-man's-switch belongs to an external heartbeat/check, out of lab scope). Validated compromise if continuous delivery proof is wanted: a dedicated child route matching `alertname="Watchdog"` with `group_interval: 4h` (6 POSTs/day) — not applied.
4. **Day-11 + Day-12 commits — DONE 2026-12-28** (`c9a186e`, `93aa9cb`; pushed to `main`). Grafana adminPassword rotation still pending explicit go. `.runner_system_id` gitignore offered, not accepted.
