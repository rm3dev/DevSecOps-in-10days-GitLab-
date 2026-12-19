# Day 9 — Runtime Security: Falco + Kubescape Operator

**Cluster:** kind-dev only (guardrail: dev namespace / fixture pods — never prod/GitLab).
**Host:** <lab-host>-class shared host, 62 GB.
**Pinned (verify 2026-12-16):** Falco chart `falcosecurity/falco:9.2.2` (app 0.45.2), Kubernetes ≥1.x, node kernel BTF check pending (Part 1). Kubescape Operator chart `kubescape/kubescape-operator:1.42.0` (app 1.42.0).

## Locked decisions (2026-12-19)

1. **Admission stays DISABLED in dev** by default (no triage cadence yet); optional stock-Ignore experiment after scan-only is green; rollback = helm upgrade back to `kubescape-operator-values.yaml`. No `mode: audit` key exists — observation = enable w/ stock Ignore + watch.
2. **Falco driver:** `modern_ebpf` (CO-RE/BTF) preferred — precheck `uname -r` ≥5.8 + `/sys/kernel/btf/vmlinux`.
3. **DAY5-LAB-002 closes today** — `seccompProfile: RuntimeDefault` on pod securityContext in `hardened.yaml` → apply → Kubescape CLI re-run → control flip evidence → close-out line in Day-5 doc.
4. **DAY9-LAB-001 reserved** for any suppression needed today (Day-4/5 discipline: id + reason + expiry + owner). None planned.
5. Pacing: Falco Part 2 detection first, Kubescape operator second, admission experiment opt-in, DAY5-LAB-002 close last, then evidence. **Do NOT** enable admission unconditionally; do NOT invent detection output — record failures honestly.

## Parts

- Part 1 — capacity + kernel precheck (`uname -r`, BTF, docker stats, helm present, kubectl top)
- Part 2 — Falco install (`-n falco`, pinned chart, modern_ebpf) → DaemonSet green → fixture pod (non-root 10001, `automountServiceAccountToken: false`, RO rootfs OK) → TTP class exec: `sh -c 'echo day9-shell-spawn; exit'` + sensitive-write attempt → evidence `kubectl -n falco logs ds/falco | grep -iE "shell|day9-lab-marker|/etc/"`
- Part 3 — Kubescape Operator scan-only (`-n kubescape`, `kubescape-operator-values.yaml`) → components green → trigger scan (operator/CR — mechanism verify on install) → summary → OPTIONAL admission enable + fixture re-apply + logs → rollback to scan-only
- Part 4 — DAY5-LAB-002: edit hardened.yaml (add seccompProfile RuntimeDefault) → apply → Falco re-run (still detects) → Kubescape CLI re-run → flip evidence → Day-5 doc updated
- Part 5 — Revert/hold: admission disabled stands; emergency-disable command in runbook (helm uninstall / rollback values)
- Part 6 — Evidence capture here + DAY5-LAB-002 close line; retention honestly noted (pod logs ephemeral → evidence doc is the artifact)

## Errata (append as we go)

- (pending Part 1) kernel/BTF status; helm version; chart values-keys verification on install (`driver.kind`, `capabilities.*`, `storage.*`); falcosidekick stays disabled; driver-loader tag = chart default (verify).
- (pending Part 3) admission CRD names/kinds; operator component names; CR scan-trigger mechanism; CRD install-once caveat on uninstall.

## Part 2 — Falco install + controlled detection (evidence, 2026-12-19)

- `helm install falco falcosecurity/falco --version 9.2.2 -n falco --create-namespace --set driver.kind=modern_ebpf` — first run deployed (rev 1); accidental double-run → "cannot re-use a name that is still in use" (harmless; Helm install ≠ idempotent — use `helm upgrade` henceforth). Release: chart `falco-9.2.2`, app `0.45.2`, STATUS `deployed`.
- **3/3 DaemonSet pods Running 2/2 (falco + falcoctl sidecar), 0 restarts.**
- `falco-falcoctl` + `falco` ConfigMaps only — **default rules are image-baked** (`/etc/falco/falco_rules.yaml`), not a separate rules ConfigMap; schema validation ok.
- Log confirms: `Opening 'syscall' source with modern BPF probe.` — modern_ebpf, NOT kmod/auto fallback. Kernel 6.8.0-1018-azure, BTF present.
- Rule classes observed in the wild (host/runc noise, dev cluster): "Executing binary not part of base image" (Critical ×3, runc mount) and "Log files were tampered" (Warning, dpkg.log openat) — container_id resolved, `container_name=<NA>`, `k8s_pod_name=<NA>`.

**TTY vs non-TTY (the honest finding):**
- `kubectl -n dev exec day9-fixture -- sh -c '...'` (non-interactive) → **NO Falco event.** Default terminal-shell rule is TTY-conditioned.
- `kubectl -n dev exec -it day9-fixture -- sh -c 'echo day9-tty-spawn; exit'` (interactive) → **EVENT FIRED (2026-12-19T13:03:32Z):** `Notice A shell was spawned in a container with an attached terminal | evt_type=execve user_uid=10001 process=sh proc_exepath=/usr/bin/dash parent=runc command=sh -c echo day9-tty-spawn; exit terminal=34816 exe_flags=EXE_LOWER_LAYER container_id=f03db81fdee0 k8s_pod_name=<NA> k8s_ns_name=<NA>` — **detection proven end-to-end.**
- `touch /etc/day9-lab-marker` → `Read-only file system` — write denied at FS layer; no rule needed/fired. Do NOT count this as an alert.

**Errata:**
- k8s metadata enrichment is OPT-IN (k8s-metacollector): without it, evidence carries container_id only — correlate via `kubectl get pods -o wide` or container_id. Cost unverified — left OFF by design for the lab.
- Exact rule name "A shell was spawned in a container with an attached terminal" (Notice) — NOT generic "Terminal shell in container"; rule semantics = attached TTY (`terminal=NonZero`), non-interactive execs unaffected by default rules.
- Container runtime socket resolution worked for host-containerd (kind nodes) — host/runc mount events appear with `container_id=host`; expect noise from runc itself (mount Critical trio) — triage, don't panic; suppression candidates → DAY9-LAB-001 if ever needed.

## Evidence log (fill as we go)

| Part | Result |
|---|---|
| 1 precheck | ✅ kernel 6.8.0-azure, BTF OK, helm v3.22.2, kind-dev ×3 nodes Ready, metrics-API absent (normal for kind) |
| 2 Falco detection | ✅ modern_ebpf loaded; TTY shell spawn detected (Notice); non-TTY silent (expected); EROFS write blocked at FS — no invent |
| 3 Kubescape scan | _pending_ |
| 3b admission experiment | _pending (optional)_ |
| 4 DAY5-LAB-002 | _pending_ |

## Part 3 — Kubescape Operator (scan-only) — evidence, 2026-12-19

Install (dev, `-n kubescape`): chart `kubescape-operator-1.42.0`, release rev 1, STATUS deployed; components Running 1/1: `kubescape`, `operator`, `kubevuln` (after grype update), `storage`, `node-agent` ×2 — **node-agent only senses dev-worker + dev-worker2 (control-plane excluded)**; appArmor reported `unloaded` on both workers; hostdata sensed 13:17:17Z. PVC `kubescape-storage` Bound (5Gi, `standard` SC, WaitForFirstConsumer).

Admission: **NOT rendered** — `kubectl get validatingwebhookconfigurations | grep kubescape` → No resources found ✓ (locked default respected).

Scan mechanism discovered (docs): `kubectl -n kubescape create job --from=cronjob/kubescape-scheduler day9-manual-scan-<n>` → job creates an `OperatorCommand` CR (`kubescapeScan`, scanV1) → operator executes → **logs print "Overall compliance-score"**:

- Scan ID `6f568737-b334-43a5-9cfb-c7a4baecbf9a` (13:18:36Z triggered, results 13:19:01Z): **compliance-score 73**; storage artifact `results/6f568737-…json`
- Post-hardened re-scan (13:29:35Z, scan `61356b53-…`): **compliance-score 74** (+1)
- `OperatorCommand` statuses: `Completed: true` (Started → Completed ~90-100s)
- "AgentRuntimeHardening" framework 100% with **no matching resources** — honest N/A; cloud controls C-0285/C-0308 missing (no cloud APIs on kind); 2 warnings "LinuxKernelVariables expected 2, got 1" (incomplete hostdata; control-plane excluded)
- grype DB cold download ≈5.5 min (13:06:38→13:11:55Z) — kubevuln readiness pending until done; API `grype.anchore.io` reachable from lab
- ScanCVE error: kindest `local-path-provisioner@sha256:04b7d0…` → `MANIFEST_SCHEMA_UNSUPPORTED` — external image, not ours; logged, no action
- `seccompprofiles.kubescape.io` CRD present, 0 CRs (no profiles materialized; profiling not exercised — acceptable for Day-9 scope)
- Notes: SaaS backend intentionally NOT configured (standalone; warnings in install output are expected). Image-vuln CRs: `vulnerabilitymanifestsummaries` ×2 (falcoctl-artifact-install; local-path-provisioner), `vulnerabilitymanifests` ×1 (falcoctl). `servicesscanresults`: 0.

CLI absent on host (user restriction) — config-scan summary captured via operator logs instead of `kubescape scan` output. Day-5 manifest NSA flip = CI evidence pending (see Day-5 close-out).

## Part 4 — DAY5-LAB-002 close (2026-12-19)

1. `hardened.yaml` + `seccompProfile: RuntimeDefault` (pod securityContext) — committed in journal (unpushed until go).
2. Applied in `dev` ns after fixes: delete+apply; `main-latest` missing → digest pin `504e6095…`; registry private → `imagePullSecrets: [registry-credentials]`; pod Running; jsonpath confirms `seccompProfile:{type:RuntimeDefault}`.
3. Falco re-verify with fix (13:28:04Z): "A shell was spawned in a container with an attached terminal" — detection intact, user_uid=10001.
4. Operator re-scan: 73 → 74 (supporting).
5. Manifest-scan authoritative flip — TWO pushes: (a) `hardened.yaml` only → pipeline **#88** (commit `6ce74b6`): Linux hardening still Failed 4/5 (base Deployment seccomp-less), Resource Summary **96.00%**; (b) + `base/deployment.yaml` seccomp → pipeline **#89** (branch day9-seccomp-base, merged): **NSA 20/20 PASSED, Linux hardening 0/5 → 100.00%, Job succeeded** — DAY5-LAB-002 fully closed. Deploy path note: `deploy_dev` green in #89 (seccomp-hardened pods, smoke OK — verify `kubectl -n dev get deploy order-service -o jsonpath='{.spec.template.spec.securityContext}'`).

## Evidence log (fill as we go)

| Part | Result |
|---|---|
| 1 precheck | ✅ kernel 6.8.0-azure, BTF OK, helm v3.22.2, kind-dev ×3 nodes Ready, metrics-API absent (normal for kind) |
| 2 Falco detection | ✅ modern_ebpf loaded; TTY shell spawn detected (Notice); non-TTY silent (expected); EROFS write blocked at FS — no invent |
| 3 Kubescape scan | ✅ scan-only install; OperatorCommand mechanism; compliance-score 73; image-vuln CRs captured; no webhook; grype cold-download noted |
| 3b admission experiment | ⏭ skipped by design (admission stays disabled; stock-Ignore drill deferred — no triage cadence yet) |
| 4 DAY5-LAB-002 | ✅ CLOSED 100% — #88 (96%, base gap) → #89 (NSA 20/20, Linux hardening 100%); Falco re-detect OK; operator 73→74 |
