# 📝 Prompt Used — Day 11 Reading

> Saved for reference. For the Day 11 commute guide: **the metrics plane on Kubernetes — kube-prometheus-stack, TSDB, PromQL, recording/alerting rules, Alertmanager ≥ 0.27 — across three lean kind clusters.**
> **Why this rewrite:** the previous Day-11 prompt (2026-12-25) was a dense expert spec-sheet; the resulting v1/v2 readings assumed Prometheus knowledge the reader didn't have (user feedback 2026-12-25: *"Never got the core concepts like i dont have that much knowledge aboyt these things"*). Day-11 prompt + both Day-11 readings were **deleted 2026-12-25 at the owner's request** to redo from zero. This prompt is the from-scratch version: same series DNA as Day-1→10, **beginner-proof teaching layer on top**, all plan locks intact. Old artifacts archived at `~/day-11-archive-2026-12-25/`.
> **State at write-time (2026-12-25):** Day-11→14 plan **FINAL** (`docs/Day-11-14-Observability-Plan.md`, pushed). Day-11→14 execution **NOT started** — no helm installs, no clusters touched for Day-11 yet. Every pin below is write-time; **re-verify live at lab time (`helm show chart`) — never from memory.**
> **Host reality:** shared intranet VM — **62 GB RAM / 16 cores** (not 16 GB). kind API ports **6443 dev / 6444 stage / 6445 prod**. Registry HTTP **:3050**; GitLab web **:3000** (Grafana's default port clashes — no host ports, port-forward only).
> **Day-11 budget:** ≤ 2 GB incremental RAM across the full dev-first install; measure with `free -g` before any install; stage/prod helm-manual.
> Host-name-free document (post 2026-12-16 rule); placeholders `<placeholders>` everywhere; never real IPs/hosts/tokens.

> **⚠️ ERRATA / beginner traps to call out and TEACH against (do NOT copy as "facts of how it works"):**
> 1. **"Prometheus app se metrics push leta hai"** — WRONG. Prometheus **scrapes** (pull): it calls each target's `/metrics` every N seconds. The app can only expose an endpoint; it cannot call Prometheus. This one fact explains targets, scrape configs, `up{}`, and network reachability.
> 2. **"Grafana hi Prometheus hai"** — WRONG. Grafana = the TV (query + render). Prometheus = the thing that collects + stores. All-green dashboards + dead Prometheus = silence — hence Watchdog/meta-monitoring (Day-14 drills; Day-11 = mention only).
> 3. **"kube-prometheus-stack se aadha Targets page DOWN — cluster toot gaya"** — NO. kind has **no etcd / scheduler / controller-manager / kube-proxy metrics endpoints**. The fix is values (`kubeEtcd.enabled=false`, `kubeScheduler.enabled=false`, `kubeControllerManager.enabled=false`, `kubeProxy.enabled=false`), not panic. DOWN-noise ≠ broken cluster.
> 4. **"histogram se seedha p95 mil jaata hai"** — NO. `rate()` per-bucket series → `sum by (le)` → `histogram_quantile(0.95, …)`. And for a *latency SLI* the SRE-correct tool is **bucket-ratio good/total** (Day-12), never `histogram_quantile` (dashboards only).
> 5. **"SLO/burn alert me hamesha `for:` lagao"** — **FORBIDDEN for burn-rate/SLO alerts** (verbatim lock; Workbook omits duration there — the short window does the job). `for:` belongs to cause-based alerts only. Detail = Day-12; here it is a printed prohibition + one-line pointer.
> 6. **"kube-state-metrics = mere app ke metrics"** — NO. kube-state-metrics = **Kubernetes object** state (pod phase, replica counts, restarts). Your app's metrics come from **your instrumentation**. Different jobs.
> 7. **"Prometheus me data hamesha rehta hai"** — NO. Retention is the contract: **dev 48h / 2 GB; stage+prod 24h / 1 GB** (plan-locked time+size caps). Dashboards over >48h of dev = empty.
> 8. **"Ek Grafana sab clusters ko"** — NOT today. **3× per-cluster Grafana** (Thanos/single-pane = later, not this series' hands-on). `external_labels: cluster=kind-dev|kind-stage|kind-prod` is set Day-11 so a future central view needs no relabel history.
> 9. **"Alertmanager = email/Slack bhejne wala"** — It is a **routing brain**: grouping, inhibition, silences, repeat intervals, receivers. Notifications are the output, not the job. Root receiver = `null` by design ("no match → no page").
> 10. **"Watchdog set hai to alerting safe hai"** — Watchdog proves the rule path *can* fire; it is a heartbeat you must also watch. Mention-only Day-11; full drill = Day-14 (P1, locked).
> 11. **"PromQL SQL jaisa hai"** — Not a query language over rows; it's vector math over time series. `by/without` = GROUP BY; `rate()` = per-second delta of a monotonic counter; instant vs range vectors behave differently in binary ops.
> 12. **"`for:` laga diya to alert late aayega, woh fine hai"** — Not fine: `for: 10m` on a 5-minute burn window delays the page past the budget-consumption decision point (see #5). Teach `pending → firing` timeline honestly.

---

Act as a **Senior Cloud-Native / SRE Architect who is also a patient teacher**. Write a comprehensive, beginner-proof study guide for my 2–3 hour commute. **Assume I know Docker, Kubernetes, Linux, and CI/CD well (I've completed Day 1 (Git internals, GitLab Omnibus, Runner executors, Docker networking), Day 2 (CI/CD core, groups/subgroups, `needs`, artifacts, dotenv), Day 3 (`include`/`extends`/`!reference`, DAG, central templates SemVer v1.3.0), Day 4 (Gitleaks hard gate + SonarQube CE quality gates), Day 5 (Kaniko builds, Trivy + consumer hard gate, Kubescape NSA 95%), Day 6 (Vault server mode 2.2.2, JWT/OIDC handshake, kind RBAC, kubeconfigs in Vault KV), Day 7 (Build Once/Promote Anywhere — digest handoff, manual stage/prod gates, 3 kind clusters), Day 8 (ZAP digest-tied DAST, non-prod only), Day 9 (Falco modern-eBPF, admission disabled/Ignore), Day 10 (Phase-2 pull GitOps — digest bump in deploy repo = promotion)**) — reference them **by name only**, never re-explain.

**But assume ZERO Prometheus, Grafana, Alertmanager, or PromQL knowledge.** Do not "skip the obvious" — the obvious is exactly what I don't know yet. **The acceptance test for Topic 1:** after reading it, I can (a) say what a metric is and why the app must expose it, (b) explain pull vs push with one sentence, (c) draw app → Prometheus → Grafana → me from memory, (d) not confuse Grafana with Prometheus.

**Teaching protocol — EVERY concept, in this order:** ① analogy/story → ② plain definition → ③ exact mechanism/config → ④ **one worked numeric example** (real-looking numbers, e.g. counter 1042→1058 over 15 s ⇒ `rate() ≈ 1.07 req/s`; histogram bucket `le="0.3"` counting 940 of 1000 requests ⇒ 94% under 300 ms) → ⑤ "common confusion" one-liner → ⑥ what breaks in prod.

Language: **Hinglish (Hindi+English) + technical English, easily understandable** — whiteboard-to-junior register: short sentences, zero corporate filler. Use **tables for every comparison**, **ASCII diagrams for every flow**. Unverifiable flags/values/fields get the marker **"verify on docs"** — never guess, never invent version numbers.

**Voice examples (match this register — do NOT drift into spec-sheet tone):**
- "Dekho, Prometheus ek aadmi ki tarah hai jo har 15 second pe tumhare app ke darwaze (`/metrics`) pe jaake poochta hai — *bhai, kya haal hai?*"
- "`counter` matlab ek number jo sirf badhta hai — jaise gaadi ka odometer. Reset sirf restart pe."
- "Alert aaya aur 3 din tak dekha hi nahi? To woh alert nahi tha — woh noise tha. Isliye `for:` sochke lagate hain."

**Read-me-first glossary (mandatory, front of guide — 25 items, one plain line each, Hinglish):** metric · time series · label · scrape · target · counter · gauge · histogram · summary · TSDB · WAL · block/head · retention · cardinality · scrape interval · recording rule · alerting rule · pending vs firing · route · receiver · group_by · inhibition · silence · SLI/SLO/error budget · port-forward. The rest of the guide uses these words **exactly** this way.

**Accuracy guardrails (do not violate):**
- Pin everything; never `:latest`. Write-time pins (2026-12-25), each marked **"verify on docs"** for lab-time re-check via `helm show chart`: kube-prometheus-stack chart from **`prometheus-community`** (`https://prometheus-community.github.io/helm-charts`; re-verify at lab; Prometheus **3.x** line is current — native histograms stable, lab stays classic). Alertmanager **≥ 0.27** — `matchers:` list syntax primary; legacy `match`/`match_re` = note-only. `promtool` + `amtool` ship in the images. `kindest/node:v1.31.4`.
- kind reality (fact, not hedge): no etcd/scheduler/controller-manager/kube-proxy metric endpoints → set `kubeEtcd.enabled=false`, `kubeScheduler.enabled=false`, `kubeControllerManager.enabled=false`, `kubeProxy.enabled=false` or Targets = permanent DOWN noise.
- Plan fidelity (non-negotiable): **TSDB caps dev 48h / 2 GB; stage+prod 24h / 1 GB** · single replicas · CPU requests ≤100m · **no host ports** (Grafana :3000 vs GitLab :3000 clash) · port-forward is the ONLY UI path · **`external_labels.cluster=kind-dev|kind-stage|kind-prod` on all 3 clusters** · **3× Grafana per-cluster (Thanos = later, not hands-on)** · stage/prod installs **helm-manual** · monitoring GitOps on dev = **Day 13**, not now · Day-11 installs **kube-prometheus-stack ONLY** (no Loki/Tempo/Alloy hands-on).
- Forward pointers = **one line each, ending "— Day-12 detail." or "— Day-13 detail." / "— Day-14 detail."** If you write a second sentence, you've failed the pointer rule. Burn table (14.4×/6×/1×) + bucket-ratio SLI + exemplar storage mechanics = Day-12/13, pointer-only.
- **`for:`-on-burn-alert prohibition verbatim:** "Burn-rate/SLO alerts MUST NOT carry `for:` — the Workbook omits duration there; the short window does the job." Print it exactly, once, in Topic 3.
- Chart repos honesty: Loki/Tempo/Grafana charts moved to **`grafana-community`** (cutoff 2026-01-30); **Alloy stays in `grafana`** (GA v1.23.0 / chart ≥1.17.0); **kube-prometheus-stack stays in `prometheus-community`** — Day-11 docs may name both repos once; Day-11 installs only kube-prometheus-stack.
- No real hostnames/IPs/registry URLs/tokens — `<placeholders>` everywhere; committed-evidence redaction rule applies.
- Hinglish voice consistent with Day-9/10 (read them for register); tables + ASCII diagrams; never "Always/never/production-ready" absolutist claims — "verify on docs" instead.
- If anything here conflicts with `docs/Day-11-14-Observability-Plan.md` (FINAL), **the plan wins** — note it at the top of the output, don't paper over it.

**Context (locked decisions — do NOT contradict):**
- 3 kind clusters (dev/stage/prod) — lean per-env stacks; dev-first (install dev, verify, then stage/prod helm-manual); falco/kubescape untouched; stage/prod get **Prom+Grafana only**; stage/prod Loki/Tempo **off unless user flips**.
- Apps: python-order-service (FastAPI, 8080, UID 10001, `/health`) is the target of every lab drill — mention-name only, full instrumentation = Day-12.
- Promotion flow: Phase-2 GitOps (digest bump = promotion) untouched; Day-11 changes nothing about deploys.
- Assumed-done prerequisites for lab: Day-6 Vault lab (kubeconfigs in KV), Day-7 (3 clusters exist!) — guide must stay valid even if labs were never run (reading ≠ execution evidence).
- Known exclusions (one line each, no detail): Pyroscope/continuous profiling · OnCall/PagerDuty/OpsGenie · tail-sampling hands-on · Thanos/Mimir hands-on · Beyla/OBI · K8s events→Loki (stretch).

---

## REQUIRED 3 TOPICS (series-standard shape; do NOT add a 4th or 5th)

### 1. Metrics Foundations — Zero se: why metrics, the pillar, the math
- **Why "green on my machine" dies silently:** the 2 AM question every app must answer; metrics as the cheapest aggregated signal (counters compress; logs don't)
- **Pillars in order (metrics → logs → traces) and why** — one paragraph each, no sermon; Day-11 = metrics only
- **Four golden signals** (latency/traffic/errors/saturation — each with a python-order-service one-liner); **RED vs USE** decision rule (RED = request-driven services → order-service; USE = resources → node-exporter); **saturation taxonomy** (utilization vs saturation vs errors — one analogy each)
- **Metric types** — counter (odometer; `_total` naming; monotonic; resets only on restart) · gauge (bathroom scale; memory/temperature) · histogram (`_bucket`/`_sum`/`_count`; `le="…"` boundary semantics; how p95 falls out of buckets; classic vs native — one line, Day-12 pointer for native) · summary (client-side quantiles — usually the wrong choice for SLOs; say why) · staleness & `rate()` behavior across resets (worked example with real numbers)
- **Labels & cardinality, taught slowly:** series = ∏(label value counts); worked explosion: `http_requests_total{method×status×endpoint×pod}` = N series → add `request_id` → RAM death; **the raw-path footgun** (`/orders/12345` vs `/orders/{id}`); **cardinality defence:** `relabel_configs` (keep/drop/replace/hashmod), `metric_relabel_configs` vs scrape-time, **`sample_limit`** guardrail, TSDB Stats as diagnosis tool — lab does this in Day-13; theory today
- **TSDB internals lifecycle diagram (ASCII):** scrape → WAL (crash safety) → head (recent hours, RAM/mmap) → compaction → persistent blocks on disk; **time+size retention** (dev 48h / 2 GB — which cap hits first is the interesting bit — explain with numbers); "why cardinality kills" (bytes per sample × active series)
- **PromQL taught as a tiny vector language:** instant vs range vectors (`http_requests_total[5m]` = set of samples), `rate/irate/increase` (worked: 1042→1058 in 15 s ⇒ rate ≈ 1.07/s, increase ≈ 16) · `by/without` (analogous GROUP BY) · binary ops & vector matching (`on/ignoring/group_left` — SQL JOIN analogy) · `histogram_quantile` broken into 3 baby steps · subquery `[5m:1m]` (one line) · `offset`/`@` · `avg_over_time` · `absent()` (explain: **silence ≠ absence** — the missing-target problem) · `topk` · compact **cheat table** (query | what it answers | when you'll use it — 12 rows)
- 1 ASCII diagram: request flow (app `/metrics` ← Prometheus scrape → TSDB → Grafana / rules → Alertmanager) + 1 cardinality-explosion diagram (label-space tree)
- End: "Key Takeaways / Interview Questions" (4, beginner-phrased)

### 2. kube-prometheus-stack — Anatomy, the 3-cluster lean install, retention honesty
- **Chart reality:** what `prometheus-community/kube-prometheus-stack` installs in ONE release, one row each: Operator (reconciles CRs → configs) · Prometheus (collects/stores) · Alertmanager (routes) · **Grafana** (per-cluster — TV, 3× total) · kube-state-metrics (**K8s object** state — pods/replicas/restarts, NOT app) · node-exporter (node USE) · kubelet/cAdvisor (container metrics) · (pushgateway/blackbox: default OFF here)
- **Operator vs naked Prometheus** — why CRDs (`Prometheus`, `ServiceMonitor`, `PodMonitor`, `PrometheusRule`) exist (versioned, GitOps-able — Day-13 tie-in); show a **minimal annotated ServiceMonitor** (selector, port, interval, namespace) and a **minimal annotated PrometheusRule** (one recording rule + one alert)
- **Recording rules:** why pre-compute (expensive PromQL, every dashboard refresh); naming convention **`level:metric:operations`** (e.g. `service:http_requests:rate5m`); **`promtool check rules`** (syntax) + **`promtool test rules`** (unit-test the math — "alert fires exactly at budget" fixture idea, Day-12 uses this for SLO)
- **kind absent targets + kind-fix values block** (the exact `kubeEtcd/kubeScheduler/kubeControllerManager/kubeProxy .enabled=false` lines + single replicas + ≤100m CPU + `external_labels` + `retention: "48h"`/`retentionSize: 2GB` dev sample with plan-lock comment)
- **Helm discipline, ordered:** `helm repo add prometheus-community …` → `helm show chart` (re-verify; why we never trust artifacthub blindly) → `helm show values | less` → `helm template … | less` (render BEFORE install — Day-13 Loki lesson applied early) → `helm install … --version <pinned>`
- **Port-forward only** — commands for Prometheus/Alertmanager/Grafana (local 3xxx-alt ports); **Targets page healthy checklist** (`up == 1`, no red from kind-absent slots, only expected targets) + `up{cluster="kind-dev"}` spot check
- **Retention honesty (time AND size):** what 48h/2GB means in practice (a bursty app hits 2 GB before 48h? — smaller scrape interval, fewer series; `--storage.tsdb.retention.size` is the real ceiling; verify via `/status`)
- 1 ASCII anatomy diagram (cluster → chart components → port-forward map)
- End: "Key Takeaways / Interview Questions" (4)

### 3. Rules & Alertmanager — the phone, its wiring, its discipline
- **Alert rule anatomy:** expression → `for:` → labels → annotations (`{{ $labels.instance }}`, `runbook_url` mandatory for paging alerts) — **annotation is for humans at 3 AM; make it useful**
- **`for:` semantics taught honestly:** `pending → firing` timeline diagram; why `for:` exists (flap dampening); **cause-based only**; **RED BOX with verbatim prohibition** (burn-rate/SLO alerts MUST NOT carry `for:` — Day-12 ships the burn table 14.4×/6×/1× + bucket-ratio latency SLI; one-line pointer each) · `keep_firing_for` (one line) · `ALERTS` metric (alerts are themselves metrics — meta!)
- **`promtool check rules` + `promtool test rules`** — what a tiny test fixture looks like (input series → expected alert), why teams that test rules never page themselves at 2 AM by accident
- **Alertmanager as routing brain** — ASCII routing-tree diagram: root `null-default` receiver (unmatched = swallowed, deliberate) → matcher children → `team-dev` (info/warning) vs `team-platform` (critical) placeholders (`<placeholders>` — no real webhook URLs!) · `group_by` / `group_wait` / `group_interval` / `repeat_interval` (each one line + a "Slack-noise saved" story) · **inhibition** (critical mutes its own child warnings — the alert-storm preventer) · **silences** (UI + `amtool silence add --duration 2h`; **silences expire — permanent problems get permanent fixes**, the Day-4/5 ticket+expiry DNA)
- **`matchers:` syntax (0.27+) vs legacy `match`/`match_re`** — comparison table (4 rows) + `time_intervals` (definition) vs `mute_time_intervals` (route field) + YAML quoting gotcha (spaces in values need quotes)
- **amtool toolkit:** `amtool check-config`, `amtool silence add/query/expire`, `amtool config routes` — what each answers in one line
- **Watchdog + meta-monitoring (mention-only):** always-firing Watchdog canary; **"who watches Prometheus?"** — scrape-failure alerts (`up == 0`); do NOT implement today — Day-14 drills it (P1, locked)
- **Rollout DNA (series continuity, one short table):** report-only (`null` receiver) → baseline (1 wk data) → hard gate (page) — same curve as Day-4 Sonar / Day-5 Trivy; permanent silencing is forbidden
- **Grafana note:** Alertmanager = the single routing plane (Day-12 Grafana alerting will NOT replace it) — one line
- End: "Key Takeaways / Interview Questions" (4)

## END-MATTER REQUIREMENTS

- **Top 5 Interview Gotchas for Day 11** — phrased as **beginner confusions**, question → wrong answer → right answer → why it matters in prod: (a) "DOWN targets in kind = broken?", (b) "Prometheus push karta hai?", (c) "p95 directly kaise?", (d) "`match` vs `matchers` on AM ≥0.27?", (e) "`for:` on SLO burn alert?" — pick the 5 sharpest from this set; at least 4 must be beginner-confusions.
- **ASCII diagrams ≥4** (request flow; TSDB lifecycle; cardinality explosion; stack anatomy/routing tree — 4 required, more welcome)
- **Lab pointer** — 8-line outline ONLY (preflight ×3 w/ `free -g`; pin verify `helm show chart`; kind-fix + lean values; helm install dev; port-forward + Targets UP checklist; stage/prod helm-manual (24h/1GB); recording rule + promtool + TargetDown drill (UI silence + amtool silence); cardinality `sample_limit` glimpse) — point to `lab/day-11/Day-11-Lab.md`; keep the line *"Reading ≠ execution evidence."*
- **🎧 Commute Tip** — 3 passes (pass 1: glossary + topic heads; pass 2: diagrams + worked numbers; pass 3: gotchas + lab outline)
- **Closing mental model (one line):** e.g. **"Day 11 = apna pulse khud expose karwao — Prometheus poochta hai, TSDB yaad rakhta hai, Grafana dikhta hai, Alertmanager phone bajaya hai."**
- **📚 One-page recap** — final table: concept | one line | "yaad rakho" one-liner (20 rows max)
- **Output shape:** Title → preamble (assumed-done + goal-in-one-line) → pins/verify block → TOC with anchors (`#preflight`, `#topic-1..3`, `#gotchas`, `#lab`, `#closing`) → PRE-FLIGHT/CE HONESTY table (≥8 rows, newcomer-worded but exact: kind absent targets; no host ports; :3000 clash; 3× Grafana; dev-first order; helm-manual stage/prod; reading≠evidence; evidence redaction; `free -g`; Day-11 installs Prom/AM/Grafana ONLY) → 3 topic sections → gotchas → lab pointer → commute tip → closing line → recap. **~650–800 lines.**
- **File:** `reading/Day-11-Reading-v2.md` (Markdown only; HTML later via `lab/scripts/build-reading-html.py` — do NOT hand-write HTML). **Do NOT commit — human reviews first.**

## QUALITY BAR / SELF-CHECK (drafting model must pass ALL)

- [ ] Zero-Prometheus reader can explain pull model, scrape, `up{}`, Grafana≠Prometheus after Topic 1
- [ ] Every topic opens with analogy + ≥1 worked numeric example
- [ ] Glossary present; terms used consistently
- [ ] Every pin 2026-12-25 + "verify on docs"; zero invented versions
- [ ] `matchers` primary; legacy `match` explicitly marked LEGACY
- [ ] No Day-12+ content — pointers only; **burn table never printed; bucket-ratio SLI never derived; prohibition on `for:`-on-burn printed verbatim once**
- [ ] kind absent targets as fact + values fix; `external_labels` locked; 3× Grafana; caps (48h/2GB dev, 24h/1GB stage/prod); ≤100m; no host ports; port-forward only
- [ ] ≥4 ASCII diagrams; tables for comparisons; all TOC anchors resolve
- [ ] Top-5 gotchas (beginner angle), lab outline-only, commute tip, closing line, recap table — all present
- [ ] No real hostnames/IPs/secrets; `<placeholders>` everywhere

**Refuse to write** if asked to: (a) install/execute anything, (b) commit/push, (c) invent pins/versions, (d) include secrets/real hosts, (e) expand Day-12/13/14 content beyond one-line pointers, (f) print the burn-rate table or derive the bucket-ratio SLI. Plan wins over this prompt on any conflict — say so at the top of the output, don't paper over it.

---

*Saved on 2026-12-25*
