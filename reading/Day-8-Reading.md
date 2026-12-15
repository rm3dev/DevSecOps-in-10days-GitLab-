# DevSecOps Deep-Dive Study Guide — DAY 8
### DAST (ZAP) in a Digest-Tied, CE-Honest Promotion Flow — Dev → Stage → Prod

Bhai, Day 8 ka focus hai: **DAST (ZAP) ko production-safe, CE-honest, digest-tied promotion flow mein fit karna** — bina GitLab paid DAST dashboard ka illusion, bina prod pe active scanning ke, aur bina “scan red = app broken” ke blind assumption ke.

Day 1–7 repeat nahi kar raha. Bas jahan connection banta hai, wahan reference dunga:

- Day 5: Kaniko digest capture, Trivy/Kubescape scans
- Day 6: Vault JWT handshake, per-cluster kubeconfig, RBAC
- Day 7: Build Once, Promote Anywhere; `KANIKO_DIGEST` dotenv handoff; dev auto → stage manual → prod manual
- Errata: server ab **62 GB / 16 cores** hai; 3 single-node kind clusters realistic hain
- kind API = **HTTPS + self-signed CA**; registry = **HTTP `gitlab:3050`** — don’t conflate
- GitLab CE = no native protected environments / environment approval rules assumed; verify 19.x docs

---

# 📘 TOPIC 1 — DAST Placement in CE Promotion Flow: ZAP after Deploy, not after Git Push

## 1.1 GitLab DAST tier trap — honestly kya hai CE reality?

GitLab ka native “DAST” feature / security dashboard / DAST report UI paid-tier oriented hai. CE pe tum:

```text
✅ ZAP ko normal CI job ki tarah chala sakte ho
✅ JSON/HTML report artifact store kar sakte ho
✅ pipeline status se gate kar sakte ho
❌ native DAST dashboard expect mat karo
❌ protected environment approvals expect mat karo
❌ one-click “DAST configuration” CE magic mat maano
```

Exact GitLab 19.x CE feature set **verify on docs**. Architectural rule:

> Day 8 design GitLab CE native DAST UI pe depend nahi karta.  
> ZAP report ek CI artifact hai, aur gate pipeline status + manual promotion discipline se hota hai.

### Comparison: GitLab native DAST vs custom ZAP CI job

| Aspect | GitLab native DAST | Custom ZAP CI job in CE |
|---|---|---|
| Tier | Usually paid-side features | Works as ordinary CI job |
| Dashboard | Native security dashboard | No CE dashboard assumption |
| Report storage | GitLab DAST reports | JSON/HTML artifact |
| Gate | Platform features | `allow_failure`, manual jobs, protected refs |
| Flexibility | Product-defined | Full control over scan mode/target |
| CE honesty | Don’t assume | ✅ Preferred pattern |

---

## 1.2 DAST must be tied to digest-deploy, not git-push

Day 7 ka core invariant:

```text
Build Once → one digest → deploy dev → scan deployed digest → promote same digest
```

ZAP ko git push pe mat chalao, kyunki:

```text
git push
  │
  ▼
no running app
  │
  ▼
ZAP target unavailable / stale / not the deployed digest
```

Correct trigger:

```text
deploy_dev success
  │
  ▼
zap_dev scans the actually deployed digest via NodePort/Service URL
```

ASCII DAG — Day 8 canonical flow:

```text
Push to main / tag
        │
        ▼
┌──────────────────┐
│ gitleaks_gate    │ .pre, needs []
└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ unit_tests       │
└────────┬─────────┘
         │
         ▼
┌──────────────────┐
│ kaniko_build     │ emits KANIKO_DIGEST dotenv
└────────┬─────────┘
         │
         ├──────────────────────┐
         ▼                      ▼
┌──────────────────┐    ┌──────────────────┐
│ trivy_image      │    │ kubescape_scan   │
│ scans digest     │    │ scans manifests  │
└────────┬─────────┘    └────────┬─────────┘
         │                       │
         └───────────┬───────────┘
                     ▼
           ┌──────────────────┐
           │ deploy_dev       │ auto, uses digest
           └────────┬─────────┘
                    ▼
           ┌──────────────────┐
           │ zap_dev          │ DAST on deployed digest
           │ report-only      │
           └────────┬─────────┘
                    ▼
           ┌──────────────────┐
           │ deploy_stage     │ manual click
           └────────┬─────────┘
                    ▼
           ┌──────────────────┐
           │ zap_stage        │ optional stage DAST
           │ before prod click│
           └────────┬─────────┘
                    ▼
           ┌──────────────────┐
           │ deploy_prod      │ manual click
           │ smoke only       │ no active ZAP on prod
           └────────┬─────────┘
                    ▼
           ┌──────────────────┐
           │ Falco runtime    │ Day 9 pointer
           └──────────────────┘
```

### “stage scans pre-manual-click” meaning

Tumhara policy:

```text
prod manual click se pehle stage environment ka DAST/report review hona chahiye.
prod pe active ZAP nahi chalega.
prod = smoke test + runtime observation (Day 9 Falco).
```

Meaning:

```text
deploy_stage → zap_stage → human reviews stage ZAP → deploy_prod manual click
```

Ya simplified lab:

```text
deploy_dev → zap_dev → deploy_stage manual → deploy_prod manual
```

But conceptual rule:

> DAST evidence must be attached to a deployed digest in a non-prod environment before prod promotion.

---

## 1.3 Day 9 / Day 10 coordination — say it once, keep contract stable

- **ZAP**: proves attack surface of the deployed digest in dev/stage.
- **Falco (Day 9)**: watches the same pod/runtime behavior after deploy.
- **ArgoCD (Day 10)**: will re-deploy digests automatically via Git sync.

Important contract:

```text
DAST job must be triggered by “digest deployed to env”, not by “git push happened”.
```

Phase 2 flow:

```text
ArgoCD syncs digest
   │
   ▼
smoke test
   │
   ▼
ZAP report-only against deployed digest
```

Ye contract Day 7 ke digest-deploy wiring se hi survive karega. Day 10 pe tum `kubectl set image` ko ArgoCD Git commit se replace karoge, lekin “scan the deployed digest” rule same rahega.

---

## 1.4 Where ZAP fits relative to Trivy/Kubescape/Sonar

Triangulation map:

```text
Source layer:
  Gitleaks       → secrets in repo/history
  SonarQube CE   → code defects/vulns (SAST, main branch reality)

Dependency/image layer:
  Trivy fs       → declared deps / vendored wheels
  Trivy image    → OS + language packages in built digest

Policy/IaC layer:
  Kubescape      → K8s manifests against frameworks
  Trivy config   → Dockerfile/YAML misconfig supplementary

Runtime attack surface:
  ZAP            → DAST on deployed dev/stage app

Runtime behavior:
  Falco          → Day 9, live pod/syscall/runtime alerts
```

ASCII triangulation:

```text
        ┌───────────────┐
        │ Source commit │
        └──────┬────────┘
               │
       ┌───────▼────────┐
       │ Gitleaks/Sonar │
       └───────┬────────┘
               │
        ┌──────▼───────┐
        │ Kaniko build │
        │ digest X     │
        └──────┬───────┘
               │
     ┌─────────▼──────────┐
     │ Trivy image scan X │
     └─────────┬──────────┘
               │
     ┌─────────▼──────────┐
     │ Kubescape manifests│
     └─────────┬──────────┘
               │
     ┌─────────▼──────────┐
     │ deploy_dev digest X│
     └─────────┬──────────┘
               │
     ┌─────────▼──────────┐
     │ ZAP DAST digest X  │
     └─────────┬──────────┘
               │
     ┌─────────▼──────────┐
     │ Falco runtime X    │ Day 9
     └────────────────────┘
```

Key interview line:

> SAST/SCA/IaC/DAST alag-alag layers hain. ZAP ka value tab hai jab wo usi digest ko scan kare jo actually cluster mein chal raha hai.

---

## ✅ Topic 1 — Key Takeaways / Interview Questions

### Key takeaways

1. GitLab CE pe native DAST dashboard/approvals assume mat karo; ZAP ko CI job ki tarah chalaao.
2. DAST must run after deploy, against deployed digest, not on git push.
3. Stage scans should happen before prod manual click; prod active ZAP nahi.
4. ZAP + Trivy + Kubescape + Sonar + Gitleaks = layered evidence, not one tool.
5. Day 10 ArgoCD cutover ke baad bhi trigger “digest deployed” rahega.

### Interview questions

**Q1: GitLab CE mein DAST kaise implement karoge?**  
Custom ZAP CI job, report artifacts, pipeline gate/manual promotion discipline. Native DAST dashboard paid-side; verify docs.

**Q2: ZAP ko MR pipeline mein kyun nahi chalate?**  
MR pipeline usually deployed digest/environment nahi hota. DAST needs running app.

**Q3: Prod pe ZAP active scan kyun nahi?**  
Active scanning disruptive hai; prod runtime security Day 9 Falco/separate controls se. Prod pe smoke only.

**Q4: ZAP kis cheez ka proof hai?**  
Deployed digest ka external attack surface/runtime behavior, not source code quality.

---

# 📘 TOPIC 2 — ZAP Scan Design: Baseline, API Scan, Target Path, Reports, Exit Codes

## 2.1 ZAP scan modes — decision table

ZAP ke multiple modes hain. Exact behavior/version details **verify on ZAP docs** for pinned image.

| Mode | What it does | Intrusiveness | When use | Day 8 verdict |
|---|---|---|---|---|
| Passive scan | Observes traffic, does not actively attack | Low | Always safe baseline | ✅ Good starting point |
| Baseline scan | Fast scan, often passive/light active depending script/version | Low-medium | CI after dev deploy | ✅ Primary Day 8 |
| Full active scan | Actively attacks endpoints | High | Controlled stage/security lab | ⚠️ Not default CI |
| API scan | Uses OpenAPI/Swagger spec to drive requests | Medium | FastAPI `/openapi.json` available | ✅ After baseline stabilizes |
| Ajax scan | Handles SPA/browser flows | Higher | JS-heavy apps | Later |

For your FastAPI app:

```text
Phase 1: zap-baseline against http://<target>:<nodeport>
Phase 2: zap-api-scan using /openapi.json
Never: full active scan against prod
```

### Pin ZAP image

Example pin:

```yaml
image: ghcr.io/zaproxy/zaproxy:2.15.0
```

Before adopting:

```text
verify tag exists, verify current stable, mirror internally to gitlab:3050/...
never use :latest
```

Recommended internal mirror:

```text
gitlab:3050/devsecops-platform/security-images/zap:2.15.0
```

---

## 2.2 Target reachability: job container → host-gateway → NodePort → pod

Tumhara Runner job container `devsecops-net` pe hai. kind cluster API HTTPS hai, but ZAP target app HTTP ho sakta hai.

Path:

```text
GitLab Runner job container
        │
        │ Docker network devsecops-net
        ▼
host VM / gitlab:host-gateway
        │
        │ kind extraPortMappings / NodePort
        ▼
kind control-plane node port 30080
        │
        │ kube-proxy / Service NodePort
        ▼
pod python-order-service:8080
```

ASCII:

```text
┌──────────────────────┐
│ Runner job container │
│ ZAP / curl / python  │
└──────────┬───────────┘
           │
           │ http://<VM_IP>:30080
           ▼
┌──────────────────────┐
│ kind dev node        │
│ NodePort 30080       │
└──────────┬───────────┘
           │
           ▼
┌──────────────────────┐
│ Service NodePort     │
│ python-order-service │
└──────────┬───────────┘
           │
           ▼
┌──────────────────────┐
│ Pod :8080            │
│ FastAPI /health      │
│ /openapi.json        │
└──────────────────────┘
```

### kind config errata for NodePort

Stale `setup-kind.sh` sirf registry mirror karta tha. DAST/Smoke ke liye `extraPortMappings` chahiye.

Example dev cluster config:

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: dev
networking:
  apiServerAddress: "0.0.0.0"
  apiServerPort: 6443
nodes:
  - role: control-plane
    extraPortMappings:
      - containerPort: 30080
        hostPort: 30080
        protocol: TCP
containerdConfigPatches:
  - |-
    [plugins."io.containerd.grpc.v1.cri".registry.mirrors."gitlab:3050"]
      endpoint = ["http://gitlab:3050"]
```

Verify exact kind schema for pinned kind CLI. NodePort `30080` default Kubernetes NodePort range ke andar hai, but verify cluster config.

### Service manifest for scan target

```yaml
apiVersion: v1
kind: Service
metadata:
  name: python-order-service-nodeport
  namespace: dev
spec:
  type: NodePort
  selector:
    app: python-order-service
  ports:
    - name: http
      port: 8080
      targetPort: 8080
      nodePort: 30080
```

Rule:

```text
ZAP target = http://<VM_IP>:30080
not cluster DNS from job container unless network truly supports it
```

---

## 2.3 FastAPI endpoints: smoke vs DAST target

Day 8 lab ke liye endpoints:

| Endpoint | Purpose | Expected |
|---|---|---|
| `/health` | Smoke test | 200 OK, simple JSON |
| `/openapi.json` | API scan input | FastAPI-generated OpenAPI |
| `/docs` | Human debug | Swagger UI, optional |
| `/lab/echo` | Deliberate vulnerable route for lab | Temporary dev-only |

Verify FastAPI actually exposes `/openapi.json` in your app. If disabled, enable in dev only or use baseline scan.

### Health endpoint example

```python
from fastapi import FastAPI

app = FastAPI()

@app.get("/health")
def health():
    return {"status": "ok"}
```

### Smoke check from job

ZAP image may not have `curl`. Use Python:

```bash
python3 - <<'PY'
import os, sys, time, urllib.request, urllib.error

target = os.environ["ZAP_TARGET"].rstrip("/")
url = f"{target}/health"

for attempt in range(1, 11):
    try:
        with urllib.request.urlopen(url, timeout=5) as resp:
            if resp.status == 200:
                print(f"Health OK: {url}")
                sys.exit(0)
    except Exception as e:
        print(f"Health attempt {attempt} failed: {e}")
    time.sleep(5)

print("Health check failed")
sys.exit(1)
PY
```

Verify Python availability in pinned ZAP image.

---

## 2.4 Baseline job design — production-grade template candidate

File:

```text
DevSecOps-Platform/central-ci-templates/templates/zap-dast.yml
```

For first proof, consumer repo mein bhi chal sakta hai; phir templates repo `v1.4.0-candidate` mein move karo.

```yaml
.zap-base:
  stage: dast
  tags:
    - docker
    - devsecops-net
  image: ghcr.io/zaproxy/zaproxy:2.15.0  # verify/mirror internally
  interruptible: false
  timeout: 20m
  variables:
    ZAP_TARGET: ""
    ZAP_REPORT_JSON: "zap-report.json"
    ZAP_REPORT_HTML: "zap-report.html"
    ZAP_LOG: "zap-baseline.log"
    ZAP_IGNORE_FILE: ".zapignore"
    ZAP_FAIL_ON_HIGH: "false"
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  artifacts:
    when: always
    paths:
      - $ZAP_REPORT_JSON
      - $ZAP_REPORT_HTML
      - $ZAP_LOG
      - zap-report.sha256
    expire_in: 30 days

zap_dev:
  extends: .zap-base
  needs:
    - job: deploy_dev
      artifacts: false
  variables:
    ZAP_TARGET: "http://192.168.x.x:30080"  # replace with VM_IP or environment-scoped variable
  allow_failure: true
  script:
    - |
      set -eu

      : "${ZAP_TARGET:?ZAP_TARGET is required}"
      : "${KANIKO_DIGEST:?KANIKO_DIGEST is required}"

      echo "ZAP target: ${ZAP_TARGET}"
      echo "Deployed digest: ${KANIKO_DIGEST}"
      echo "Pipeline: ${CI_PIPELINE_URL}"
      echo "Job: ${CI_JOB_URL}"

      python3 - <<'PY'
      import os, sys, time, urllib.request

      target = os.environ["ZAP_TARGET"].rstrip("/")
      url = f"{target}/health"

      for attempt in range(1, 13):
          try:
              with urllib.request.urlopen(url, timeout=5) as resp:
                  if resp.status == 200:
                      print(f"Health OK: {url}")
                      sys.exit(0)
          except Exception as e:
              print(f"Health attempt {attempt} failed: {e}")
          time.sleep(5)

      print("Health check failed before ZAP scan")
      sys.exit(1)
      PY

      # Verify exact zap-baseline.py flags on ZAP docs for pinned version.
      zap-baseline.py \
        -t "${ZAP_TARGET}" \
        -r "${ZAP_REPORT_HTML}" \
        -J "${ZAP_REPORT_JSON}" \
        -l "${ZAP_LOG}"

      sha256sum "${ZAP_REPORT_JSON}" | awk '{print $1}' > zap-report.sha256

      python3 - <<'PY'
      import json, os, sys, datetime

      report_path = os.environ["ZAP_REPORT_JSON"]
      ignore_path = os.environ.get("ZAP_IGNORE_FILE", ".zapignore")
      fail_on_high = os.environ.get("ZAP_FAIL_ON_HIGH", "false").lower() == "true"

      with open(report_path, "r", encoding="utf-8") as f:
          report = json.load(f)

      site = report.get("site", [])
      alerts = []

      # ZAP JSON schema can vary by version. Verify against pinned docs.
      for s in site:
          for a in s.get("alerts", []):
              alerts.append(a)

      def risk(alert):
          return str(alert.get("risk", alert.get("riskcode", ""))).lower()

      def confidence(alert):
          return str(alert.get("confidence", alert.get("confidencerank", ""))).lower()

      high = [a for a in alerts if "high" in risk(a)]
      medium = [a for a in alerts if "medium" in risk(a)]
      low = [a for a in alerts if "low" in risk(a)]

      ignored = []
      actionable_high = []

      # Load ignore file if present. This is pipeline-side discipline, not necessarily native ZAP suppression.
      ignore_entries = []
      if ignore_path and os.path.exists(ignore_path):
          try:
              import yaml
              with open(ignore_path, "r", encoding="utf-8") as f:
                  data = yaml.safe_load(f) or {}
              ignore_entries = data.get("entries", [])
          except Exception as e:
              print(f"WARNING: could not parse ignore file: {e}")

      def is_ignored(alert):
          name = str(alert.get("alert", alert.get("name", "")))
          url = str(alert.get("url", ""))
          param = str(alert.get("param", ""))
          today = datetime.date.today().isoformat()

          for entry in ignore_entries:
              expires = entry.get("expires", "")
              if expires and expires < today:
                  continue
              if entry.get("alert") and entry["alert"] not in name:
                  continue
              if entry.get("url_pattern") and entry["url_pattern"] not in url:
                  continue
              if entry.get("param") and entry["param"] != param:
                  continue
              return True
          return False

      for a in high:
          if is_ignored(a):
              ignored.append(a)
          else:
              actionable_high.append(a)

      summary = {
          "target": os.environ.get("ZAP_TARGET", ""),
          "digest": os.environ.get("KANIKO_DIGEST", ""),
          "pipeline_iid": os.environ.get("CI_PIPELINE_IID", ""),
          "job_id": os.environ.get("CI_JOB_ID", ""),
          "total_alerts": len(alerts),
          "high": len(high),
          "medium": len(medium),
          "low": len(low),
          "ignored_high": len(ignored),
          "actionable_high": len(actionable_high),
      }

      print("ZAP_SUMMARY " + json.dumps(summary, separators=(",", ":")))

      if fail_on_high and actionable_high:
          print("ERROR: actionable HIGH findings exist and ZAP_FAIL_ON_HIGH=true")
          sys.exit(1)

      sys.exit(0)
      PY
```

Caveats:

- `zap-baseline.py` flags verify on docs.
- ZAP JSON schema version-dependent hai; parser ko pinned report format ke against test karo.
- `.zapignore` YAML parsing ke liye `pyyaml` chahiye. Agar ZAP image mein nahi hai, internal toolbox use karo ya JSON ignore file rakho.
- Native ZAP suppression mechanisms verify on docs; pipeline-side ignore file accountability ke liye hai.

---

## 2.5 API scan with FastAPI OpenAPI

After baseline stabilizes:

```text
ZAP target = http://<VM_IP>:30080
OpenAPI spec = http://<VM_IP>:30080/openapi.json
```

Conceptual:

```bash
zap-api-scan.py \
  -t "${ZAP_TARGET}/openapi.json" \
  -f openapi \
  -r "${ZAP_REPORT_HTML}" \
  -J "${ZAP_REPORT_JSON}" \
  -l "${ZAP_API_LOG}"
```

Verify exact flags on ZAP docs. API scan can generate more active requests than baseline. Use only dev/stage.

### Baseline vs API scan table

| Aspect | Baseline | API scan |
|---|---|---|
| Input | URL target | OpenAPI/Swagger spec |
| Coverage | Discovered pages/endpoints | Spec-defined endpoints |
| Speed | Faster | Depends spec size |
| Intrusiveness | Lower | Medium/high |
| Best for | Initial CI gate | REST API apps like FastAPI |
| Risk | Misses hidden endpoints | Spec may expose internal endpoints |
| Day 8 order | Start here | Later |

Rule:

> API scan sirf tab jab `/openapi.json` dev/stage pe intentionally exposed ho aur spec mein sensitive internal admin endpoints na hon.

---

## 2.6 Exit code semantics trap

Junior assumption:

```text
ZAP job exit 0 = no HIGH findings
```

Reality:

```text
ZAP script exit code may indicate scan completion/errors, not necessarily alert threshold.
Exact behavior version/script-dependent. Verify on docs.
```

Robust pattern:

```text
1. Run ZAP, produce JSON report.
2. Parse JSON.
3. Apply ignore policy.
4. Decide exit code yourself.
5. Use allow_failure for rollout maturity.
```

### Gate matrix

| State | `allow_failure` | Parser exit | Pipeline effect |
|---|---:|---:|---|
| Report-only onboarding | `true` | 0/1 | Pipeline green, report visible |
| Advisory gate | `true` | 1 | Job red, pipeline may continue depending config |
| Hard gate | `false` | 1 | Pipeline red, promotion blocked |
| Hard gate with ignored findings | `false` | 0 if all HIGH ignored validly | Promotion allowed, audit trail exists |

Day 8 recommendation:

```text
zap_dev = allow_failure: true initially
flip to false only after:
  - zero actionable HIGH
  - ignore file has tickets/expiry/owner
  - scan is stable/non-flaky
  - team triage workflow exists
```

---

## 2.7 False positives and suppression discipline

ZAP findings can be noisy:

- missing security headers
- information disclosure
- cookie flags
- CSP absent
- reflected content in lab route
- OpenAPI/docs exposure
- 404/500 behavior
- scan artifacts

Suppression rule:

```text
Never bare ignore.
Every ignore = alert + scope + reason + ticket + owner + expiry.
```

Example `.zapignore`:

```yaml
version: 1
entries:
  - alert: "XSS: Reflected"
    url_pattern: "/lab/echo"
    param: "q"
    reason: "Temporary Day 8 lab route, dev-only, scheduled removal"
    ticket: DAY8-LAB-001
    owner: platform-sec
    expires: 2026-12-31

  - alert: "Content Security Policy (CSP) Header Not Set"
    url_pattern: "/openapi.json"
    reason: "Machine-readable spec, low exploitability in current context"
    ticket: DAY8-LAB-002
    owner: app-team
    expires: 2026-12-31
```

Better than ignore: fix.

For header findings:

```text
add security headers middleware
```

For XSS:

```text
escape output, disable HTML response for untrusted input, or remove lab route
```

---

## 2.8 Report artifact flow

ASCII:

```text
ZAP scan
   │
   ├── zap-baseline.log
   ├── zap-report.html
   ├── zap-report.json
   └── zap-report.sha256
          │
          ▼
GitLab job artifacts
          │
          ├── downloaded by engineer
          ├── parsed by CI summary
          └── referenced in MR/release notes
```

Evidence chain:

```text
Pipeline IID + Job ID
  + KANIKO_DIGEST
  + ZAP_TARGET
  + zap-report.json SHA256
  + Trivy report artifact
  + Kubescape report artifact
  + GitLab environment deployment history
  + Vault audit log
```

Compliance narrative:

> “Prod mein jo digest chala, wahi digest dev/stage pe ZAP se scan hua, report ka SHA pipeline artifact mein hai, aur environment history batati hai kis user ne promote kiya.”

CE reality:

```text
No native DAST dashboard required.
Artifacts + logs + audit are enough for lab/Phase 1.
```

---

## ✅ Topic 2 — Key Takeaways / Interview Questions

### Key takeaways

1. ZAP image pinned and ideally internally mirrored.
2. Target must be deployed digest reachable via NodePort/host-gateway path.
3. Baseline first, API scan later, active full scan not default.
4. Do not trust ZAP script exit code alone; parse report and enforce policy.
5. Ignore file must carry ticket, owner, expiry.
6. Report artifacts + SHA form evidence chain with Trivy/Kubescape/env history.

### Interview questions

**Q1: ZAP exit code 0 ka matlab HIGH findings nahi?**  
Script exit code scan completion/error reflect kar sakta hai. Gate ke liye JSON parse karo.

**Q2: FastAPI API scan ke liye kya chahiye?**  
`/openapi.json` reachable ho, spec safe ho, ZAP API scan flags verified hon.

**Q3: NodePort kyun use kar rahe ho?**  
Runner job container se kind pod tak controlled path; cluster DNS directly reachable na ho sakta hai.

**Q4: False positive ko kaise handle karoge?**  
Fix preferred. Ignore only with ticket, owner, expiry, narrow scope.

**Q5: ZAP report kyun artifact banana chahiye?**  
Evidence chain: digest + pipeline + scan report SHA + environment history.

---

# 📘 TOPIC 3 — Metrics, Runbook, and Promotion Evidence (DAST Debt Burndown)

## 3.1 Per-pipeline ZAP summary line

Har ZAP job ek machine-readable summary line print kare:

```text
ZAP_SUMMARY {"target":"http://192.168.x.x:30080","digest":"sha256:...","pipeline_iid":"123","job_id":"456","total_alerts":18,"high":2,"medium":5,"low":11,"ignored_high":1,"actionable_high":1}
```

Track over time:

| Metric | Meaning |
|---|---|
| `actionable_high` | Real HIGH after valid ignores |
| `ignored_high` | Accepted risk count |
| `medium` | Trend matters |
| `scan_duration` | Flakiness/performance |
| `report_sha256` | Evidence immutability |
| `digest` | Links scan to exact image |
| `target` | Environment URL |
| `pipeline_iid` | Audit correlation |

DAST debt burndown:

```text
Week 1: actionable_high = 12
Week 2: actionable_high = 5
Week 3: actionable_high = 1
Week 4: actionable_high = 0, allow_failure=false
```

Vanity metric avoid:

```text
Total alerts ever = meaningless
New/actionable HIGH per digest = meaningful
```

---

## 3.2 Compliance/evidence chain — 360° story

Three screens for audit:

```text
1. GitLab environment history
   - who promoted which digest to dev/stage/prod
   - which pipeline/job
   - when

2. Pipeline artifacts
   - Trivy image report on digest
   - Kubescape manifest report
   - ZAP JSON/HTML report + SHA
   - dotenv KANIKO_DIGEST

3. Vault audit log
   - which CI job authenticated via JWT
   - which kubeconfig KV path read
   - when
```

ASCII evidence chain:

```text
GitLab Pipeline #123
  │
  ├── kaniko_build
  │     └── KANIKO_DIGEST=sha256:X
  │
  ├── trivy_image
  │     └── trivy-image.json (digest X)
  │
  ├── kubescape_scan
  │     └── kubescape-report.json
  │
  ├── deploy_dev
  │     └── environment dev deployment history
  │
  ├── zap_dev
  │     ├── zap-report.json
  │     └── zap-report.sha256
  │
  └── deploy_stage/prod manual
        └── user click + same digest X
```

One-liner:

> Digest is the spine; every scan/report/deployment hangs off the same spine.

---

## 3.3 Operational runbook — 3 a.m. style

### ZAP job red: first question

```text
Is it the app or the scanner?
```

Decision tree:

```text
ZAP red
  │
  ├── Target unreachable?
  │     ├── deploy_dev failed?
  │     ├── NodePort not mapped?
  │     ├── Service selector wrong?
  │     ├── host-gateway/VM IP wrong?
  │     └── app health endpoint failing?
  │
  ├── Scanner warmup issue?
  │     ├── ZAP couldn't connect?
  │     ├── scan timeout?
  │     ├── OpenAPI spec missing/invalid?
  │     ├── auth required but not configured?
  │     └── scope too broad?
  │
  ├── Real finding?
  │     ├── HIGH actionable?
  │     ├── MEDIUM trend?
  │     └── false positive?
  │
  └── Policy issue?
        ├── ignore expired?
        ├── ticket missing?
        └── allow_failure flipped too early?
```

### Runbook commands

From admin shell:

```bash
kubectl config use-context dev
kubectl get pods -n dev -l app=python-order-service
kubectl get svc -n dev
kubectl describe svc python-order-service-nodeport -n dev
curl -fsS http://<VM_IP>:30080/health
curl -fsS http://<VM_IP>:30080/openapi.json | head -20
```

From job logs:

```text
look for:
  Health check failed before ZAP scan
  zap-baseline.py connection errors
  report JSON empty
  parser schema error
```

### Baseline flaky ops notes

ZAP scans can be non-deterministic due:

- app startup latency
- endpoint timing
- scan policy
- rate limits
- async routes
- OpenAPI discovery
- network path through NodePort

Mitigations:

| Issue | Fix |
|---|---|
| App not ready | health wait loop before ZAP |
| Scan timeout | increase job timeout, reduce scope |
| Too many endpoints | baseline first, API scan selective |
| Flaky HIGH due timing | re-run once, then triage; don’t auto-ignore |
| NodePort unreachable | verify kind extraPortMappings and VM firewall |
| OpenAPI missing | disable API scan until spec stable |

Retry policy:

```text
One automatic retry only for transient target/connection failures.
Do not retry to “hope” finding disappears.
```

### When to escalate to stage scan

Escalate when:

```text
dev finding depends on stage config/data
dev route not representative
auth/role behavior needs stage secrets
performance/rate limiting differs
third-party integration only in stage
```

But:

```text
stage scan bhi pre-prod manual click ke pehle hona chahiye.
prod active scan nahi.
```

---

## 3.4 Gate rollout maturity for ZAP

Same DNA as Trivy/Sonar:

```text
Phase 1: report-only
  allow_failure: true
  summary printed
  artifacts stored
  team triages

Phase 2: baseline
  ignore file curated
  actionable_high = 0 for main branch
  scan stable

Phase 3: advisory hard gate
  allow_failure: false
  fail only actionable HIGH
  expired ignores fail

Phase 4: promotion gate
  stage ZAP required before prod manual click
  evidence linked to digest
```

Flip criteria:

```text
allow_failure: false ONLY if:
  - zero actionable HIGH
  - all ignores have ticket/owner/expiry
  - scan not flaky for 10+ pipelines
  - target path stable
  - rollback/runbook exists
```

Otherwise keep report-only and document why:

```text
ZAP remains report-only because scan flakiness / open HIGH triage / target instability.
```

---

## 3.5 Metrics table for weekly review

| Metric | Target | Action if bad |
|---|---|---|
| actionable HIGH per digest | 0 before hard gate | triage/fix |
| ignored HIGH count | decreasing | expire/review tickets |
| medium trend | stable/decreasing | rule tuning |
| scan duration | predictable | scope reduction |
| target unreachable failures | near 0 | fix NodePort/health |
| report artifact missing | 0 | fix artifacts |
| expired ignore used | 0 | fail pipeline |
| ZAP vs Trivy overlap | low | clarify layers |

Weekly review agenda:

```text
1. Last week’s actionable HIGH
2. Expired ignores
3. Flaky scans
4. New endpoints in OpenAPI
5. Header/CSP debt
6. Stage/prod promotion exceptions
```

---

## ✅ Topic 3 — Key Takeaways / Interview Questions

### Key takeaways

1. ZAP summary line should be machine-readable and tied to digest/pipeline/job.
2. DAST debt burndown tracks actionable HIGH, not total alerts.
3. Evidence chain = GitLab env history + pipeline artifacts + Vault audit.
4. Scan red first debug: target/app vs scanner vs policy.
5. Hard gate only after stable scan, curated ignores, zero actionable HIGH.
6. Stage scan before prod manual click; prod active ZAP not allowed.

### Interview questions

**Q1: DAST metric kaunsa track karoge?**  
Actionable HIGH per deployed digest, ignored HIGH with expiry, scan stability.

**Q2: ZAP red ho toh pehle kya check karoge?**  
Target reachable? deploy health? NodePort? scanner warmup? report generated?

**Q3: Hard gate kab flip karoge?**  
Jab scan stable ho, zero actionable HIGH ho, ignore file ticketed ho.

**Q4: Compliance evidence kaise doge?**  
Pipeline ID, digest, ZAP report SHA, Trivy/Kubescape artifacts, environment history, Vault audit.

---

# 🎯 Top 5 Interview Gotchas for Day 8

## Gotcha 1: GitLab DAST tier trap

Wrong:

```text
GitLab CE has native DAST dashboard / protected environment approvals
```

Right:

```text
CE can run ZAP as CI job and store artifacts.
Native DAST/security dashboard/environment approvals are paid-side or version-dependent.
Verify GitLab 19.x docs.
```

Interview line:

> I don’t design CE pipelines around paid DAST UI. I use ZAP as a CI job, parse reports, and gate via pipeline status/manual promotion discipline.

---

## Gotcha 2: ZAP-in-MR trap

Wrong:

```text
Run ZAP on merge request pipeline
```

Right:

```text
DAST needs deployed digest.
MR pipeline may not have stable environment/deployed app.
Run after deploy_dev/deploy_stage.
```

Interview line:

> ZAP is not a static MR check. It scans a running deployment, so it must be tied to digest-deploy events.

---

## Gotcha 3: Active-scan-vs-prod trap

Wrong:

```text
Scan prod with ZAP active scan for “latest evidence”
```

Right:

```text
Prod = smoke test only.
Active DAST on dev/stage.
Runtime security on prod = Falco/monitoring/admission controls (Day 9).
```

Interview line:

> Active scanning production can disrupt service and raise legal/operational risk. I scan deployed non-prod digests and use runtime controls for prod.

---

## Gotcha 4: Exit-code semantics trap

Wrong:

```text
zap-baseline.py exit 0 means no HIGH findings
```

Right:

```text
Script exit code may reflect scan execution, not alert policy.
Parse JSON report, apply ignore policy, then decide exit code.
```

Interview line:

> I treat ZAP report as data. The CI job enforces the gate by parsing the report and validating suppressions.

---

## Gotcha 5: False-positive without ticket trap

Wrong:

```text
Add alert to ignore file and move on
```

Right:

```text
Every ignore needs:
  alert scope
  reason
  ticket
  owner
  expiry
Expired ignore = pipeline fail.
```

Interview line:

> Suppression is risk acceptance, not noise removal. It must be auditable and time-bound.

---

# 🧪 30–45 Minute Lab Exercise: ZAP on python-order-service dev digest

## Choice + rationale

Target choice:

```text
Deliberately vulnerable dev build of python-order-service
```

Rationale:

- hum fix kar sakte hain, sirf ignore nahi
- FastAPI app owned hai
- dev-only route se prod risk nahi
- ZAP baseline + header/XSS findings realistically dikhte hain
- Juice Shop optional alternative hai, lekin usme “fix” hamara app nahi hota

Optional fallback:

```text
Juice Shop in security namespace with pinned verified tag
```

Use juice-shop only if you don’t want to modify app code. But for Day 8 lab, vulnerable dev route better hai.

---

## Part 1 — Verify FastAPI endpoints and NodePort (7 min)

### Step 1: Ensure `/health` and `/openapi.json` exist

Local/dev:

```bash
curl -fsS http://<VM_IP>:30080/health
curl -fsS http://<VM_IP>:30080/openapi.json | head -20
```

Expected:

```json
{"status":"ok"}
```

OpenAPI JSON start:

```json
{
  "openapi": "3.0...",
  "info": {...}
}
```

Agar `/openapi.json` disabled hai:

```text
Day 8 baseline scan chalao; API scan later enable karo dev-only.
```

### Step 2: Add NodePort service

`k8s/base/service-nodeport.yaml`:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: python-order-service-nodeport
  namespace: dev
spec:
  type: NodePort
  selector:
    app: python-order-service
  ports:
    - name: http
      port: 8080
      targetPort: 8080
      nodePort: 30080
```

Apply via dev context:

```bash
kubectl config use-context dev
kubectl apply -f k8s/base/service-nodeport.yaml
```

Verify:

```bash
kubectl get svc -n dev
curl -fsS http://<VM_IP>:30080/health
```

### Step 3: kind extraPortMappings errata

Agar `setup-kind.sh` purana hai, add:

```yaml
nodes:
  - role: control-plane
    extraPortMappings:
      - containerPort: 30080
        hostPort: 30080
        protocol: TCP
```

Cluster recreate karna pad sakta hai. Verify kind docs.

---

## Part 2 — Seed deliberately vulnerable dev route (8 min)

Add temporary route:

```python
from fastapi import FastAPI, Query
from fastapi.responses import HTMLResponse

app = FastAPI()

@app.get("/health")
def health():
    return {"status": "ok"}

@app.get("/lab/echo", response_class=HTMLResponse)
def echo(q: str = Query("")):
    return f"<html><body>Echo: {q}</body></html>"
```

Push to `main`/dev branch that triggers deploy.

Expected ZAP findings:

```text
Reflected XSS / unsafe HTML response
Missing security headers
Possible information disclosure
```

Do not deploy this to stage/prod without removal or strong guard.

Better: gate by env var:

```python
import os
from html import escape

ENABLE_LAB_ROUTES = os.getenv("ENABLE_LAB_ROUTES", "false") == "true"

if ENABLE_LAB_ROUTES:
    @app.get("/lab/echo", response_class=HTMLResponse)
    def echo(q: str = Query("")):
        return f"<html><body>Echo: {q}</body></html>"
```

Dev ConfigMap:

```yaml
ENABLE_LAB_ROUTES: "true"
```

Stage/prod:

```yaml
ENABLE_LAB_ROUTES: "false"
```

---

## Part 3 — Wire `zap_dev` job (10 min)

First proof consumer `.gitlab-ci.yml` mein; phir templates repo `v1.4.0-candidate` mein move karo.

```yaml
stages:
  - .pre
  - build
  - scan
  - deploy-dev
  - dast
  - deploy-stage
  - deploy-prod

variables:
  APP_NAME: python-order-service
  IMAGE_REPO: $CI_REGISTRY_IMAGE
  ZAP_TARGET: "http://192.168.x.x:30080"  # replace with actual VM IP

include:
  - project: DevSecOps-Platform/central-ci-templates
    ref: v1.3.0
    file:
      - templates/gitleaks.yml
      - templates/kaniko-push.yml
      - templates/trivy.yml
      - templates/kubescape.yml
      - templates/deploy-kubectl.yml

zap_dev:
  stage: dast
  tags: [docker, devsecops-net]
  image: ghcr.io/zaproxy/zaproxy:2.15.0  # verify/mirror internally
  needs:
    - job: deploy_dev
      artifacts: false
  variables:
    ZAP_REPORT_JSON: zap-report.json
    ZAP_REPORT_HTML: zap-report.html
    ZAP_LOG: zap-baseline.log
    ZAP_IGNORE_FILE: .zapignore
    ZAP_FAIL_ON_HIGH: "false"
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  allow_failure: true
  artifacts:
    when: always
    paths:
      - zap-report.json
      - zap-report.html
      - zap-baseline.log
      - zap-report.sha256
    expire_in: 30 days
  script:
    - |
      set -eu

      : "${ZAP_TARGET:?ZAP_TARGET required}"
      : "${KANIKO_DIGEST:?KANIKO_DIGEST required from deploy_dev/kaniko dotenv}"

      echo "ZAP target: ${ZAP_TARGET}"
      echo "Digest: ${KANIKO_DIGEST}"

      python3 - <<'PY'
      import os, sys, time, urllib.request

      target = os.environ["ZAP_TARGET"].rstrip("/")
      url = f"{target}/health"

      for attempt in range(1, 13):
          try:
              with urllib.request.urlopen(url, timeout=5) as resp:
                  if resp.status == 200:
                      print(f"Health OK: {url}")
                      sys.exit(0)
          except Exception as e:
              print(f"Health attempt {attempt} failed: {e}")
          time.sleep(5)

      print("Health check failed")
      sys.exit(1)
      PY

      zap-baseline.py \
        -t "${ZAP_TARGET}" \
        -r "${ZAP_REPORT_HTML}" \
        -J "${ZAP_REPORT_JSON}" \
        -l "${ZAP_LOG}"

      sha256sum "${ZAP_REPORT_JSON}" | awk '{print $1}' > zap-report.sha256

      # Use parser from Topic 2 template or simplified inline JSON count.
      python3 - <<'PY'
      import json, os, sys

      with open(os.environ["ZAP_REPORT_JSON"], "r", encoding="utf-8") as f:
          report = json.load(f)

      alerts = []
      for site in report.get("site", []):
          alerts.extend(site.get("alerts", []))

      def risk(a):
          return str(a.get("risk", a.get("riskcode", ""))).lower()

      high = [a for a in alerts if "high" in risk(a)]
      medium = [a for a in alerts if "medium" in risk(a)]
      low = [a for a in alerts if "low" in risk(a)]

      summary = {
          "target": os.environ.get("ZAP_TARGET"),
          "digest": os.environ.get("KANIKO_DIGEST"),
          "pipeline_iid": os.environ.get("CI_PIPELINE_IID"),
          "job_id": os.environ.get("CI_JOB_ID"),
          "total_alerts": len(alerts),
          "high": len(high),
          "medium": len(medium),
          "low": len(low),
      }

      print("ZAP_SUMMARY " + json.dumps(summary))
      PY
```

Add `.zapignore` initially empty or with lab route:

```yaml
version: 1
entries: []
```

Push and run pipeline.

Expected:

```text
deploy_dev green
zap_dev runs
report artifacts exist
ZAP_SUMMARY printed
allow_failure true → pipeline may stay green despite findings
```

---

## Part 4 — Triage 1–2 findings honestly (7 min)

Open `zap-report.html` or parse JSON.

Pick two findings:

### Finding A: Reflected XSS in `/lab/echo`

Decision:

```text
Real, but temporary lab route.
Option 1: fix by escaping output.
Option 2: ignore with ticket DAY8-LAB-001 and expiry.
```

Preferred: fix.

Fix code:

```python
from html import escape

@app.get("/lab/echo", response_class=HTMLResponse)
def echo(q: str = Query("")):
    return f"<html><body>Echo: {escape(q)}</body></html>"
```

### Finding B: Missing security headers

Fix with middleware:

```python
from starlette.middleware.base import BaseHTTPMiddleware

class SecurityHeadersMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request, call_next):
        response = await call_next(request)
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "DENY"
        response.headers["Referrer-Policy"] = "no-referrer"
        response.headers["Content-Security-Policy"] = "default-src 'self'"
        return response

app.add_middleware(SecurityHeadersMiddleware)
```

Verify FastAPI/Starlette middleware behavior for pinned version.

Re-run pipeline.

Expected:

```text
XSS HIGH disappears
header findings reduce/disappear
```

---

## Part 5 — Break-It drill: real HIGH → fix/ignore → re-scan clean (8 min)

### Step 1: Deliberately introduce weak response

Keep `/lab/echo` unescaped:

```python
return f"<html><body>Echo: {q}</body></html>"
```

Run pipeline.

Observe:

```text
ZAP_SUMMARY high >= 1
zap_dev job red or warning depending allow_failure
report artifact contains HIGH
```

### Step 2A: Fix properly

Escape output + add headers.

Re-run:

```text
actionable_high = 0
```

### Step 2B: Ignore with ticket

If you choose not to fix immediately:

```yaml
version: 1
entries:
  - alert: "XSS: Reflected"
    url_pattern: "/lab/echo"
    param: "q"
    reason: "Temporary dev lab route, removal tracked"
    ticket: DAY8-LAB-001
    owner: platform-sec
    expires: 2026-12-31
```

Parser should mark it ignored.

Re-run:

```text
actionable_high = 0
ignored_high = 1
```

But hard gate still not advisable until ticket closed.

---

## Part 6 — Flip `allow_failure` only if ready (3 min)

Criteria checklist:

```text
[ ] zero actionable HIGH
[ ] ignore entries all have ticket/owner/expiry
[ ] scan ran stable at least 3–5 pipelines
[ ] target health wait works
[ ] report artifacts generated every time
[ ] team knows runbook
```

If yes:

```yaml
zap_dev:
  allow_failure: false
  variables:
    ZAP_FAIL_ON_HIGH: "true"
```

If no:

```text
Keep allow_failure: true.
Document reason in MR/lab doc:
  “ZAP remains report-only due scan flakiness / open HIGH triage / target instability.”
```

CE honest note:

```text
allow_failure=false is pipeline gate, not environment approval.
Prod manual click still requires human discipline.
```

---

## Part 7 — Capture evidence (5 min)

Lab doc mein ye paste karo:

```text
Pipeline IID:
Job ID:
KANIKO_DIGEST:
ZAP_TARGET:
ZAP report SHA256:
Trivy report artifact link:
Kubescape report artifact link:
GitLab environment dev deployment URL:
Triage notes:
  - DAY8-LAB-001: XSS lab route, fixed/ignored
  - DAY8-LAB-002: CSP/header debt, fixed
Decision:
  allow_failure true/false because...
```

Verify Vault audit:

```bash
docker exec vault tail -n 100 /vault/logs/audit.log | jq .
```

Look for kubeconfig read during `deploy_dev`.

Verify GitLab environment history:

```text
Deployments → dev → digest matches KANIKO_DIGEST
```

Verify cluster image:

```bash
kubectl config use-context dev
kubectl get deploy python-order-service -n dev -o jsonpath='{.spec.template.spec.containers[0].image}'
```

Expected:

```text
gitlab:3050/.../python-order-service@sha256:SAME_DIGEST
```

---

# 🧠 Day 8 Final Mental Model

```text
DAST =
  deployed digest target
+ non-prod environment
+ pinned ZAP image
+ baseline/API scan
+ parsed report
+ ticketed suppressions
+ evidence artifact
+ manual promotion discipline
```

Promotion contract:

```text
dev deploy digest X
  → ZAP scans X
  → stage deploy X
  → optional ZAP scans X
  → prod manual click only after stage evidence
  → prod smoke only
  → Falco runtime Day 9
```

Evidence triangle:

```text
GitLab environment history
        │
        ├── pipeline artifacts: Trivy/Kubescape/ZAP
        │
        └── Vault audit: which job read which kubeconfig
```

Save-worthy one-liner:

> Day 8 makes DAST part of the digest chain of custody: ZAP scans the deployed non-prod image, the report is bound to the same digest and pipeline, suppressions are ticketed and expiring, and prod remains smoke-tested plus runtime-monitored — not actively scanned.

---

### 📌 Errata (added 2026-12-15, body verbatim; verified against live sources)

Body kept verbatim as pasted. Verified corrections to apply before running any of this:

1. **`zap-baseline.py -l` is NOT a log-file flag.** Verified against zaproxy.org baseline-scan docs + CLI help (github issue #5527): `-l level` sets minimum alert level to show (`PASS, IGNORE, INFO, WARN, FAIL`) — passing `${ZAP_LOG}` there makes the script mis-parse its arguments (usage error → exit 3). **Fix:** write the log via stdout redirection, e.g. `zap-baseline.py -t "$ZAP_TARGET" -r "$ZAP_REPORT_HTML" -J "$ZAP_REPORT_JSON" 2>&1 | tee "$ZAP_LOG"`. (Same bug reproduced in the API-scan snippet's `-l "${ZAP_API_LOG}"`.) The guide's own "verify exact flags on docs" caveat was the right instinct — this is what it catches.
2. **Baseline exit-code semantics are concrete, not just "verify":** documented exit codes are **0 = success, 1 = ≥1 FAIL, 2 = ≥1 WARN and no FAILs, 3 = any other failure**; everything defaults to WARN unless a `-c` config file overrides per-rule (`-I` makes it not fail on warnings). So the "Exit code semantics trap" is real but the correction is: you CAN gate on exit code via a `-c` config (FAIL on rules you care about) — JSON parsing + ignore policy is still the more auditable route. Also note the **native** suppression mechanism: `zap-baseline.py -g zap-config.conf` generates a default rules file (all WARN); set rules to IGNORE/FAIL — the guide's `.zapignore` YAML is a custom layer and needs `pyyaml` in the image (the guide itself flags this).
3. **`ghcr.io/zaproxy/zaproxy:2.15.0` EXISTS (verified 2026-12-15**, anonymous manifest 200) — the guide's pin is valid. But it is **not the current stable** — Docker Hub `zaproxy/zap-stable` shows `2.17.1` (built 2026-11-29) as latest; pick one and mirror into `gitlab:3050` before the lab.
4. **`/health` exists in the app** (`app/main.py` line 17) and `/openapi.json` is FastAPI-default-enabled — good. Confirmed before relying on the smoke step.
5. **ZAP JSON schema shape:** `site[] → alerts[]` is right, but `url` / `param` / `evidence` live on **`alerts[].instances[]`**, not on the alert object. The guide's `is_ignored()` reads them off the alert → **every ignore would fail to match** (silently). Fix in the parser: `any(inst for inst in a.get("instances", []) if ...)` against url/param/evidence per instance.
6. **`zap_dev.needs` missing `kaniko_build`:** the guide's job does `: "${KANIKO_DIGEST:?}"` but `needs:` only lists `deploy_dev` with `artifacts: false`, and deploy_dev consumed the dotenv itself — **KANIKO_DIGEST will be UNSET in zap_dev → guaranteed failure.** Add:
   ```yaml
   needs:
     - job: deploy_dev
       artifacts: false
     - job: kaniko_build
       artifacts: true   # dotenv → KANIKO_DIGEST
   ```
7. **NodePort `30080` vs the Day-7 plan's `:31081`:** inconsistent — pick ONE and use it in both labs (either keep 31081 for Days 7+8, or re-map dev's extraPortMappings to 30080 and update the Day-7 smoke URL). The guide's kind config correctly notes that adding `extraPortMappings` requires **cluster recreation** and that it widens the Day-7 `setup-kind.sh` errata — sequence the kind rewrite once, with both NodePorts, before any lab run.
8. **`tags: [docker, devsecops-net]`** — no runner in this stack is documented to carry tags (jobs so far ran un-tagged); adding unknown tags makes the job **pending forever**. Verify with `gitlab-runner verify` / the Runner tags UI, or drop the tags line.
9. **Custom `stages: [scan, dast, ...]` in consumer YAML** must also exist in any included templates (included `.pre`/`build`/`test` names must not collide); the current consumer declares only `build, test` — adding stages means touching both files for a clean pipeline graph.
10. **`docker exec vault tail /vault/logs/audit.log`** — placeholder/verify: the Day-6 Vault on :3200 is not necessarily a container named `vault`, and the audit file path is whatever you configured. Verify before the lab; non-blocking for the reading.
11. **Cosmetic:** CSP `default-src 'self'` will break FastAPI's `/docs` Swagger UI assets (CDN-loaded) — relax for `/docs` or accept it; this guide added Title/subtitle heading lines (omittted in the paste) and minor typo fixes (“ZAP chalaao”).
12. **Not an error, just drift risk:** guide says `zap-api-scan.py` flags `-l` for log as well — same misuse as #1; verify flags on pinned docs before using.

None of these invalidate the architecture (digest-tied DAST, non-prod only, parse-report-gate) — they are implementation-level corrections to fold into the Day-8 lab.
