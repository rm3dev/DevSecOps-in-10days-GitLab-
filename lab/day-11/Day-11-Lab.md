# Day 11 — Metrics & Observability Lab (kindest dev): kps install, rules & Alertmanager drill, Evidence

**Cluster:** kind-dev only (lean `kube-prometheus-stack`, release `kps`) — stage/prod EXPLICITLY out of scope.
**Pinned (verified 2026-12-26):** chart `prometheus-community/kube-prometheus-stack` **96.10.0** (app `prom/prometheus:v3.17.0`; distroless). Companion pins logged, not installed (Day-11 scope is kps): loki 22.7.0 · tempo 3.2.2 · alloy 1.17.0.
**Time base (important):** host shell displays **local time**, while Prometheus container logs and the Prometheus/Alertmanager UIs stamp **UTC**. All UTC timestamps below are from the user's pasted UI/log output. The install record showed host-local `10:47:17` (IST) at `helm install` — reconciled as ~05:17 UTC; not re-verifiable post-hoc, flagged honestly rather than papered over.

## Locked decisions (2026-12-26)

1. **Dev-first** — "slowly and detailed" pace; stage/prod parity at speed, later.
2. **Render before install** — `helm template` reviewed and namespace-verified before install (`--namespace monitoring`, 51× ns locks, no NodePort/hostPort; CR locks: retention 48h/2GB, scrape 30s, external label `cluster: kind-dev`, Prometheus CPU 100m, replicas 1).
3. **Scrape interval 30s (plan-wins)** — reading v2 showed 15s in places; reading erratum note owed at close-out.
4. **`serviceMonitorSelectorNilUsesHelmValues: false`** + explicit `{}`; `ruleSelector.matchLabels` is `release: kps` (NilUsesHelmValues applies to ServiceMonitors only) → **PrometheusRule must carry `release: kps`** or the operator silently does not load it.
5. **Grafana admin password = password manager (option B), not Vault**; never printed. The `kps-grafana` secret is deliberately RETAINED — the chart injects it via `secretKeyRef` on every pod start; deleting it would break the next Grafana start. Noted, not done.
6. **Redaction** — no raw IPs/hostnames/tokens/passwords in this journal; instance references are redacted to `<ksm-instance>`.
7. **Down-injection via Service `targetPort` patch** — kindnet (kind CNI) does **not** enforce NetworkPolicy; a deny policy is a no-op and was tried-then-deleted. `targetPort: http → 9999` republishes via EndpointSlice → scrape refused → `up == 0` while the pod stays Running.

## Parts — status

- **Step 1 preflight ✅ (2026-12-25/26)** — kind-dev context, nodes Ready, repo pins re-checked, `helm repo` indexed.
- **Step 2 pins ✅** — kps 96.10.0 / loki 22.7.0 / tempo 3.2.2 / alloy 1.17.0 (HTTP 200 / chart index checked).
- **Step 3 render ✅** — `helm template … --namespace monitoring` piped to a scratch file; reviewed (namespace pins, CR locks, no host-exposed ports). Install gated on this review.
- **Step 4 install ✅ (2026-12-26, host local morning)** — `helm install kps …` → **DEPLOYED, REVISION 1**. ~9 pods, 0 restarts, all ClusterIP; Grafana service port **80** (not 3000; port-forward `3001:80` from laptop). Targets page: **22/22 UP** @ Step-4 check. Grafana home OK.
- **Step 5 rules ✅ (2026-12-26)** — `lab/day-11/day11-rules.yaml` (recording rule `service:http_requests:rate5m`; alert `TargetDown` `up == 0` / `for: 5m` / severity warning / runbook placeholder). Validation path: **`promtool check rules` cannot parse the PrometheusRule CR** (`line 1: field apiVersion not found in type rulefmt.RuleGroups`) → python-extracted `spec.groups` → `promtool check rules /dev/stdin` → **`SUCCESS: 2 rules found`**. CR applied; pod logs clean reloads (rules ~95–109 ms, **zero rule errors**); Status → Rules page shows both groups; `TargetDown` was `ok` (eval 30s) pre-drill.
- **Step 6 TargetDown drill ✅ (2026-12-26)** — full lifecycle below.
- **Step 7 close-out** — this journal + README flip; **commit pending explicit go**.

## Step 6 — drill timeline (UTC; from pasted UI/log evidence)

| Time (UTC) | Event |
|---|---|
| 06:46:13Z | **First** down-injection window (Service targetPort → 9999). Restored within seconds — **pre-dampener**, alert never left ok. |
| 06:49:16Z | **T0** — second down-injection: `kubectl patch svc kps-kube-state-metrics --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":9999}]'` |
| ~06:50–06:54Z | Rules page: `TargetDown` **pending (1)**; `up{job="kube-state-metrics"}` → only `<ksm-instance>:9999` = 0 |
| 06:55:05Z | **firing** — Rules page `firing (1)`; AM affected-alert `since` timestamp 06:55:05.175Z (~5m49s after T0 = `for: 5m` + eval/scrape alignment) |
| 06:59:22Z | UI silence created — id `a5f1e166-bd94-4ec7-896b-84e6e73bac45`; matchers `alertname="TargetDown"`, `instance="<ksm-instance>:9999"`; comment `DAY11-DRILL`; ends 08:56:36Z; **affected alerts: 1**; state active |
| ~07:01Z | amtool twin created (pod `alertmanager-…-0 -c alertmanager`, `--alertmanager.url=http://127.0.0.1:9093`) — id `b42e720e-9807-4b87-98a0-731b829af158`; author `day11-lab`; 1h; ends 08:01:16Z; comment `DAY11-DRILL amtool twin`. `amtool silence query` listed both |
| ~07:0xZ | **Restore**: `kubectl patch svc … targetPort="http"` — `get svc` prints `http`. `up{job="kube-state-metrics"}` → **1** at new instance `<ksm-instance>:8080` (stale `:9999`=0 series drained automatically) |
| ~07:0xZ | Rules page: `TargetDown` **inactive (1)**; AM alert row resolved/disappeared |
| ~07:1xZ | Both silences **expired**; final `amtool silence query` → empty table (no active TargetDown silences) |

## What the drill proved

1. **`for: 5m` dampener is real** — the 06:46:13Z window fired nothing; only the held window crossed the dampener.
2. **Rule → Prometheus → Alertmanager** path works end-to-end with `release: kps` selector and zero rule errors.
3. **External labels are stamped at the Prometheus→AM hop only** — `cluster="kind-dev"` appeared in the AM affected-alert list (`alertname=TargetDown cluster=kind-dev … prometheus=monitoring/kps-kube-prometheus-stack-prometheus`), and is NOT queryable in PromQL (`up{cluster="kind-dev"}` → empty) and NOT shown in the Rules page labels. **First external-labels-on-wire proof of the series.**
4. **Two independent silence paths** (UI 2h + amtool 1h) both suppress the same alert (`affected: 1`) and both expired cleanly — drill hygiene honored (nothing left dangling).
5. **Stale series** from a dead target drain automatically once SD re-discovers the healed endpoint; no manual cleanup.

## Discovery log / dead ends (honest)

1. **Absent targets are invisible to `up == 0`.** Scale the target deployment to 0 → zero endpoints → EndpointSlice empty → SD finds nothing → **no `up` series at all** → `TargetDown` can NEVER fire on total absence. The correct guard is `absent(up{job="kube-state-metrics"})` — **not applied (deferred, see below)**.
2. **kindnet does not enforce NetworkPolicy** — the deny-ingress NP (`/tmp/day11-deny-ksm.yaml`, real labels after a placeholder-matchLabels unmarshal failure left nothing created) applied cleanly but could not drop traffic; **deleted**; Service-targetPort patch used instead.
3. **`promtool check rules` rejects the CR** — apiVersion/kind/metadata are not rulefmt. Extract `.spec.groups` (python+yaml) → pipe rulefmt via stdin → SUCCESS. `promtool test rules` via stdin abandoned — `rule_files:` needs a real in-container path (distroless image; no file writes). Empirical drill substituted for unit-testing the alert expression.
4. **amtool quirks in-pod**: `silence query` requires `--alertmanager.url=http://127.0.0.1:9093` (no implicit localhost); `--active` is not a supported flag in this build; expiry confirmed by empty query instead. Expire outputs were not pasted — cleanup verified by the empty query, noted honestly.
5. **Rules page labels exclude external labels** (by design; stamping happens at egress to AM/remote_write/federation) — AM affected-alerts list is the correct proof surface.
6. **Empty vectors are valid** — `count(up == 0)` returning empty is not an error; empty `count()` over an empty vector is correct and means "zero matches".
7. **Grafana svc port is 80** (not 3000); port-forward `3001:80`. `kps-grafana` secret must NOT be deleted (chart injects via `secretKeyRef` each pod start).
8. **Port-forwards run on the laptop** (`--kubeconfig Downloads/kind-dev`, port-forward only); everything else (kubectl/helm/promtool exec) runs on the shared server (default kubeconfig, context `kind-dev`).
9. **First window 06:46:13Z wasted** — restore before the dampener elapsed; no firing. Lesson: hold the broken state for the full `for:`.
10. **Stale `:9999 = 0` row persisted briefly post-restore** — expected staleness, drained on its own; do not "fix" by hand.

## Errata (Day-11, verified this session)

1. **Scrape interval 30s, not 15s** — plan/values locked 30s; reading v2 mentions were pedagogy. Reading footnote owed at close-out.
2. **`release: kps` label mandatory on PrometheusRules** — operator `ruleSelector.matchLabels` is exact; `NilUsesHelmValues` does NOT save you for rules.
3. **promtool + CR** — parse `spec.groups` only.
4. **external_labels ≠ query-time labels** — PromQL examples filtered on `cluster` return empty; stamped only on egress.
5. **NetworkPolicy drill impossible on kind** — down-injection pattern is Service targetPort patch (or scale-to-0, but see #1).
6. **`absent()` required for the absent-target class** — documented; rule deferred by user decision 2026-12-26.

## Telemetry memo (NOTE-ONLY — no changes applied)

- Prometheus CR as rendered/installed: externalLabels `cluster: kind-dev`; retention 48h / size 2GB; scrape 30s; replicas 1; **22/22 targets UP** at Step-4 check (kube-state-metrics included).
- Rules: Status → Rules shows `day11.recording` (`service:http_requests:rate5m`) and `day11.alerts` (`TargetDown`, eval ~1 ms/30s); pod logs show two reloads pre-drill and one post-apply.
- Alertmanager: default receivers/routes **not audited**; no Slack/webhook/ticket receiver wired in this lab — alerting terminates at the AM UI only. Inhibition policy: none. Grouping: observed single group (`namespace="monitoring"`) carrying the TargetDown alert; Watchdog coexisted earlier in the session.
- No telemetry changes applied anywhere (NOTE-ONLY). Follow-ups: wire/audit a real receiver (or the lab's existing notify path), consider `absent()` coverage, review AM grouping/inhibition once a receiver exists.

## Evidence log

| Step | Result |
|---|---|
| preflight/pins/render | ✅ (render reviewed + namespace-verified before install) |
| install | ✅ DEPLOYED REVISION 1 (2026-12-26); all ClusterIP; Grafana :80; 22/22 targets UP |
| rules | ✅ CR applied; promtool `SUCCESS: 2 rules found` (rulefmt extraction); clean reloads; Status → Rules OK |
| drill | ✅ inject 06:49:16Z → pending → firing 06:55:05Z → UI + amtool silences → restore → `up`=1 → rule inactive |
| silences | ✅ created (UI 06:59:22Z + amtool twin), verified, **both expired**; final query empty |
| close-out | ⏳ journal + README flip done here; **commit pending user go** |

## Open items / gaps (honest)

- **`TargetAbsent` (`absent(up{job="kube-state-metrics"})`, `for: 5m`, severity info) — DEFERRED by user decision 2026-12-26.** The scale-to-0 class is real and un-firable by `up == 0`; add on Day-12 (or a targeted rules iteration) with promtool re-check.
- **No real AM receiver** wired/audited — alerts reached AM UI only.
- **Reading v2 erratum footnote** (scrape 30s vs 15s) — to add at close-out.
- **Vault kubeconfigs expired 2026-12-20** (Day-6 re-init overdue; CI unaffected — OIDC).
- **GitHub fine-grained PAT still un-revoked** (exposed ×15+; revocation overdue).
- **falcosidekick `admin:admin`** rotation pending (ClusterIP-only, lab).
- **`.runner_system_id`** untracked on host clone — propose `.gitignore` (offered, not yet accepted).
- **kind-dev kubeconfig** — candidate to regenerate after the series (referenced in redaction policy).
- **Stage/prod parity** for this stack — at speed, separate decision.
- Commit of `lab/day-11/day11-rules.yaml` (+ this journal + README flip) is **pending explicit go**; host clone is never pushed from here.

## Redaction

No raw IPs, hostnames, tokens, passwords, or kubeconfigs appear in this file. Instance labels are written `<ksm-instance>`; `runbook_url` is the placeholder `https://<runbook-host>/day-11-target-down`. Digests/IDs are intentionally kept where useful (silence IDs are ephemeral AM identifiers, not secrets).
