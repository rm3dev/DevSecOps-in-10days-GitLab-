# 🎧 DevSecOps Deep-Dive Study Guide — DAY 6
### Vault (Dev → Server Mode) • GitLab CI → Vault Zero-Trust Handshake • Kubernetes RBAC per kind Cluster

> **Assumed (Day 1-5 done):** Omnibus/Runner/Docker networking, variable precedence, templates repo v1.0.0→v1.1.0, Gitleaks/Sonar gates, Kaniko builds + digest capture, Trivy/Kubescape scans, RBAC basics refresher aaj bhi fast milega.

> **Your fixed context (Day 6 builds on this):** GitLab CE intranet (web **3000**, SSH **3001**, registry **3050**, Sonar **3100**, Vault **3200**); `/etc/hosts` → `gitlab` • Runner Docker executor on `devsecops-net` (jobs resolve `gitlab`/`vault` via Docker DNS, `gitlab:host-gateway` extra_hosts) • **Vault abhi DEV mode me hai (dev-root-token, in-memory, known root token — insecure by design, aaj replace hoga)** • 3 kind clusters planned, namespaces dev/stage/prod + security + argocd • **Day 6 = kubeconfigs + RBAC only** (promotion logic Day 7, ArgoCD Day 10) • Phase 1 = kubectl push, Phase 2 = ArgoCD pull • Zero static secrets in GitLab: `id_token → Vault → kubeconfig` • Apps: FastAPI (UID 10001, port 8080), Spring Boot (temurin-17), Go scratch.

> **⚠️ ERRATA (tumhare current compose me):** `hashicorp/vault:latest` dev mode me chal raha hai — **`latest` pin karna Day 5 guardrail ka violation hai** (mutable tag, uncontrolled upgrades, state format surprises). Aaj isko fix karenge: pinned version + server mode. **Errata #2:** Day 5 ke stale kind example me registry mirror port **5050** likha tha — **galat, tumhara registry 3050 hai** — neeche corrected config hai.

> **Version pins (current stable deploy se pehle VERIFY karo — ye guide ke write-time ke examples hain):**
> - `hashicorp/vault:1.20.3` — verify latest stable on vault docs
> - `kindest/node:v1.31.4` + kind CLI `v0.25.0` — verify on kind releases
> - `alpine/k8s:1.31.4` style kubectl images ya `bitnami/kubectl:1.31.4` — verify
> - Vault CLI config keys JWT auth ke liye current version docs se cross-check karo — jahan unsure hai wahan **"verify on docs"** likha hai.

---

## 📑 Table of Contents

1. [Vault — From Dev Mode to Server Mode (Zero-Trust Foundations)](#topic-1)
2. [GitLab CI → Vault Zero-Trust Handshake (JWT/OIDC Deep Dive)](#topic-2)
3. [Kubernetes RBAC — Least-Privilege Access per Cluster](#topic-3)
4. [Top 5 Interview Gotchas for Day 6](#gotchas)
5. [Lab (30-45 min): Vault Migration + kind + JWT→kubectl Handshake + Deny Proof](#lab)

---

<a id="topic-1"></a>
# TOPIC 1: Vault — From Dev Mode to Server Mode (Zero-Trust Foundations)

---

## 1.1 Dev Mode — The Honest Autopsy

**Dev mode kya hai (exact):** `-dev` flag ke saath Vault chalta hai:

- **Storage: pure in-memory** — process restart = **sab secrets GONE**.
- **Ek fixed, publicly-known root token** (`dev-root-token` by default / `-dev-root-token-id` se customize) — jo bhi jaanta hai wo admin hai.
- **No unseal** — seal hote hi na hai, koi key custody nahi.
- **No audit device by default** — kya hua, kya koi ne dekha, koi record nahi.
- TLS nahi, single listener, config file nahi — sab defaults.

**Har cheez jo toot jaati hai jaise hi REAL secret andar aata hai:**

| Concern | Dev mode me | Real secret ke saath impact |
|---|---|---|
| Restart/persistence | In-memory wipe | **Kubeconfigs/secrets udd jaate hain** — prod deploy ruk jaata hai |
| Access control | Known root token sabke paas | "Everyone is root" — least privilege ka koi matlab nahi |
| Unseal | N/A | N/A — but custody model ka abhyas bhi nahi hota |
| Audit | Off | Compliance story zero (Day 4 audit lesson echo) |
| Network | Plain HTTP, any interface | Secret MITM possible intranet pe |
| Version | `latest` (errata) | Upgrade unpredictability — format/API drift |

**Rule:** Dev mode sirf **learning/experiments** ke liye — aaj ki Lab isi ko server mode me le jaati hai. Koi bhi secret jo CI use karega, **server mode ke baad hi** andar jaayega.

---

## 1.2 Server Mode — Architecture & Init (Shamir Custody)

### Single-node architecture (tumhare 16GB VM pe)

```
┌─────────────────── VAULT SERVER (single node, same 16GB VM) ────────────────────┐
│                                                                                 │
│  ┌────────────────────┐    TLS-or-plain listener     ┌────────────────────┐     │
│  │  LISTENER tcp      │◀──── :3200 (intranet) ──────▶│  CI jobs (Runner)  │     │
│  │  vault:3200        │                              └────────────────────┘     │
│  │  tls_disable=true  │    ┌────────────────────┐                               │
│  └─────────┬──────────┘    │  ADMIN (vault CLI) │  operator terminal se         │
│            │               └────────────────────┘                               │
│            ▼                                                                    │
│  ┌──────────────────────────────────────────────────────────┐                   │
│  │  VAULT CORE: seal/unseal, auth methods, secret engines,  │                   │
│  │  policies (ACL), token store, audit broker               │                   │
│  └─────────┬────────────────────────────────────────────────┘                   │
│            ▼                                                                    │
│  ┌──────────────────────────────────────────────────────────┐                   │
│  │  STORAGE BACKEND: raft (integrated) ya file              │                   │
│  │  ★ ENCRYPTED AT REST — storage ko padhne se kuch nahi    │                   │
│  │    milta bina unseal keys ke (barrier encryption)        │                   │
│  └──────────────────────────────────────────────────────────┘                   │
└─────────────────────────────────────────────────────────────────────────────────┘
```

**file vs integrated raft (even for 1 node):**

| Aspect | `storage "file"` | `storage "raft"` (recommended) |
|---|---|---|
| Snapshots | ❌ File-system level copy (inconsistent risk) | ✅ **`vault operator raft snapshot save`** — native, consistent, atomic |
| HA/future | Nahi | ✅ Multi-node clustering ka raasta khula hai |
| Complexity | Trivial | Chhota sa extra config (node_id) |
| Tumhare liye | Sirf throwaway | **Lab + future-proof — RAFT lo** |

Raft 1-node pe bhi isliye, kyunki **DR story** snapshot-based hoti hai (1.7) — file backend pe tumhe "DB chal rahe hai jab copy kiya" jaisa consistency risk uthana padta hai.

### Shamir unseal — custody model

```
INIT:
vault operator init -key-shares=5 -key-threshold=3

  ──▶ 5 UNSEAL SHARES banate hain (Shamir's Secret Sharing)
  ──▶ 3 shares milke hi seal khulta hai (3-of-5)
  ──▶ 1 INITIAL ROOT TOKEN bhi milta hai

KEY CUSTODY MODEL:
  Share 1 ──▶ Platform lead (encrypted/handwritten, NEVER plain text in Git/chat)
  Share 2 ──▶ DevSecOps engineer (tum)
  Share 3 ──▶ Sealed envelope / offline storage (vault ke andar NAHI!)
  Share 4 ──▶ (backup custodian)
  Share 5 ──▶ (backup custodian)
  ROOT TOKEN ──▶ INIT ke baad TURANT REVOKE (vault token revoke <root-token>)
                ★ THE STEP EVERYONE SKIPS AND REGRETS ★
```

- **Root token revoke after init:** root token = forever-admin. Init ke waqt ek baar zaroori kaam (audit device enable, policies, auth methods) karo, phir **revoke**. Jab root-level kaam ho, `generate-root` process se (shares ke threshold se) naya temporary root banate hain.
- **Seal status:** Vault restart/VM reboot → **SEALED**. Unseal = 3 shares manually daalna (ya auto-unseal — 1.7).

---

## 1.3 Server Mode Config for YOUR Lab (docker-compose)

```yaml
# docker-compose.yml (Vault service — server mode, pinned)
services:
  vault:
    image: hashicorp/vault:1.20.3          # ★ PINNED (verify current stable; errata: latest nahi!)
    container_name: vault
    ports:
      - "3200:8200"
    environment:
      VAULT_ADDR: "http://0.0.0.0:8200"
      # ★ KOI dev-root-token NAHI — server mode me tokens init se aate hain
      VAULT_LOCAL_CONFIG: |
        listener "tcp" {
          address     = "0.0.0.0:8200"
          tls_disable = 1                      # intranet HTTP lab (TLS boundary — neeche)
        }
        storage "raft" {
          path    = "/vault/data"
          node_id = "vault-lab-1"
        }
        disable_mlock = true                  # container me mlock nahi chalega bina cap se
        api_addr     = "http://vault:8200"    # ★ Docker DNS name — CI jobs isi se access karte
        ui           = true
    cap_add:
      - IPC_LOCK                              # ★ disable_mlock=false + IPC_LOCK = proper way;
                                              #   lab me disable_mlock=true ka trade-off documented
    volumes:
      - vault-data:/vault/data                # ★ persistence (dev mode me ye NAHI tha)
      - vault-logs:/vault/logs
    command: server
    mem_limit: 512m                           # ★ resource budget (1.4 table)

volumes:
  vault-data:
  vault-logs:
```

**Config decisions explained:**

- **`tls_disable=1` (intranet HTTP lab):** honest call — **TLS mandatory ho jaata hai jis pal doosra trust boundary aata hai** (VM ke bahar koi client, koi cloud component, ya multi-tenant network). Tumhara current boundary: sab kuch ek VM pe, `devsecops-net` internal. TLS ki move Day 9/10 adjacency (kind pods ya ArgoCD se Vault access) me plan karo. **Verify on docs:** listener TLS keys + `tls_min_version` current version ke liye.
- **`disable_mlock` vs `IPC_LOCK`:** Vault memory ko swap-out se bachane ke liye `mlock` karta hai. Container me `IPC_LOCK` capability chahiye. **Proper way:** `cap_add: IPC_LOCK` + `disable_mlock=false` (harden way). **Lab way:** `disable_mlock=true` (swap risk documented — 16GB VM pe swap off hona chahiye). Trade-off ko likh ke rakho.
- **`api_addr = http://vault:8200`:** client-facing address advertise hota hai — CI jobs Docker DNS (`vault`) se aayenge (Day 1 networking recall). Host `/etc/hosts` me `gitlab` hai; **`vault` bhi add karo host se access ke liye** (ya host-gateway IP).

### Resource budget reality check (16GB VM)

| Component | Budget |
|---|---|
| GitLab (Day 1 tuned) | ~2.5-3GB |
| PostgreSQL (shared/GitLab+Sonar) | ~0.5-1GB |
| SonarQube trio (512MB heap caps) | ~1.5-2GB |
| Runner + job containers (1-2 concurrent) | ~1-2GB |
| **Vault (server, raft)** | **~256-512MB** — realistic single-node lab usage |
| **kind clusters** | ★ See 3.5 — **THE budget killer** |
| OS/host | ~1-1.5GB |
| **Total (without kind)** | ~6-9GB — comfortable |
| **3 kind clusters × 3 nodes** | ❌ **Not feasible** — kind node ≈ control-plane + kubelet + pods; 9 nodes = multiple GB each |
| **3 clusters × 1 control-plane node** | ⚠️ Tight but possible (~2.5-4.5GB total) — **honest recommendation: pehle DEV cluster 1-node, stage/prod banao jab zaroorat ho** |

---

## 1.4 KV v2 Deep Dive

### Mount & path model (the thing everyone trips on)

```
SECRET ENGINES VIEW (Vault path namespace):        KUBERNETES-STYLE LOGICAL VIEW:

kv-v2 engine mounted at: secret/                   "secret/myapp/db" jaisa sochte ho...

★ VAULT API paths (KV v2):
  secret/data/<group>/<app>/<key>      ← READ/WRITE (data prefix!)
  secret/metadata/<group>/<app>/<key>  ← LIST/versions/delete-metadata

★ CLI short form (vault kv command data/ prefix khud lagata hai):
  vault kv get  secret/ci/kubeconfig/dev      (CLI me "secret/..." likhte ho)
  vault kv put  secret/ci/kubeconfig/dev  file=@kubeconfig-dev.yaml
  vault kv get  -format=json secret/ci/kubeconfig/dev
```

- **`data/` vs `metadata/` trap (the classic):** policy me `secret/data/apps/*` read deta hai, lekin **directory listing ke liye `secret/metadata/apps/*` pe `list` capability chahiye**. Bina metadata path ke `vault kv list` fail hota hai even though get kaam karta hai. (Exact ACL semantics — verify on docs.)
- **KV v2 vs generic secrets engine:** v2 me **versioning, soft delete, restore, CAS (check-and-set), version metadata** built-in — generic engine (v1-style) ye nahi deta. CI secrets ke liye v2 standard hai.

```bash
# Versioning + soft delete semantics:
vault kv put secret/ci/kubeconfig/dev file=@kc-dev.yaml     # version 1
vault kv put secret/ci/kubeconfig/dev file=@kc-dev-v2.yaml  # version 2 (purana zinda!)
vault kv get -version=1 secret/ci/kubeconfig/dev            # purana version read
vault kv delete  secret/ci/kubeconfig/dev                   # SOFT delete (data/ null version)
vault kv undelete -version=2 secret/ci/kubeconfig/dev       # restore possible!
vault kv destroy -version=1 secret/ci/kubeconfig/dev        # HARD delete (irreversible)
vault kv metadata delete secret/ci/kubeconfig/dev           # poora metadata + versions gone

# CAS (concurrent-write protection):
vault kv put -cas=2 secret/ci/kubeconfig/dev file=@kc.yaml  # sirf tab likho jab current version 2 hai
```

**`vault kv get -format=json` vs raw API:** CLI JSON me `data.data.<key>` + `data.metadata.version` structure deta hai; raw API (`/v1/secret/data/...`) same shape. Job script me: `vault kv get -format=json -field=file secret/...` (field extraction) ya `jq -r '.data.data.kubeconfig'` — **artifact me kabhi mat likhna** (Topic 2.5).

---

## 1.5 Policies — Path-Based ACL Anatomy

### HCL anatomy + KV v2 pathing

```hcl
# ci-deploy.hcl — CI deploy jobs ke liye (Day 2 contract me SONAR_PROJECT_KEY jaisi naming discipline)

# ★ KV v2 READ — data/ prefix pe:
path "secret/data/ci/kubeconfig/*" {
  capabilities = ["read"]
}

# ★ LIST directory — metadata/ prefix pe (trap — 1.4):
path "secret/metadata/ci/kubeconfig/*" {
  capabilities = ["list", "read"]
}

# ★ Apne token ki info (health-check pattern in jobs):
path "auth/token/lookup-self" {
  capabilities = ["read"]
}
# ★ Token renewal (agar renewable token use karenge):
path "auth/token/renew-self" {
  capabilities = ["update"]
}
```

```hcl
# apps-readonly.hcl — app teams ke liye (KV read-only on apne paths)
path "secret/data/apps/*" {
  capabilities = ["read", "list"]     # note: list data pe nahi, metadata pe chahiye (upar dekho)
}
# admin.hcl — platform admins: ["sudo", "create", "read", "update", "delete", "list"] etc.
```

| Concept | Rule |
|---|---|
| **Deny-by-default** | Jo path match nahi hua = DENY. Koi "deny rule" nahi likha jaata — **permissions union by grant** hai (K8s RBAC jaisa — Topic 3.1) |
| Capabilities | `read, list, create, update, delete, sudo, patch` — `sudo` = sensitive root-ish paths ke liye extra flag |
| Wildcards | `*` prefix matching (`secret/data/ci/*`) — **kyun** zyada broad na rakho: kubeconfigs ke saath `*` = koi bhi secret |
| Test loop | `vault policy read ci-deploy` (verify jo likha) + `vault token capabilities -token=<tok> secret/data/ci/kubeconfig/dev` (effective perms) |

**Naming convention (tumhare repo me):** `apps-readonly`, `ci-deploy`, `admin` — policy files **platform templates repo me as-code** rakho (non-secret content, MR review — Day 3 discipline). Decide: **Haan, policies templates repo me** — justified kyunki content non-secret hai, review + semver + rollback sab milte hain (verify: policy as code ke official patterns docs me).

---

## 1.6 Auth Methods — Decision Matrix for YOUR Context

| Method | Kiske liye | Tumhare stack me | Verdict |
|---|---|---|---|
| **JWT/OIDC** | GitLab CI jobs (Day 6 ka core!) | GitLab `id_token` → Vault | ✅ **CI ka primary** |
| **AppRole** | Machines/services bina OIDC ke (role_id + secret_id) | Backup scripts, external tools (jo GitLab se nahi) | ✅ Reserved for non-CI automation |
| **Kubernetes auth** | Pods inside k8s (SA tokens) | Kind pods → Vault (Day 9 adjacency) | 🕐 Later |
| **userpass** | Humans quickly | — | ❌ CI ke liye REJECTED (static creds, weak) |
| **cert (TLS)** | mTLS infra | Intranet HTTP me moot | ❌ Rejected for CI |

**CI me userpass/cert kyun reject:** dono **long-lived static credentials** hain — leak = permanent access (Day 2 threat model). JWT/OIDC ka poora point: **koi static secret hi GitLab me store nahi** — token cryptographically short-lived hai.

---

## 1.7 Tokens & Lifecycle + Audit

| Concept | Saaf baat |
|---|---|
| **TTL** | Har token ki expiry (e.g. 15 min CI tokens). Default TTL + max TTL per auth role |
| **Renewable vs non-renewable** | Renewable token `vault token renew` se extend (max TTL tak); CI ke liye **non-renewable short-lived** simplest hai — job 15 min me khatam |
| **Orphan/child** | Child token parent ke revoke hone pe mar jaata hai; orphan nahi. CI tokens ko orphan banao agar parent-service token ki lifecycle alag hai — **verify on docs** |
| **Token accessor** | Token ki **lookup/revoke handle** — token VALUE ke bina audit/revoke. Audit logs me token accessor aata hai (value nahi!) — isliye "kaunsa deploy kab kya use kiya" traceable bina secrets log kiye |
| **Lease revocation** | `vault lease revoke <lease_id>` / `vault token revoke <token\|accessor>` — compromised token ka kill switch |
| **Audit device** | `vault audit enable file file_path=/vault/logs/audit.log` — **HMAC'd sensitive fields** (values hashed), har request-response record. On disk, volume-mounted. Limits: log rotation tum khud handle karo (logrotate/journald redirect); dev-like setup me retention chhota |

**Audit audit:** Day 4 ka lesson yahan full-circle hota hai — Gitleaks se log hygiene, Sonar se evidence, ab **Vault audit** se "kaun, kab, kya secret, kis token se" — bina kisi PAT ke.

---

## 1.8 Operational Reality + Migration Plan

**Auto-unseal honest note:** cloud KMS/HSM (AWS KMS, Transit etc.) se auto-unseal possible hai — **tumhare intranet lab me out of scope**. Manual unseal = 3-of-5 shares (1.2). Iska matlab: **VM reboot ke baad deploy job 3 shares ke bina fail karega** — runbook ready rakho.

**3 a.m. "sealed Vault" runbook (one-liners):**

```bash
vault status                                  # Sealed: true? 
vault operator unseal <share-1>               # custodian A
vault operator unseal <share-2>               # custodian B
vault operator unseal <share-3>               # custodian C → Unseal Progress: 3/3 → Active
vault status                                  # Sealed: false, HA enabled (raft)
vault operator raft snapshot save /backup/raft-$(date +%F).snap   # DR backup (scheduled cron!)
```

**Migration plan (dev → server) — what actually moves:**

```
1. DEV mode me KOI SECRET NAHI tha (by design) → migrate karne ko kuch nahi.
2. Compose diff: image pin, KOI -dev flag/VAULT_DEV_LISTENER nahi, command: server,
   raft volume, cap_add IPC_LOCK, mem_limit.
3. INIT: vault operator init -key-shares=5 -key-threshold=3
   → 5 shares + 1 root token SECURELY capture (Lab me: one-time file, phir print/delete)
4. Root token se: audit enable, KV mount, policies load, JWT auth setup (Topic 2)
5. ROOT TOKEN REVOKE (1.2 — the skipped step)
6. VERIFICATION GATES:
   vault status            → Sealed: false, Storage: raft, version pinned
   vault kv put/get roundtrip on a test path
   vault policy read ci-deploy && vault token capabilities test (allow AND deny paths)
```

---

### ✅ Topic 1 — Key Takeaways

- Dev mode = in-memory + known root token + no unseal + no audit — **learning-only**; real secrets ke saath har guarantee toot-ti hai. Errata: `vault:latest` → pinned version.
- Shamir: `init -key-shares=5 -key-threshold=3` → distributed custody; **root token revoke after init** = the skipped step.
- Single-node lab: **raft storage** (snapshots!), `tls_disable=1` until second trust boundary, `IPC_LOCK`/`disable_mlock` trade-off documented, ~256-512MB budget.
- KV v2: `data/` read, `metadata/` list — **the prefix trap**; versioning + soft delete + CAS; `kv get -format=json` in jobs.
- Policies: deny-by-default, `auth/token/lookup-self` pattern, test via `vault token capabilities`; policy-as-code templates repo me (non-secret).
- Auth: **JWT/OIDC for CI** (aaj), AppRole non-CI machines, K8s auth Day 9; userpass/cert rejected.
- Tokens: short-lived non-renewable CI-friendly; **accessor = audit without value**; audit device HMAC redacts secrets; raft snapshot = DR; sealed-Vault runbook ready rakho.

### ❓ Topic 1 — Interview Questions

1. Dev mode me kya-kya guarantee nahi hota? Production me iska use kab justified hai?
2. Shamir unseal custody model explain karo — 3-of-5 kyun, shares kahan rakhte hain?
3. Root token init ke baad revoke kyu zaroori hai? Jab root access chahiye to kya karte ho?
4. file vs raft storage — 1 node pe bhi raft kyu?
5. KV v2 me `data/` aur `metadata/` path prefix ka farak? `vault kv list` kyu fail hota hai jab read kaam karta hai?
6. Deny-by-default ka matlab? Capability set me `sudo` kab chahiye?
7. JWT/OIDC vs AppRole vs K8s auth — tumhare stack me kaun kahan?
8. Token accessor kya hai aur audit trail me kyu value se better hai?
9. Auto-unseal kya hai, tumhare lab me kyu nahi, sealed Vault ka runbook kya hai?

---

<a id="topic-2"></a>
# TOPIC 2: GitLab CI → Vault Zero-Trust Handshake (JWT/OIDC Deep Dive)

---

## 2.1 Why JWT Beats Static Tokens — The Threat Model

```
STATIC TOKEN (purana dard):                    ID_TOKEN (OIDC way):

VAULT_TOKEN = hvs.XXXXX (GitLab CI/CD var)     job start → GitLab id_token MINT karta hai
  │                                            (aud: vault, lifetime: job ka)
  ├─ variable DB me AT-REST (hamesha)          │
  ├─ LEAK = FOREVER access                     ▼
  ├─ rotate karna manual process               Vault validates: signature + iss + aud
  └─ kisi ko pata bhi nahi kab leak hua        + bound_claims (project_path, ref_protected…)
                                               │
                                               ▼
                                               short-lived Vault token (15 min) →
                                               KV read → kubectl → job end →
                                               token EXPIRES. GitLab me kuch store NAHI.
```

**The principle (end-to-end):** "No secrets in variables" — GitLab sirf **identity proof** (signed JWT) issue karta hai; Vault **authorization decide** karta hai us proof ke claims se. Leak scenario bhi bounded: id_token **sirf job ke duration tak** valid + audience-bound (sirf Vault use kar sakta) + single-issuer (sirf tumhara GitLab) + cryptographically verifiable (forge nahi ho sakta bina instance key ke).

---

## 2.2 GitLab Side — `id_tokens:` Block & Claims Anatomy

```yaml
# .gitlab-ci.yml (consumer ya template — deploy jobs me)
vault_kubeconfig:
  stage: deploy
  id_tokens:                       # ★ GitLab CI/CD OIDC feature
    VAULT_ID_TOKEN:
      aud: https://vault.internal  # ★ custom audience — Vault role se MATCH hona chahiye (2.4)
  script:
    - export VAULT_ADDR="http://vault:8200"
    - export VAULT_TOKEN="$(vault write -field=token auth/jwt/login
        role=ci-gitlab jwt=$VAULT_ID_TOKEN)"
    - vault kv get -field=file secret/ci/kubeconfig/dev > kc-dev.yaml
    - chmod 600 kc-dev.yaml
    - kubectl --kubeconfig kc-dev.yaml -n dev get pods
```

**JWT claims anatomy (GitLab CE id_token — exact claim names/availability CE docs me VERIFY karo; ye representative set hai):**

| Claim | Meaning | Bound karoge to kya hota |
|---|---|---|
| `iss` | Issuer = tumhara GitLab URL (`http://gitlab:3000`) | Vault `bound_issuer` match karega |
| `aud` | Audience (tumhara set kiya hua) | Vault `bound_audiences` |
| `sub` | Subject (project/ref combo — format verify on docs) | Role binding ka base |
| `project_path` | e.g. `devsecops-platform/project-alpha/billing-api` | ★ least-privilege: sirf ye project |
| `ref` | Branch/tag name (e.g. `main`) | ★ sirf main se deploy |
| `ref_protected` | `true` agar protected ref | ★ **sabse important guard** (2.4) |
| `ref_type` | `branch` / `tag` | tag-only deploys ke liye |
| `pipeline_source` | push/web/schedule/… | manual deploy jobs scope |
| `job_id`, `user_login`, `user_id` | Attribution | audit correlation (1.7 audit + ye claim = perfect trail) |

**Least-privilege bound set (recommended):**

```
bound_claims:
  project_path = "devsecops-platform/project-alpha/billing-api"
  ref_protected = "true"
  ref           = "main"        # (ya ref_type=tag for tag-triggered deploys — Day 1 tag discipline)
```

---

## 2.3 Vault Side — JWT Auth Mount & Role

```bash
# 1. Mount + configure (server-mode setup, root token ke saath — ek baar):
vault auth enable jwt

# 2. ★ THE INTRANET HTTP PROBLEM (Day-6 ka THE trap — guardrail section) ★
#    Vault JWT auth ko GitLab ke PUBLIC KEYS chahiye. 3 options:

# OPTION A — jwt_validation_pubkeys (PEM, NO TLS discovery chahiye):
#   GitLab instance JWKS (http://gitlab:3000/-/jwks) se public key(s) nikaalo,
#   PEM me Vault config me paste kar do.
vault write auth/jwt/config \
    jwt_validation_pubkeys=@gitlab-jwks.pem \
    bound_issuer="http://gitlab:3000"
#   ✔ Works without TLS discovery ✔ keys GitLab rotation pe MANUALLY update karne padte hain

# OPTION B — oidc_discovery_url + oidc_discovery_ca_pem:
vault write auth/jwt/config \
    oidc_discovery_url="http://gitlab:3000" \
    oidc_discovery_ca_pem=@gitlab-ca.pem
#   ⚠️ Discovery endpoint config .well-known/openid-configuration serve karta hai;
#   HTTP discovery + custom CA ke exact semantics — VERIFY ON DOCS (Vault version pe
#   depend karta hai; Option A sabse predictable hai HTTP intranet me).

# OPTION C — GitLab ko HTTPS pe move karo (cleanest, but migration kaam):
#   TLS cert + external_url change + registry/SSH reconfig — Day 9/10 adjacency me
#   plan karo. Jab tak intranet HTTP hai, Option A use karo.
```

**Guardrail-honest summary:** Option A (pubkeys PEM) tumhare HTTP setup ke liye sabse straightforward hai; Option B ke HTTP-discovery semantics version-dependent hain (**verify on docs**); Option C endgame hai. **Kisi bhi haal me `https://` discovery URL mat lagana `http://gitlab:3000` ke against — TLS error milega** (2.4).

```bash
# 3. Role — least privilege (2.2 bound_claims se):
vault write auth/jwt/role/ci-gitlab \
    role_type="jwt" \
    bound_issuer="http://gitlab:3000" \
    bound_audiences="https://vault.internal" \
    user_claim="sub" \
    bound_claims='{"project_path":"devsecops-platform/project-alpha/billing-api","ref_protected":"true"}' \
    claim_mappings='{"project_path":"project_path","job_id":"job_id"}' \
    token_policies="ci-deploy" \
    token_ttl="15m" \
    token_max_ttl="30m"
#   (exact flag names/values — VERIFY ON DOCS for your pinned Vault version)
```

| Key | Role |
|---|---|
| `bound_issuer` | `iss` claim match |
| `bound_audiences` | `aud` claim match |
| `bound_claims` | ★ least-privilege filters (project_path, ref_protected) |
| `claim_mappings` | JWT claims → token metadata (audit enrichment) |
| `token_ttl` | Short-lived Vault token (15m) — job se zyada zinda nahi |

---

## 2.4 The Full Handshake Sequence (memorize this diagram)

```
RUNNER JOB                GITLAB (instance key)          VAULT (auth/jwt + raft)
    │                            │                             │
    │ 1. job start: id_tokens block dekh ke GitLab mint karta hai             │
    │◀──── VAULT_ID_TOKEN (JWT: iss=gitlab, aud=vault, claims: project_path,   │
    │      ref=main, ref_protected=true, job_id…)  ── SIGNED by GitLab key ── │
    │                                                                          │
    │ 2. job: vault write auth/jwt/login role=ci-gitlab jwt=$VAULT_ID_TOKEN    │
    │─────────────────────────────────────────────────────────────────────────▶│
    │                                       3. Vault validates:                │
    │                                          a. SIGNATURE (JWKS/pubkey — 2.3)│
    │                                          b. iss == bound_issuer          │
    │                                          c. aud ∈ bound_audiences        │
    │                                          d. bound_claims match           │
    │                                       4. PASS → token issue (ci-deploy   │
    │                                          policy, TTL 15m)                │
    │◀══════════ VAULT_TOKEN (short-lived) ═══════════════════════════════════ │
    │                                                                          │
    │ 5. vault kv get secret/ci/kubeconfig/dev   (policy: read allowed)        │
    │─────────────────────────────────────────────────────────────────────────▶│
    │◀──── kubeconfig (file field) ────────────────────────────────────────────│
    │                                                                          │
    │ 6. kubectl --kubeconfig kc.yaml -n dev apply / get                       │
    │     (audit log 1.7: auth + KV read + token accessor + job_id mapped)     │
    │ 7. job ends → VAULT_TOKEN expires (15m) → kubeconfig file disk se        │
    │    delete (never artifact) → kisi store me kuch nahi bacha                │
```

**Failure modes in the wild (interview gold):**

| Failure | Symptom | Root cause |
|---|---|---|
| **Audience mismatch** | "invalid audience" login fail | Job ne `aud: X` mint kiya, role `bound_audiences: Y` |
| **`ref_protected=false`** | "claim not satisfied" | Pipeline unprotected branch pe chala — role ne deny kiya (✅ working as designed!) |
| **Clock skew** | exp/nbf validation fail | VM clock drift — NTP har host pe |
| **JWKS rotation mid-job** | Fresh jobs fail, purane token validation inconsistent | GitLab key rotate hui, Vault pubkeys (Option A) stale — manual update cycle |
| **Vault sealed mid-deploy** | 503 / "Vault is sealed" | VM reboot, kisi ne unseal nahi kiya (1.8 runbook) |
| **bound_claims typo** | "claim not found" vs "no match" — **error message farak pehchano** | Key naam galat (claim exist hi nahi) vs value galat (claim hai but match nahi) |
| **HTTPS discovery vs HTTP server** | TLS handshake error | `oidc_discovery_url=https://gitlab:3000` but server HTTP — THE Day-6 trap (2.3 Option C tak ka journey) |
| **CI_JOB_JWT (deprecated)** | Naye GitLab versions me nahi milta | Purani variable — **use NOT karo; `id_tokens:` block current mechanism hai** (verify deprecation timeline on docs) |

---

## 2.5 Secret Hygiene in the Job + Auditability + Policy-as-Code

**Hygiene rules (checklist style):**

- Kubeconfig `chmod 600` + **artifact me KABHI nahi** (`artifacts:exclude` explicit rakho) + job end pe `rm -f`.
- `vault kv get -field=...` se value direct file me pipe — **stdout pe echo kabhi nahi** (Day 4 redaction lesson).
- `VAULT_TOKEN` export **sirf script scope me** — trace output (`set -x`) off (GitLab runner already redacts secrets, but Vault token masking ke liye variable masked form me bhi export karo ya `export VAULT_TOKEN=$(...)` pattern hi kaafi hai — verify runner redaction on docs).
- `CI_JOB_TOKEN` sirf registry ke liye (Day 5 recall) — **Vault ke liye NOT, concerns alag hain** (tumhara decision).

**Auditability story (compliance line):** Vault audit log me har JWT login → **token accessor** + **claim_mappings se job_id/user** — matlab "kaunsa pipeline job, kis user ke MR se, kis waqt, kaunsa secret padh gaya" — ye wo compliance trail hai jo CE users usually PAT-based hack se fake karte the. **Audit shipping (SIEM/Loki) = Day-6/9 adjacency** — abhi file device kaafi hai.

**Policy-as-code:** Vault policies + JWT role configs **templates repo me** (non-secret, MR-reviewed, semver — Day 3 discipline). Actual secrets (kubeconfigs) sirf Vault me — Git me kabhi nahi (Day 2 secret placement matrix ka final answer).

---

### ✅ Topic 2 — Key Takeaways

- JWT/OIDC = identity proof, Vault = authorization; **GitLab me koi static secret nahi** — id_token job-lifetime bounded, audience-bound, signature-verifiable.
- `id_tokens:` block + custom `aud`; bound karo: `project_path`, `ref_protected=true`, `ref`/`ref_type` — least privilege claims se.
- **THE Day-6 trap: intranet HTTP + JWKS.** Option A `jwt_validation_pubkeys` (PEM, no TLS), Option B discovery + CA (verify semantics), Option C HTTPS migration. `https://` URL against HTTP server = TLS error.
- Handshake: mint → login → validate (sig+iss+aud+claims) → 15m token → KV read → kubectl → expire. Har failure mode ka error signature yaad rakho.
- `CI_JOB_JWT` deprecated — `id_tokens:` hi current. `CI_JOB_TOKEN` registry-only.
- Audit log = accessor + job_id (claim_mappings) = real compliance story. Policies-as-code in templates repo.

### ❓ Topic 2 — Interview Questions

1. Static VAULT_TOKEN vs id_token — threat model me exactly kya improve hota hai?
2. `id_tokens: aud` kya control karta hai aur Vault role me kis key se bind hota hai?
3. Intranet HTTP GitLab ke saath Vault JWT auth ke 3 options — trade-offs ke saath?
4. bound_claims me `ref_protected=true` kyu sabse important guard hai?
5. Handshake ke steps order me batao — signature kaun validate karta hai, token kaun issue karta hai?
6. "claim not found" vs "no match" error ka farak kya batata hai?
7. Token accessor audit me kyu kaafi hai, token value kyu nahi?
8. CI_JOB_JWT vs id_tokens — kya hua aur kyu?

---

<a id="topic-3"></a>
# TOPIC 3: Kubernetes RBAC — Least-Privilege Access per Cluster

---

## 3.1 Fast Refresher — Subjects, Roles, Bindings, Union Model

```
SUBJECTS:  User (human, cert) │ Group │ ServiceAccount (pod/CI identity — HUMARA case)

ROLE (namespace-scoped)              CLUSTERROLE (cluster-wide)
  rules → apiGroups/resources/verbs    rules → cluster-scoped resources (nodes, PVs)
  ya namespace resources ko reuse      ya cluster-wide reuse ke liye

RoleBinding (namespace me)           ClusterRoleBinding (cluster-wide)
  binds ROLE   ←→ SUBJECT              binds CLUSTERROLE ←→ SUBJECT
```

**Union model (critical):** K8s RBAC me **deny rule NAHI hota** — jo grant hua wo allow, jo grant nahi hua wo deny. Multiple bindings = **union of permissions**. Isliye "permissions kam karna" = bindings hatao, "ek cheez deny karo" = wo grant kabhi diya hi nahi hona chahiye. (Vault deny-by-default same DNA — 1.5.)

---

## 3.2 The Deployer ServiceAccount Design (decision point)

**Decision:** per-cluster ek `gitlab-deployer` SA + per-namespace RoleBindings — **per-env SAs nahi**. Kyun:

- SA identity = cluster-scoped resource; **3 clusters me 3 SAs** (ek per cluster) hi isolation boundary hai.
- Namespace-level **Role** + **RoleBinding** se per-env scoping milti hai — ek hi SA dev/stage/prod ke apne-apne cluster me deploy karta hai, aur cluster boundary hi env boundary hai (3.4).
- Per-env SA (3 SA per cluster) = extra objects, RBAC confusion, koi real security gain nahi jab clusters hi alag hain.

```yaml
# k8s/rbac/gitlab-deployer.yaml (dev cluster — har cluster me same shape)
apiVersion: v1
kind: ServiceAccount
metadata:
  name: gitlab-deployer
  namespace: dev
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: gitlab-deployer-role
  namespace: dev
rules:
  # Apps/Distros to deploy:
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  # Core workload objects:
  - apiGroups: [""]
    resources: ["pods", "services", "configmaps"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  # Pods status/log access (post-deploy verification):
  - apiGroups: [""]
    resources: ["pods/log", "pods/status"]
    verbs: ["get", "list"]
  # Ingress (networking.k8s.io):
  - apiGroups: ["networking.k8s.io"]
    resources: ["ingresses"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
  # ★ SECRETS: get/list NAHI diya — kubeconfig Vault se aata hai, in-cluster
  #   secrets CI ke business nahi. (Agar app secrets SA ke through chahiye hote
  #   to bhi sirf specific resourceNames — blast radius callout neeche.)
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: gitlab-deployer-binding
  namespace: dev
subjects:
  - kind: ServiceAccount
    name: gitlab-deployer
    namespace: dev
roleRef:
  kind: Role
  name: gitlab-deployer-role
  apiGroup: rbac.authorization.k8s.io
```

**Forbidden verbs — CI ko KABHI nahi dene:**

| Verb | Kyu fatal |
|---|---|
| `escalate` | Role/RoleBinding modify karke khud ko zyada perms de sakta hai |
| `bind` | Kisi bhi ClusterRole ko khud ke SA se bind kar sakta hai (admin takeover) |
| `impersonate` | Kisi bhi user/SA ki tarah act kar sakta hai |
| `*` (wildcard resources/verbs) | Least privilege ka the end — ek SA = cluster root |
| `secrets` (get/list) | **Blast radius:** in-cluster secrets = DB creds, tokens — CI compromise = data breach |

**Delete decision:** `deployments` pe `delete` dete hain (rollout reset/recreate scenarios), lekin `namespaces`, `rbac.authorization.k8s.io/*` pe **kuch nahi** — SA kabhi apni permissions badal hi nahi sakta.

---

## 3.3 Kubeconfig Anatomy for Automation

```yaml
# kubeconfig-dev.yaml — SINGLE FILE PER CLUSTER (Vault KV: secret/data/ci/kubeconfig/dev)
apiVersion: v1
kind: Config
clusters:
- name: kind-dev
  cluster:
    server: https://0.0.0.0:6443              # kind apiServerAddress (3.5)
    certificate-authority-data: <BASE64-CA>   # ★ cluster CA — --embed-certs ke saath
users:
- name: gitlab-deployer
  user:
    token: <SA-TOKEN>                          # ya client-certificate-data (3.4 trade-off)
contexts:
- name: dev
  context:
    cluster: kind-dev
    user: gitlab-deployer
    namespace: dev                             # ★ default namespace bake — job me -n har jagah
current-context: dev
```

- **`--embed-certs`:** `kubectl config set-credentials gitlab-deployer --token=...` + `kubectl config set-cluster kind-dev --embed-certs=true --server=... --certificate-authority=ca.crt` → **self-contained single file** (Vault KV me chhota aur portable).
- **File perms `0600`** + **never commit** (Gitleaks gate pehle din se isko pakad leta — Day 4 recall!).
- **Generation commands:**

```bash
kubectl config set-cluster kind-dev --server=https://0.0.0.0:6443 \
  --certificate-authority=ca.crt --embed-certs=true --kubeconfig=kc-dev.yaml
kubectl config set-credentials gitlab-deployer --token=$TOKEN --kubeconfig=kc-dev.yaml
kubectl config set-context dev --cluster=kind-dev --user=gitlab-deployer \
  --namespace=dev --kubeconfig=kc-dev.yaml
kubectl config use-context dev --kubeconfig=kc-dev.yaml
```

---

## 3.4 Token Strategy — The Honest Trade-Off

| Option | Kya hai | Trade-off |
|---|---|---|
| **A. TTL'd SA token in kubeconfig (Vault KV)** | `kubectl create token gitlab-deployer -n dev --duration=…` (TokenRequest API, bounded) se token generate → kubeconfig me embed → Vault KV me | ★ **Simplest robust for CI**. Token TTL bounded (max duration cluster config pe depend — verify on docs; default 1h, extendable). Rotation = Vault KV update (CRON/manual). Trade-off: token zinda hai TTL tak bina kisi session ke |
| **B. Job me `kubectl create token`** | Job kubeconfig ke SA token se hi SA token mint karta hai | ⚠️ **Chicken-and-egg:** token mint karne ke liye `serviceaccounts/token` create RBAC chahiye — jo khud ek privileged grant hai, aur uske liye pehle SA token chahiye. Kind lab me koi clean bootstrap nahi |
| **C. Exec credential plugin** | Kubeconfig me exec command (e.g. Vault/Vault-agent se token fetch) | Clean design, but CI job me extra tooling + Vault token chicken-egg phir aata hai (job ke paas Vault token hai — actually feasible, Day 9/10 me reconsider) |
| **Legacy Secret-mounted SA token** | Old auto-generated long-lived secrets | ❌ **NEVER** — unbounded, non-auditable, deprecated direction (verify current docs) |

**Tumhari recommendation (documented trade-off):** **Option A** — kubeconfig (with TTL'd token) Vault KV me, rotation runbook ke saath. RBAC tightly scoped hai (3.2), to token leak ka blast radius = **ek namespace, limited verbs**. Job long-lived access nahi rakhta (kubeconfig job end pe delete). Long-term: exec-plugin pattern Day 9+ pe revisit.

```bash
# Token creation (Option A):
kubectl create token gitlab-deployer -n dev --duration=24h
# ★ flags: --duration (bounded by cluster max — verify), --audience (API server default;
#   custom audiences server config pe depend — verify on docs)
```

---

## 3.5 kind Cluster Specifics — Config, Ports, Mirror, Budget

```yaml
# kind-dev.yaml — 1 control-plane node (budget reality!), API server host-reachable
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: dev
networking:
  apiServerAddress: "0.0.0.0"       # ★ host se (aur host-gateway mapped job containers se)
  apiServerPort: 6443                # dev=6443, stage=6444, prod=6445 (distinct ports)
containerdConfigPatches:             # ★ REGISTRY MIRROR — errata fix: 3050 (5050 NAHI!)
- |-
  [plugins."io.containerd.grpc.v1.cri".registry.mirrors."gitlab:3050"]
    endpoint = ["http://gitlab:3050"]
# ★ NOTE: HTTP (insecure) registry — kind ke naye containerd me config_path +
#   hosts.toml style bhi hai; EXACT patch key pinned kind/containerd docs me
#   VERIFY karo. Ye patch node containerd ko batata hai: gitlab:3050 images
#   isi HTTP endpoint se laao (TLS verify skip via http:// scheme).
nodes:
- role: control-plane                # ★ 1 node only — 16GB VM budget (1.3 table)
# - role: worker                     # (Day 9+ jab resources dein, tab socho)
```

```bash
kind create cluster --config kind-dev.yaml --image kindest/node:v1.31.4  # ★ pinned (verify)
kubectl cluster-info --context kind-dev
```

**Why the mirror matters (Day 1 trap recall, kind edition):** kind node ka containerd **host ke andar docker network me** hai — `gitlab` naam wahan resolve hota hai (Docker DNS), lekin TLS/HTTP registry config **containerd-level** dena padta hai. Bina mirror: `ErrImagePull`/TLS errors. Mirror ke saath: pods `gitlab:3050/ns/project:tag` directly pull karte hain — **`imagePullSecrets` ki zaroorat nahi** (registry anonymous/CI-token push ho chuka, pull public-internal hai — agar private pull chahiye to imagePullSecret lesson Day 7).

**Registry path rule echo (Day 5):** kind me pull path = `gitlab:3050/<namespace>/<project>/<service>:<tag>` — built-in registry constraint wahi.

**RBAC binding diagram (per cluster):**

```
CLUSTER: kind-dev (API :6443)                    NAMESPACE: dev
┌──────────────────────────────────────────┐   ┌────────────────────────────┐
│  ClusterRole (system, untouched)         │   │  Role: gitlab-deployer-role│
│  (admin, view, edit — hum inko NAHI      │   │   deployments/pods/svc/cm/ │
│   chhedte)                               │   │   ingresses (verbs list)   │
└──────────────────────────────────────────┘   └────────────▲───────────────┘
                                                            │ RoleBinding
                                     ┌──────────────────────┴────────────────┐
                                     │  ServiceAccount: gitlab-deployer      │
                                     │  (namespace: dev)                     │
                                     └──────────────────────▲────────────────┘
                                                            │ kubeconfig (Vault KV)
                                                            │ token (TTL'd)
                                     ┌──────────────────────┴────────────────┐
                                     │  CI job (kubectl push — Phase 1)      │
                                     └───────────────────────────────────────┘
STAGE cluster: same shape, :6444, namespace stage     PROD: :6445, namespace prod
(isolation = cluster boundary — kubeconfig leak = SIRF ek env ka access, 3.4)
```

**3 clusters vs 1 cluster 3 namespaces (the isolation argument):**

| Aspect | 3 clusters | 1 cluster, 3 namespaces |
|---|---|---|
| Kubeconfig leak blast radius | **Ek env** | **Poora cluster (saare envs)** — Phase 1 me worst case |
| RBAC complexity | Per-cluster simple, identical | Cross-namespace binding mistakes possible |
| Resource cost | 3× node overhead (kind me heavy) | Lighter |
| Failure isolation | Node/upgrade per cluster | Shared control plane |
| Tumhara call | ✅ (1-node kind per cluster) | Dev-only budget phase me |

**Namespace labels:** `env=dev` (NetPol/Quota selectors Day 9 adjacency); ResourceQuota + NetworkPolicy = **Day 9** (pointer only).

---

## 3.6 RBAC Debugging Cheat-Sheet

```bash
# 1. Effective permission check (THE tool):
kubectl auth can-i create deployments.apps -n dev \
  --as=system:serviceaccount:dev:gitlab-deployer        # yes/no
kubectl auth can-i get secrets -n dev \
  --as=system:serviceaccount:dev:gitlab-deployer        # no  ← expected!

# 2. Bindings + roles ka deep view:
kubectl get rolebindings -n dev -o wide                # subjects dikhate hain
kubectl describe role gitlab-deployer-role -n dev      # policy rules
kubectl get clusterrolebindings -o wide                # galat ClusterRoleBinding dhundne ke liye

# 3. SA token se live test (job ke andar):
kubectl --kubeconfig kc-dev.yaml auth can-i --list     # self-scan of effective perms

# 4. Server-side dry run (apply bina apply):
kubectl --kubeconfig kc-dev.yaml -n dev apply --dry-run=server -f deploy.yaml

# 5. reconcile (declarative RBAC management):
kubectl auth reconcile -f rbac.yaml

# 6. Denied request audit: API server audit log / events — annotations me
#    "RBAC: role ... denied" (audit enablement cluster-level — Day 9 adjacency)
```

---

## 3.7 Phase 1 → Phase 2 Bridge (ArgoCD, one paragraph)

Phase 1 ka `gitlab-deployer` SA + Role = **push model** — CI job kubectl se cluster me objects likhta hai. Phase 2 (Day 10) me ArgoCD **pull model** lega: ArgoCD ka apna SA + RBAC (uske sync rights), CI ka role sirf **Git me manifests push** karna ho jaata hai (kubectl direct access retirement), aur Vault ka role app-secrets provisioning me shift hota hai (kubeconfig-in-Vault ki zaroorat khatam hoti hai CI ke liye). RBAC fundamentals (union model, forbidden verbs, `auth can-i` debugging) exactly wahi carry over — sirf subject GitLab-SA se ArgoCD-SA ban jaata hai. Phase 1 stepping stone isliye hai: push model se cluster/CI coupling seekhte ho, pull model me wo coupling khatam hoti hai — but bina Phase 1 ke Phase 2 ka RBAC debugging samajh nahi aata.

---

### ✅ Topic 3 — Key Takeaways

- RBAC = subjects + Role/ClusterRole + Bindings; **union model, no deny** — restriction by omission (Vault DNA same).
- **Per-cluster `gitlab-deployer` SA + per-namespace RoleBinding** — clusters hi env isolation hain.
- Verbs: get/list/watch/create/update/patch/delete on deployments/pods/svc/cm/ingresses; **NEVER: escalate, bind, impersonate, `*`, secrets get/list** (blast radius callouts).
- Kubeconfig: single self-contained file per cluster (embed-certs), 0600, Vault KV me (`secret/data/ci/kubeconfig/<env>`), never Git.
- Token strategy: **Option A (TTL'd SA token in kubeconfig)** documented trade-off; `kubectl create token` = TokenRequest API (bounded); legacy Secret tokens NEVER.
- kind: 1-node per cluster, distinct API ports 6443/6444/6445, `apiServerAddress: 0.0.0.0`, **containerdConfigPatches mirror for `gitlab:3050` HTTP (errata: 3050, not 5050 — verify exact key)**, mirror = no imagePullSecrets.
- Phase 1 push → Phase 2 ArgoCD pull: RBAC fundamentals carry over, subject badalta hai.

### ❓ Topic 3 — Interview Questions

1. Union-of-permissions model kya hai? Deny rule kyu nahi hota aur iska design implication?
2. Per-cluster SA vs per-env SA — trade-offs aur tumhara recommendation kyun?
3. CI SA ko kaise verbs kabhi nahi milne chahiye? `escalate`/`bind` exploit example?
4. Kubeconfig automation ke liye kaise generate/secure karte ho? Embed-certs kyu?
5. `kubectl create token` vs legacy Secret tokens — farak aur kyu legacy avoid?
6. TTL'd token in Vault kubeconfig ka trade-off kya hai? Exec-plugin pattern kab better?
7. kind me registry mirror kyu chahiye aur kahan configure hota hai? imagePullSecrets kyu nahi lagane pade?
8. 3 clusters vs 1 cluster/3 namespaces — blast radius argument?
9. `auth can-i` se RBAC debug kaise karte ho? Server-side dry-run kya deta hai?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 6

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **Intranet HTTP GitLab + Vault JWKS discovery** | "Standard OIDC discovery https assume karta hai — intranet HTTP me `jwt_validation_pubkeys` (PEM from GitLab JWKS endpoint) use karte hain ya `oidc_discovery_ca_pem`; `https://` URL against HTTP server = TLS error. Exact keys pinned version docs se verify." |
| **2** | **Root token revoke after init (the skipped step)** | "Root token = forever-admin; init ke turant baad revoke, aur jab root kaam ho `generate-root` threshold process se — custody model tabhi meaningful hai." |
| **3** | **KV v2 `data/` vs `metadata/` policy path trap** | "Read `secret/data/...` pe, lekin `vault kv list` `secret/metadata/...` pe `list` capability maangta hai — bina uske get chalta hai aur list fail hota hai." |
| **4** | **Legacy SA Secret tokens vs TokenRequest** | "`kubectl create token` bounded + audience-scoped hai; Secret-mounted tokens unbounded aur deprecated direction — CI me kabhi legacy token." |
| **5** | **CI SA ko secrets access dena** | "Kubeconfig Vault se aata hai — CI ko in-cluster `secrets` get/list dena hi nahi; ek SA token leak = namespace-scoped, limited-verbs blast radius by design." |

---

<a id="lab"></a>
# 🧪 Lab (30-45 min): Vault Migration + kind + JWT→kubectl Handshake + Deny Proof

**Goal:** Dev→server migration, KV+policy, ek kind cluster + scoped RBAC, aur full JWT→Vault→kubectl handshake ending in `auth can-i` proof + deliberate deny + audit verify.

### Part A — Vault dev → server (10 min)

1. Compose fix karo: `hashicorp/vault:1.20.3` (errata — latest nahi), `command: server`, raft + volume, `cap_add: IPC_LOCK`, `mem_limit: 512m`, no dev flags (1.3 config).
2. `docker compose up -d vault` → `vault operator init -key-shares=5 -key-threshold=3` → **5 shares + root token one-time file me capture → turant secure karo (print/delete)**.
3. 3 shares se unseal (1.8 runbook practice!) → `vault status` verify (Sealed: false, raft).
4. **Root token se setup:** `vault audit enable file file_path=/vault/logs/audit.log`; KV v2 mount (`vault secrets enable -path=secret -version=2 kv`); **ROOT TOKEN REVOKE** (1.2 — mat skip karna!).

### Part B — KV v2 + ci-deploy policy + allow/deny test (8 min)

5. `ci-deploy.hcl` load karo (1.5) — `vault policy write ci-deploy ci-deploy.hcl`.
6. Dummy kubeconfig test path: `vault kv put secret/ci/kubeconfig/dev file=@test.yaml`.
7. **2 test tokens:** `vault token create -policy=ci-deploy` (A) aur `-policy=apps-readonly` (B):
   - Token A: `vault kv get secret/ci/kubeconfig/dev` → ✅ allow; `vault kv list secret/ci/kubeconfig/` → ✅ (metadata path!); `vault kv put secret/other/x` → ❌ **deny**.
   - Token B: kubeconfig path → ❌ deny (boundaries working).
   - `vault token capabilities -token=<A> secret/data/ci/kubeconfig/dev` → `read` verify.

### Part C — ONE kind cluster + gitlab-deployer RBAC (12 min)

8. `kind-dev.yaml` banao (3.5): 1 control-plane, `apiServerAddress: 0.0.0.0`, port **6443**, **containerdConfigPatches mirror `gitlab:3050` (errata: 3050, 5050 nahi — exact key verify on docs)**. `kind create cluster --config kind-dev.yaml --image kindest/node:v1.31.4`.
9. `dev` namespace + `gitlab-deployer` SA + Role + RoleBinding apply karo (3.2 YAML).
10. **Budget check:** `docker stats` — GitLab + Sonar + Vault + kind node ka total dekho. Agar >12GB pe pahunch gaye → stage/prod clusters aaj skip (honest call, 1.3 table).
11. Token mint: `kubectl create token gitlab-deployer -n dev --duration=24h` → kubeconfig generate (3.3 commands, embed-certs) → `vault kv put secret/ci/kubeconfig/dev file=@kc-dev.yaml`.
12. **Deny proof (before CI):** `kubectl auth can-i get secrets -n dev --as=system:serviceaccount:dev:gitlab-deployer` → `no`; `can-i create deployments` → `yes`.

### Part D — GitLab CI: JWT → Vault → kubectl handshake (10 min)

13. Vault JWT auth setup: `vault auth enable jwt` → **Option A `jwt_validation_pubkeys`** (GitLab JWKS `http://gitlab:3000/-/jwks` se PEM nikaalo — 2.3) → role `ci-gitlab` with `bound_issuer=http://gitlab:3000`, `bound_audiences`, `bound_claims` (`ref_protected=true`), `token_ttl=15m`, `token_policies=ci-deploy`.
14. Job:

```yaml
vault_deploy_check:
  stage: deploy
  id_tokens:
    VAULT_ID_TOKEN:
      aud: https://vault.internal
  image: bitnami/kubectl:1.31.4        # ★ pinned (verify tag) — vault CLI bhi chahiye
                                        # (alpine + apk vault / ya alpine/k8s image — verify)
  script:
    - export VAULT_ADDR="http://vault:8200"
    - export VAULT_TOKEN="$(vault write -field=token auth/jwt/login role=ci-gitlab jwt=$VAULT_ID_TOKEN)"
    - vault kv get -field=file secret/ci/kubeconfig/dev > kc-dev.yaml && chmod 600 kc-dev.yaml
    - kubectl --kubeconfig kc-dev.yaml auth can-i create deployments -n dev   # expect: yes
    - kubectl --kubeconfig kc-dev.yaml auth can-i get secrets -n dev          # expect: no ★ DENY
    - echo "apiVersion: v1" > t.yaml; echo "kind: ConfigMap" >> t.yaml
    - kubectl --kubeconfig kc-dev.yaml -n dev apply --dry-run=server -f t.yaml  # server-side OK
    - rm -f kc-dev.yaml
  environment: { name: dev }
```

15. Pipeline chalao → handshake green + **deliberate deny line dekho** (`can-i get secrets` = no) — RBAC boundary proof.
16. **Negative test:** same job ko feature branch pe chalao (unprotected ref) → Vault role **deny** karega (`ref_protected` bound) — fail mode table 2.4 live.

### Part E — Audit verification (5 min)

17. `vault` container me: `grep jwt /vault/logs/audit.log | tail` — login request, **token accessor** (value nahi!), aur KV read entries dekho.
18. Optional: `claim_mappings` me `job_id` mapped hai to audit record me GitLab job_id correlate karo — **"kaunsa deploy kab kya padha"** — Day 4 compliance story ka final piece.

**Lab se seekhne wali 3 cheezein:** (1) init/unseal/root-revoke custody ka muscle memory; (2) JWT handshake + HTTP JWKS Option A ka real behaviour; (3) RBAC union model ka deny-proof — `can-i` outputs hi tumhara evidence hai, plus audit log = compliance trail.

---

**Commute tip:** Pehla pass — Vault architecture + Shamir custody + KV v2 path trap; doosra pass — handshake sequence diagram + failure modes table + JWKS options (2.3 THE trap); teesra pass — RBAC design + forbidden verbs + kind config; last 15 min — Top 5 Gotchas + lab walkthrough. Day 7 me digest-pinned promotion (Day 5 digest artifact → kind dev/stage/prod) isi RBAC upar chalèga. All the best! 🎧
