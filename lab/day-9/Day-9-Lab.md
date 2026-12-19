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

## Evidence log (fill as we go)

| Part | Result |
|---|---|
| 1 precheck | _pending_ |
| 2 Falco detection | _pending_ |
| 3 Kubescape scan | _pending_ |
| 3b admission experiment | _pending (optional)_ |
| 4 DAY5-LAB-002 | _pending_ |
