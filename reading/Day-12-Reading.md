# DAY 12 READING — `absent()` Problem Class, Alertmanager Internals & In-Cluster Notification Wiring

**Corrections applied while saving (2026-12-26, validated against live kind-dev state):** pins filled (AM image `v0.35.1-distroless` in chart 96.10.0; kps **stock** AM config captured verbatim; `amtool cluster show` verified); loaded-vs-recorded helm config erratum added (Day-12 live finding); Day-11 empirical anchors kept (firing **06:55:05Z**; both silences expired; final query empty); lab commands renamed to actual kps resource names; `day12-rules.yaml` documented **as applied** (explicit `job`/`cluster` labels recommendation is **not yet applied** — next rules revision); "Day-14 lock" softened to roadmap follow-up (unverifiable here); runbook placeholder unified to `https://<runbook-host>/day-12-…`.

**Assumed done:** Day 1–11 by name only. Day 11 ke do gaps — `absent()` missing rule + AM receiver unwired — Day 12 close karta hai. Day 11 decisions reopen nahi karta; Day 12 **augments** Day 11.

**Goal in one line:** Day 12 = `absent()` ka problem class samajhna, Alertmanager ko in-pod `amtool` se read-only audit karna, aur ek honest in-cluster webhook sink ke saath notification path prove karna — bina kisi external SaaS ke, bina permanent silence ke, bina double alert plane ke.

> **Validation status at save time (2026-12-26):** sections marked "verified live 2026-12-26" were observed on the shared server / port-forwarded UIs today. Sections marked "verify on docs" were not verifiable at write time — never guess them in the lab. Day-12 drills (A: scale-to-0; B: targetPort 9999) are **not executed yet** at save time; timeline anchors marked T_fire/T_resolve are captured during the drill, not asserted.

---

## Pins / verify block

Write-time: 2026-12-26. Lab execution se pehle har pin verify karo. **Bold** = verified live this session; the rest need verify-on-lab.

| Pin | Value / rule | Verify |
|---|---|---|
| kube-prometheus-stack chart | **96.10.0** | `helm show chart` on lab |
| Prometheus app | `prom/prometheus:v3.17.0` (ships in chart 96.10.0) | `kubectl -n monitoring get sts kps-kube-prometheus-stack-prometheus -o jsonpath='{.spec.template.spec.containers[0].image}'` |
| Alertmanager app | **`quay.io/prometheus/alertmanager:v0.35.1-distroless`** — verified live 2026-12-26 (chart default dump) | `kubectl -n monitoring exec <am-sts>-0 -c alertmanager -- amtool --version` |
| `promtool` | Inside Prometheus image (chart-pinned) | `kubectl -n monitoring exec -i prometheus-kps-kube-prometheus-stack-prometheus-0 -c prometheus -- promtool --version` |
| `amtool` | Inside Alertmanager image (chart-pinned) | `kubectl -n monitoring exec -i alertmanager-kps-kube-prometheus-stack-alertmanager-0 -c alertmanager -- amtool --version` |
| `--alertmanager.url` | **Mandatory** for `amtool` subcommands incl. `silence query` — verified live 2026-12-26 (`required flag --alertmanager.url not provided`) | carry-forward verified |
| `--active` flag | **Unsupported** in shipped amtool — verified live 2026-12-26 (`unknown long flag '--active'`) | carry-forward verified |
| `amtool cluster show` | **Works** — verified live 2026-12-26 (`Cluster Status: disabled`, single-node AM) | with `--alertmanager.url=http://127.0.0.1:9093` |
| `amtool silence add/query/expire` | **Works** — Day-11 UI+amtool twin silences created, queried, expired; final query empty | carry-forward verified |
| `amtool config show` | **Works** — prints loaded (not desired!) config; stock route captured 2026-12-26 | carry-forward verified |
| `amtool check-config <file>` | Unverified in shipped build | verify on docs before relying |
| Silence hygiene | create → use → **expire** (empty final query = closing proof) | Day-11 standard |
| promtool CR→rulefmt extraction | **Verified 2026-12-26** (Day-11 + Day-12): extract `.spec.groups` → `promtool check rules /dev/stdin` → `SUCCESS: N rules found` | carry-forward verified |
| kps stock AM config | **Verified live 2026-12-26** (see Topic 2.2 block) | `amtool config show` |
| Node image | `kindest/node:v1.31.4` | `kubectl get nodes -o wide` |
| kind CNI | kindnet; **NetworkPolicy NOT enforced** | Day-11 fact carry-forward |
| Release name / namespace | `kps` / `monitoring` | fixed |
| ruleSelector | `matchLabels: release: kps` — PrometheusRules MUST carry it | Day-11 render-verified |
| Day-11 rules | `day11-rules.yaml` already applied; **do not edit in place** | fixed |
| Day-12 rules | `day12-rules.yaml` → CR `day12-lab-rules`, group `day12.alerts`, rule **TargetAbsent** (`absent(up{job="kube-state-metrics"})`, `for: 5m`) — **applied 2026-12-26** (07:26:58Z reload, `SUCCESS: 1 rules found`); severity **info → warning** (bumped 2026-12-26 after stock InfoInhibitor suppressed the info alert — see §LIVE-FINDING + journal) | fixed |
| Stage/prod | **Out of scope** | kind-dev only |
| Host ports | **No new host listening ports** | port-forward only |
| Redaction | No raw IPs/hostnames; silence IDs OK; AM config = summary table / as-found route block only (no secrets inside anyway) | fixed |
| CE honesty | No GitLab-native alert-intelligence plane; lab receiver in-cluster only | fixed |
| Scale-to-0 drill | Acceptable in dev; restore immediately | deliberate, reversible |

---

## Table of Contents

- [Read-me-first glossary](#glossary)
- [PRE-FLIGHT / CE HONESTY](#preflight)
- [TOPIC 1 — The `absent()` Problem Class](#topic-1)
- [TOPIC 2 — Alertmanager Internals](#topic-2)
- [TOPIC 3 — Notification Wiring + Day-12 Operational Model](#topic-3)
- [Top 5 Interview Gotchas for Day 12](#gotchas)
- [Lab Pointer](#lab)
- [Closing Mental Model](#closing)
- [One-page Recap](#recap)

---

## <a id="glossary"></a>Read-me-first glossary

| Term | Plain meaning |
|---|---|
| `up` | Per-scrape binary metric (1/0) from Prometheus scrape engine |
| Staleness marker | TSDB signal that a series stopped receiving samples |
| Service Discovery (SD) | Dynamic target discovery (ServiceMonitors/PodMonitors) |
| `absent()` | Returns 1 if NO matching series exists at the evaluation instant |
| `absent_over_time()` | Returns 1 if NO matching series exists across the whole range window |
| Equality-selector labels | `absent()` copies only `=` matcher labels from the selector (live-verified); no metric name/dynamic labels |
| Dampener | `for:` in the rule — never inside the expression |
| Watchdog | Always-firing alert proving the alerting pipeline is alive |
| Null receiver | Receiver that deliberately swallows alerts (blackhole) |
| `send_resolved` | Whether resolved notifications are sent (webhook default true — verify on docs) |
| Inhibition | Automatic state-based muting of child alerts |
| Silence | Manual time-bound mute; expires automatically |
| `mute_time_intervals` | Route-level scheduled mute window |
| `group_by` | Labels defining a notification group |
| `group_wait` | Initial delay before first notification for a new group |
| `group_interval` | Batch delay for subsequent notifications in an existing group |
| `repeat_interval` | Re-notification cadence for unresolved alerts |
| `continue: true` | After this route matches, also evaluate sibling routes |
| rulefmt | Prometheus rule-file format `promtool` validates |
| CR→rulefmt extraction | Pulling `.spec.groups` out of the PrometheusRule CR for `promtool` |
| `amtool` | Alertmanager CLI; ships in AM image; needs `--alertmanager.url` |
| External labels | Added at Prometheus egress (AM/remote_write); NOT in rules page |
| Sink | Receiver endpoint that actually consumes the notification |

---

## <a id="preflight"></a>PRE-FLIGHT / CE HONESTY (the "read this before the lab" block)

| Lock | What it means | Why |
|---|---|---|
| GitLab CE has no native alert-intelligence plane | No GitLab-managed routing; (b) option needs verification, never assumed | "Click to enable alerting" ka illusion mat rakho |
| Intranet-only | Receiver in-cluster only; external SaaS rejected | payload contents + intranet constraint |
| kind-dev only | Stage/prod out of scope | augments Day 11, never redoes it |
| No new host ports | Port-forward only; shared-host policy intact | Day-11 lock carry-forward |
| Scale-to-0 acceptable in dev | absent-path drill only; restore immediately | deliberate, reversible — never called a "break" |
| kindnet | NetworkPolicy NOT enforced (Day-11 live finding) | Down-injection = Service `targetPort` patch |
| Rule separation | `day11-rules.yaml` stays; Day-12 adds `day12-rules.yaml` (CR `day12-lab-rules`, group `day12.alerts`) | do not edit Day-11 CR in place |
| ruleSelector | `release: kps` on every PrometheusRule | chart-managed selector |
| Journals after execution | Day-11 journal committed/staged with Day-12 batch; Day-12 journal AFTER drills | evidence-first |
| AM config hygiene | Chart values → `helm upgrade`; never `kubectl edit`; **always verify loaded config after upgrade** | see Topic 2.7 (Day-12 REVISION 3 live finding) |
| No double alert plane | Grafana unified alerting NOT enabled in parallel | Topic 3 decision matrix |
| Silence governance | Expiry mandatory; ticket in comment; expire post-drill; empty final query | Day-11 standard |
| Ticket discipline | `DAY12-LAB-001` if any suppression introduced; expect none | carry-forward |
| Evidence redaction | No raw IPs/hostnames; AM config = as-found route block, no URLs committed | fixed |
| helm `--set` hygiene | Install-time `--set` persists in release metadata; `helm get values` echoes it (adminPassword printed 2026-12-26) — rotate if echoed; never re-run those commands | Day-12 live finding |

---

## <a id="topic-1"></a>TOPIC 1 — The `absent()` Problem Class: Why `up == 0` Is Not Enough

### 1.1 `up` semantics — precisely

**Analogy / story:**
Prometheus ek security guard hai jo har scrape interval (**30s** in kps-plan-lock; 15s reading-pedagogy was an erratum) pe har darwaze (target) pe knock karta hai. Darwaza khula → `up=1`. Darwaza band → `up=0`. Lekin agar darwaza hi gayab ho gaya (building demolished), guard ko pata hi nahi chalta ki darwaza tha. Wo sirf listed darwazon ka log rakhta hai.

**Plain definition:**
`up` per-scrape binary metric from the scrape engine. One series per target: `up{job="…", instance="…", …}`.

| Scenario | `up` behavior | Series state |
|---|---|---|
| Target healthy, scrape OK | `up = 1` | series present, fresh |
| Target in SD, scrape refused (conn refused/timeout/5xx) | `up = 0` | series present, value 0 |
| Target removed from SD (scale-to-0, svc/selector deleted) | **NO `up` series emitted** | series goes stale; queries return empty |
| Target never in SD | NO `up` series | nothing to query |

**Staleness markers:** When a target disappears from SD, Prometheus marks its series stale. The default **5m lookback** bounds how long stale samples are visible to queries. (Exact v3.17.0 behavior/config keys: verify on docs — do not hard-assert minute-precision in the journal; record observed T-series disappearance during the drill.)

**Day-11 empirical anchors (verified live 2026-12-26):**

```text
9999 targetPort drill:  T0 06:49:16Z → TargetDown firing 06:55:05Z (~5m49s = for:5m + eval alignment)
                        (first short window 06:46:13Z never fired — pre-dampener)
scale-to-0 experiment:  NO up series observed at all → up == 0 could never match
```

**Common confusion one-liner:**
`up == 0` matlab target list mein hai, scrape fail ho raha hai. Dono hi absent hain to koi row nahi.

**What breaks in prod:**
Sirf `up == 0` wala stack SD-removal events (Scale-to-0, misconfigured ServiceMonitor, wrong labels) pe **blind** — series hi nahi, alert hi nahi. Day-11 live proof.

---

### 1.2 The three queries and what each fires on

**Analogy:** Teen alarm types — darwaza khulne se inkaar karta hai (`up == 0`), darwaza hi list se gayab (`absent()`), poore window se gayab (`absent_over_time()`).

| Query | Fires when | Result labels | Use case |
|---|---|---|---|
| `up == 0` | In SD, scrape failed | Full original labels | scrape-refused |
| `absent(up{job="kube-state-metrics"})` | Zero matching series at instant | equality-selector labels only (`{job=…}`) | target vanished |
| `absent_over_time(up{job="kube-state-metrics"}[5m])` | Zero matching series over whole 5m window | equality-selector labels only | sustained absence |

**Critical trap — what labels does `absent()` actually carry?**
`absent()` copies **only the equality (`=`) matchers from the selector** (verified live 2026-12-26: `absent(up{job="kube-state-metrics"})` → `{job="kube-state-metrics"}`) — and **nothing else**: no metric name, no `instance`/`pod`/`namespace`, and `=~` matchers do **not** pass through. `{{ $labels.job }}` therefore renders (it was matched), but `{{ $labels.instance }}`/`namespace` render **empty**, and routing must never lean on more than what you matched with `=`. Safest: explicit `labels:` in the rule; annotations shouldn't depend on labels the selector didn't match:

```yaml
- alert: TargetAbsent
  expr: absent(up{job="kube-state-metrics"})
  for: 5m
  labels:
    severity: info
    job: kube-state-metrics      # ← explicit (improvement — NOT yet applied; see as-applied note)
    cluster: kind-dev            # ← explicit
  annotations:
    summary: "target absent: job kube-state-metrics"
    description: "absent(up{job=\"kube-state-metrics\"}) active for 5m — target gone from SD."
    runbook_url: "https://<runbook-host>/day-12-target-absent"
```

> **As applied 2026-12-26** (`lab/day-12/day12-rules.yaml`, CR `day12-lab-rules`, group `day12.alerts`, `interval: 30s`):
> - **07:26:58Z** — applied with `severity: info` (annotations use no template vars).
> - **12:20:30Z** — TargetAbsent fires (info); AM swallows it — stock chart **`InfoInhibitor`** (inhibits `severity="info"`) holds it suppressed for ~76 min. Sink: silence.
> - **13:36:46Z** — rule reload (apply) drops the info alert → InfoInhibitor exits → TargetAbsent delivered **un-inhibited, status=firing** (firing POST #1, info).
> - **13:39:46Z** — info fingerprint hits `endsAt` → AM expires it → **resolved POST** (`send_resolved: true` proven).
> - **~13:43Z** — bump to **`severity: warning`** (after two label-value typos, self-corrected on host), apply, CR generation 4.
> - **13:47:40Z** — **clean firing POST #3** (warning) after dampener re-arm; **13:52:40Z** — ksm restored → `up` returns → **resolved POST #4**. Rules page clear; AM empty.
> - Still missing: rule-side explicit `job`/`cluster`/`namespace` labels (annotations carry no `{{ }}` vars by design). Follow-up when the rules set is iterated.

**Common confusion one-liner:**
`absent()` sirf selector ke equality (`=`) labels daata hai (`{job="…"}` — verified); metric name aur dynamic labels missing — routing ke liye explicit `labels:` daalo, annotations dynamic labels pe na bharosa karo.

**What breaks in prod:**
No `job`/`cluster` on the alert → AM route matchers fail → alert lands in root receiver (today: **null** — i.e. nowhere).

---

### 1.3 `for:` interaction with each query

**Day-11 lesson restated:** dampener lives in the rule (`for:`), not inside the expression.

| Query | `for:` behavior |
|---|---|
| `up == 0`, `for: 5m` | Fires only if `up == 0` continuously for 5m |
| `absent(...)`, `for: 5m` | Fires only if zero-series holds continuously for 5m |
| `absent_over_time(...[5m])` | Window already in expr; adding `for: 5m` on top ≈ double delay — pick one |

**Worked example (honest, no invented precision):**

```text
scale-to-0 at T0
  → SD drops target; no new up samples
  → series marked stale (propagation on following eval cycles — typically fast for SD-removed targets; measure, don't assume)
  → absent(up{job="kube-state-metrics"}) returns 1 once zero series exist
  → for: 5m → pending → firing (T_fire recorded in the Day-12 drill)
Contrast anchor: Day-11 up==0 route T0 06:49:16Z → firing 06:55:05Z
```

**Common confusion one-liner:**
`absent_over_time(...[5m])` + `for: 5m` = effective ~10m delay. Choose one dampener.

**What breaks in prod:**
Double-dampening: real absence invisible for 10 minutes. Excessive `for:` on `absent()` is not "safer" — it's slower.

---

### 1.4 Day-11 empirical evidence — what we learned

| Drill | Method | Result | Lesson |
|---|---|---|---|
| Scrape-refused | Service `targetPort` → 9999 (kindnet: NP is a no-op) | `up == 0` present; **TargetDown firing 06:55:05Z** | `up == 0` works for refused scrapes |
| Pre-dampener hold | First window 06:46:13Z restored within seconds | never fired | Hold the broken state for the full `for:` |
| SD-absent | `kubectl scale deploy/kps-kube-state-metrics --replicas=0` | **NO `up` series at all** | `absent()` required |
| Notification | AM affected-alerts list showed `cluster="kind-dev"` | external labels visible at AM egress only | rules page ≠ AM payload |

**Rules-page labels vs AM labels:** The rules page shows rule `labels:` (+ severity) only; `external_labels` (`cluster: kind-dev`) are stamped at egress (AM / remote_write / federation). PromQL filters on `cluster` return **empty** — verified 2026-12-26. The AM affected-alerts list is the proof surface for external labels.

**Common confusion one-liner:**
`cluster` label rules page pe nahi dikhega; AM payload mein dikhega.

**What breaks in prod:**
Debugging "where is cluster label?" when it's egress-stamped — ends in false escalation to chart changes. It was never in the local query path.

---

### 1.5 Recording-rule hygiene

**Analogy:** Recording rule = spreadsheet me pre-calculated column. Alert rule = conditional formatting jo page karta hai.

| Aspect | Recording rule | Alert rule |
|---|---|---|
| Purpose | Pre-compute for dashboards/other rules | Detect → notify |
| Output | New time series | Alert state |
| Naming | `level:metric:operation` | PascalCase |
| Example | `service:http_requests:rate5m` | `TargetDown`, `TargetAbsent` |

**Day-11 pattern carry-forward:**

```yaml
- record: service:http_requests:rate5m
  expr: sum by (service) (rate(http_requests_total[5m]))
```

(Day-11 as-applied used `sum by (service)`; `by (namespace, service)` is the richer variant — prefer it in the next revision; decide, don't drift.)

**Interval alignment:** scrape 30s; rule group interval aligned at 30s (`day12.alerts` is explicit `interval: 30s`; Day-11 group relied on the effective 30s default). Misaligned rule intervals = query lag/doubling.

**Common confusion one-liner:**
Recording rule kisi ko page nahi karta; sirf query cost kam karta hai.

**What breaks in prod:**
Bina recording rules ke har dashboard refresh pe expensive `rate()+sum by()` doobara — Prometheus CPU burn.

---

### 1.6 Alert design checklist — what belongs in every stack

**Analogy:** Fire alarm (TargetDown), CO detector (TargetAbsent), heartbeat (Watchdog). Ek bhi missing → silent disaster class.

| Alert | Query | Severity | `for:` | Why |
|---|---|---|---|---|
| TargetDown | `up == 0` | warning (Day-11 as-applied) / critical if pager exists | 5m | Scraped but refusing |
| TargetAbsent | `absent(up{job="…"})` | **info (as applied)** | 5m | Gone from SD |
| Watchdog | `vector(1)`-style always-true (chart-managed) | info | none | Pipeline alive proof |

**Severity taxonomy:** info = observe, never page · warning = investigate, team channel · critical = human action **with a pager path** — critical bina path ke decoration hai.

**`runbook_url` mandatory** (placeholder `https://<runbook-host>/day-12-…` until real pages exist).

**`for:` for dampeners only** — cause-based alerts. SLO/burn-rate alerts pe NOT (Day-11 prohibition carried forward).

**Suppression ticket discipline:** `DAY12-LAB-001`+ if anything must be suppressed — expiry + owner mandatory; permanent silencing forbidden. Expect none in Day-12.

**Common confusion one-liner:**
`up == 0` aur `absent()` complementary hain — redundant nahi.

**What breaks in prod:**
Only-`up==0` stack = blind to SD-removal — exactly the Day-11 gap.

---

### 1.7 ASCII: `absent()` vs `up == 0` state machine

```text
┌───────────────────────────────────────────────────────────────────┐
│                  TARGET STATE × QUERY BEHAVIOR                    │
├──────────────────┬──────────────────┬──────────────────┬──────────┤
│ State            │ up == 0          │ absent(up{…})    │ a_o_t[5m]│
├──────────────────┼──────────────────┼──────────────────┼──────────┤
│ Healthy          │ 0 (no fire)      │ 0 (no fire)      │ 0        │
├──────────────────┼──────────────────┼──────────────────┼──────────┤
│ Refused          │ 1 (FIRE)         │ 0                │ 0        │
├──────────────────┼──────────────────┼──────────────────┼──────────┤
│ SD-absent        │ 0 ⚠️ BLIND SPOT  │ 1 (FIRE)         │ 1 (FIRE) │
├──────────────────┴──────────────────┴──────────────────┴──────────┤
│ ⚠️ If only up == 0 is monitored, SD-removal is INVISIBLE.          │
└───────────────────────────────────────────────────────────────────┘
```

---

### Topic 1 — Key Takeaways

1. `up` per-scrape; SD-removal → series stale → `up == 0` blind.
2. `absent()` carries only equality-selector labels (`{job="…"}`); instance/namespace/dynamic labels are ** absent-by-design** — set explicit `labels:` for routing; annotations must not depend on dynamic labels.
3. `absent_over_time` already windowed — don't double with `for:`.
4. Day-11 live proof: scale-to-0 → zero `up` series → TargetDown un-firable.
5. Recording rules: `level:metric:operation`, 30s-aligned.
6. Every stack: TargetDown + TargetAbsent + Watchdog; critical ⇒ pager path.
7. `for:` dampener in the rule, never in the expression.

### Topic 1 — Interview Questions

**Q1. `up == 0` kyun kaafi nahi?** Target SD se hat jaye to series hi nahi rehti; `up == 0` ka match karne ke liye series present honi chahiye. `absent()` missing series detect karta hai.
**Q2. `absent()` ka result kaisa?** Value 1 + sirf equality-selector labels (`{job="…"}` — live-verified 2026-12-26); metric name/instance/namespace missing. Routing ke labels `labels:` block mein daalo.
**Q3. `absent()` vs `absent_over_time()`?** Instant check vs window check; don't stack `for:` on the range version.
**Q4. Rules page pe `cluster` kyun nahi dikh ta?** Egress-stamped external label; AM payload mein dikhta hai.

---

## <a id="topic-2"></a>TOPIC 2 — Alertmanager Internals: Routing, Grouping, Inhibition, Silencing

### 2.1 Full AM lifecycle in pod (verified live 2026-12-26)

**Analogy:** Phone exchange — calls aati hain, routing table dekhti hai, group banati hai, suppress karti hai, receiver pe bhejti hai. `amtool` = technician handset, hamesha `--alertmanager.url=http://127.0.0.1:9093` ke saath.

**kps reality (chart 96.10.0):**
- AM app image: **`quay.io/prometheus/alertmanager:v0.35.1-distroless`** (chart default dump, 2026-12-26).
- AM pod sts: `alertmanager-kps-kube-prometheus-stack-alertmanager` (single replica, `replicas: 1`).
- Config comes from chart-rendered Secret consumed by the `Alertmanager` CR; verify live secret with `kubectl -n monitoring get secrets | grep -i alertmanager` — **do not assume the name** (Day-12 live finding).
- Chart reload path should be atomic (in-process), but **REVISION 3 helm upgrade recorded new config in release values without AM loading it** (see 2.7) — verify, don't trust.
- `amtool cluster show --alertmanager.url=…` → **`Cluster Status: disabled`** — verified (single-node; HA off; expected for lean dev).

| Action | Command (in-pod) | Status |
|---|---|---|
| Show loaded config | `amtool config show --alertmanager.url=http://127.0.0.1:9093` | ✅ verified |
| Query silences | `amtool silence query --alertmanager.url=http://127.0.0.1:9093` | ✅ verified (empty = clean) |
| Add silence | `amtool silence add … --duration=1h --comment='...' 'alertname="TargetDown"'` | ✅ verified (Day-11 twin `b42e720e-…`) |
| Expire silence | `amtool silence expire --alertmanager.url=… <id>` | ✅ verified |
| Cluster status | `amtool cluster show --alertmanager.url=…` | ✅ verified (`disabled`) |
| `amtool check-config` | — | verify on docs (unverified) |
| `--active` flag | — | **unsupported** (verified) |

**Common confusion one-liner:**
`amtool config show` *loaded* config dikhata hai, *desired* (helm-recorded) nahi. Ye do alag cheezen ho sakti hain.

---

### 2.2 Routing tree anatomy — and the verified kps stock route

**Analogy:** Airport baggage: root conveyor → airline chutes → carousel. `continue: true` = ek bag do chutes se guzar sakti hai; default pehla match jeetata hai.

**VERIFIED STOCK (amtool config show, 2026-12-26) — this is what every fresh kps install ships:**

```yaml
global:
  resolve_timeout: 5m
  # …chart defaults (smtp/slack/pagerduty URLs = empty defaults, no creds)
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

**Read this plainly:** fresh kps = **nothing is ever notified to anyone**. Alerts fire; the root route swallows them. That is a deliberate report-only baseline — acceptable for observing, **never acceptable for `critical`**.

**Stock inhibits** (namespace+alertname equality — narrow; a critical elsewhere in the same namespace+alertname suppresses lower severities of the same alertname). A hand-rolled example (`equal: [instance, cluster]`) is the *pattern*, not chart truth.

**`matchers:` vs `match:`:** modern key is `matchers:` (list, quoted values). `match:` is legacy — don't mix.

**`continue: true`:** after a matching child route, sibling routes are still evaluated. Default false.

**Worked example:** `TargetDown severity=warning` → root (`receiver: null`) → **swallowed** as stock. With Day-12 wiring: root → `webhook-sink` → POST → sink logs.

**Common confusion one-liner:**
`matchers:` PromQL nahi hain — label label literal match karte hain (`=`, `=~`).

**What breaks in prod:** Root null + no child coverage = **silent alerting** — everyone believes alerting works.

---

### 2.3 Grouping — `group_by`, `group_wait`, `group_interval`, `repeat_interval`

**Analogy:** 12 fire alarms ek building mein — `group_by: [building]` → 1 notification.

| Knob | Meaning | Effect |
|---|---|---|
| `group_by` | Which labels define a group | Same group → 1 notification |
| `group_wait` | Initial delay for NEW group | Wait for more alerts to join |
| `group_interval` | Delay for SUBSEQUENT alerts in existing group | Batching |
| `repeat_interval` | Re-notification for unresolved alerts | Anti-forget |

kps stock: `group_by: [namespace]`, 30s / 5m / **12h**. Day-12 lab overlay (in `lab/day-12/values-day12.yaml`) tightens to **10s / 1m / 1h** for faster drill signal — restore chart defaults at close-out if preferred.

**Worked example:** 12 `PodNotReady` warnings, one namespace, same alertname → 1 group → 1 notification. `group_wait: 30s` → first send at t=30s; 13th alert joining at t=20s rides free.

**am-formatter Go-templates** (verify exact variable list on docs for AM v0.35):
`.CommonLabels` · `.GroupLabels` · `.Alerts` (each: `.Status`, `.Labels`, `.Annotations`) · `.Status` · `.Receiver`. Default webhook payload is JSON carrying all of the above — the Day-12 sink parses exactly this.

**Common confusion one-liner:**
`group_wait` ≠ `group_interval`. New-group join window vs existing-group batch delay.

---

### 2.4 Inhibition rules

**Analogy:** Building ka main power gaya (critical) → har flat ka light switch alert mat bhejo (warnings).

**Semantics:** source alert active + target matches `target_matchers` + `equal:` labels match → target suppressed **automatically** while source is active.

**Stock kps inhibits** (verbatim in 2.2): critical→(warning|info), warning→info, InfoInhibitor pair — all `equal: [namespace, alertname]` (InfoInhibitor: `[namespace]`).

**Canonical example (illustrative, not chart truth):**

```yaml
inhibit_rules:
  - source_matchers: [severity="critical"]
    target_matchers: [severity="warning"]
    equal: [instance, cluster]
```

**Absent vs up==0 interplay:** mutually exclusive failure modes (one needs the series, one needs its absence) — inhibition between them is unnecessary. Inhibit **across** related alerts on the same entity (NodeDown ⊃ PodNotReady), not across disjoint ones.

| Inhibition | Silence |
|---|---|
| Automatic, state-based | Manual, time-bound |
| Disappears with the source alert | Independent expiry clock |
| Storm prevention | Maintenance/drill windows |

**Common confusion one-liner:**
Inhibition = "ye alert us alert ki wajah se hai, suppress" — silence = "main jaanta hoon, abhi mat bhejo".

**What breaks in prod:**
Overly broad inhibits (no/weak `equal:`) hide genuine warnings. Narrow always.

---

### 2.5 Silencing discipline (Day-11 standard carry-forward)

| Rule | Detail |
|---|---|
| Matchers exact | `alertname="TargetDown" instance="…"` — never bare namespace-wide |
| Expiry mandatory | `--duration=2h` style; never permanent |
| Comment = drill/incident + ticket | `DAY11-DRILL` precedent |
| Author | `--author=<handle>` |
| Post-drill expire | `amtool silence expire <id>` |
| Closing proof | empty `silence query` |

Day-11 executed standard (verified): UI silence `a5f1e166-…` (2h) + amtool twin `b42e720e-…` (1h) — both expired; final query empty.

**Silences vs inhibition vs `mute_time_intervals`:** one-off drill → silence · standing parent/child → inhibition · recurring window → mute_time_intervals · permanent noise → **fix the root cause**.

**Common confusion one-liner:**
Silence alert delete nahi karti — sirf notification rokti hai; alert Prometheus mein zinda rehta hai.

---

### 2.6 Watchdog / dead-man's switch

**Analogy:** Heartbeat monitor — agar heartbeat band, alarm baje. Watchdog = hamesha-firing alert.

- Stock route swallows it (`Watchdog → null`, verified 2026-12-26) — i.e. **today nobody is paged even if AM dies**; the "who watches the watcher" question is real.
- Design goal (roadmap follow-up, **not** Day-12 scope): Watchdog → real receiver; missing heartbeat = page. Don't fake this in Day-12; note it honestly.

**Common confusion one-liner:**
Watchdog "sab theek" prove karta hai — uski aabhaav hi sabse bada signal hai.

---

### 2.7 Config hygiene — and the Day-12 live finding (read this twice)

**Anti-pattern list:**

| Anti-pattern | Why bad | Correct |
|---|---|---|
| `kubectl edit` on AM config Secret | Operator/chart re-render overwrites | Chart values → `helm upgrade` |
| Raw AM config in evidence/git | URL/creds leak | As-found route block / summary table only |
| Grafana unified alerting as 2nd plane | Double-paging, split silence state | AM sole plane |
| Inline webhook URLs in git | Leak | values file + (if secret) k8s Secret, never plaintext in repo |
| **`helm upgrade` said "deployed" → assuming AM reloaded** | **REVISION 3 recorded the sink route in release values; AM still loaded stock config** (verified 2026-12-26; root cause pending — Secret render vs reload path) | **After every upgrade: `amtool config show` is the only truth**; if stale → check generated Secret → `rollout restart sts/alertmanager-kps-kube-prometheus-stack-alertmanager` |
| install-time `--set` secrets assumed private | `helm get values` echoes them (Grafana adminPassword printed 2026-12-26) | Treat release metadata as sensitive; rotate if echoed; avoid `--set` for secrets on repeat upgrades |

**Persistence note:** AM silences live in AM's own data (emptyDir in this lean install) — pod restart drops them. Day-11 drill silences were already expired; a restart loses nothing of value today. Plan drills accordingly; never restart AM mid-incident to "fix" config.

**Validation:** `amtool check-config <rendered-file>` — verify availability for v0.35.1 before relying.

**Post-upgrade verify block (add to your muscle memory):**

```bash
helm upgrade … # whatever change you intend
kubectl -n monitoring rollout status sts/alertmanager-kps-kube-prometheus-stack-alertmanager
amtool --alertmanager.url=http://127.0.0.1:9093 config show   # ← MUST reflect the change
kubectl -n monitoring logs sts/alertmanager-kps-kube-prometheus-stack-alertmanager --since=10m | tail -20
```

**Common confusion one-liner:**
`helm get values` = what was *recorded*; `amtool config show` = what AM *loaded*. Recording ≠ loading.

**What breaks in prod:**
Trusting the upgrade message → alerting silently unchanged → incident meets a null receiver. This is the exact 2026-12-26 REVISION-3 scenario (still open at save time; see errata).

---

### 2.8 ASCII: AM request flow

```text
Prometheus rule eval (pending → firing after for:)
        │ POST /api/v2/alerts
        ▼
┌─────────────────────────────────┐
│  ALERTMANAGER (v0.35.1)         │
│  1. receive                     │
│  2. inhibition rules            │
│  3. silences                    │
│  4. mute_time_intervals         │
│  5. group_by                    │
│  6. group_wait (10s lab / 30s)  │
│  7. route tree match            │
│  8. render (Go templates)       │
│  9. receiver                    │
│ 10. group_interval (1m lab)     │
│ 11. repeat_interval (1h lab)    │
│  ─ RESOLVED: resolve → receiver │
│    (send_resolved: true)        │
└───────────────┬─────────────────┘
                ▼
        webhook sink → 200 OK → stdout → kubectl logs = evidence
```

---

### Topic 2 — Key Takeaways

1. In-pod amtool; `--alertmanager.url` mandatory; `--active` unsupported.
2. **Stock kps = root `null` (verified) — alerts notify nobody.**
3. Chart default inhibits: critical→warning|info, warning→info, `equal: [namespace, alertname]`.
4. `group_*` knobs: new-group delay vs existing-group batch vs unresolved re-page.
5. Inhibition (auto, state-based) ≠ silence (manual, time-bound, expirable).
6. Watchdog stock-swallowed; delivery-based watchdog = follow-up, not Day-12.
7. **`amtool config show` after every helm upgrade — the only loaded-config truth (Day-12 live finding).**
8. `helm get values` echoes install-time `--set` secrets — treat as sensitive.

### Topic 2 — Interview Questions

**Q1. kps default route kya hai?** (verified) Root `receiver: "null"`, child Watchdog → null, 30s/5m/12h, `group_by: [namespace]` — nothing reaches a human.
**Q2. Inhibition vs silence?** State-based automatic suppression vs manual time-boxed mute with expiry.
**Q3. `group_wait` vs `group_interval`?** New-group join window vs existing-group batch delay.
**Q4. Config `kubectl edit` se kyun nahi?** Operator/chart overwrite — drift + silent loss; chart values → `helm upgrade`, then verify with `amtool config show`.
**Q5. `helm upgrade` deployed bolne ke baad kya verify karoge?** `amtool config show` (+ sts logs) — REVISION 3 ne config record kiya par AM stock par raha; recording ≠ loading.

---

## <a id="topic-3"></a>TOPIC 3 — Notification Wiring (In-Cluster, Honest) + Day-12 Operational Model

### 3.1 The decision matrix for THIS lab — option (a) chosen

| Option | Description | Verdict |
|---|---|---|
| (a) In-cluster webhook sink | ConfigMap-run python stdlib `http.server` (`do_POST` → stdout dump → 200 OK); Deployment+ClusterIP Service in `monitoring` | ✅ **CHOSEN 2026-12-26** (user decision) — `lab/day-12/webhook-sink.yaml`; evidence via `kubectl logs` |
| (b) GitLab CE Operations → Alerts | Ticket-adjacent sink in intranet GitLab | Not chosen — CE tier/availability never verified; revisit when wanted |
| (c) Grafana unified alerting | Parallel plane | ❌ REJECTED |
| (d) External SaaS (Slack/PagerDuty/email/webhook.site) | Outbound | ❌ REJECTED (intranet + payload contents) |
| (e) Document-only (null receiver) | Day-11 status quo | Fallback; not needed once sink verified |

> **Honesty note (2026-12-26, superseded same-day):** at save time, AM served stock config after REVISION 3 (recording ≠ loading). **Same day, after `rollout restart sts/alertmanager-kps-kube-prometheus-stack-alertmanager`: `amtool config show` → `receiver: webhook-sink` ✅ and delivery LIVE-PROVEN** — Drill A firing (13:47:40Z) / resolved (13:52:40Z); Drill B firing (14:04:45Z) / grouped resolve (14:10:45Z) — see `lab/day-12/Day-12-Lab.md`.

---

### 3.2 In-cluster webhook sink — as built (sketch + applied artifact)

Applied: `lab/day-12/webhook-sink.yaml` — ConfigMap `day12-webhook-sink` (python stdlib `sink.py`) + Deployment (1 replica, `runAsUser 65534`, `readOnlyRootFilesystem`, drop ALL caps, 5–50m CPU / 32–64Mi) + **ClusterIP** Service `:8080`, image `docker.io/library/python:3.12-alpine`. No credentials, no external egress, no host ports.

Core of the sink (trimmed):

```python
class H(BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', '0') or 0))
        data = json.loads(body or b'{}')
        print(f"[{ts}] POST {self.path} alerts={len(data.get('alerts', []))} recv={data.get('receiver')}")
        for a in data.get('alerts', []):
            lab = a.get('labels', {})
            print("  - alertname=%s severity=%s status=%s cluster=%s instance=%s ns=%s"
                  % (lab.get('alertname'), lab.get('severity'), a.get('status'),
                     lab.get('cluster'), lab.get('instance'), lab.get('namespace')))
        ...  → 200 OK, response 'ok'
```

**AM → sink route (chart values overlay, `lab/day-12/values-day12.yaml`):**

```yaml
alertmanager:
  config:
    route:
      receiver: "webhook-sink"        # was: "null"
      group_by: [namespace]
      group_wait: 10s
      group_interval: 1m
      repeat_interval: 1h
      routes:
        - receiver: "null"            # Watchdog preserved quiet
          matchers: [alertname="Watchdog"]
          continue: false
    receivers:
      - name: "null"
      - name: "webhook-sink"
        webhook_configs:
          - url: "http://day12-webhook-sink.monitoring.svc:8080/alert"
            send_resolved: true
```

**Common confusion one-liner:** Sink ClusterIP hai — AM same namespace/cluster mein hai; DNS `day12-webhook-sink.monitoring.svc` resolves in-cluster; koi NodePort/hostPort nahi.

**What breaks in prod:**
Sink permanently down → AM retries (verify backoff on docs). Watchdog-to-sink (follow-up) is "who watches the sink" answer.

---

### 3.3 `send_resolved` semantics

`send_resolved: true` (webhook default true — verify on docs): alert clears → `.Status = "resolved"` POST. Capture **both** phases.

```text
FIRING:    […] POST /alert alerts=1 recv=webhook-sink
           - alertname=TargetAbsent severity=info status=firing cluster=kind-dev …   (13:36:46 — un-inhibited on reload; side door)
RESOLVED:  […] POST /alert alerts=1 recv=webhook-sink
           - alertname=TargetAbsent severity=info status=resolved cluster=kind-dev …  (13:39:46 — AM endsAt expiry; send_resolved works)
           - alertname=TargetAbsent severity=warning status=firing cluster=kind-dev …  (13:47:40 — clean run)
           - alertname=TargetAbsent severity=warning status=resolved cluster=kind-dev … (13:52:40 — ksm restored; clean resolve)
```

**Common confusion one-liner:**
`send_resolved: false` → resolved message kabhi nahi; on-call thinks incident still open.

---

### 3.4 Alert → ticket narrative

`runbook_url` placeholder (`https://<runbook-host>/day-12-target-absent`) until real pages exist. Suppressions/exceptions → `DAY12-LAB-00N` + expiry + owner. Expect **none** today. Placeholder → real URL rename = documented close-out step, not silent edit.

---

### 3.5 Operational model going forward

| Environment | Allowed severities | Paging? | Review |
|---|---|---|---|
| dev | info + warning | ❌ | weekly "what fired and why" |
| stage | info + warning + critical (audit) | team channel | burndown |
| prod | critical ⇒ **pager path mandatory** | ✅ | on-call |

**AM config flow:** edit values → `helm template` (review) → `helm upgrade --version 96.10.0` → **`amtool config show`** (verify loaded) → sts logs (reload lines) → journal.

**Silence governance:** expiry mandatory · comment = `<TICKET> <reason>` · author set · weekly audit · permanent problems get permanent fixes.

**Weekly review:** firing history (Prometheus Status → Alerts) → silences currently active (`amtool silence query`) → sink logs (`kubectl logs deploy/day12-webhook-sink`) → classify true positive / noise / missing rule → fix, ticket, or inhibit.

**AM self-monitoring:** `amtool cluster show` (this install: `disabled` — single node, fine for lab) + real watchdog delivery = follow-up day. Do not fake completeness.

---

### 3.6 360° evidence chain update

```text
DAY 1–11:  commit → digest → scan → deploy → runtime watch
DAY 12:    commit → digest → scan → deploy → runtime watch → AM notification received
                                                             (sink log: firing + resolved)
```

One sentence each: Day-5 Kaniko/Trivy (digest) → Day-7 dotenv handoff → Day-8 ZAP → Day-9 runtime watch → **Day-12 last-mile "a human knew"**. Day-10 ArgoCD and Day-12 AM config share one discipline: **render → review → apply (helm) → verify loaded state (`amtool config show` / `argocd app get`)** — never trust the "deployed" message alone.

---

### 3.7 ASCII: Day-11 → Day-12 drill comparison

```text
DAY 11 — up==0 path (targetPort 9999)
T0 06:49:16Z → firing 06:55:05Z → AM (receiver: null!) → swallowed
LESSON: rule path works; nobody notified.

DAY 12 — absent() path (scale-to-0; restore immediately after)
T0    kubectl scale deploy/kps-kube-state-metrics --replicas=0
T+    SD drop → NO up series → absent(up{…}) → 1
T_f   TargetAbsent PENDING → (for: 5m) → FIRING   [T_fire = drill timestamp]
      AM → webhook-sink → sink POST (if loaded-config verified)
T_r   scale --replicas=1 → up=1 → TargetAbsent RESOLVED → resolved POST
LESSONS: absent() closes SD-removal class; sink proves last-mile; verify loaded config.
```

---

### Topic 3 — Key Takeaways

1. In-cluster sink chosen (option a) — no external SaaS, ever, for this lab.
2. `send_resolved: true` — capture firing AND resolved.
3. dev = info+warning, no pager; prod critical ⇒ pager path.
4. Config via values + `helm upgrade`; **verify loaded** via `amtool config show`.
5. Silences: expiry + ticket + expire + empty final query.
6. 360°: …→ runtime watch → **notification received**.
7. ArgoCD (Day-10) and AM (Day-12): same render-review-apply-verify discipline.
8. Helm release metadata echoes install-time `--set` secrets — treat as sensitive.

### Topic 3 — Interview Questions

**Q1. External SaaS kyun reject?** Intranet + payload (pod/instance identities). Option (a) only.
**Q2. `send_resolved` false kiya to?** Resolved kabhi nahi jayega; on-call confused.
**Q3. Prod critical bina pager path?** Decoration — document or fix, never pretend.
**Q4. AM config change ke baad sabse pehla verification?** `amtool config show` (+ sts logs) — upgrade success ≠ loaded config.
**Q5. 360° chain me Day 12 ka link?** "AM notification received" — metrics exist → human knew; sink logs are the evidence.

---

## <a id="gotchas"></a>Top 6 Interview Gotchas for Day 12

| # | Beginner confusion | Wrong answer | Right answer | Why in prod |
|---|---|---|---|---|
| 1 | "Alert fired, alerting works" | Rule hai, AM mein gaya, sab theek | Receiver `null` → void. **`amtool config show` verifies loaded route** | Everyone believes alerting works; rot compounds |
| 2 | "`absent()` labels deta hai" | `{{ $labels.job }}` kaam karega | equality-selector labels only; metric/dynamic labels missing — explicit `labels:` for routing | Route/annotations silently break |
| 3 | "Silence = problem solved" | Permanent mute | Silences **expire**; permanent problems get permanent fixes; `expire` + empty query = proof | Blindfold incidents |
| 4 | "Grafana alerting bhi on karo" | Double coverage | Double paging, split silences — AM sole plane | Trust erosion, MTTR up |
| 5 | "in-pod amtool bina flags chalega" | Auto-detects AM | `--alertmanager.url=http://127.0.0.1:9093` **mandatory**; `--active` unsupported (v0.35.1 — verified) | Drill evidence incomplete |
| 6 | "helm upgrade → done" | deployed = reloaded | **REVISION 3 (2026-12-26): overlay recorded, AM loaded stock.** `amtool config show` alag check hai | Silent config no-op; incident vs null receiver |

---

## <a id="lab"></a>Lab Pointer — 30–45 min, dev-first, reproducible

> **Execution honesty:** Reading ≠ execution. Journals AFTER execution. Day-12 drills are **pending at save time**.

### Step 1 — Preflight

```bash
kubectl config current-context          # kind-dev
kubectl -n monitoring get pods          # all Running
kubectl -n monitoring get prometheuses,alertmanagers,prometheusrules -o yaml > /tmp/day12-pre.yaml
```

### Step 2 — `day12-rules.yaml` (as applied)

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: day12-lab-rules
  namespace: monitoring
  labels:
    release: kps
spec:
  groups:
    - name: day12.alerts
      interval: 30s
      rules:
        - alert: TargetAbsent
          expr: absent(up{job="kube-state-metrics"})
          for: 5m
          labels:
            severity: warning   # applied 2026-12-26 (info suppressed by stock InfoInhibitor); NOTE: explicit job/cluster/namespace labels = recommended next revision (not applied)
          annotations:
            summary: "target absent: job kube-state-metrics"
            description: "absent(up{job=\"kube-state-metrics\"}) has held for 5m — target gone from SD (scaled to 0 / config removed), NOT merely refused."
            runbook_url: "https://<runbook-host>/day-12-target-absent"
```

```bash
# promtool via CR→rulefmt extraction (verified pattern)
python3 -c "import yaml,os; d=yaml.safe_load(open(os.path.expanduser('~/DevSecOps-in-10days-GitLab-/lab/day-12/day12-rules.yaml'))); open('/tmp/day12-rulefmt.yaml','w').write(yaml.safe_dump({'groups': d['spec']['groups']}))"
kubectl -n monitoring exec -i prometheus-kps-kube-prometheus-stack-prometheus-0 -c prometheus -- \
  promtool check rules /dev/stdin < /tmp/day12-rulefmt.yaml
# → SUCCESS: 1 rules found   (verified 2026-12-26)
kubectl apply -f ~/DevSecOps-in-10days-GitLab-/lab/day-12/day12-rules.yaml
kubectl get prometheusrule -n monitoring day12-lab-rules    # created ✅ (2026-12-26)
# verify: Status → Rules shows day12.alerts / TargetAbsent (state inactive while ksm up)
#         reload log: "Completed loading of configuration file … rules=93ms" (07:26:58Z ✅)
```

### Step 3 — AM audit (read-only; baseline before changes)

```bash
amtool() { kubectl -n monitoring exec -i alertmanager-kps-kube-prometheus-stack-alertmanager-0 -c alertmanager -- amtool --alertmanager.url=http://127.0.0.1:9093 "$@"; }
amtool config show                      # as-found: root null route (block in Topic 2.2) — 2026-12-26 verified
amtool silence query 'alertname="TargetDown"'   # EMPTY — Day-11 silences expired ✅
amtool cluster show                     # Cluster Status: disabled ✅
```

As-found summary table for the journal (no URLs/secrets — route block only). **NO changes pushed yet at audit time.**

### Step 4 — Wire (decision already made 2026-12-26: in-cluster sink)

```bash
kubectl apply -f ~/DevSecOps-in-10days-GitLab-/lab/day-12/webhook-sink.yaml
kubectl -n monitoring rollout status deploy/day12-webhook-sink
helm get values kps -n monitoring > /tmp/day12-values-pre.yaml    # backup
helm list -n monitoring                                            # release kps, chart 96.10.0 ✅ (REV≥3)
helm upgrade kps prometheus-community/kube-prometheus-stack --version 96.10.0 \
  -n monitoring \
  -f ~/DevSecOps-in-10days-GitLab-/lab/day-11/values-kind-dev.yaml \
  -f ~/DevSecOps-in-10days-GitLab-/lab/day-12/values-day12.yaml \
  --reuse-values --wait
kubectl -n monitoring rollout status sts/alertmanager-kps-kube-prometheus-stack-alertmanager
amtool config show    # ← REVISION 3: STILL STOCK (2026-12-26, open) — must pass before drills
```

**Do NOT proceed to drills until `config show` prints `receiver: webhook-sink`.**

### Step 5 — Drill A (absent path)

```bash
kubectl -n monitoring scale deploy/kps-kube-state-metrics --replicas=0   # deliberate, dev-only
# verify: up{job="kube-state-metrics"} → EMPTY (UI/API); TargetDown stays INACTIVE
#         day12.alerts → TargetAbsent → pending → (for: 5m) → FIRING   (record T0/T_fire)
kubectl -n monitoring logs deploy/day12-webhook-sink --tail=10           # expect firing POST (after verify fix)
kubectl -n monitoring scale deploy/kps-kube-state-metrics --replicas=1   # restore immediately
# verify: up → 1; TargetAbsent → resolved; sink logs resolved POST
```

### Step 6 — Drill B (up==0 through the notification path — NO silences)

```bash
kubectl -n monitoring patch svc kps-kube-state-metrics --type=json \
  -p='[{"op":"replace","path":"/spec/ports/0/targetPort","value":9999}]'
# up → 0; TargetDown pending → firing (~6m); sink POST; restore targetPort="http"; resolve POST
```

### Step 7 — Teardown or keep (decision)

Keep sink (ClusterIP, internal, zero creds) if you want ongoing delivery evidence; else `kubectl -n monitoring delete -f webhook-sink.yaml` **and** revert the AM overlay via another `helm upgrade` (remove `-f values-day12.yaml`). Document the decision in the journal either way.

### Step 8 — Evidence

`lab/day-12/Day-12-Lab.md` — preflight/backup, rules applied + promtool output, AM as-found block, both drills with dual-base timestamps, sink log lines (instance labels redacted), keep/delete decision, `DAY12-LAB-001` (or none), README Day-12 row flip, **commit pending explicit go**.

---

## <a id="closing"></a>Commute Tip + Closing Mental Model

**🎧 3 passes:** (1) Glossary + Topic 1 — `absent()` class; (2) Topic 2 — verified stock config + the REVISION-3 lesson; (3) Topic 3 — sink decision + lab steps.

**Closing mental model:**

> Day 12 = `absent()` se SD-removal blind spot band karo, `amtool` se AM ke phone exchange ko as-found audit karo (root `null` — verified), aur in-cluster sink ke saath last-mile delivery prove karo — bina external SaaS, bina permanent silence, bina double plane. Metrics exist karna kaafi nahi; **kisi ko pata chalna chahiye** — aur "deployed" kabhi bhi "loaded" ka proof nahi hai.

---

## <a id="recap"></a>One-page Recap

| Concept | One line | Yaad rakho |
|---|---|---|
| `up` | Scrape-engine binary | SD-removal → series stale → no row |
| `up == 0` | Refused-but-present | fires, needs series |
| `absent()` | No series ⇒ 1 | `=` matcher labels only (`{job=…}`) — explicit `labels:` for routing |
| `absent_over_time()` | Windowed | don't stack `for:` |
| Day-11 empirical | 9999 drill fired 06:55:05Z; silences expired | first window 06:46:13Z = dampener lesson |
| Day-12 rule | `day12-lab-rules` → TargetAbsent, severity **warning** (bumped 2026-12-26) | explicit job/cluster/namespace labels; **InfoInhibitor lessons** in journal |
| kps stock route | root **null**, Watchdog→null, 30s/5m/12h (verified) | nothing notifies anyone |
| Stock inhibits | crit→warn/info, warn→info, `[namespace,alertname]` | narrow by design |
| `amtool` | `--alertmanager.url` mandatory; `--active` unsupported | v0.35.1 verified |
| `amtool cluster show` | `Cluster Status: disabled` (single-node) | fine for lab |
| Grouping | `group_by`=[namespace]; wait/interval/repeat = 30s/5m/12h stock | Day-12 overlay: 10s/1m/1h |
| Silences | expiry + ticket + expire + empty query | Day-11 standard |
| Config hygiene | values → `helm upgrade` → **`amtool config show`** | REVISION 3: recorded ≠ loaded |
| `helm get values` | echoes install-time `--set` | Grafana adminPassword printed — rotate if echoed |
| Sink | python stdlib echo-receiver, ClusterIP, 1/1 Running | evidence = `kubectl logs` |
| 360° chain | …→ runtime watch → **notification received** | Day-10: same discipline as ArgoCD |
| Redaction | no raw IPs; silence IDs OK; config = route block only | fixed |
| Commit | Day-11 + Day-12 pending explicit go | host untouched |
