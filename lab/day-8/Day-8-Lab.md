# Day 8 Lab — OWASP ZAP DAST (Dev → report-only → triage → honest gate)

> Runbook-first. Filled in as we execute (like Day-7-Lab.md). Redaction: no IPs/tokens in this file — `<HOST_IP>` placeholders only. Lab-internal `172.18.0.x` allowed in evidence blocks only.
> Status: **Part 0 wiring staged 2026-12-19** — consumer job added, overlay patched; execution pending user go + GitLab sync.

## Locked decisions (2026-12-19, user-approved)
1. **Scan wiring path:** consumer-level `zap_api_scan_dev` in `lab/day-2/apps/python-order-service/.gitlab-ci.yml` FIRST (proof), templates v1.4.0-candidate promotion later via Day-3 playbook (NOT now).
2. **Target 1 (pipeline):** order-service via **NodePort 31081** — dev overlay only (`service-nodeport-patch.yaml` + `allow-zap-ingress` allow-rule, open to lab network by explicit decision; stage/prod stay ClusterIP + default-deny).
3. **Target 2 (triage drill):** `bkimminich/juice-shop:v20.5.0` **in kind dev, namespace `juice-shop`** (deliberate-vulnerable app; HIGHs guaranteed → realistic triage). No free published host port for it (31081–3 taken; kind extraPortMappings fixed at creation) → **scan via `kubectl port-forward` from the lab host** + ZAP run on host (`docker run zaproxy/zap-stable:2.15.0 zap-baseline.py -t http://127.0.0.1:31085`). Teardown = `kubectl delete ns juice-shop`.
4. **ZAP_TARGET** = dev-scoped **protected** CI/CD variable, URL only (`http://<host-gateway>:31081`); user creates via GitLab UI (never in repo, never in chat from assistant side).
5. **`allow_failure: true`** (report-only) until: zero untriaged Highs + all findings ticketed → then flip decision documented separately (Day-4/5 playbook). Never flipped silently.
6. **No `id_tokens:`** in the job (DAST needs no Vault); needs = `[kaniko_build (artifacts:true), deploy_dev]`; rules = default branch only; artifacts `when: always`, 1-week expiry.
7. ZAP image = **Docker Hub `zaproxy/zap-stable:2.15.0`** (verified 200; GHCR fallback `ghcr.io/zaproxy/zaproxy:2.15.0` also 200 — verified; the v1 `zap-stable@ghcr` 403 name is a known dead reference, do not use).
8. **API scan** (`zap-api-scan.py -f openapi`, `/openapi.json` is FastAPI-native) for target 1; **baseline scan** for juice-shop (breadth over depth on the vulnerable app).

## Ground truth / prerequisites
- Day-7 promotion lane GREEN: dev=stage=prod @ same digest; 2026-12-19 re-store Vault kubeconfigs (valid till 2026-12-20T05:32Z — Day-8 deploys after that need Part A loop again).
- NodePort 31081 mapped on the **dev control-plane** since cluster creation (`setup-kind-3.sh`, Day-6 D9) — verify on host: `docker port dev-control-plane | grep 31081` (or kind config).
- order-service Service is currently **ClusterIP** (Day-7 smoke used port-forward) → dev overlay patch makes it NodePort 31081 (dev-only).
- default-deny Netpol blocks external pod ingress → dev overlay adds `allow-zap-ingress` (open lab-network, TCP 8080; decision locked).
- GitHub journal = pull-only from shared host; GitLab landing via ephemeral glpat clone + MR (Day-7 pattern).

## Stages
`dast` added AFTER `deploy` (DAG: … deploy_dev → zap_api_scan_dev). Job pulls `zaproxy/zap-stable:2.15.0` cold on first run (Hub ~600 MB, runner has Hub access).

## Part A — pre-flight (host, read-only)
```bash
docker port dev-control-plane | grep -i 31081        # expect 0.0.0.0:31081->31081/tcp
curl -fsS http://127.0.0.1:31081/health              # after overlay apply + CI sync
curl -fsS http://127.0.0.1:31081/openapi.json | head # FastAPI spec reachable
```
## Part B — juice-shop (host applies; cluster state)
```bash
kubectl --context kind-dev apply -f lab/day-8/juice-shop.yaml   # ns juice-shop + Deployment + ClusterIP SVC
kubectl --context kind-dev -n juice-shop rollout status deploy/juice-shop
kubectl --context kind-dev -n juice-shop port-forward svc/juice-shop 31085:3000 &
docker run --rm -v "$PWD:/out" zaproxy/zap-stable:2.15.0 zap-baseline.py -t http://127.0.0.1:31085 -r /out/zap-juiceshop-baseline.html -I   # host network? No — 127.0.0.1 works with port-forward from host; use --network=host if docker bridge blocks
```
## Part C — CI wiring (executed in workspace; commit → MR → merge)
`.gitlab-ci.yml`: stage `dast` + `zap_api_scan_dev` (see repo). Artifacts: `zap-api-report.html`, `zap-warnings.md` (`when: always`).

## Part D — triage (honest)
Expected noise for JSON APIs: CSP/HSTS missing (browser-only headers), anti-CSRF absent on token-less APIs — triage each: reproduce (curl) → **fix** (middleware headers) **or** ticketed ignore (`DAY8-LAB-001`, owner, expiry 2027-03-01; mirrors Day-5 exception discipline). Never bare-ignore.

## Part E — break-it (juice-shop)
Baseline alert list → pick a HIGH (e.g. XSS / missing headers) → show instance evidence → decision (fix vs ticket) → re-scan → note delta.

## Part F — gate decision + evidence
- Keep `allow_failure: true` UNLESS: zero untriaged Highs AND every finding fixed/ticketed → then flip + document why in this file.
- Evidence: pipeline #, ZAP job #, artifact SHA (`sha256sum zap-api-report.html` in job log — or drop into this file's evidence block), digest scanned ($KANIKO_DIGEST line), triage notes, flip rationale.
- Journal push (go) → README Day-8 row flip → Day-9 pointer (Falco runtime on the same digest pod + Kubescape operator).

## Errata (append as we go)
- **2026-12-19:** dev overlay kustomization failed `apply -k` — `service-nodeport-patch.yaml` (a patch) was listed under `resources:` → `may not add resource with an already registered id: Service.v1.[noGrp]/order-service`. **Fix:** patch moved to `patches:` (strategic merge); `resources:` keeps only NEW objects (`zap-ingress.yaml`). Lesson: overlays — new objects in `resources:`, changes to existing objects in `patches:`. Failure occurred **before** any cluster change; live dev untouched.
- (pending verifications) zaproxy/zap-stable:2.15.0 pull on runner; ZAP wrapper `/zap/zap-api-scan.py` path on 2.15.0 (mount-hint from guide errata #9); exit codes 0/1/2/3 semantics — `-I` behaves as documented; ZAP_TARGET UI var creation; juice-shop image size/pull on kind node; port-forward vs docker --network path.
- **2026-12-19:** RBAC scoped netpol grant too narrow — CI could `get` only `default-deny`, not the new `allow-zap-ingress` → `apply -k` failed "networkpolicies \"allow-zap-ingress\" is forbidden" (Service flip applied; Deployment/rollout untouched). **Fix:** scoped `resourceNames` → `["default-deny", "allow-zap-ingress"]` in `lab/day-6/rbac-{dev,stage,prod}.yaml`; applied on host; deploy_dev Retry. Lesson: when an overlay gains a second named resource, extend the scoped RBAC in the same change.
- **2026-12-19:** ZAP wrapper exit-3 — "A file based option has been specified but the directory '/zap/wrk' is not mounted" — wrapper only checks `os.path.exists('/zap/wrk/')` (running_in_docker() path). GitLab docker executor mounts nothing at /zap/wrk. **Fix:** `before_script: mkdir -p /zap/wrk` + copy `/zap/wrk/zap-*` back into `$CI_PROJECT_DIR` for artifact globs. ZAP_TARGET env-scoped variable confirmed working (deploy_dev green incl. allow-zap-ingress + NodePort 31081 flip).

## Part D — triage log (live)

| # | Finding | Severity | Target | Decision | Ticket / Evidence |
|---|---|---|---|---|---|
| 1 | ZAP is Out of Date (scanner version 2.15.0 vs current stable 2.17.0) | Medium | zap-stable image itself, NOT the app | **Ticketed ignore** — keep `zaproxy/zap-stable:2.15.0` (user decision 2026-12-19); revisit at Day-9/Day-10 or on next image bump | `DAY8-LAB-001` — owner: devsecops lab (repo); expiry: 2027-03-01; rationale: finding reflects scanner age, not app risk; pipeline is report-only; bump deferred deliberately, not by oversight |
| 2 | X-Content-Type-Options Header Missing | Low | API responses (`X-Content-Type-Options: nosniff` not set) | **Ticketed ignore** (user decision 2026-12-19); fix = one-line header middleware, deferred to next app touch | `DAY8-LAB-002` — owner: devsecops lab (repo); expiry: 2027-03-01; rationale: browser MIME-sniffing header; JSON API, nosniff deferred deliberately, not bare-ignore |
| 3 | A Client Error response code was returned (422) | Informational | API validation responses | **Ticketed ignore** (user decision 2026-12-19) | `DAY8-LAB-003` — owner: devsecops lab (repo); expiry: 2027-03-01; rationale: FastAPI default 422 validation status (Alert on HTTP Response Code Error script); framework behavior, not app bug |
| 4 | Non-Storable Content | Informational | API responses | **Ticketed ignore** (user decision 2026-12-19) | `DAY8-LAB-003` (same ticket) — non-storable is CORRECT for API responses; no action |
| 5 | Storable and Cacheable Content | Informational | benign endpoint (openapi.json/health class) | **Ticketed ignore** (user decision 2026-12-19) | `DAY8-LAB-003` (same ticket) — benign endpoint caching; revisit if sensitive/user-specific endpoints ever become cacheable |

## Gate decision — 2026-12-19 (documented, not silent)

**Criterion (Part F) technically satisfied:** zero untriaged Highs; ALL findings fixed/ticketed — `DAY8-LAB-001` (ZAP out of date, keep 2.15.0), `DAY8-LAB-002` (X-Content-Type-Options, deferred), `DAY8-LAB-003` (422 + Non-Storable + Storable/Cacheable). No app-level High/Critical findings observed.

**Decision: `zap_api_scan_dev` stays `allow_failure: true` (report-only).** Flip NOT done — deferred deliberately to Day-9/close-out, not because criterion unmet. Reasons: (a) single successful scan is thin evidence for making the gate binding; (b) flip = separate documented Day-4/5 playbook decision; (c) all WARNs currently pass via `-I` — binding failure needs a FAIL-level rule config + observed behavior on ≥2 consecutive runs. Revisit at Day-9 (Falco) close-out with fresh pipeline data.

## Evidence (minimal, 2026-12-19)

- `deploy_dev` on `d612901a`: GREEN after RBAC widen (`allow-zap-ingress created`); Service → NodePort 31081; deployment rollout OK; smoke OK. Deployed digest `sha256:8990fd8cfe52fc9ad4cd16f2ae10ce367851e1a7b423ef9400a0f23f34bc28a9`.
- `dast / zap_api_scan_dev`: GREEN (report-only) — ZAP target reached via `ZAP_TARGET` env var (dev, Protected); wrapper confirmed present at `/zap/zap-api-scan.py`; `/zap/wrk` mkdir fix applied (`31471a9`); artifacts `zap-api-report.html` + `zap-warnings.md` uploaded; scan findings triaged (rows 1-5 above). Pipeline/job numbers not recorded this session.
- Digest caveat: kaniko rebuilds change digest every build (`959e59ff…` → `8990fd8c…`) — never hardcode `KANIKO_DIGEST`.

## Part E — break-it drill results (juice-shop, 2026-12-19)

Target: `juice-shop` ns, svc `juice-shop:3000`, host port-forward `31085` → ZAP baseline (host-run, `zaproxy/zap-stable:2.15.0`):

```
Total of 116 URLs
FAIL-NEW: 0   WARN-NEW: 8   PASS: 59   (exit with -I: non-failing)
```

Scan scope: passive only (baseline). juice-shop ke famous exploitable flaws (SQLi, XSS, broken access control) **active-scan/manual findings** hain — baseline kata nahi deta. **Zero Highs ≠ secure target** — yeh baasline-scan limitation hai, by design.

| Warn | Instances | Triage |
|---|---|---|
| Information Disclosure - Suspicious Comments [10027] | 14 | Static JS comments; intentionally noisy target — DAY8-LAB-004 |
| Content Security Policy (CSP) Header Not Set [10038] | 11 | Browser defense-in-depth gap; upstream app, fix not ours — DAY8-LAB-004 |
| Storable but Non-Cacheable Content [10049] | 10 | Cache-control directives — DAY8-LAB-004 |
| Cross-Domain Misconfiguration [10098] | 11 | CORS wide open in challenge app — DAY8-LAB-004 |
| Modern Web Application [10109] | 12 | SPA fingerprinting, near-informational — DAY8-LAB-004 |
| Dangerous JS Functions [10110] x2 | 2 | `main.js` + `chunk-ChpS9ZCw.js` — illustrative evidence for Part E (no HIGH existed); upstream challenge code by design — DAY8-LAB-004 |
| ZAP is Out of Date [10116] | 1 | = DAY8-LAB-001 (scanner age, host-side note) |
| Sub Resource Integrity Attribute Missing [90003] | 12 | SRI defense-in-depth — DAY8-LAB-004 |

**DAY8-LAB-004** — juice-shop baseline WARNs, accepted: owner `devsecops lab`; expiry **2027-03-01**; rationale: intentionally-vulnerable third-party teaching target deployed in kind-dev for DAST verification only; findings are upstream/by-design, not regressions of OUR code; juice-shop is NOT our shipping artifact. Fix/ticket for our own app = DAY8-LAB-002/003.

**Decision (default applied, user skipped prompt):** no single HIGH picked — none exists. If an active scan (full-scan) is ever run against juice-shop, expect Highs (SQLi/XSS class) — that is the designed outcome, not a regression.

Evidence artifacts (host): `~/zap-reports/juice-shop-baseline.{html,md}`. Exit code not captured. Reports may be root-owned (mount ran without `--user`) — `sudo chown` if needed.

**Teardown (host):** `kubectl --context kind-dev delete namespace juice-shop` (port-forward terminal band karke). ns saaf hone ka confirm paste karo.
