# 🎧 DevSecOps Deep-Dive Study Guide — DAY 9
### Runtime Security Model • Falco Rules & Kubescape Controls • Runtime Gates, Dev→Stage→Prod Policy & Day-10 Bridge

> **Assumed (Day 1-8 done, referenced by name only):** Omnibus/Runner/Docker networking, templates v1.3.0, Gitleaks/Sonar gates, Kaniko+Trivy+Kubescape-CLI, Vault JWT/OIDC + per-cluster `gitlab-deployer`, Build Once/digest promotion, ZAP digest-coupled DAST. **62 GB / 16 cores shared host capacity framing from Day 6/7.** DAY5-LAB-002 (seccomp) aaj close hoga. **DAY9-LAB-001** reserved for new suppressions (Day-4/5 DNA: expiry + ticket).

> **⚠️ Accuracy discipline (this guide follows it strictly):** har chart value, flag, CRD field, rule ID, image tag jahan write-time pe verify nahi hua — **"verify on docs"** likha hai. Rule IDs invent nahi kiye — rule **classes** generic naam se described hain. Pins verified 2026-12-16: Falco chart `falcosecurity/falco:9.2.2` (appVersion **0.45.2**, index OK), app `docker.io/falcosecurity/falco:0.45.2` (HTTP 200), driver-loader `0.45.2` (HTTP 200), falcoctl `0.14.3` (HTTP 200; chart default values me `falcoctl.image.tag`/`falcoctl.config.artifact` confirm), falcosidekick `2.35.1` (**HTTP 200; disabled by default**) • Kubescape chart `kubescape/kubescape-operator:1.42.0` (appVersion **1.42.0**, index OK; **CRDs install-once caveat** — upgrade paths CRD-aware honi chahiye — verify on docs).

> **CE honesty up front:** GitLab CE me **koi native runtime security nahi hai** (Day 8 DAST tier trap ka runtime counterpart) — Falco/Kubescape **helm-based self-management** hai. Kubescape ka optional **SaaS portal NOT required** — standalone, **in-cluster storage** pe results. Say it plainly: ye tools tum maintain karoge, koi vendor console nahi.

---

## 📑 Table of Contents

1. [Runtime Security Model — Why Pre-deploy Is Not Enough](#topic-1)
2. [Falco Rules & Kubescape Controls — Writing, Triaging, Excluding](#topic-2)
3. [Runtime Gates, the Dev→Stage→Prod Policy & the Day-10 Bridge](#topic-3)
4. [Top 5 Interview Gotchas for Day 9](#gotchas)
5. [Lab (30-45 min): Falco Detection + Kubescape Operator + DAY5-LAB-002 Close](#lab)

---

<a id="topic-1"></a>
# TOPIC 1: Runtime Security Model — Why Pre-deploy Is Not Enough

---

## 1.1 Shift-Left Ends at Deploy Time — The Timeline

```
COMMIT ───────────────────────────────────────────────────────────────▶ RUNTIME
  │            │              │              │                  │
  ▼            ▼              ▼              ▼                  ▼
Gitleaks    Trivy/SCA     Kubescape-CLI   ZAP (DAST)      FALCO + KUBESCAPE
(Day 4,     (Day 5,       (Day 5, yaml    (Day 8, live    OPERATOR (aaj)
 secrets)   image CVEs)   misconfig)      HTTP surface)   SYSCALL + LIVE K8S
────────────────────────────────────────────────────────────────────────
                    SHIFT-LEFT kya pakadta hai (deploy SE PEHLE)         │
                                                                         │
   Runtime jo pakadta hai — aur KUCH BHI AUR NAHI pakad sakta:           ▼
   • Image CVEs kubectl apply pe FIRE NAHI hote — exploit hote waqt chalte hain
   • Zero-days (scanner DB me nahi the)
   • Mis-runtime behaviour: process galat kaam (crypto-miner, reverse shell)
   • Drift: k8s object se hat ke kuch aur chal raha
   • Lateral movement: pod se pod, SA token abuse, DNS/outbound probing
   ★ "Good-looking pod, galat process" — sirf runtime lens dekh sakta hai
```

**The framing:** har layer ka ek blind spot hai jo agli layer pakadti hai. **Pre-deploy = static truth; runtime = actual behaviour.** Zero-day CVE (Trivy DB me nahi) ek running pod me **process pattern** ban ke dikhta hai — wahi Falco ka domain.

---

## 1.2 Falco Architecture — Kernel se Pod-Log Tak

```
┌────────────────── KIND NODE (container) ──────────────────────────┐
│                                                                   │
│  ┌─────────────┐   syscalls    ┌──────────────────────────────┐   │
│  │  KERNEL     │◀──────────────│ pods/containerd (node ke     │   │
│  │ (host kernel│   capture     │ andar ke containers)         │   │
│ │ Ubuntu,      │               └──────────────────────────────┘   │
│ │ BTF check    │                                                  │
│ │ /sys/kernel/ │   ┌─────────────────────────────────────────┐   │
│ │ btf/vmlinux  │──▶│ FALCO DAEMONSET (privileged-ish,       │   │
│ │  — verify    │   │ namespace: falco)                       │   │
│ └─────────────┘   │  driver (kmod | classic eBPF |          │   │
│                   │  modern eBPF CO-RE)                     │   │
│                   │  → syscall event stream (source=syscall) │   │
│                   │  → rules engine (falco-rules ConfigMap)  │   │
│                   │  → matched events → OUTPUT lines         │   │
│                   │  → stdout → kubectl logs (Day-9 evidence)│   │
│                   └─────────────────────────────────────────┘   │
│  container collector plugin (default): containerd/CRI enrichment  │
│  → container.image, pod id/name/namespace/labels                  │
│  k8s-metacollector (OPT-IN, `collectors.kubernetes.enabled=true`) │
│  → full k8s.* enrichment (extra component — verify cost first)    │
└───────────────────────────────────────────────────────────────────┘
```

### Driver options — the honest table (kind pe kaunsa)

| Driver | Kaise kaam karta hai | Kernel requirement | Kind/host pe |
|---|---|---|---|
| **Kernel module** | Host kernel me module load | Matched kernel headers (driver-loader build) | kind node ke andar module load = fragile (kernel host ka, node container ka nahi) |
| **Classic eBPF** | Probe compiled per-kernel | Kernel headers/BTF per version | Same fragility |
| **Modern eBPF (CO-RE/BTF)** ★ preferred | Pure BTF — compile-once, portability via `/sys/kernel/btf/vmlinux` | **5.8+ kernel, BTF present** | ✅ **Precheck: `uname -r` (5.8+?) + `ls /sys/kernel/btf/vmlinux`** — Lab step 1. Chart 9.2.2 value: `driver.kind=modern_ebpf` (`driver.leastPrivileged`/`driver.modernEbpf.*` — verify exact least-privileged keys) |
| **`falco-driver-loader`** | Driver install helper init container | Driver-type pe depend | Chart me driver-loader default tag = chart appVersion (**0.45.2** — verify**). Explicit override only with reason (verify on docs) |

- **Perf cost (honest):** syscall capture overhead **~1-5%** ke range me report hota hai — exact number workload/kernel pe depend karta hai; "zero overhead" koi nahi hai, aur tight numbers mat quote karo (measure in your lab).
- **falcoctl:** rules/drivers **artifact installer** — rules ko remote registry se fetch karke install karta hai (`falco-rules:5` refs default; chart default falcoctl tag **0.14.3** — verify on docs).
- **Rules live kahan:** chart se **`<release>-rules` ConfigMap** (release `falco` → `falco-rules`) — **override/append** custom rules ke liye apna ConfigMap + chart values `customRules:` / `rules_file` paths (exact values keys — verify on docs).

### Falco rule anatomy (generic — ye class example hai, verbatim default rule nahi)

```yaml
# ILLUSTRATIVE rule-class anatomy (generic names — actual default rules
# falcosecurity/rules repo + installed falco-rules ConfigMap me dekho — verify on docs)
- list: shell_binaries            # ★ LIST: reusable value set
  items: [ash, bash, csh, ksh, sh, tcsh, zsh, dash]

- macro: spawned_process          # ★ MACRO: reusable condition fragment
  condition: evt.type = execve and evt.dir = <

- macro: container_entrypoint
  condition: container and not proc.pname exists   # (field names verify on docs)

- rule: Spawned Shell in Container (CLASS EXAMPLE)
  desc: A shell was spawned inside a container — common in attacks,
        rare in legitimate app operation
  condition: >
    spawned_process and container and
    proc.name in (shell_binaries) and
    not container_entrypoint           # exceptions/entrypoint filtering
  output: >
    "Shell spawned in container
     (user=%user.name container=%container.info
      image=%container.image.repo_digest
      pod=%k8s.pod.name ns=%k8s.ns.name
      parent=%proc.pname cmdline=%proc.cmdline)"
  priority: WARNING
  tags: [container, shell, mitre_execution]
```

| Anatomy piece | Role |
|---|---|
| `list` | Reusable values (shell binaries, sensitive dirs) |
| `macro` / `macro-list` | Condition fragments — rules compose karte hain |
| `rule` | condition + output + priority + tags |
| `output` | ★ **Evidence line** — jo fields print kare wahi triage me milta hai; **env values KABHI print mat karo** (secrets log leak — Day 4 DNA) |
| `exceptions` | Rule-level suppression (names/fields — 2.1) |

**Event fields** (syscall source): `container.image`, `proc.cmdline`, `k8s.ns.name`, `k8s.pod.name`, `user.name`, `evt.type`, `fd.name` — field syntax **verify on docs** for pinned version (fields version drift karte hain). Note: chart 9.2.2 ka default `collectors.kubernetes.enabled=false` hai — pod id/name/namespace/labels mil jaate hain (annotations fallback); full `k8s.*` field family ke liye `k8s-metacollector` opt-in karo (extra component — verify cost pehle).

---

## 1.3 Falco in kind — The Honest Visibility Map

```
HOST (shared lab host, 62GB — Docker daemon yahan hai)
├── GitLab container            ◀── ✗ INVISIBLE to in-kind Falco
├── SonarQube / Vault / Runner  ◀── ✗ INVISIBLE (host Docker containers)
└── kind node container "dev"   ◀── Falco DaemonSet IS node ke andar
        └── node ke containerd + pods ◀── ✅ VISIBLE (node container ke
                                               child namespaces ki syscalls)
```

**Honest points:**

1. **Kind node = container.** Falco DaemonSet kind node ke andar **host kernel syscall visibility** use karta hai, lekin uski duniya = **node container ke andar ki cheezein** (node's containerd, node's pods). **Host Docker containers (GitLab!) invisible hain** — in-kind Falco GitLab ko nahi dekhta. (Runtime security GitLab ke liye = alag host-level deployment, out of scope aaj — Day-9+ backlog note.)
2. **Privileged requirements:** Falco ko kernel access chahiye — chart RBAC/privileged values **verify on docs**; **least-privilege deviation explicitly document karo** (namespace `falco` me isolated install; kaunsa privilege kyu diya — ye security-engineer honesty hai). `driver.modernEbpf.leastPrivileged: true` matlab caps `{CAP_SYS_RESOURCE, CAP_BPF, CAP_PERFMON, CAP_SYS_PTRACE}` — verify exact key/caps in your chart version (verify on docs).
3. **DaemonSet = per-node ek Falco** — single-CP kind node pe ek pod. Scope: **node ki SAB syscalls** (in-kind).

---

## 1.4 Kubescape Operator — vs Day-5 CLI (the confusion to kill)

| | **Day-5 Kubescape CLI** | **Kubescape OPERATOR (aaj)** |
|---|---|---|
| Kya hai | One-shot manifest scanner (CI job) | **In-cluster continuous platform** (Helm release, many pods) |
| Input | YAML files repo se | **Live cluster state** (+ rescan triggers) |
| Output | CI report artifact | **Scan CRs in-cluster** (storage component me persisted) |
| Controls | NSA/CIS/MITRE frameworks | **Same control-ID family** (C-00xx) — **version drift CLI↔operator possible: verify IDs against installed operator** |
| Admission control | ❌ | ✅ (validating webhook — 1.5) |
| Vulnerability scanning | Image scan (Trivy-style) | **kubevuln** component — live images continuously |
| SaaS portal | ❌ not needed | ❌ **NOT required — standalone in-cluster storage** (say it plainly) |

### Component table (single Helm release `kubescape/kubescape-operator:1.42.0` — verify chart version)

| Component values key | Kya karta hai |
|---|---|
| **operator** (`capabilities.operator`, image `quay.io/kubescape/operator:v0.2.209`) | CRDs reconcile, scan CRs process karta hai, framework triggers |
| **storage** (`storage.enabled: true` + `configurations.persistence: enable`; top-level `persistence.storageClass`/`accessMode`/`size`; image `quay.io/kubescape/storage:v0.0.382`) | Results persist (in-cluster — kind default StorageClass `local-path` handles PVCs — verify) |
| **scheduler** (`kubescapeScheduler` / `kubevulnScheduler` CronJobs) | Scheduled scans (default cadence; `scanSchedule` value — verify) |
| **kubevuln** (`capabilities.vulnerabilityScan`) | Live image vulnerability scanning (image `quay.io/kubescape/kubevuln:v0.3.578`) |
| **node-agent** (`capabilities.runtimeObservability` etc.) | Node/pod-level runtime signal |
| **admission webhook** (`capabilities.admissionController`) | Validating webhook `kubescape-admission-webhook` — **default OFF in Day-9 values, enable deliberately** (1.5) |

- **CRDs install-once caveat:** operator chart ke CRDs (scan CRs, Rules, SecurityExceptions) alag install hote hain — **upgrade pe CRD overwrite semantics dekhna** (verify on docs for 1.42.0). Fresh install lab me simpler.
- **RBAC breadth:** operator **cluster-admin-ish by design** (scans sab kuch, admission intersepts) — **honestly say it, aur bound what's bindable** (namespace scan scoping via `includeNamespaces`/`namespaceFilters`, dedicated namespace `kubescape`, admission off until understood).
- **excludeControls global config:** chart values me **`excludeControls: []`** — operator scans se control IDs omit karta hai; **global scope** (namespace scoping alag mechanism: `includeNamespaces` / `namespaceFilters` / SecurityException CRDs — verify on docs). Day-5 CLI exceptions ka counterpart — **same ticket + expiry discipline (DAY9-LAB-001)**.
- **Resource budget (capacity check FIRST):** operator + storage + scheduler + kubevuln + node-agent + admission = **many pods per cluster; expect ~0.5-1.5GB added per cluster** — 62GB host pe fine, lekin pehle capacity check (Lab step 1), consistent with Day-5/6 capacity notes.

### Compliance frameworks (operator exposure)

- NSA, MITRE ATT&CK, CIS frameworks — **live snapshot** of misconfigured deployments; **Day-5 CLI scorecard = manifest view; operator = live view** — same controls, do lenses. Score drift between the two = drift detection signal.
- Admission control = **"policy engine" proof** — controls sirf report nahi, block bhi kar sakte hain (1.5 — but audit-first discipline; chart ka stock webhook `failurePolicy: Ignore` render karta hai).

---

## 1.5 Admission Control — The Honest Deep-Dive

```
ADMISSION WEBHOOK REQUEST FLOW (validating):

kubectl apply (pod X)
      │
      ▼
API SERVER ──▶ etcd se pehle: admission chain
      │              ├─ MutatingWebhookConfiguration  (default/patch)
      │              └─ ValidatingWebhookConfiguration ★ (Kubescape)
      │                     │ HTTPS POST: AdmissionReview (object spec)
      │                     ▼
      │             ┌──────────────────────┐
      │             │ kubescape-admission  │  ← operator ka webhook pod
      │             │ -webhook (namespace  │     (kubescape namespace)
      │             │  kubescape)          │     scoping ≠ Helm values —
      │             └──────────┬───────────┘     CRD/admission rules layer
      │                        │ AdmissionResponse:
      │                        │   allowed: true/false + status message
      ▼                        ▼
  allowed=true → etcd → pod chala        allowed=false → 403 "admission webhook
                                                            denied" (blocked pod look)
```

Chart 1.42.0 reality (verified against shipped `values.yaml` + `templates/operator/admission-webhook/webhook.yaml`, 2026-12-16):

| Mechanism | Kya karta hai | Chart 1.42.0 reality | Tumhara policy |
|---|---|---|---|
| **`failurePolicy: Fail`** | Webhook down = **saari matching pod creations FAIL** | ⚠️ **Self-DoS trap** — chart **renders `Ignore`**, do not hand-patch to `Fail` without incident review | Prod-enforce me bhi pehle `Ignore` discipline ke saath |
| **`failurePolicy: Ignore`** | Webhook down = fail-open (policy bypass hota hai, cluster zinda) | ✅ **Stock chart default — yehi audit-phase ka default rahega** | Day-9 enable karne pe bhi default behavior `Ignore` |
| **`namespaceSelector` / `objectSelector`** | Kis namespaces/objects pe webhook fire ho | ⚠️ **Helm me values NAHI** — webhook template fixed rules (`pods`, `pods/*`, `roles`, `clusterroles`, `rolebindings`, `clusterrolebindings`, `networkpolicies`) + **`failurePolicy: Ignore`**, koi selector knobs nahi | Scoping **admission rule / SecurityException CRDs** me — schema **verify on docs**; kabhi default-all trust nahi |
| **"Audit → Enforce" rollout** | Pehle evaluate/log, phir deny | ⚠️ **`mode: audit` chart key NAHI hai** — `capabilities.admissionController: enable\|disable` hi key hai; allow/deny decision admission rules/CRDs ke paas | ★ **audit-then-enforce** discipline — enforce ek **deliberate, reversible decision** hai, `mode` flag se nahi hota |

**"Blocked pod" kya dikhta hai:** `kubectl get pods` me pod kabhi nahi banta; `kubectl apply` pe error like `admission webhook "kubescape-admission-webhook" denied the request` (exact message format — verify on docs).

**Emergency disable (chart 1.42.0 syntax):**

```bash
# Preferred: Helm ke through admission capability OFF
helm upgrade kubescape kubescape/kubescape-operator --version 1.42.0 \
  --reuse-values --set capabilities.admissionController=disable
# ya complete removal (lab):
helm uninstall kubescape -n kubescape
# ★ CRDs install-once caveat: uninstall CRDs clean nahi karta by default —
#   re-install paths verify on docs
# Last-resort break-glass: kubectl delete validatingwebhookconfiguration kubescape-admission-webhook
#   (document + incident review; routine ops nahi)
```

---

### ✅ Topic 1 — Key Takeaways

- Pre-deploy gates deploy-time pe khatam; **runtime owns everything after** — zero-days, drift, mis-behaviour, lateral movement = syscall/process lens.
- Falco = kernel syscall events + rules engine + output lines → pod logs. **modern eBPF (CO-RE/BTF) preferred** — precheck `uname -r` (5.8+) + BTF file.
- Falco in kind: **node container ke andar ki duniya visible; host Docker (GitLab) invisible** — honest visibility map.
- Rule anatomy: list/macro/rule; output = evidence (**no env values**); exceptions API = ticketed suppression.
- Kubescape Operator ≠ CLI: live continuous platform, many components (~0.5-1.5GB/cluster), **standalone in-cluster storage (SaaS portal not required)**, CRDs install-once, cluster-admin-ish RBAC — bound what's bindable.
- Admission control: webhook flow, **stock chart `failurePolicy: Ignore`**, scoping via CRDs (not Helm), **`mode: audit` nahi hota** — enforce ek deliberate Helm upgrade se decide hota hai; emergency-disable runbook ready.

### ❓ Topic 1 — Interview Questions

1. "Shift-left is not enough" — kaunse threat classes sirf runtime dekh sakti hai?
2. Falco ke 3 driver options — kind/host pe kaunsa aur kyun? Precheck commands?
3. Falco ko host Docker containers kyu nahi dikhte (kind me)? Iska security implication kya hai?
4. Falco rule anatomy — list/macro/rule/output ka role? Output me env values kyu print nahi karte?
5. Kubescape CLI vs Operator — kab kaunsa? Component architecture batao.
6. Kubescape SaaS portal kyu nahi chahiye? In-cluster storage ka trade-off?
7. Admission webhook ka request flow batao. Chart 1.42.0 ka stock `failurePolicy` kya hai aur kyun Fail dangerous hai?
8. Audit-then-enforce kyu mandatory discipline hai? `mode: audit` chart key kyu nahi hai? Emergency disable ka runbook step?

---

<a id="topic-2"></a>
# TOPIC 2: Falco Rules & Kubescape Controls — Writing, Triaging, Excluding

---

## 2.1 Falco Rule Classes You Will Actually See (generic names, never invented IDs)

| Rule CLASS (generic) | Kya detect karta hai | Example output line (illustrative) | Kahan milta hai |
|---|---|---|---|
| **Spawned shell in container** | Container me `bash/sh` spawn (interactive attack ka pehla signal) | `Shell spawned (pod=fixture-debug ns=dev image=...bash cmdline="bash -i")` | Default rules (falcosecurity/rules — verify exact rule names on docs / installed ConfigMap) |
| **Write below well-known directories** | `/etc`, `/usr/bin` me write (persistence attempt) | `File written below /etc (pod=X file=/etc/passwd)` | Default rules |
| **Sensitive mount open/read** | SA token / sensitive paths ka read | `Sensitive file opened (file=/var/run/secrets/.../token)` | Default rules |
| **Outbound connection (unexpected)** | Pod se unexpected external connection (exfil/mining pool) | `Outbound connection (pod=X dst=192.0.2.9 dstport=4444)` | Default/custom rules |
| **Sudo / privilege escalation bits** | `sudo` attempt, setuid writes | `Sudo attempted (user=... )` | Default rules |
| **Crypto-miner patterns** | Known miner process/commandline patterns | `Crypto-miner-like process (cmdline=...)` | Default rules |

- **Rule IDs invent NAHI kiye** — default rules installed `<release>-rules` ConfigMap me dekho (`kubectl get cm -n falco falco-rules -o yaml | grep -A2 '^- rule'`) — **verify on docs/installed content**.
- **Exceptions API:** rule ke andar `exceptions:` block (names + fields) — **ticket discipline: har exception = DAY9-LAB-001 ref + expiry + owner** (Day-4 allowlist DNA). Koi bare exception nahi.

**Custom rule wiring:** apne rules alag ConfigMap me + chart values se mount (exact values key — **verify on docs**; `customRules:` ek documented starting point hai — exact behavior verify), rules engine merge karta hai (priority conflict pe chart config decide — verify).

---

## 2.2 Kubescape Controls — CLI Carry-Over & Exclusions

- **Same control-ID family** (Day-5 CLI C-00xx style) — lekin **CLI 1.3.0-line aur operator 1.42.0 ke beech version drift possible**: **verify IDs against the INSTALLED operator** (scan CR results me control IDs dekho — exact CRD fields verify on docs).
- **excludeControls precedent:** Day-5 me CLI exceptions ek mechanism ke saath ship hue the (v1.3.0) — operator me **chart values `excludeControls: []`** same kaam karta hai (**global scope only** — namespace-scope alag: `includeNamespaces`/`namespaceFilters` scan targeting, aur SecurityException CRDs per-resource — **verify on docs**).
- **Global vs namespace scope decision:** control globally noisy (framework-level mismatch) → global exclude (documented, owned, expiry); control sirf ek namespace me FP → namespace-scope targeting (`includeNamespaces: "dev"`) ya scoped SecurityException — **verify CRD schema install ke baad**. **Same DAY9-LAB-001 + expiry discipline.**

---

## 2.3 Alert Triage Flow at Runtime (the flowchart)

```
FALCO EVENT / KUBESCAPE FAILING CONTROL
        │
        ▼
┌─ CLASSIFY ────────────────────────────────────────────┐
│ True positive INCIDENT?            Noise/expected?    │
│ (shell spawn on prod fixture =     (probe exec churn, │
│  incident path)                    known maintenance) │
└──────┬───────────────────────────────┬────────────────┘
       ▼                               ▼
┌─ CONTAIN ─────────┐          ┌─ DOCUMENT ─────────────┐
│ dev pod: kubectl  │          │ exception + DAY9-LAB-001│
│ delete pod        │          │ + expiry + owner        │
│ escalate: incident│          │ (rule-level, scoped)    │
│ process (prod)    │          └─────────────────────────┘
└──────┬────────────┘
       ▼
┌─ FIX / TICKET ────────────────────────────────────────┐
│ Root cause? (image? manifest? RBAC?)                  │
│ → app fix (Day 7 digest flow) / control exclusion     │
└──────┬────────────────────────────────────────────────┘
       ▼
┌─ REGRESSION CHECK ────────────────────────────────────┐
│ Simulated TTP RE-RUN → detection ab kaisa?            │
│ (fix = alert gone; suppress = still detected + ignored)│
└────────────────────────────────────────────────────────┘
```

**3 a.m. Falco-red runbook:**

```bash
# 1. Event dekho (kya, kahan):
kubectl logs -n falco daemonset/falco | grep -i "<rule-class>" | tail -20
# 2. Pod identify + contain:
kubectl -n dev get pod <pod> -o wide           # kya chal raha
kubectl -n dev delete pod <pod>                # dev fixture: contain (restart karega)
# prod = incident process (SEPARATE runbook — Day-9+ scope note)
# 3. Source image/manifest audit → fix (Day 7 digest flow) ya DAY9-LAB-001 exception
# 4. Regression: simulated TTP re-run → detection behaviour confirm
```

---

## 2.4 Noise Management on kind — The FP Reality

| Noise source | Kya hota hai | Mitigation |
|---|---|---|
| **`exec` probes** | ★ Liveness/readiness **`exec` probes kubelet se `sh -c` spawn** karte hain → shell-spawn rule false positives! **`httpGet` probes spawn NAHI karte** | **Lab manifests me `httpGet` probes prefer karo**; unavoidable exec probes ko documented exception me scope karo (rule-level, pod-specific) |
| Helm/operator health checks | Operator pods khud shell/exec use karte hain legit kaam me | Scope with output filters |
| NodePort dev churn | Pod restarts → expected spawn patterns | Expected-pattern exceptions (documented), noise ≠ incident |
| Kubelet outbound | Node-level connections — **kubelet apne aap pod-level Falco nahi dekhta** (node-level process) | Scope noise with output filters (`proc.name`, `container.name` — **verify exact output field syntax at write time**) |

**Filter discipline:** rule output me **`container.name`/`k8s.ns.name` explicit print** karo — triage me turant "kiska noise hai" dikh jaata hai; aur custom rules ko namespace-scoped condition daal do (`k8s.ns.name = dev` — Day 8 placement policy echo).

---

## 2.5 DAY5-LAB-002 Close-Out (seccomp) — the mechanics

```yaml
# lab/day-2/apps/python-order-service/k8s/hardened.yaml me add:
apiVersion: apps/v1
kind: Deployment
spec:
  template:
    metadata: ...
    spec:
      automountServiceAccountToken: false        # (Day-5 hardening already — Falco demo pods bhi isi pattern me)
      securityContext:
        seccompProfile:                          # ★ the fix (pod-level, k8s 1.19+ —
          type: RuntimeDefault                    #    verify apiserver version ack)
      containers:
        - name: python-order-service
          # ... existing hardening (UID 10001, readOnlyRootFilesystem, caps)
```

**Close-out steps (evidence ke saath):**

1. `hardened.yaml` edit → `kubectl apply` (dev namespace, Day 7 deploy path).
2. **Falco unaffected check:** Falco DaemonSet abhi bhi rules enforce kar raha hai (fixture TTP re-run se verify) — seccomp ne Falco ka kaam nahi toda.
3. **Kubescape CLI re-run** (Day-5 pattern): `kubescape scan framework nsa <yaml-dir> --format json` — **Linux-hardening control flip evidence** (control pass pe shift — control ID installed version pe verify; exact flags verify on pinned CLI — 1.3.0 line).
4. **Mark DAY5-LAB-002 done** in Day-5 doc: date + image digest + Kubescape output hash (evidence discipline — Day 8 style).
5. Falco-side bonus: seccomp-limited pods me anomalous syscalls fail-fast — **runtime signal bhi clean hota hai** (defense-in-depth).

---

### ✅ Topic 2 — Key Takeaways

- Rule classes (spawned shell / sensitive write / outbound / sudo / miner) — **generic classes, real IDs installed ConfigMap me**; exceptions API = ticket + expiry (DAY9-LAB-001).
- Kubescape control IDs CLI↔operator **version drift** — verify against installed operator; `excludeControls` = **global** omit list; namespace scoping = `includeNamespaces`/`namespaceFilters`/SecurityException CRDs — same discipline.
- Triage: classify → contain (delete pod dev / incident prod) → fix/ticket → **regression re-run TTP**.
- Noise: **exec probes shell spawn karte hain (httpGet nahi)** — manifests me httpGet prefer; kubelet = node-level; output filters (`proc.name`, `container.name`) se scope.
- DAY5-LAB-002: `seccompProfile: RuntimeDefault` pod-level → reapply → CLI re-scan → control flip → doc me date+hashes. Falco unaffected (still valid).

### ❓ Topic 2 — Interview Questions

1. Falco ke default rule classes me se 4 batao — kaunsi attack phases cover karte hain?
2. Exceptions API ka policy kya hona chahiye (fields, expiry, ticket ref)?
3. Kubescape CLI aur operator ka control-ID drift kaise handle karte ho?
4. `exec` probe vs `httpGet` probe — Falco noise me farak kyu padta hai?
5. Runtime alert triage flow — contain vs fix vs suppress ka decision tree?
6. DAY5-LAB-002 close-out ke steps — seccompProfile kahan lagta hai aur evidence kya capture karte ho?
7. Output filters se noise scoping kaise karte ho? Field syntax kaise verify karte ho?

---

<a id="topic-3"></a>
# TOPIC 3: Runtime Gates, the Dev→Stage→Prod Policy & the Day-10 Bridge

---

## 3.1 Policy Tiering — Observe First, Enforce Deliberately

| Env | Falco | Kubescape admission | Rationale |
|---|---|---|---|
| **dev** | Observe + alert only | **Admission disabled** (`capabilities.admissionController: disable`) | Triage cadence pehle banao; dev churn me enforce = friction without value |
| **stage** | Observe + **burn-down metrics** | **Enable webhook, stock `failurePolicy: Ignore`** (evaluate/log; no block unless rules deny) | Prod-jaisa config pe policy behaviour test hota hai, zero prod risk |
| **prod** | Observe + incident process | **Enforce — SIRF hard rules** (missing limits, privileged, hostPath, SA-token-mount); **never noisy controls** | Blocklist small + well-triaged; noisy control enforcement = team revolt (Day 4 DNA) |

**Rollback/exception path (documented in runbook):**

```bash
# Emergency admission disable (dev/lab — prod me incident process ke saath):
helm upgrade kubescape kubescape/kubescape-operator --version 1.42.0 \
  --reuse-values --set capabilities.admissionController=disable
# ya complete removal (lab): helm uninstall kubescape -n kubescape
# ★ CRDs install-once caveat: uninstall CRDs clean nahi karta by default —
#   re-install paths verify on docs
# Last resort (break-glass, documented): kubectl delete validatingwebhookconfiguration kubescape-admission-webhook
```

- **Prod admission ≠ prod scan** (Day-8 rule stands): prod pe active DAST nahi, prod pe admission **enforcement** hai — alag concepts, dono stage pe prepare hote hain.
- **Enforce-list discipline:** har enforced control ka **prior audit history + triage record** hona chahiye — "kal tak warn tha, aaj block" = surprise = revolt.

---

## 3.2 Cluster Placement & the Cheap Canary Check

**Placement decision (lab):** **dev-only install aaj** (Falco + operator dev cluster me) — stage/prod me expand jab triage cadence stable ho. Resource/risk angle: 3 clusters me operator = 3× overhead (~0.5-1.5GB each — 62GB host fine, lekin lab simplicity pehle). Falco DaemonSet node-level scope (dev node); operator `includeNamespaces: "dev"` (chart-level scan targeting) / `namespaceFilters` / SecurityException CRDs — verify schema install ke baad.

**CI canary evidence (cheap, honest — Day 7 promotion flow me):**

```yaml
runtime_state_check:
  stage: verify
  needs: [{job: deploy_dev, artifacts: false}]
  image: alpine/k8s:1.31.4                    # pinned (Day 7)
  script:
    - ./ci/vault-fetch-kubeconfig.sh dev       # Day 6 preamble (job-side Vault = http://vault:8200)
    - |
      echo "Falco pods healthy: $(kubectl -n falco get ds falco -o jsonpath='{.status.numberReady}')"
      echo "Kubescape operator running: $(kubectl -n kubescape get pods --field-selector=status.phase=Running --no-headers | wc -l)"
    # ★ promotion job log me runtime-stack "pods healthy" line — canary evidence
```

- Ye "runtime security state check" har promotion ke baad **evidence line** deta hai — runtime stack deploy ke saath healthy hai ya nahi (interview me "how do you know runtime monitoring didn't silently die?" ka answer).
- **RBAC note:** Day-6 `gitlab-deployer` SA namespace-scoped hai — cluster-wide read ke liye **alag `ci-runtime-reader` SA + Vault kubeconfig** banao (narrow read-only ClusterRole); deployer SA ko broaden KABHI nahi.

---

## 3.3 Day-10 (ArgoCD) Bridge — What Survives

```
DAY-9 RUNTIME STACK                      DAY-10 ARGOCD CUTOVER
─────────────────────                    ─────────────────────
admission webhook (validating)  ──────▶  **BEFORE-SYNC policy gate** —
                                          ArgoCD ka sync bhi admission se
                                          guzarta hai (same API path!) ★
Falco (watches PODS)            ──────▶  **FALCO SURVIVES cutover** —
                                          Falco pipelines ko nahi dekhta,
                                          running pods dekhta hai
DAST digest contract (Day 8)    ──────▶  Runtime watch + DAST converge:
                                          "what got scanned is what's
                                           running, and the running
                                           thing is watched" — ONE
                                           digest identity
```

- **Admission + GitOps ka interplay:** ArgoCD sync `kubectl apply`-equivalent karta hai — **same admission chain** — matlab policy gate automatically GitOps flow me bhi lagta hai. (Ye Day-9 ka design decision Day-10 me free me payoff deta hai.)
- RBAC subjects swap (CI SA → ArgoCD SA — Day 7 bridge echo); runtime stack unchanged.

---

## 3.4 Metrics That Matter (burndown framing, now at runtime)

| Metric | Kya measure karta hai | Kahan |
|---|---|---|
| **TTP-class detection count / week** | Runtime detection actually kaam kar raha hai (simulated TTPs ka hit rate) | Lab drill logs |
| **Untriaged Falco alerts** | Triage cadence healthy ya backlog | Falco log grep + triage doc |
| **Kubescape continuous-compliance delta** (Monday vs Friday) | Score trend (drift ya improvement) | Operator scan CRs / scheduled CronJob outputs (Day-5 CLI scorecard comparison) |
| **Admission denials prevented (prod-bad-deployments)** | Enforcement ka actual value | Webhook evaluation events |

**360° evidence chain (final update — commit se syscall tak):**

```
pipeline # ──▶ digest (dotenv) ──▶ Trivy/Kubescape-CLI outputs (Day 5)
   ──▶ ZAP artifact SHA (Day 8) ──▶ deploy (Day 7 env history)
   ──▶ **Falco event log snippet** (runtime proof)
   ──▶ **operator scan score post-deploy** (live compliance snapshot)
= "Ye digest jo prod me hai: build hua, scan hua, deploy hua, scan-hua, aur
   RUNTIME ME WATCHED hai" — the full story (Day-8 chain + runtime legs)
```

---

### ✅ Topic 3 — Key Takeaways

- Tiering: **dev admission-disabled → stage webhook-with-Ignore → prod hard-rules-only** (noisy controls kabhi enforce nahi); rollback/emergency-disable runbook step ready.
- **Admission + GitOps free interplay:** ArgoCD sync bhi admission chain se guzarta hai — policy gate Day-10 me free me milta hai.
- Falco cutover-proof hai (pods watch karta, pipelines nahi); digest identity teeno layers converge.
- CI canary line (Falco/operator pods healthy post-promotion) = cheap honest runtime-stack evidence — **`ci-runtime-reader` SA pattern** (deployer broaden nahi).
- Metrics: TTP-class count, untriaged alerts, compliance delta, admission denials — runtime burndown (Day-4 framing).
- Evidence chain final: pipeline → digest → scans → deploy → Falco event → operator score.

### ❓ Topic 3 — Interview Questions

1. Dev/stage/prod runtime policy tiering justify karo — enforce list me kya-kya aayega aur kya nahi?
2. `failurePolicy` aur audit-then-enforce ka prod rollout plan batao. Self-DoS se kaise bachte ho?
3. Admission control ArgoCD (GitOps) me kaise automatically kaam karta hai?
4. Falco kyu ArgoCD cutover se unaffected hai?
5. Runtime-stack "canary evidence" CI me kaise capture karte ho?
6. Runtime burndown ke 4 metrics — kaunsa sabse pehle setup karoge aur kyu?
7. 360° evidence chain ab kya kya include karta hai (Day-8 se aaj tak)?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 9

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **GitLab-native runtime trap** | "GitLab CE me runtime security nahi hota — Falco/Kubescape helm-based self-management hai; Kubescape SaaS portal optional hai, hum standalone in-cluster storage pe chalate hain." |
| **2** | **eBPF-vs-kernel-module trap on kind/host** | "kind node container hai — host kernel visibility chahiye; modern eBPF (CO-RE/BTF, 5.8+) preferred kyunki kernel module/classic eBPF ko per-kernel build chahiye jo container me fragile hai — precheck `uname -r` + BTF file." |
| **3** | **Admission-webhook failurePolicy self-DoS trap** | "Chart 1.42.0 unconditionally `failurePolicy: Ignore` render karta hai — Fail pe jaane se pehle namespace-scoping + emergency-disable review mandatory; aur `mode: audit` chart key exist hi nahi karti." |
| **4** | **Operator-vs-CLI confusion trap** | "CLI = one-shot manifest scan in CI; operator = in-cluster continuous platform with admission + runtime — control IDs drift karte hain versions ke beech, installed operator ke against verify." |
| **5** | **SA-token-mount in Falco demo pods trap** | "Demo/fixture pods bhi `automountServiceAccountToken: false` rakhte hain (Day-5 hardening) — warna aapka 'detection drill' khud ek real lateral-movement surface ban jaata hai, aur sensitive-mount rule alert ka sabse aasan target." |

---

<a id="lab"></a>
# 🧪 Lab (30-45 min): Falco Detection + Kubescape Operator + DAY5-LAB-002 Close

**All Break-It actions: dev namespace, dev kind cluster, fixture pods only.** (Simulate ≠ break prod/GitLab — guardrail.)

### Part 1 — Capacity + kernel precheck (5 min)

```bash
uname -r                          # 5.8+? (modern eBPF CO-RE ke liye)
ls /sys/kernel/btf/vmlinux        # BTF present?
docker stats --no-stream          # capacity check (62GB host — operator ~0.5-1.5GB/cluster budget)
which helm || echo "helm install needed — see install guide"   # (verify helm install commands on docs)
kubectl top nodes 2>/dev/null || true
```

### Part 2 — Falco install + controlled detection (12 min)

1. Install (dev cluster, namespace `falco`, pinned chart/app versions — **values keys verify on docs**; falcosidekick disabled default):

```bash
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm repo update
helm install falco falcosecurity/falco --version 9.2.2 -n falco --create-namespace \
  --set driver.kind=modern_ebpf          # ★ flag/value verify on docs
kubectl -n falco get pods                # DaemonSet Running verify
kubectl -n falco get cm                  # falco-rules ConfigMap (default rules — rule names yahin dekho)
```

2. **Fixture pod** deploy karo dev namespace me — `automountServiceAccountToken: false`, UID 10001 pattern (Day-5 hardening — gotcha #5 avoid). Agar fixture me `readOnlyRootFilesystem: true` hai (recommended), toh `touch` jaise writes **EROFS fail hongi** — wahi expected behavior hai; evidence = write *attempt* (below).

3. **Controlled detection (TTP simulation — generic class):**

```bash
kubectl -n dev exec <fixture-pod> -- sh -c 'echo day9-shell-spawn; exit'     # spawned-shell TTP class
kubectl -n dev exec <fixture-pod> -- touch /etc/day9-lab-marker || true      # sensitive-write attempt (harmless marker; EROFS expected if RO rootfs)
# evidence capture:
kubectl -n falco logs ds/falco | grep -iE "shell|day9-lab-marker|/etc/" | tail -5
# ★ expected: Falco event lines with pod/ns/image fields (if rule fires on failed open too — verify)
#   else record honestly: write denied at FS layer before rule fired. Do NOT invent detection evidence.
# → outputs Day-9-Lab.md me paste
```

### Part 3 — Kubescape Operator (scan-only) + optional admission experiment (13 min)

4. Install (dev cluster, pinned chart, **admission DISABLED to start** — chart 1.42.0 keys; verified 2026-12-16):

```bash
helm repo add kubescape https://kubescape.github.io/helm-charts/
helm repo update
cat > lab/day-9/kubescape-operator-values.yaml <<'EOF'
clusterName: dev
storage:
  enabled: true
capabilities:
  configurationScan: enable
  vulnerabilityScan: enable
  admissionController: disable   # Day-9 default — no webhook rendered
  continuousScan: disable        # opt-in: continuousScanning.matchingRules.namespaces: [dev]
EOF
helm install kubescape kubescape/kubescape-operator --version 1.42.0 -n kubescape --create-namespace \
  -f lab/day-9/kubescape-operator-values.yaml
kubectl -n kubescape get pods                   # components table match (operator/storage/scheduler/kubevuln/node-agent — names verify)
kubectl get validatingwebhookconfigurations | grep kubescape || echo "no kubescape webhook — expected Day-9 default"
```

5. **Trigger a scan** (operator CR ya scheduler default — mechanism verify on docs) → **"controls failed/passed" summary capture:** `kubectl -n kubescape get <scan-cr-kind>` (kind/fields verify on install) → summary Day-9-Lab.md me. SaaS portal nahi chahiye — in-cluster storage (1.4).

6. **OPTIONAL — enable admission webhook (stock Ignore) and observe** — this is NOT `mode: audit` (chart key does not exist):

```bash
cat > lab/day-9/kubescape-admission-values.yaml <<'EOF'
clusterName: dev
storage:
  enabled: true
capabilities:
  configurationScan: enable
  vulnerabilityScan: enable
  admissionController: enable    # webhook rendered; stock failurePolicy is Ignore
  continuousScan: disable
EOF
helm upgrade kubescape kubescape/kubescape-operator --version 1.42.0 -n kubescape -f lab/day-9/kubescape-admission-values.yaml
kubectl get validatingwebhookconfigurations | grep kubescape
# admission rules/CRDs exist? verify schema — do NOT hand-write rule YAML from memory
# fixture pod re-apply → observe API output + `kubectl get pods` + operator logs:
kubectl logs -n kubescape deploy/operator --tail=100 | grep -iE 'admission|webhook|deny|validat' || true
# rollback to Day-9 default when done:
helm upgrade kubescape kubescape/kubescape-operator --version 1.42.0 -n kubescape -f lab/day-9/kubescape-operator-values.yaml
```

### Part 4 — DAY5-LAB-002 close (7 min)

7. `hardened.yaml` me `securityContext.seccompProfile: {type: RuntimeDefault}` add (2.5) → `kubectl apply`.
8. Falco unaffected verify (TTP re-run from Part 2 — ab bhi detect hota hai).
9. **Kubescape CLI re-run** (Day-5 pattern; exact flags verify on pinned CLI) → **control flip evidence** → Day-5 doc me `DAY5-LAB-002: DONE <date> <output-hash>`.

### Part 5 — Revert/hold decisions (3 min)

10. Admission **stays disabled in dev** (triage cadence nahi hai abhi) — `capabilities.admissionController=disable` decision + rationale lab doc me. Emergency-disable command runbook me note karo (3.1).

### Part 6 — Evidence capture (5 min)

11. `lab/day-9/Day-9-Lab.md` me: commands + outputs (Falco event lines, scan summary, admission experiment result, CLI flip), DAY9-LAB-001 placeholder (agar koi suppression hui), **DAY5-LAB-002 close-out line**. No artifact shipping needed — runtime logs in-cluster (retention compromise stated honestly: pod logs ephemeral, audit via evidence doc).

**Lab se seekhne wali 3 cheezein:** (1) Falco syscall detection ka real output — TTP class → event line → evidence; (2) Kubescape operator audit-first discipline (admission sirf deliberate, reversible); (3) DAY5-LAB-002 close-out — pre-deploy hardening + runtime watch ek saath verify hote hain.

---

**Commute tip:** Pehla pass — runtime timeline + Falco architecture + kind visibility map; doosra pass — rule anatomy + rule classes table + triage flowchart; teesra pass — policy tiering + admission webhook flow + Day-10 bridge; last 15 min — Top 5 Gotchas + lab walkthrough. Day 10 pointer: ArgoCD cutover (admission gate free me mil jaayega, digest identity converge). All the best! 🎧
