# 🎧 DevSecOps Deep-Dive Study Guide — DAY 9
### Runtime Security — Falco (Kernel/eBPF Intrusion Detection) + Kubescape Operator (In-cluster Compliance & Admission) + the Day-5 Residual Close-Out

> Bhai, Day 9 ka focus hai: **runtime security** — matlab deploy ke baad cluster ke andar kya ho raha hai, usko observe/control karna. Day 1–8 ne commit, image, manifest, digest, DAST tak ka chain khada kiya. Day 9 usi chain ko **syscall + live cluster policy** layer se complete karta hai.

Main Day 1–8 ko repeat nahi kar raha. Bas reference dunga:

- Day 5: Kaniko digest, Trivy image scan, Kubescape CLI NSA scan, DAY5-LAB-002 residual seccomp issue
- Day 6: Vault server mode 2.2.2, Shamir unseal, KV v2, GitLab `id_tokens` → Vault JWT, per-cluster `gitlab-deployer` RBAC, TokenRequest kubeconfigs in Vault
- Day 7: Build Once / Promote Anywhere, `KANIKO_DIGEST` dotenv handoff, dev auto → stage/prod manual
- Day 8: ZAP DAST tied to deployed digest, non-prod scan policy
- Day 10 pointer: ArgoCD GitOps pull model

---

# ⚠️ Day 9 Pre-flight: Errata, Versions, Honest Boundaries

## 1. Resource reality correction

Purane guides mein “16GB VM” budget tha. Wo **errata** hai.

Tumhara current server:

```text
62 GB RAM / 16 cores
```

Is par:

```text
GitLab CE Omnibus 19.x
SonarQube CE + PostgreSQL
Vault 2.2.2
3 kind clusters, 1 control-plane node each
Falco + Kubescape Operator in dev first
```

realistically chal sakta hai, but **capacity check first** zaroori hai.

Approximate added budget for runtime stack per cluster:

| Component | Rough added memory |
|---|---:|
| Falco DaemonSet + driver/init | small to moderate; depends syscall load |
| Kubescape Operator suite | many pods: operator, storage, scheduler, kubevuln, node-agent, admission-controller |
| Combined per cluster | expect ~0.5–1.5 GB added, verify in your lab |

Rule:

> Day 9 mein pehle sirf `dev` cluster mein install karo. Stage/prod mein promote karne se pehle triage cadence, resource headroom, aur admission failure mode clear hona chahiye.

---

## 2. Pinned versions table — never `:latest`

| Tool | Pinned version for Day 9 | Note |
|---|---|---|
| Falco Helm chart | `falcosecurity/falco` chart `9.2.2` | verify chart availability and values at install time |
| Falco app image | `docker.io/falcosecurity/falco:0.45.2` | verify actual pod image after install |
| Falco driver-loader | `0.45.2` expected | verify chart/initContainer image |
| Falcoctl | `0.14.3` expected | verify chart image if used |
| Falcosidekick | `2.35.1` | Day 9 mein disabled; external alert forwarding later |
| Kubescape Operator chart | `kubescape/kubescape-operator` chart `1.42.0` | verify chart/repo and CRD behavior |
| kind node image | `kindest/node:v1.31.4` | already used in Day 6/7 lab |
| kind CLI | pin the exact kind version present on your host and record it in evidence | do not floating-install in production scripts |
| Helm | pinned version on host/CI toolbox | verify `helm version` |

Important:

> Chart version pin karna enough nahi. Install ke baad actual running images verify karo:
>
> ```bash
> kubectl get pods -n falco -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].image}{"\n"}{end}'
> kubectl get pods -n kubescape -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].image}{"\n"}{end}'
> ```
>
> Exact jsonpath/output verify on docs if needed.

---

## 3. GitLab CE honesty

GitLab CE 19.x mein:

```text
❌ No assume GitLab-native runtime security dashboard
❌ No assume protected environment runtime policy integration
❌ No one-click Falco/Kubescape product toggle
✅ Helm-based self-managed runtime security
✅ CI job artifacts can store summaries, but raw runtime logs stay in-cluster
```

Verify exact CE feature set on GitLab docs. Day 9 design CE-native runtime UI pe depend nahi karta.

---

## 4. Kubescape SaaS portal not required

Kubescape Operator ko optional SaaS/portal integration mil sakta hai, but Day 9 ke liye:

```text
❌ SaaS portal required nahi
✅ Standalone in-cluster operation with storage component + PVC
✅ Results via kubectl get on operator CRDs
✅ Admission control in-cluster
```

Plainly bolo:

> We are running Kubescape Operator standalone against in-cluster storage. No external Kubescape portal dependency.

---

## 5. kind + Falco visibility boundary

kind nodes Docker containers hain.

```text
Host VM
├── GitLab CE container
├── SonarQube container
├── Vault container
├── kind-dev node container
│   └── Kubernetes API server, kubelet, containerd, pods
├── kind-stage node container
└── kind-prod node container
```

Falco DaemonSet `dev` cluster ke andar chal raha hai. Wo:

```text
✅ kind-dev node ke andar ke pod/container syscalls dekh sakta hai
❌ host VM ke baahar ke Docker containers (GitLab, SonarQube, Vault) ko nahi dekhta
❌ doosre kind clusters ko nahi dekhta
```

Falco ko kernel syscall visibility chahiye. kind environment mein iske liye privileged-ish access / host kernel interfaces / possibly `hostPID` or equivalent chart settings require ho sakti hain. Exact chart keys/RBAC values **verify on docs**.

Least-privilege deviation:

| Component | Deviation | Justification |
|---|---|---|
| Falco DaemonSet | kernel tracing, `/proc`, possibly privileged/host namespaces | runtime syscall visibility |
| Kubescape Operator | broad cluster read, admission webhook | continuous compliance + policy enforcement |

In deviations ko document karo, namespace isolate karo, images pin karo, unnecessary integrations disable karo.

---

## 6. Break-It scope

Day 9 ke saare “attack simulation” actions:

```text
only dev namespace
only dev kind cluster
only fixture pods
never stage/prod
never GitLab host
never Vault host
never destructive prod action
```

Simulated TTPs:

| Action | Purpose |
|---|---|
| `kubectl exec` shell spawn | detect interactive shell in container |
| harmless file write under `/etc` | detect sensitive directory write |
| read mounted SA token path | verify token mount absent/present |
| DNS/outbound probe from temp pod | detect network egress behavior |

Ye “hacking” nahi, controlled detection validation hai.

---

# 📘 TOPIC 1 — Runtime Security Model: Why Pre-deploy Is Not Enough

## 1.1 Shift-left ends at deploy; runtime owns everything after

Day 4–8 ne bahut kuch pakda:

```text
Gitleaks       → secrets in source/history
SonarQube CE   → source defects, main-branch quality gate
Trivy          → dependencies/image CVEs
Kubescape CLI  → manifest/IaC misconfig
Kaniko         → reproducible digest build
ZAP            → deployed non-prod HTTP attack surface
```

Lekin runtime mein aisa bhi ho sakta hai:

```text
Image clean-looking
Manifest passes policy
DAST report acceptable

Phir bhi:
  app compromise ho jata hai
  attacker shell spawn karta hai
  sensitive file write hota hai
  crypto miner outbound connection karta hai
  pod lateral movement try karta hai
```

Pre-deploy gates “known bad configuration/CVE” pakadte hain. Runtime detection “unknown bad behavior” pakadta hai.

### Timeline map

```text
Commit / MR
   │
   ▼
Source gates
   Gitleaks hard gate
   SonarQube CE main-branch gate
   lint/unit tests
   │
   ▼
Build
   Kaniko digest X
   │
   ▼
Artifact gates
   Trivy image scan digest X
   Kubescape CLI manifest scan
   │
   ▼
Deploy dev
   digest X running
   │
   ▼
DAST
   ZAP against digest X in dev/stage
   │
   ▼
Runtime watch
   Falco syscall/process/network events
   Kubescape Operator continuous compliance + admission
   │
   ▼
Promotion
   same digest X → stage → prod
   prod = smoke + runtime watch, not active ZAP
```

ASCII placement:

```text
        PRE-BUILD          BUILD/ARTIFACT         DEPLOY/RUNTIME
┌──────────────────┐   ┌──────────────────┐   ┌──────────────────────┐
│ Gitleaks         │   │ Kaniko digest    │   │ Falco                │
│ SonarQube CE     │   │ Trivy image      │   │ Kubescape Operator   │
│ unit tests       │   │ Kubescape CLI    │   │ admission control    │
│ lint             │   │                  │   │ runtime alerts       │
└──────────────────┘   └──────────────────┘   └──────────────────────┘
        │                       │                        │
        └───────────────────────┴────────────────────────┘
                         same digest chain of custody
```

### Layer comparison

| Layer | Tool | Catches | Escapes to runtime |
|---|---|---|---|
| Source secret | Gitleaks | committed secrets | runtime-injected secret misuse |
| Source quality/SAST | SonarQube CE | code defects, some vuln patterns | exploitability in live config |
| Dependency SCA | Trivy fs/image | package CVEs | zero-day not yet in DB, runtime exploitation |
| IaC policy | Kubescape CLI | manifest misconfig | drift, manual `kubectl edit`, runtime process behavior |
| DAST | ZAP | HTTP attack surface in dev/stage | non-HTTP paths, post-auth runtime abuse |
| Runtime syscall | Falco | shell spawn, sensitive writes, unexpected processes, egress | encrypted app-layer logic bugs |
| Continuous compliance | Kubescape Operator | live cluster posture, admission violations | app business-logic abuse |

Architect line:

> Runtime security ka kaam ye prove karna hai ki “jo image scan hua, jo manifest approve hua, jo digest deploy hua — wahi cheez cluster mein galat behavior na kare.”

---

## 1.2 Falco architecture: drivers, syscall events, container metadata, rules

Falco ek runtime threat detection engine hai. Core idea:

```text
Kernel syscall events
   │
   ▼
Falco driver captures events
   │
   ▼
Container/K8s plugin enriches metadata
   │
   ▼
Rules evaluate condition
   │
   ▼
Alert output to stdout/file/external sink
```

### Driver models

| Driver | Concept | Pros | Cons | Day 9 preference |
|---|---|---|---|---|
| Kernel module | Loadable kernel module | mature | kernel headers/version fragility | avoid if possible |
| Classic eBPF | eBPF probes, may need compilation/artifacts | more portable than kmod | still driver complexity | fallback |
| Modern eBPF | BTF/CO-RE based | preferred on modern kernels, less brittle | requires kernel BTF support | ✅ preferred |

Modern eBPF ke liye host kernel check:

```bash
uname -r
ls -l /sys/kernel/btf/vmlinux
```

Agar `/sys/kernel/btf/vmlinux` present hai, modern eBPF path likely viable. Exact Falco support for pinned version **verify on docs**.

### Syscall source

Falco rules often use:

```text
source = syscall
```

Matlab kernel syscall events: `execve`, `open`, `connect`, etc. Exact events/rules verify.

### Container plugin / metadata enrichment

Raw syscall ke saath Falco container/K8s metadata enrich karta hai:

| Field class | Meaning |
|---|---|
| `container.image` | image name/reference |
| `container.id` | container id |
| `proc.cmdline` | process command line |
| `proc.name` | process binary name |
| `k8s.ns.name` | Kubernetes namespace |
| `k8s.pod.name` | pod name |
| `k8s.node.name` | node name |

Exact field names syntax **verify on Falco docs**. Chart 9.2.2 default keeps the Kubernetes collector disabled (`collectors.kubernetes.enabled: false`) and relies on the container collector fallback for pod ID/name/namespace/labels. If you need full `k8s.*` enrichment, enable `collectors.kubernetes.enabled: true` (deploys k8s-metacollector) — extra component, extra cost; verify before enabling.

Kind reality:

```text
Falco inside kind-dev node can enrich pods scheduled on that node.
It does not see host GitLab/Sonar/Vault containers.
```

### Performance cost

Syscall capture overhead non-zero hai. It depends:

- syscall rate
- rule complexity
- container churn
- driver mode
- node workload

Honest statement:

> Do not assume zero overhead. Benchmark in your workload. For lab kind clusters it is usually acceptable, but production node profiling is mandatory.

Avoid fixed percentages unless you measure.

### Rules, macros, lists, exceptions

Falco policy model:

```text
Lists   → collections of values
Macros  → reusable conditions
Rules   → alert definitions with condition/output/priority/tags/exceptions
```

Conceptual anatomy:

```yaml
# Verify exact Falco 0.45.2 rule schema on docs
- list: allowed_shells
  items: [sh, bash, zsh]

- macro: container
  condition: container.id != host

- rule: Spawned shell in container
  desc: Detect interactive shell spawn inside a container
  condition: >
    container and
    proc.name in allowed_shells
  output: Shell spawned in container (image=%container.image repo=%container.image.repository pod=%k8s.pod.name ns=%k8s.ns.name cmd=%proc.cmdline)
  priority: Warning
  tags: [shell, container, day9-lab]
  exceptions: []
```

Important:

- Default rule names may differ. Verify installed rules.
- Output fields can leak secrets if command-line args contain secrets.
- Rules must not print env vars.
- `proc.cmdline` useful but dangerous if users pass tokens as args.

---

## 1.3 Falco in kind honestly

### What Falco sees in kind

```text
kind-dev node container
├── kubelet
├── containerd
├── pod sandboxes
├── app containers
└── Falco DaemonSet pod
```

Falco inside this node can observe syscalls from processes in that node’s workload domain, depending driver/privileges. It does **not** see:

```text
host Docker containers outside kind
other kind clusters
GitLab Omnibus processes
Vault process
SonarQube process
```

### Chart/RBAC deviations

Falco install may require:

- DaemonSet scheduling on control-plane node
- access to `/proc`
- kernel tracepoints/eBPF programs
- possibly privileged/securityContext capabilities
- possibly `hostPID` or similar (verify chart values)

Document as explicit deviation:

| Deviation | Why | Mitigation |
|---|---|---|
| privileged-ish Falco pods | kernel syscall visibility | isolated namespace, pinned images, no external sink unless needed |
| host kernel access | eBPF/kmod | modern eBPF where possible |
| broad node process visibility | runtime detection | output filters, exceptions with tickets |

### Falcosidekick disabled

Day 9:

```yaml
# verify exact key
falcosidekick:
  enabled: false
```

Why:

- external alert forwarding adds dependency
- lab evidence via pod logs enough
- Day 9 scope is in-cluster detection, not SIEM

---

## 1.4 Kubescape Operator architecture vs Day-5 CLI

Day 5 tumne Kubescape CLI use kiya tha:

```text
one-shot scan
manifests/yaml or live cluster
JSON report artifact
exceptions file
```

Day 9 Kubescape Operator different beast hai:

```text
continuous in-cluster controller
CRDs
scheduled/triggered rescans
persistent results in-cluster
admission webhook
node agent
vulnerability scanning integration
```

### Component table

| Component | Role | Day 9 note |
|---|---|---|
| operator | reconciles CRDs, coordinates scans | control plane |
| storage | persists scan results in-cluster | PVC needed |
| scheduler CronJobs | trigger scheduled scans (`kubescape-scheduler`, `kubevuln-scheduler`) | verify `kubescapeScheduler` / `kubevulnScheduler` values |
| kubevuln | vulnerability scanning component | verify images/policies after install |
| node-agent | node-level collection / runtime telemetry | verify DaemonSet/values before enabling enforcement |
| admission webhook | `kubescape-admission-webhook` ValidatingWebhookConfiguration; chart 1.42.0 ships `failurePolicy: Ignore` | keep `capabilities.admissionController` disable-first in Day 9 |

Exact deployment/daemonset names verify after install.

### CRDs install-once caveat

Helm chart upgrade mein CRDs often install-once semantics rakhte hain. Matlab:

```text
helm upgrade may not automatically update CRD schemas
```

Verify Kubescape Operator docs for upgrade path. Lab mein fresh install ho toh simpler.

### Storage / PVC

Operator results in-cluster persist hote hain. Storage component PVC use karta hai.

kind default StorageClass:

```text
local-path
```

Usually PVC bind ho jana chahiye, but verify:

```bash
kubectl get storageclass
kubectl get pvc -n kubescape
kubectl describe pvc -n kubescape <pvc-name>
```

### Frameworks

Operator exposes frameworks like:

```text
NSA
MITRE ATT&CK
CIS Kubernetes Benchmark
```

Exact framework names/CRDs verify.

Misconfigured deployment scoring:

```text
privileged container → high severity control fail
hostPath mount → fail
missing resource limits → fail/warn depending framework
allowPrivilegeEscalation true → fail
running as root → fail
automountServiceAccountToken true → may fail depending control
```

Relation to Day-5 CLI:

| Aspect | Day-5 CLI | Day-9 Operator |
|---|---|---|
| Input | YAML/manifest or one-shot live scan | live cluster continuous |
| Output | JSON report artifact | CRDs + kubectl get |
| Exceptions | CLI exceptions file | excludeControls config; verify scope |
| Admission | ❌ | ✅ optional |
| Drift detection | ❌ one-shot | ✅ rescan |
| Best use | pre-deploy gate | runtime posture + policy gate |

Same controls family, different phase.

### RBAC breadth honesty

Kubescape Operator ko cluster-wide read chahiye:

```text
pods, deployments, daemonsets, services, configmaps, secrets?, RBAC objects, nodes, CRDs, etc.
```

Exact RBAC verify:

```bash
kubectl get clusterrole,clusterrolebinding -o wide | grep kubescape
kubectl describe clusterrole <kubescape-clusterrole-name>
```

Say plainly:

> Operator is broad by design. It is not a least-privilege workload. Bound what is bindable at chart/CRD level: pinned images, dedicated namespace, `excludeControls` with tickets, admission disabled until the webhook behavior is understood, and ticketed exceptions only. In chart 1.42.0 the stock `ValidatingWebhookConfiguration` has no `namespaceSelector`/`objectSelector`; scoping is a CRD/policy concern — verify the exact schema before enforcing.

---

## 1.5 Admission control deep dive

Kubescape admission control = validating webhook path.

### Webhook flow

```text
kubectl apply / ArgoCD sync / any API write
        │
        ▼
kube-apiserver
        │
        ├── MutatingWebhookConfiguration (if any)
        │
        ▼
ValidatingWebhookConfiguration
        │
        ▼
Kubescape admission-controller Service
        │
        ▼
AdmissionReview request
        │
        ▼
policy evaluation
        │
        ├── allow
        └── deny with message
```

ASCII:

```text
Client
  │
  ▼
API Server
  │
  ├─► Admission Webhook: kubescape-admission
  │       │
  │       ├─ evaluate controls/frameworks
  │       ├─ allow?
  │       └─ deny?
  │
  ▼
persist object if allowed
```

### failurePolicy

| failurePolicy | Behavior if webhook unavailable | Risk |
|---|---|---|
| `Fail` | API request blocked | self-DoS if webhook down |
| `Ignore` | request allowed | policy bypass during outage |

Day 9 rollout:

```text
start disabled or audit
then failurePolicy Ignore + namespaceSelector narrow
then selected enforce paths
```

Never default-on for all namespaces without review.

### Namespace / object scoping honesty (chart 1.42.0)

The stock admission webhook template in kubescape-operator 1.42.0 has **no `namespaceSelector` / `objectSelector` values in Helm** — `templates/operator/admission-webhook/webhook.yaml` renders `failurePolicy: Ignore` with fixed rules for `pods`, `pods/*`, `roles`, `clusterroles`, `rolebindings`, `clusterrolebindings`, and `networkpolicies`. Do not assume `admissionController.mode: audit` exists — it does not.

Scope is enforced at the **admission rule / SecurityException CRD** layer (e.g. `match.namespaceSelector`, `match.objectSelector`), not by Helm values. Exact CRD schema — verify on Kubescape docs/installed chart before relying on it. Lab fixture pods pe pehle test karo, aur agar karke enforce nahi ho saka toh audit/dry-run log se content lo, denial enforce se nahi.

### Audit vs enforce

Conceptual modes:

| Mode | Meaning |
|---|---|
| disabled | `capabilities.admissionController: disable` — no webhook objects rendered |
| enabled + `failurePolicy: Ignore` | stock chart behavior: evaluate/log; API allowed even if assessment fails |
| rules decide allow/deny | Kubescape admission rules/CRDs decide deny messages; denial only when rule evaluation says deny and webhook is enabled |

Exact Kubescape Operator keys **verify on docs**. Chart 1.42.0 key is `capabilities.admissionController: enable|disable`. There is no documented `mode: audit` key in values.yaml.

```yaml
# values-day9.yaml — scan-only first
capabilities:
  admissionController: disable   # webhook not rendered
```

```yaml
# admission-experiment values — enable only after Part 7 baseline works
capabilities:
  admissionController: enable    # webhook rendered; stock failurePolicy is Ignore
```

### Blocked pod kaisa dikhta hai?

Agar enforce mode mein violation:

```bash
kubectl apply -f bad-pod.yaml
```

Expected:

```text
Error from server (Forbidden): admission webhook "..." denied the request: ...
```

Pod create nahi hoga. `kubectl get pod` mein object nahi milega. Events may or may not appear depending API path; verify.

### Emergency disable

Agar admission webhook prod/stage deploys block kar raha hai:

Options:

1. Helm upgrade: set `capabilities.admissionController: disable` (chart 1.42.0 key)
2. If break-glass needed: document, then remove/disable the `kubescape-admission-webhook` ValidatingWebhookConfiguration — not routine ops
3. Scaling pods is not a policy disable; if the webhook object exists and is unreachable, `failurePolicy` behavior applies (chart renders `Ignore`)

Emergency:

```bash
kubectl get validatingwebhookconfigurations
kubectl describe validatingwebhookconfiguration <kubescape-webhook-name>
```

Then only if documented and incident-approved:

```bash
kubectl delete validatingwebhookconfiguration <name>
```

Say plainly:

> Deleting webhook config is break-glass, not routine ops.

---

### ✅ Topic 1 — Key Takeaways / Interview Questions

### Key takeaways

1. Pre-deploy gates catch known config/CVE; runtime catches behavior/drift.
2. Falco modern eBPF preferred if host BTF present; verify kernel and chart.
3. Falco in kind sees kind node workloads, not host GitLab/Sonar/Vault.
4. Falco requires privileged-ish deviations; document and isolate.
5. Kubescape Operator is continuous in-cluster compliance, not Day-5 CLI.
6. Operator storage persists results in-cluster; SaaS portal not required.
7. Admission control starts disabled/stock-Ignore; enforce is deliberate and reversible.
8. failurePolicy Fail + unreachable webhook = self-DoS risk; chart 1.42.0 defaults to `Ignore` — do not patch to `Fail` without an incident review.

### Interview questions

**Q1. Pre-deploy Kubescape CLI aur Kubescape Operator mein difference?**  
CLI one-shot scan/report. Operator = in-cluster CRDs, storage, scheduled cron scans, admission webhook (chart default: disabled-by-capability flag unless enabled; webhook failurePolicy Ignore).

**Q2. Falco kind mein host containers dekhta hai?**  
Nahi. Falco kind node ke andar visible workloads dekhta hai. Host GitLab/Sonar/Vault invisible hain unless Falco host pe chalao, jo Day 9 scope nahi.

**Q3. Admission webhook failurePolicy Fail kyun dangerous hai?**  
Webhook down ho to saare matching API writes block ho sakte hain. Self-DoS.

**Q4. Kubescape Operator SaaS portal required hai?**  
Nahi. Standalone in-cluster storage se chal sakta hai. Verify chart config.

**Q5. Falco output mein secrets kaa leak ho sakta hai?**  
`proc.cmdline` agar user ne token/password command arg mein diya. Rules/env output avoid karo, secrets ko args mein mat do.

---

# 📘 TOPIC 2 — Falco Rules & Kubescape Controls: Writing, Triaging, Excluding

## 2.1 Falco rule classes you will actually see

Default rule names vary by Falco version/ruleset. Use **rule classes**, not invented IDs. Verify installed rule names:

```bash
kubectl get configmap -n falco
kubectl get configmap -n falco <rules-configmap> -o yaml
```

Exact configmap name verify.

### Rule class map

| Rule class | Typical behavior | Example simulated TTP |
|---|---|---|
| spawned shell in container | `sh`, `bash`, etc. exec inside container | `kubectl exec -- /bin/sh` |
| write below well-known directories | write to `/etc`, `/usr/bin`, etc. | `touch /etc/day9-lab-marker` |
| sensitive mount opens | access mounted secrets/token paths | read `/var/run/secrets/...` |
| outbound network connection | unexpected egress/connect | DNS/HTTP probe from fixture pod |
| sudo attempt | privilege change inside container | not needed for lab, but class exists |
| privilege escalation bits | setuid/capability changes | not needed for lab |
| crypto-miner patterns | known miner process/connection patterns | not simulated in lab |

Conceptual Falco alert shape:

```text
Falco alert:
  rule class: spawned shell in container
  priority: Warning
  namespace: dev
  pod: day9-fixture
  container: shell
  image: <pinned-fixture-image>
  command: /bin/sh
```

Exact output format verify.

---

## 2.2 Falco exceptions with ticket discipline

Day 4/5/8 ka DNA:

```text
No bare ignore.
Every suppression = reason + ticket + owner + expiry.
```

Day 9 exception ticket:

```text
DAY9-LAB-001
```

Example conceptual exception policy:

```yaml
# Verify exact Falco 0.45.2 exception schema on docs
- name: DAY9-LAB-001
  rule: <default-rule-name-for-shell-spawn>
  # scope fields may include container image, namespace, pod labels, process name
  # verify exact supported fields
  reason: Temporary dev fixture for Day 9 validation
  ticket: DAY9-LAB-001
  owner: platform-security
  expires: 2026-12-31
```

Rules:

| Do | Don’t |
|---|---|
| scope to dev namespace | global shell exception |
| scope to fixture pod label/image | exception for all pods |
| set expiry | permanent ignore |
| link ticket | “noise hai, remove kar do” |
| re-test after fix | hide true incident |

Exception placement:

- Falco rules file/ConfigMap
- chart custom rules/exceptions values
- verify exact mechanism for chart 9.2.2

---

## 2.3 Kubescape controls and CLI carry-over

Day 5 CLI exceptions already established pattern:

```text
control ID + resource + reason + ticket + expiry
```

Day 9 Operator uses `excludeControls` or equivalent config. Exact field names verify.

Conceptual:

```yaml
# verify exact Kubescape Operator chart values/CRD schema
excludeControls:
  - controlID: "<control-id-from-installed-operator>"
    reason: "Day 9 lab fixture exception"
    ticket: DAY9-LAB-001
    expires: "2026-12-31"
    scope:
      namespaces:
        - dev
```

Important drift warning:

> Control IDs between Kubescape CLI version and Operator version can differ. Verify IDs against installed Operator, not from memory.

Chart 1.42.0 reality checks:

```text
- top-level excludeControls: []  → omits control IDs from operator scans — global, not namespace-scoped
- excludeNamespaces / includeNamespaces → operator scan targeting by namespace (default includeNamespaces empty; excludeNamespaces defaults to system namespaces)
- namespaceFilters.enabled → live namespace filtering; toggling requires rollout
- SecurityException CRDs → per-target exceptions (verify schema/kinds on installed chart)
```

### Global vs namespace scope

| Scope | Use | Risk |
|---|---|---|
| global `excludeControls` | known org-wide platform exception | blindfold across envs |
| `includeNamespaces` for dev | operator scans only dev | preferred lab scope |
| SecurityException CRD scoped | one failing control on one resource | okay with ticket + expiry |
| exclude by resource/label | narrowest lab fixture exception | verify CRD schema first |

Rule:

> Start by scoping scans to `dev` namespaces at chart level. Control exclusions only with ticket/owner/expiry. Global `excludeControls` needs security owner approval and expiry.

---

## 2.4 Alert triage flow at runtime

### Triage decision tree

```text
Falco/Kubescape alert
       │
       ▼
1. Which digest/pod/namespace?
       │
       ├── dev fixture? → lab triage
       ├── stage/prod? → incident severity
       │
       ▼
2. True positive or noise?
       │
       ├── True positive
       │     ├── contain: delete/isolate pod
       │     ├── rotate secrets if exposed
       │     ├── forensic logs/events
       │     └── fix root cause
       │
       └── Noise / expected
             ├── validate why expected
             ├── add scoped exception with ticket/expiry
             └── schedule removal
```

ASCII triage flow:

```text
Event
  │
  ▼
Scope? ── dev fixture ──► Lab triage
  │
  ▼
prod/stage?
  │
  ▼
True positive?
  ├── Yes ─► Contain ─► Rotate ─► Fix ─► Regression re-test
  │
  └── No ─► Ticketed scoped exception ─► Expiry review
```

### 3 a.m. Falco red runbook

```text
1. Open Falco pod logs:
   kubectl logs -n falco ds/falco --tail=500

2. Identify:
   namespace, pod, container image, process, rule class

3. Is it dev/stage/prod?
   prod → incident channel
   dev → lab triage

4. Check deployed digest:
   kubectl get pod <pod> -n <ns> -o jsonpath='{.spec.containers[0].image}'

5. Compare with GitLab environment history / KANIKO_DIGEST

6. If shell spawn in prod:
   - do not just restart
   - capture pod spec/events
   - scale/delete workload if safe
   - rotate credentials if SA token/env exposure possible
   - open incident

7. If noise:
   - confirm expected source
   - add scoped exception with DAY9 ticket
   - set expiry
```

### Containment options

| Action | When |
|---|---|
| `kubectl delete pod` | ephemeral bad pod, stateless dev |
| scale deployment to zero | wider compromise |
| network policy deny | lateral movement containment |
| rotate secrets | token/credential exposure suspected |
| quarantine namespace | advanced, Day 9+ |

Day 9 lab mein containment fixture pod delete tak limited rakho.

---

## 2.5 False-positive reality on kind

### Exec probes vs httpGet probes

Kubernetes probes:

| Probe type | Does it spawn process? | Falco noise? |
|---|---:|---:|
| `httpGet` | No, kubelet HTTP request | low |
| `tcpSocket` | No pod process spawn | low |
| `exec` | Yes, runs command in container | can trigger shell/process rules |

Rule:

> Lab manifests mein `httpGet` probes prefer karo. `exec` probes only jab necessary ho, aur documented exception/probe command scope ke saath.

Example:

```yaml
readinessProbe:
  httpGet:
    path: /health
    port: 8080
```

Avoid:

```yaml
readinessProbe:
  exec:
    command: ["sh", "-c", "curl -fsS localhost:8080/health"]
```

kyunki ye shell/process spawn kar sakta hai.

### kubelet/node-level noise

kind node container ke andar kubelet/containerd bhi chal rahe hain. Falco ko node-level processes dikhnge depending driver/scoping. Pod-level alerts ko filter karo:

```text
k8s.ns.name
container.image
pod labels
proc.name
```

Exact output/filter syntax verify.

### NodePort dev churn

Dev environment mein:

- frequent deploys
- pod restarts
- smoke jobs
- ZAP scans
- fixture exec

is se alerts noisy ho sakte hain. Mitigation:

| Noise source | Fix |
|---|---|
| smoke exec commands | use httpGet / dedicated smoke image |
| ZAP requests | app-layer, usually not syscall shell noise unless command exec |
| dev shell debugging | scoped exception with expiry |
| probe exec | replace with httpGet |
| operator health checks | verify probe types |

---

## 2.6 DAY5-LAB-002 close-out: seccompProfile

Day 5 residual issue:

```text
DAY5-LAB-002 = missing seccompProfile
```

Day 9 close karna hai.

### Edit hardened manifest

Path:

```text
lab/day-2/apps/python-order-service/k8s/hardened.yaml
```

Add pod-level securityContext:

```yaml
spec:
  template:
    spec:
      securityContext:
        runAsNonRoot: true
        runAsUser: 10001
        seccompProfile:
          type: RuntimeDefault
      containers:
        - name: python-order-service
          image: gitlab:3050/devsecops-platform/project-alpha/python-order-service@sha256:<digest>
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop: ["ALL"]
```

Verify Kubernetes API version and field support. `seccompProfile` is stable in modern Kubernetes; your kind node `v1.31.4` should support, but verify.

### Reapply

```bash
kubectl config use-context dev
kubectl apply -f lab/day-2/apps/python-order-service/k8s/hardened.yaml
kubectl rollout status deployment/python-order-service -n dev --timeout=120s
```

### Re-run Kubescape CLI

Use Day-5 pinned Kubescape CLI image/binary. Do not use `:latest`.

Conceptual:

```bash
kubescape scan framework nsa \
  -f lab/day-2/apps/python-order-service/k8s/ \
  --format json \
  --output day9-post-seccomp-kubescape-cli.json
```

Exact flags verify for pinned CLI version.

Evidence:

```text
Linux hardening / seccomp control flips from fail to pass
```

Mark in Day-5 doc:

```text
DAY5-LAB-002 closed on YYYY-MM-DD
commit: <sha>
manifest hash: <sha256 hardened.yaml>
Kubescape CLI report: day9-post-seccomp-kubescape-cli.json
operator rescan: pending/complete
```

---

### ✅ Topic 2 — Key Takeaways / Interview Questions

### Key takeaways

1. Use Falco rule classes, not invented rule IDs.
2. Exceptions must be scoped, ticketed, expiring.
3. Kubescape Operator control IDs may drift from CLI; verify installed operator.
4. Triage flow: scope → true/noise → contain/fix/ticket → re-test.
5. Exec probes create runtime noise; prefer httpGet.
6. DAY5-LAB-002 closes with seccompProfile RuntimeDefault + CLI/operator evidence.

### Interview questions

**Q1. Falco alert true positive kaise distinguish karoge noise se?**  
Namespace, pod, image, digest, process, command, expected deployment activity, probe type, ticketed exceptions.

**Q2. Kubescape CLI control ID operator mein same hoga?**  
Assume nahi. Verify against installed operator version.

**Q3. Exec probe Falco ke liye kyun problem hai?**  
Probe container mein process spawn karta hai, shell/process rules trigger kar sakta hai.

**Q4. Exception ko global kyun nahi karte?**  
Blast radius badh jata hai. Namespace/resource scoped + expiry preferred.

**Q5. DAY5-LAB-002 kaise close karoge?**  
seccompProfile RuntimeDefault add karo, reapply, Kubescape CLI rescan, operator evidence, doc update.

---

# 📘 TOPIC 3 — Runtime Gates, Dev→Stage→Prod Policy & Day-10 Bridge

## 3.1 Policy tiering: dev/stage/prod

Day 9 policy honest tiering:

| Environment | Falco | Kubescape Operator | Admission |
|---|---|---|---|
| dev | observe + alert | scheduled scan / opt-in continuous | disabled (`capabilities.admissionController: disable`) |
| stage | observe + alert | scheduled scan + metrics | enable webhook only after dev baseline; stock `failurePolicy: Ignore`; enforce only ticketed low-noise rules |
| prod | observe + alert | scheduled scan + metrics | enable only narrow, hard rules; never on unreviewed failurePolicy Fail |

### Prod enforce candidates

Only after baseline:

```text
privileged: true
hostPath mounts
missing resource limits (if org standard stable)
allowPrivilegeEscalation: true
running as root where policy forbids
automountServiceAccountToken: true where not needed
```

Never enforce noisy controls day-zero:

```text
CSP headers
broad image registry rules
legacy namespace exceptions
flaky framework controls
```

### Admission ≠ prod scan

Day 8 rule stands:

```text
ZAP active scan non-prod pe.
Admission control prod pe policy gate ho sakta hai, lewo runtime active scan nahi.
```

---

## 3.2 Placement across clusters

Lab sequence:

```text
Day 9:
  install Falco + Kubescape Operator in dev only

After triage cadence:
  install in stage

After stage burn-down + capacity + admission-behavior review:
  enable admission in prod only for narrow, low-noise rules — never as a blanket day-zero enforce
```

Resource math:

```text
3 clusters × operator suite
= more pods, PVCs, node-agent, admission webhooks
```

62GB host pe possible, but:

- heavy Kaniko/Trivy/ZAP jobs ke saath deploy time avoid karo
- Runner concurrent=2 rakho
- capacity check before each install

### Scope honesty: Falco vs Kubescape admission

```text
Falco: DaemonSet — all scheduled pods on the kind-dev node (namespace-agnostic)
Kubescape Operator: pods in kubescape namespace
Kubescape admission webhook: chart renders one ValidatingWebhookConfiguration without namespaceSelector in 1.42.0 — scope lives in admission rules/SecurityException CRDs, not Helm values
```

If you need namespace-scoped admission: express it in the CRD/policy schema — verify exact keys on installed chart + Kubescape docs. Do not edit the chart-rendered webhook by hand; that is not GitOps-safe.

---

## 3.3 CI runtime state check after promotions

Goal:

> Promotion job ke baad ek cheap “runtime state healthy” line log karo.

But RBAC caveat:

Day-6 `gitlab-deployer` SA namespace-scoped hai. Usko:

```text
kubectl get ds -n falco
kubectl get pods -n kubescape
kubectl get validatingwebhookconfigurations
```

ka permission nahi hai unless explicitly granted.

Do options:

| Option | Verdict |
|---|---|
| broaden deployer SA | ❌ avoid |
| create separate `ci-runtime-reader` SA + Vault kubeconfig | ✅ preferred |
| run manual from admin shell | okay for lab, not CI evidence |

### `ci-runtime-reader` design

ClusterRole concept:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: ci-runtime-reader
rules:
  - apiGroups: ["apps"]
    resources: ["daemonsets", "deployments", "replicasets"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["pods", "namespaces", "services"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["admissionregistration.k8s.io"]
    resources: ["validatingwebhookconfigurations"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["kubescape.io"] # verify API group
    resources: ["*"] # narrow later; verify CRD names
    verbs: ["get", "list", "watch"]
```

Say honestly:

> `resources: ["*"]` for kubescape.io is a starting convenience. Narrow after you know exact CRDs.

SA:

```text
namespace: ci
name: ci-runtime-reader
```

TokenRequest kubeconfig:

```text
secret/data/ci/kubeconfig/dev-runtime-reader
```

Vault policy:

```hcl
path "secret/data/ci/kubeconfig/dev-runtime-reader" {
  capabilities = ["read"]
}
```

### CI job conceptual

```yaml
runtime_state_check_dev:
  stage: post-deploy
  needs:
    - job: deploy_dev
      artifacts: true
  image: <pinned-internal-kubectl-toolbox-image>
  id_tokens:
    VAULT_ID_TOKEN:
      aud: "http://vault:8200"
  variables:
    VAULT_ADDR: "http://vault:8200"
    VAULT_ROLE: "ci-gitlab-runtime-reader"
    KUBECONFIG_PATH: "$CI_PROJECT_DIR/.kubeconfig-runtime-dev"
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  script:
    - |
      set -eu
      : "${KANIKO_DIGEST:?KANIKO_DIGEST required}"

      vault login -method=jwt role="$VAULT_ROLE" jwt="$VAULT_ID_TOKEN" # verify CLI flags

      vault kv get -field=kubeconfig secret/ci/kubeconfig/dev-runtime-reader > "$KUBECONFIG_PATH"
      chmod 600 "$KUBECONFIG_PATH"

      FALCO_READY=$(kubectl --kubeconfig "$KUBECONFIG_PATH" -n falco get ds falco -o jsonpath='{.status.numberReady}' 2>/dev/null || echo 0)
      FALCO_DESIRED=$(kubectl --kubeconfig "$KUBECONFIG_PATH" -n falco get ds falco -o jsonpath='{.status.desiredNumberScheduled}' 2>/dev/null || echo 0)

      KS_PODS=$(kubectl --kubeconfig "$KUBECONFIG_PATH" -n kubescape get pods --no-headers 2>/dev/null | wc -l || echo 0)

      echo "RUNTIME_STATE_CHECK digest=${KANIKO_DIGEST} falco_ready=${FALCO_READY}/${FALCO_DESIRED} kubescape_pods=${KS_PODS}"

      if [ "$FALCO_READY" = "0" ]; then
        echo "WARNING: Falco not ready in dev"
      fi

      rm -f "$KUBECONFIG_PATH"
      vault token revoke -self || true
  after_script:
    - rm -f "$KUBECONFIG_PATH" || true
  artifacts:
    when: never
```

Verify:

- exact DaemonSet name
- jsonpath fields
- Vault CLI flags
- toolbox image pin
- RBAC permissions

This is cheap evidence:

```text
promotion happened
runtime watchers were present
digest X deployed with Falco/Kubescape state recorded
```

---

## 3.4 Day-10 ArgoCD bridge

One paragraph only:

Day 10 ArgoCD pull model `kubectl set image` push flow ko replace karega: Git commit mein digest update hoga, ArgoCD sync karega, admission webhook same digest/object ko evaluate karega, Falco pod ko watch karega. RBAC subject CI `gitlab-deployer` SA se ArgoCD controller SA mein shift hoga, lekin digest contract same rahega: **what got scanned is what’s running, and the running thing is watched**.

---

## 3.5 Metrics that matter

Runtime metrics should be burndown-oriented, not vanity.

| Metric | Meaning | Good trend |
|---|---|---|
| TTP-class detections per week | shell spawn, sensitive write, egress classes | decreasing or explained |
| untriaged Falco alerts | alerts without ticket/decision | near zero |
| Kubescape compliance delta Mon–Fri | control failures added/removed | decreasing new fails |
| admission denials prevented | bad deployments blocked | meaningful only after stable policy |
| expired exceptions in use | should fail pipeline/operator review | zero |
| operator scan completeness | scans actually running | stable |
| Falco daemon readiness | watcher alive | high |

Avoid:

```text
total alerts ever = vanity
```

Focus:

```text
new actionable runtime findings per digest/environment
```

---

## 3.6 360° evidence chain update

Day 8 evidence chain ko Day 9 extend karo:

```text
Pipeline #
  │
  ├── KANIKO_DIGEST
  ├── Trivy image report on digest
  ├── Kubescape CLI manifest report
  ├── ZAP report on deployed digest (dev/stage)
  ├── GitLab environment deployment history
  ├── Vault audit: job read kubeconfig
  ├── Falco event log snippet post-deploy
  └── Kubescape Operator scan summary post-deploy
```

ASCII:

```text
commit abc1234
   │
   ▼
digest sha256:X
   │
   ├── Trivy: X scanned
   ├── Kubescape CLI: manifests scanned
   ├── ZAP: dev digest X scanned
   ├── deploy_dev: env history records X
   ├── Falco: runtime events for pod running X
   └── Kubescape Operator: live posture for pod/deployment X
```

Compliance narrative:

> “Prod/stage mein jo digest chal raha hai, wahi build-time scan hua, deploy-time policy pass hua, DAST non-prod pe validate hua, aur runtime watchers usi workload ko dekh rahe hain.”

---

### ✅ Topic 3 — Key Takeaways / Interview Questions

### Key takeaways

1. Dev observe-only; stage audit/metrics; prod narrow enforce only after baseline.
2. Admission enforce is deliberate and reversible.
3. Falco/Kubescape install dev first; capacity check before stage/prod.
4. CI runtime state check needs separate read-only RBAC, not broadened deployer.
5. Day-10 ArgoCD changes actor, not digest contract.
6. Metrics: actionable TTPs, untriaged alerts, compliance delta, admission denials prevented.
7. Evidence chain now includes runtime logs/CRD summaries.

### Interview questions

**Q1. Prod admission kab enable karoge?**  
Jab controls stable ho, noisy exceptions triaged ho, rollback path clear ho, aur admission scoping demonstrated in dev/stage.

**Q2. CI se Falco state kaise check karoge bina deployer RBAC broaden kiye?**  
Separate `ci-runtime-reader` SA + Vault kubeconfig + narrow read-only ClusterRole.

**Q3. ArgoCD cutover ke baad Falco ka role?**  
Same: watches running pods. Pipeline actor change hota hai, runtime visibility nahi.

**Q4. Admission denial ka metric kyun important hai?**  
Ye proves karta hai policy ne bad deployment ko actual entry se roka, not just reported it.

**Q5. 360 evidence chain mein runtime kya add karta hai?**  
Falco event snippet + operator live scan summary, linked to same digest/pipeline.

---

# 🧭 Consolidated ASCII Diagrams

## 1. Day-5 → Day-9 timeline

```text
Day 5                         Day 7                         Day 8                         Day 9
Pre-artifact gates            Promotion                       DAST                          Runtime
─────────────────             ───────────────                 ─────────────                 ─────────────
Trivy image scan digest       dev auto deploy                 ZAP on dev digest             Falco syscall watch
Kubescape CLI manifests       stage manual                    report-only                   Kubescape Operator
                              prod manual                     non-prod only                 admission audit/enforce
                                                                                              runtime evidence
```

## 2. kind node Falco view

```text
Host VM
├── GitLab container        ← not visible to in-kind Falco
├── SonarQube container     ← not visible
├── Vault container         ← not visible
│
└── kind-dev node container
    ├── kubelet
    ├── containerd
    ├── pod: python-order-service
    ├── pod: day9-fixture
    └── DaemonSet: falco
          │
          └── sees syscalls/events within this node’s workload domain
```

## 3. Admission webhook flow

```text
kubectl apply / ArgoCD sync
        │
        ▼
kube-apiserver
        │
        ▼
ValidatingWebhookConfiguration
        │
        ▼
Kubescape admission-controller
        │
        ├── allow → object persisted
        └── deny  → API error, object not created
```

## 4. Triage flow

```text
Alert
  │
  ▼
Which env/pod/digest?
  │
  ├── dev fixture → lab triage
  └── stage/prod → incident path
        │
        ▼
True positive?
  ├── Yes → contain → rotate → fix → re-test
  └── No  → scoped ticketed exception → expiry review
```

## 5. Evidence flow

```text
Pipeline #
  │
  ├── dotenv KANIKO_DIGEST
  ├── Trivy report artifact
  ├── Kubescape CLI report artifact
  ├── ZAP report artifact
  ├── GitLab environment history
  ├── Vault audit log
  ├── Falco pod log snippet
  └── Kubescape Operator CRD summary
```

---

# 🎯 Top 5 Interview Gotchas for Day 9

## Gotcha 1: GitLab-native runtime trap

Wrong:

```text
GitLab CE will show Falco/Kubescape runtime dashboard
```

Right:

```text
CE = self-managed Helm installs + in-cluster logs/CRDs + CI summaries.
No native runtime security product assumption.
```

Interview line:

> I treat Falco and Kubescape Operator as cluster-native security plane, not GitLab UI features. Evidence is correlated through pipeline, digest, Vault audit, and cluster logs/CRDs.

---

## Gotcha 2: eBPF vs kernel module trap on kind/host

Wrong:

```text
Any Falco driver will work everywhere
```

Right:

```text
Modern eBPF needs BTF/CO-RE support.
Kernel module may fail due kernel headers/version.
Verify uname -r, /sys/kernel/btf/vmlinux, chart driver mode.
```

Interview line:

> On modern kernels I prefer Falco modern eBPF. On kind, I validate host BTF and node visibility before trusting detections.

---

## Gotcha 3: admission webhook failurePolicy self-DoS trap

Wrong:

```text
Turn on enforce with failurePolicy Fail for maximum security
```

Right:

```text
Webhook unavailable + Fail = all matching deploys blocked.
Start disabled, enable only with understood `failurePolicy: Ignore`, enforce only narrow low-noise rules after baseline.
```

Interview line:

> Admission control is availability-sensitive. I roll it out reversibly: audit → scoped ignore/fail review → narrow enforce.

---

## Gotcha 4: operator vs CLI confusion trap

Wrong:

```text
Kubescape Operator is just CLI in a pod
```

Right:

```text
Operator = CRDs, storage, scheduler, node-agent, kubevuln, admission, continuous posture.
CLI = one-shot scan/report.
```

Interview line:

> CLI gives pre-deploy evidence. Operator gives live cluster compliance and admission policy. Same frameworks, different lifecycle phase.

---

## Gotcha 5: SA token mount in Falco demo pods trap

Wrong:

```text
Read SA token in fixture to test sensitive mount rule
```

Right:

```text
Hardened fixture should have automountServiceAccountToken: false.
If token is absent, rule may not trigger; that is a pass for hardening, not failure.
If present, it is a finding.
```

Interview line:

> I don’t intentionally mount SA tokens in lab fixtures unless testing legacy behavior. Day-5 hardening expects no mount; Falco sensitive-mount rule is for detecting unexpected access where mounts exist.

---
# 🧪 30–45 Minute Lab Exercise: Falco + Kubescape Operator in dev kind cluster

Goal:

1. capacity/kernel precheck
2. Falco install dev cluster
3. controlled TTP simulation + log evidence
4. Kubescape Operator install (scan-only, admission disabled)
5. scan summary capture
6. optional admission experiment (enable webhook; stock failurePolicy Ignore)
7. DAY5-LAB-002 seccomp close
8. hold/revert decisions documented

All actions only in `dev` cluster/namespace.

---

## Part 0 — Create lab doc

```bash
mkdir -p lab/day-9
touch lab/day-9/Day-9-Lab.md
```

Evidence template:

```markdown
# Day 9 Lab Evidence

Date:
Host:
Cluster context: dev
Digest under test:
Kernel:
BTF present:
Falco chart:
Falco image:
Kubescape Operator chart:
Kubescape pods:
Admission:
Simulated TTPs:
Falco alerts:
Kubescape scan summary:
DAY5-LAB-002 status:
Decisions:
```

---

## Part 1 — Capacity + kernel precheck (5 min)

On host:

```bash
free -h
df -h
uname -r
ls -l /sys/kernel/btf/vmlinux
helm version
kubectl config use-context dev
kubectl describe node dev-control-plane | sed -n '/Allocated resources/,$p'
```

Verify:

- enough RAM headroom
- BTF present for modern eBPF
- Helm available
- dev context active

Record:

```text
kernel:
BTF: present/absent
allocated resources:
```

If BTF absent:

```text
Use fallback driver per Falco docs, but lab confidence reduces.
Do not force kernel module from memory; verify chart/docs.
```

---

## Part 2 — Install Falco in dev cluster (8 min)

Add repo:

```bash
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm repo update
```

Create values file:

```bash
cat > lab/day-9/falco-values.yaml <<'EOF'
# Verify every key against Falco chart 9.2.2 docs
driver:
  kind: modern_ebpf

falcosidekick:
  enabled: false
EOF
```

Install:

```bash
helm install falco falcosecurity/falco \
  --namespace falco \
  --create-namespace \
  --version 9.2.2 \
  --values lab/day-9/falco-values.yaml
```

Verify:

```bash
kubectl get pods -n falco -o wide
kubectl get ds -n falco
kubectl logs -n falco ds/falco --tail=100
```

Exact DaemonSet name verify.

Check images:

```bash
kubectl get pods -n falco -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].image}{"\n"}{end}'
```

Expected pinned:

```text
falcosecurity/falco:0.45.2
driver-loader/falcoctl images as per chart, verify
```

If pods not Running:

```bash
kubectl describe pod -n falco <pod>
kubectl describe node dev-control-plane
```

Check:

- taints/tolerations
- privileged/securityContext
- driver init errors
- BTF availability

---

## Part 3 — Controlled detection: shell spawn fixture (7 min)

Create fixture pod. Use a pinned fixture image. If public busybox/alpine, verify tag and mirror internally. Example placeholder:

```bash
cat > lab/day-9/day9-fixture.yaml <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: day9-fixture
  namespace: dev
  labels:
    app: day9-fixture
    day9.lab/fixture: "true"
spec:
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    runAsUser: 10001
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: shell
      image: <pinned-fixture-image:tag> # verify/mirror; do not use :latest
      command: ["sleep", "infinity"]
      securityContext:
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
EOF
```

Apply:

```bash
kubectl apply -f lab/day-9/day9-fixture.yaml
kubectl wait --for=condition=Ready pod/day9-fixture -n dev --timeout=60s
```

Simulate TTP 1: spawned shell

```bash
kubectl exec -n dev day9-fixture -- /bin/sh -c 'echo day9-shell-spawn; exit'
```

Capture Falco evidence:

```bash
kubectl logs -n falco ds/falco --tail=200 | grep -i 'day9-fixture\|dev\|shell'
```

Exact grep/rule name verify. Paste matching line into lab doc.

Expected rule class:

```text
spawned shell in container
```

Cleanup marker:

```bash
kubectl exec -n dev day9-fixture -- rm -f /etc/day9-lab-marker || true
```

---

## Part 4 — Controlled detection: sensitive path write attempt (5 min)

The fixture in Part 3 intentionally uses `readOnlyRootFilesystem: true`. That means a real write to `/etc/day9-lab-marker` will fail with a read-only filesystem error. That is expected — do not “fix” it by making the root filesystem writable just to force an alert.

Simulate a harmless write attempt under `/etc`:

```bash
kubectl exec -n dev day9-fixture -- touch /etc/day9-lab-marker || true
```

Do not modify `/etc/passwd`. Use marker filename only.

Capture Falco evidence:

```bash
kubectl logs -n falco ds/falco --tail=200 | grep -i 'day9-fixture\|/etc/day9-lab-marker\|write'
```

Expected outcomes:

```text
A. Falco logs a write/open attempt touching a well-known directory, even if syscall fails with EROFS — good evidence, keep it.
B. No Falco alert because the write is denied before/at filesystem layer and the rule does not fire on failed open/touch — also acceptable; record it honestly.
```

If you need a positive write-alert demo for the rule, only do it in a lab-only variant fixture with an explicitly writable, non-sensitive well-known directory created for the test (verify which paths your Falco ruleset covers), then revert to the hardened fixture. Do not loosen the hardened fixture permanently.

Cleanup:

```bash
kubectl exec -n dev day9-fixture -- rm -f /etc/day9-lab-marker || true
```

If Falco does not detect:

```text
verify driver mode, rule enabled, container metadata enrichment, event output.
Record the honest result rather than inventing detection evidence.
```

---

## Part 5 — SA token mount check (3 min)

Expected hardened fixture:

```yaml
automountServiceAccountToken: false
```

Check:

```bash
kubectl exec -n dev day9-fixture -- ls -la /var/run/secrets/kubernetes.io/serviceaccount || true
```

Expected:

```text
directory absent or not mounted
```

Interpretation:

```text
If absent → hardening pass.
If present → finding, fix manifest.
```

Do not intentionally mount SA token just to trigger rule unless testing legacy behavior, and then document as lab-only.

---

## Part 6 — Outbound/DNS probe (4 min)

Use fixture image tools or temp pod with pinned netcat/curl/busybox. Verify available commands.

Option A: DNS probe:

```bash
kubectl exec -n dev day9-fixture -- nslookup kubernetes.default.svc.cluster.local || true
```

Option B: TCP connect to cluster DNS/API if tools exist:

```bash
kubectl exec -n dev day9-fixture -- nc -zv kube-dns.kube-system.svc.cluster.local 53 || true
```

Exact service name/IP verify.

Capture:

```bash
kubectl logs -n falco ds/falco --tail=200 | grep -i 'day9-fixture\|outbound\|connect'
```

Expected rule class:

```text
outbound network connection
```

If no alert:

```text
rule may be scoped to unexpected processes/images. Verify default rules and exceptions.
```

---

## Part 7 — Install Kubescape Operator in dev (8 min)

Add repo:

```bash
helm repo add kubescape https://kubescape.github.io/helm-charts/
helm repo update
```

Create values (chart 1.42.0 keys, verified against values.yaml):

```bash
cat > lab/day-9/kubescape-operator-values.yaml <<'EOF'
# Verified keys for kubescape-operator chart 1.42.0
# Goal: standalone, in-cluster storage, admission OFF for Day-9 baseline
clusterName: dev

storage:
  enabled: true
  # PVC/class settings: verify on docs/local disk; kind local-path usually binds default class

capabilities:
  configurationScan: enable
  vulnerabilityScan: enable
  admissionController: disable   # no webhook objects rendered — Day-9 default
  continuousScan: disable        # opt-in only: set continuousScanning.matchingRules.namespaces: [dev]

# excludeControls: [] # add only with ticket/expiry
EOF
```

Install:

```bash
helm install kubescape-operator kubescape/kubescape-operator \
  --namespace kubescape \
  --create-namespace \
  --version 1.42.0 \
  --values lab/day-9/kubescape-operator-values.yaml
```

Verify:

```bash
kubectl get pods -n kubescape -o wide
kubectl get deploy,ds -n kubescape
kubectl get pvc -n kubescape
kubectl get storageclass
kubectl get validatingwebhookconfigurations | grep kubescape
```

Expected webhook check at this stage:

```bash
kubectl get validatingwebhookconfigurations | grep kubescape && echo "webhook present (unexpected for Day-9 baseline)" || echo "no kubescape webhook — expected"
```

Exact resource names verify.

Check images:

```bash
kubectl get pods -n kubescape -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].image}{"\n"}{end}'
```

Record chart/app version.

---

## Part 8 — Capture Kubescape scan summary (5 min)

Discover CRDs:

```bash
kubectl api-resources | grep -i kubescape
```

Then:

```bash
kubectl get <scan-cr-kind> -A
kubectl get <scan-cr-kind> -A -o wide
```

Exact CRD kind/name verify.

If operator schedules periodically, wait or trigger according to docs. Do not invent command. Possible evidence sources:

```bash
kubectl logs -n kubescape deploy/<operator-or-scheduler-deployment> --tail=200
kubectl logs -n kubescape deploy/<admission-controller-deployment> --tail=200
```

Capture summary:

```text
controls failed:
controls passed:
framework:
namespace:
resource:
```

Paste into lab doc.

If no results yet:

```text
verify storage PVC bound, scheduler running, scan CR created.
```

---

## Part 9 — Optional admission experiment (enable then observe; 5 min)

Create non-compliant but harmless fixture for admission evaluation. First enable webhook with the experiment values; there is no `mode: audit` key in chart 1.42.0 — stock `failurePolicy: Ignore` means denials should not hard-block API calls, but admission rules/CRDs can still evaluate and log. Verify your installed behavior.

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
helm upgrade kubescape-operator kubescape/kubescape-operator -n kubescape -f lab/day-9/kubescape-admission-values.yaml --version 1.42.0
```

Prefer `--dry-run=server` if webhook evaluates dry-run; verify.

```bash
cat > lab/day-9/day9-noncompliant-fixture.yaml <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: day9-noncompliant-fixture
  namespace: dev
  labels:
    app: day9-noncompliant-fixture
spec:
  containers:
    - name: shell
      image: <pinned-fixture-image:tag>
      command: ["sleep", "infinity"]
EOF
```

Try server-side dry-run:

```bash
kubectl apply -f lab/day-9/day9-noncompliant-fixture.yaml --dry-run=server
```

Verify whether admission webhook evaluates dry-run. If yes, capture API output/admission logs.

If dry-run does not evaluate webhook, apply real fixture briefly:

```bash
kubectl apply -f lab/day-9/day9-noncompliant-fixture.yaml
kubectl get pod day9-noncompliant-fixture -n dev
kubectl delete pod day9-noncompliant-fixture -n dev
```

Check admission logs (exact deployment/pod names verify):

```bash
kubectl get pods -n kubescape
kubectl logs -n kubescape deploy/operator --tail=200 | grep -i 'admission\|webhook\|deny\|validation' || true
```

Expected when webhook enabled (stock failurePolicy Ignore):

```text
policy evaluated (if rules configured)
violation logged or ignored per rule outcome
object persists — unless your configured admission rules say deny
```

If object blocked:

```text
admission rules in your cluster are actively denying. That is enforce behavior, not audit. Disable/fix immediately for Day-9 lab.
```

Roll back admission to Day-9 default:

```bash
helm upgrade kubescape-operator kubescape/kubescape-operator -n kubescape -f lab/day-9/kubescape-operator-values.yaml --version 1.42.0
kubectl get validatingwebhookconfigurations | grep kubescape || echo "admission webhook absent — expected Day-9 default"
```

Hold decision:

```text
Dev admission remains disabled (capabilities.admissionController: disable) until triage cadence + rule correctness exists.
```

---

## Part 10 — DAY5-LAB-002 seccomp close-out (5 min)

Edit:

```text
lab/day-2/apps/python-order-service/k8s/hardened.yaml
```

Ensure pod-level:

```yaml
securityContext:
  seccompProfile:
    type: RuntimeDefault
```

Apply to dev:

```bash
kubectl config use-context dev
kubectl apply -f lab/day-2/apps/python-order-service/k8s/hardened.yaml
kubectl rollout status deployment/python-order-service -n dev --timeout=120s
```

Re-run Kubescape CLI using pinned Day-5 CLI version:

```bash
kubescape scan framework nsa \
  -f lab/day-2/apps/python-order-service/k8s/ \
  --format json \
  --output lab/day-9/day9-post-seccomp-kubescape-cli.json
```

Exact flags verify.

Evidence:

```bash
grep -i seccomp lab/day-9/day9-post-seccomp-kubescape-cli.json || true
```

Or inspect report HTML/JSON.

Update Day-5 doc:

```text
DAY5-LAB-002 closed on <date>
manifest: lab/day-2/apps/python-order-service/k8s/hardened.yaml
commit: <sha>
report: lab/day-9/day9-post-seccomp-kubescape-cli.json
```

---

## Part 11 — Revert/hold decisions (2 min)

Day 9 default decisions:

```text
Falco dev: enabled observe/alert
Kubescape Operator dev: enabled continuous scan
Admission dev: disabled (`capabilities.admissionController: disable`), not enforce
Stage/prod: not installed/enforced yet
Falcosidekick: disabled
Exceptions: only DAY9-LAB-001 scoped/expiring
```

If anything unstable:

```bash
helm uninstall falco -n falco
helm uninstall kubescape-operator -n kubescape
```

But uninstall removes lab evidence. Better snapshot outputs first.

---

## Part 12 — Final evidence capture (3 min)

Fill `lab/day-9/Day-9-Lab.md`:

```markdown
# Day 9 Lab Evidence

Date:
Host:
Cluster context: dev
Kernel:
BTF present:
Falco chart: 9.2.2
Falco image: docker.io/falcosecurity/falco:0.45.2 (verify actual)
Kubescape Operator chart: 1.42.0
Admission: audit/disabled

## Capacity
free -h:
df -h:
allocated resources:

## Falco TTP simulations
1. shell spawn:
   command:
   falco log line:

2. sensitive file write:
   command:
   falco log line:

3. SA token mount:
   expected absent:
   observed:

4. outbound/DNS probe:
   command:
   falco log line or no-alert explanation:

## Kubescape Operator
pods:
PVC:
scan CR summary:
controls failed/passed:

## Admission experiment
manifest:
dry-run/apply result:
admission log snippet:
blocking observed? yes/no

## DAY5-LAB-002
seccompProfile added:
CLI report:
control flipped:
status: closed/pending

## Decisions
Falco dev: observe/alert
Kubescape dev: continuous scan
Admission dev: disabled
Stage/prod: deferred
Exceptions: DAY9-LAB-001 scoped/expiring
```

---

# 🧠 Day 9 Final Mental Model

```text
Runtime security =
  syscall visibility (Falco)
+ live cluster posture (Kubescape Operator)
+ reversible admission policy
+ ticketed exceptions
+ digest-linked evidence
```

Core invariants:

```text
1. Pre-deploy gates are not enough.
2. Falco in kind sees kind node workloads, not host GitLab.
3. Kubescape Operator is not CLI; it is continuous in-cluster control plane.
4. Admission starts audit/disabled; enforce is deliberate.
5. Exceptions need ticket + owner + expiry.
6. DAY5-LAB-002 closes with seccompProfile evidence.
7. Day-10 ArgoCD changes actor, not digest/runtime contract.
```

Save-worthy one-liner:

> Day 9 closes the loop from commit to syscall: the same digest that passed Trivy/Kubescape CLI/ZAP is now watched at runtime, with Falco behavior alerts and Kubescape Operator live policy — while admission enforcement remains reversible, scoped, and evidence-backed.
