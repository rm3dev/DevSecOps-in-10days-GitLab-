# 🎧 DevSecOps Deep-Dive Study Guide — DAY 6

> Vault (dev → server mode, JWT/OIDC) + Kubernetes RBAC. Generated from `prompts/Day-6-Reading-Prompt.md`.

Bhai, Day 6 ka focus hai: **Vault ko dev-mode toy se real server-mode secret store banana**, **GitLab CE job se zero-trust JWT handshake karna**, aur **Kubernetes RBAC ko least-privilege deployer boundary tak laana**.

Day 1–5 repeat nahi kar raha. Bas jahan connection banta hai, wahan reference dunga.

---

# ⚠️ Pre-flight Errata / Corrections

Ye cheezein apne notes/compose mein fix kar lo, warna Day 6 lab mid-way fail karega:

| Item | Galat / stale | Correct approach |
|---|---|---|
| Vault image | `hashicorp/vault:latest` + dev mode | Pin specific version, e.g. `hashicorp/vault:2.2.2`; server mode use karo. `:latest` aur dev-mode both insecure/irreproducible. |
| Vault dev mode | `dev-root-token`, in-memory, auto-unsealed | Real secrets ke liye bilkul mat use karo. Dev mode persistence, audit, seal/unseal, key custody sab nahi deta. |
| Registry mirror port | stale example `5050` | Tumhara GitLab registry port **3050** hai. kind containerd mirror bhi `gitlab:3050` point karega. |
| GitLab ↔ Vault native integration | “toggle” assume karna | GitLab CE mein native Vault UI/integration nahi hai. `secrets: vault` keyword paid/Premium-side feature hai. CE job ko manually `id_tokens` + Vault API/CLI use karna hoga. Verify on docs. |
| Kubernetes SA tokens | legacy Secret-mounted SA token | Legacy tokens never-expire aur audience-bound nahi hote. `kubectl create token` / TokenRequest API use karo, bounded TTL + audience ke saath. |
| 3 kind clusters × 3 nodes on 16GB VM | realistic nahi | Lab mein 1 control-plane node per cluster se start karo; ideally pehle sirf `dev` cluster. 3×3 nodes GitLab+SonarQube+Vault+Runner ke saath 16GB pe tight/unsafe hai. |

---

# 📘 TOPIC 1 — Vault: From Dev Mode to Server Mode

## 1.1 Dev mode vs Server mode — honestly kya farak hai?

Tumhara current compose likely kuch aisa kar raha hoga:

```yaml
# WRONG for real secrets
services:
  vault:
    image: hashicorp/vault:latest
    command: vault server -dev -dev-root-token-id=root
```

Ye **dev mode** hai.

### Dev mode kya karta hai?

```text
Vault dev mode
├── in-memory storage
├── starts unsealed
├── fixed/known root token
├── no persistent data
├── no real audit device by default
├── no unseal ceremony
└── restart = sab kuch gaya
```

### Server mode kya karta hai?

```text
Vault server mode
├── persistent storage (file / integrated raft)
├── starts SEALED
├── requires operator init
├── requires unseal keys (Shamir) or auto-unseal config
├── root token generated once, should be revoked after setup
├── audit devices configurable
├── policies/auth/secrets real lifecycle
└── restart = sealed, data persists
```

### Comparison table

| Aspect | Dev mode | Server mode |
|---|---|---|
| Storage | In-memory | Persistent: file / integrated raft / external backend |
| Seal state | Always unsealed | Starts sealed |
| Root token | Known/fixed, e.g. `root` | Generated at init; revoke after setup |
| Unseal keys | Not meaningful | Shamir key shares/threshold or auto-unseal |
| Audit | Not production-grade | File/syslog/socket audit devices |
| Persistence across restart | ❌ No | ✅ Yes |
| Use case | Local experiment | Real secrets, CI handshake, kubeconfigs, app secrets |
| Your Day 6 decision | Replace it | Migrate to server mode |

### “Real secret daalte hi kya break hota hai?”

Dev mode mein agar tum kubeconfig/app secret daaloge:

```text
Container restart
   │
   ▼
In-memory storage wipe
   │
   ▼
Secret gone
   │
   ▼
Pipeline suddenly fails
```

Aur bura:

- koi unseal boundary nahi
- koi real audit trail nahi
- root token sabko pata
- storage encrypted/persisted nahi
- backup/DR nahi
- policy/auth lifecycle toy hai

Isliye Day 6 ka first task: **Vault ko server mode mein le jana**.

---

## 1.2 Single-node Vault architecture for your lab

Tumhara lab:

```text
16GB VM
├── GitLab CE
├── GitLab Registry
├── SonarQube CE + PostgreSQL
├── GitLab Runner
├── Vault
└── future kind clusters
```

Vault ke liye practical single-node design:

```text
                    devsecops-net
                         │
        ┌────────────────┼────────────────┐
        │                │                │
   GitLab CE        SonarQube CE       Vault
  gitlab:3000      sonarqube:3100     vault:3200
        │                │                │
        └────────────────┼────────────────┘
                         │
                  PostgreSQL / volumes
```

Inside Vault container:

```text
┌──────────────────────────────────────────────┐
│ hashicorp/vault:2.2.2                        │
│                                              │
│  listener tcp :8200                          │
│      │                                       │
│      ├── API / UI                            │
│      ├── auth/jwt                            │
│      ├── secret KV v2 mount                  │
│      └── audit file device                   │
│                                              │
│  storage "raft"                              │
│      path=/vault/data                        │
│      node_id=vault1                          │
└──────────────────────────────────────────────┘
```

### Storage choice: file vs integrated raft

| Storage | Pros | Cons | Lab verdict |
|---|---|---|---|
| `file` | Simple, local directory | Snapshot/HA story weaker, manual backup more fragile | Okay for tiny lab |
| `raft` integrated storage | Built-in, snapshot support, future multi-node path, single-node bhi chalega | Thoda config overhead | ✅ Recommended |
| External DB/Consul | HA options | Extra dependency, RAM/ops cost | ❌ Not for 16GB shared VM |

Single-node pe bhi raft use karne ka reason:

```text
raft gives:
  - consistent storage
  - operator raft snapshot save/load
  - cleaner upgrade/DR path
  - future 3-node Vault if needed
```

Verify exact raft config keys on current Vault docs for pinned version.

---

## 1.3 docker-compose: dev → server mode

### Errata: pinned image

Use:

```yaml
image: hashicorp/vault:2.2.2
```

Reason:

- `2.2.2` recent patch release as of Dec 2026.
- Phir bhi production mein upgrade se pehle release notes verify karo.
- Never `:latest`.

### Compose example

```yaml
services:
  vault:
    image: hashicorp/vault:2.2.2
    container_name: vault
    hostname: vault
    restart: unless-stopped
    networks:
      - devsecops-net
    ports:
      - "3200:8200"
    volumes:
      - ./vault/config:/vault/config:ro
      - ./vault/data:/vault/data
      - ./vault/logs:/vault/logs
    # If you enable mlock, add:
    # cap_add:
    #   - IPC_LOCK
    # For lab simplicity, many people set disable_mlock=true instead.
    # Trade-off documented below.

networks:
  devsecops-net:
    external: true
```

### `vault/config/vault.hcl`

```hcl
storage "raft" {
  path    = "/vault/data"
  node_id = "vault1"
}

listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = true
}

api_addr     = "http://vault:8200"
cluster_addr = "http://vault:8201"

ui = true

# Lab trade-off:
# disable_mlock = true avoids needing IPC_LOCK cap, but allows sensitive
# memory to be swapped. For a stricter lab, remove this and add cap_add IPC_LOCK.
disable_mlock = true
```

### `tls_disable = true` — kab acceptable hai?

Tumhara network:

```text
Intranet-only
devsecops-net
no public exposure
```

Lab ke liye HTTP Vault acceptable ho sakta hai, but boundary samjho:

| Condition | HTTP Vault okay? |
|---|---|
| Single trusted VM, private Docker network, no public route | Lab-only, documented risk |
| Second trust boundary appears (different host, VM network, users crossing zones) | TLS mandatory |
| Internet-facing / multi-team / compliance | TLS mandatory |
| Vault token/kubeconfig/app secrets real production | TLS mandatory |

Moment jo TLS mandatory banata hai:

```text
Vault ab “my laptop/container lab” nahi,
“multiple systems/trust zones ka secret source” ban gaya.
```

### `disable_mlock` vs `IPC_LOCK`

Vault memory locking karta hai taaki sensitive data swap pe na jaye.

| Option | Behavior | Docker requirement | Lab recommendation |
|---|---|---|---|
| `disable_mlock = true` | Vault mlock syscall skip karta hai | None | Simplest, but weaker memory protection |
| mlock enabled | Vault tries to lock memory | `cap_add: [IPC_LOCK]` | Better, but compose/VM permissions handle karo |

Verify exact behavior on Vault docs for pinned version.

For Day 6 lab:

```text
Start with disable_mlock=true to avoid IPC_LOCK complexity.
Document it as lab-only compromise.
Later harden with IPC_LOCK if needed.
```

---

## 1.4 Shamir unseal + `vault operator init` walkthrough

Vault server pehle baar start karne par:

```text
Vault is sealed
Vault is not initialized
```

### Init

```bash
export VAULT_ADDR=http://localhost:3200
export VAULT_TOKEN=   # unset, don't assume dev root token

vault operator init -key-shares=5 -key-threshold=3
```

Output concept:

```text
Unseal Key 1: xxxx
Unseal Key 2: xxxx
Unseal Key 3: xxxx
Unseal Key 4: xxxx
Unseal Key 5: xxxx

Initial Root Token: hvs.xxxxx
```

### Shamir custody model

```text
Master key
   │
   ├── Shamir split into 5 shares
   │
   └── Any 3 shares can reconstruct
```

Recommended distribution for real team:

| Share | Custody |
|---|---|
| 1 | Platform lead, offline |
| 2 | Security lead, offline |
| 3 | Ops lead, offline |
| 4 | Backup vault/secret manager |
| 5 | Legal/escrow or secondary offline storage |

Lab mein:

```text
3 shares enough, 5 total for realism.
Unseal keys ko Git/CI variables/chat mein mat daalo.
```

### Unseal

```bash
vault operator unseal <key1>
vault operator unseal <key2>
vault operator unseal <key3>

vault status
```

Expected:

```text
Sealed: false
Initialized: true
Version: 2.2.2
```

### Root token: the step everyone skips and regrets

Initial root token unrestricted access deta hai.

Correct flow:

```text
1. init
2. unseal
3. login with root token
4. create auth/policies/KV/bootstrap secrets
5. revoke root token
6. daily operations me root token use mat karo
```

Commands:

```bash
vault login hvs.xxxxxx
# do setup
vault token revoke hvs.xxxxxx
```

Agar root token lose ho gaya aur emergency chahiye:

```text
vault operator generate-root
```

Ye unseal keys maangta hai. Root token ko routine admin token mat banao.

---

## 1.5 KV v2 deep dive

### Mount

Naye Vault mein KV v2 often `secret/` pe default enabled hota hai, but verify:

```bash
vault secrets list
```

Agar nahi hai:

```bash
vault secrets enable -path=secret kv-v2
```

### KV v2 path model

API level pe KV v2 paths aise hote hain:

```text
secret/data/<path>       # actual secret data
secret/metadata/<path>   # metadata, versions, delete/undelete/destroy operations
secret/delete/<path>     # soft delete version(s)
secret/undelete/<path>   # undelete version(s)
secret/destroy/<path>    # permanently destroy version(s)
```

CLI `vault kv` ye prefixes abstract karta hai:

```bash
vault kv put secret/ci/kubeconfig/dev kubeconfig=@kubeconfig.yaml
vault kv get secret/ci/kubeconfig/dev
vault kv get -format=json secret/ci/kubeconfig/dev
```

But policy ko real API paths chahiye:

```hcl
path "secret/data/ci/kubeconfig/*" {
  capabilities = ["read"]
}
```

### KV v2 vs generic/KV v1

| Feature | KV v1 | KV v2 |
|---|---|---|
| Versioning | ❌ | ✅ |
| Soft delete | ❌ | ✅ |
| Undelete | ❌ | ✅ |
| Destroy specific version | ❌ | ✅ |
| Metadata | Limited | Richer |
| Policy path complexity | Simpler | `data/` and `metadata/` prefixes |
| Recommended | Legacy only | ✅ Yes |

### Versioning + soft delete semantics

```text
Write v1
Write v2
Delete
   │
   ▼
Soft delete: latest version marked deleted
Data still exists until destroy
Undelete possible
```

Permanent removal:

```bash
vault kv metadata get secret/ci/kubeconfig/dev
vault kv delete -versions=2 secret/ci/kubeconfig/dev
vault kv destroy -versions=2 secret/ci/kubeconfig/dev
```

Exact flags/version semantics verify on docs for pinned Vault version.

### `vault kv get -format=json` vs raw API

KV v2 JSON output nested hota hai:

```json
{
  "request_id": "...",
  "data": {
    "data": {
      "kubeconfig": "apiVersion: v1..."
    },
    "metadata": {
      "version": 3
    }
  }
}
```

Isliye:

```bash
jq -r '.data.data.kubeconfig'
```

CLI `-field=kubeconfig` ise hide karta hai:

```bash
vault kv get -field=kubeconfig secret/ci/kubeconfig/dev
```

### The `data/` vs `metadata/` policy trap

Everyone hits this:

```hcl
# WRONG for KV v2 read
path "secret/ci/kubeconfig/dev" {
  capabilities = ["read"]
}
```

Correct:

```hcl
path "secret/data/ci/kubeconfig/dev" {
  capabilities = ["read"]
}
```

List chahiye to:

```hcl
path "secret/metadata/ci/kubeconfig/" {
  capabilities = ["list"]
}
```

Delete/undelete/destroy ke liye extra paths:

```hcl
path "secret/delete/ci/kubeconfig/*" {
  capabilities = ["update"]
}

path "secret/undelete/ci/kubeconfig/*" {
  capabilities = ["update"]
}

path "secret/destroy/ci/kubeconfig/*" {
  capabilities = ["update"]
}
```

Verify exact capability mapping on docs; Vault versions ne patch/delete capabilities bhi introduce kiye hain.

---

## 1.6 Policies: path-based ACL

Vault policy model:

```text
Token
  └── policies
        └── path permissions
              └── capabilities
```

Deny-by-default:

```text
Jo path policy mein nahi, wo allowed nahi.
```

### Example: CI deploy policy

```hcl
# policies/ci-deploy-dev.hcl

# Read kubeconfig for dev cluster
path "secret/data/ci/kubeconfig/dev" {
  capabilities = ["read"]
}

# Optional: list kubeconfigs under ci/kubeconfig
path "secret/metadata/ci/kubeconfig/" {
  capabilities = ["list"]
}

# Self introspection for debugging
path "auth/token/lookup-self" {
  capabilities = ["read"]
}

path "auth/token/renew-self" {
  capabilities = ["update"]
}

path "auth/token/revoke-self" {
  capabilities = ["update"]
}
```

### Capabilities table

| Capability | Meaning |
|---|---|
| `create` | Non-existing resource banao |
| `read` | Read/list? Read alag, list alag |
| `update` | Existing resource update |
| `patch` | Partial update, if supported/version-specific |
| `delete` | Delete |
| `list` | List directory/path |
| `sudo` | Privileged operations |
| `deny` | Explicit deny; semantics verify on docs |

For CI deployer:

```text
read + list mostly
no sudo
no delete unless required
no create/update on secret data unless app bootstrap needs it
```

### Policy testing

```bash
vault policy write ci-deploy-dev policies/ci-deploy-dev.hcl
vault policy read ci-deploy-dev
```

Token capabilities:

```bash
vault token capabilities <token> secret/data/ci/kubeconfig/dev
```

Expected:

```text
read
```

Negative test:

```bash
vault token capabilities <token> secret/data/ci/kubeconfig/prod
```

Expected:

```text
denied / empty
```

### Naming convention

| Policy | Purpose |
|---|---|
| `admin-emergency` | Break-glass, rarely used |
| `ci-deploy-dev` | GitLab CI dev deployer |
| `ci-deploy-stage` | Stage deployer |
| `ci-deploy-prod` | Prod deployer, stricter |
| `app-runtime-dev` | App pods reading runtime secrets, Day 9 |
| `backup-operator` | Snapshot/DR operator |

---

## 1.7 Auth methods: decision matrix for your context

| Auth method | Use case | Your Day 6 verdict |
|---|---|---|
| JWT/OIDC | GitLab CI id_tokens, external workload identity | ✅ Primary for CI |
| AppRole | Machines/services without OIDC, legacy runners, bastion scripts | ✅ Secondary/bootstrap |
| Kubernetes auth | Pods inside cluster reading Vault | ⏳ Day 9 adjacency |
| userpass | Humans/static password | ❌ CI ke liye reject |
| cert | mTLS client cert | ❌ CI ke liye overkill unless PKI story exists |
| token | Direct root/service token | ❌ Static secret smell; only bootstrap/emergency |

### Why not userpass/cert for CI?

```text
userpass:
  static password
  rotation pain
  no pipeline context claims

cert:
  mTLS client cert management
  good for machines, but Day 6 goal is GitLab job identity
```

JWT/OIDC naturally carries:

```text
project_path
ref
ref_type
ref_protected
job_id
pipeline_id
user claims
```

Ye least-privilege role binding ke liye gold hai.

---

## 1.8 Tokens & lifecycle

### Token types

| Concept | Meaning |
|---|---|
| TTL | Token kitni der valid hai |
| Max TTL | Renewal ke baad bhi maximum lifetime |
| Renewable | Token extend ho sakta hai |
| Non-renewable | Expire hone par khatam |
| Orphan token | Parent revoke se not affected |
| Child token | Parent revoke se revoke ho sakta hai |
| Accessor | Token ka stable identifier, audit/revoke ke liye, token value nahi |

### Useful commands

```bash
vault token lookup
vault token renew
vault token revoke -accessor <accessor>
vault lease revoke <lease-id>
```

CI job ke liye ideal:

```text
short TTL
non-renewable or limited renewal
policy scoped
auto-expire after job
```

Example role TTL:

```text
ttl = 15m
max_ttl = 15m
```

Deploy job 5 min mein khatam hona chahiye. Agar 15 min se zyada chahiye, job design review karo.

### Audit device

Enable file audit:

```bash
vault audit enable file file_path=/vault/logs/audit.log
```

Audit log captures:

```text
API requests
responses
token accessor
path
operation
policy/entity info depending config
timestamps
```

Important:

- Vault by default sensitive string values ko HMAC-SHA256 se hash karta hai audit log mein.
- Token value raw audit mein nahi hoti by default.
- Accessor se revoke/trace kiya ja sakta hai.
- File audit single VM pe tamper-proof nahi hai.
- Audit log disk full ho sakta hai; dedicated volume/rotation plan rakho.
- Audit device failure behavior version/config-dependent hai; verify on docs.

Lab runbook:

```bash
tail -f /vault/logs/audit.log | jq .
```

---

## 1.9 Operational reality: unseal, DR, 3 a.m. sealed Vault

### Auto-unseal?

Auto-unseal external KMS/HSM seal config maangta hai. Tumhara lab intranet VM hai; Day 6 scope mein manual Shamir unseal hi rakho. Verify edition/feature support on docs if later automate karna ho.

### DR / backup

Raft snapshot:

```bash
vault operator raft snapshot save /backup/vault-$(date +%F).snap
```

Restore:

```bash
vault operator raft snapshot load /backup/vault-2026-12-14.snap
```

Snapshot se pehle:

```text
- Vault unsealed hona chahiye
- snapshot file ko encrypted/offline store karo
- restore drill karo, otherwise backup fictional hai
```

### 3 a.m. sealed Vault runbook

```text
1. Check: vault status
2. If sealed: collect 3 authorized unseal key holders
3. vault operator unseal x3
4. vault status confirm unsealed
5. Check audit log for unexpected auth failures
6. If root token lost but emergency needed: vault operator generate-root
7. Post-incident: why sealed? restart? crash? host maintenance?
```

One-liner:

> Sealed Vault = locked safe. Unseal keys = custody ceremony. Root token = emergency key, not daily driver.

---

## 1.10 Migration plan: dev → server

### What actually moves?

Agar dev mode mein koi real secret nahi tha:

```text
Nothing secret moves.
You are not migrating data; you are replacing a toy with a real system.
```

Agar dev mode mein galti se kuch daala tha:

```text
Treat it as leaked/ephemeral.
Rotate/recreate in server mode.
```

### Config diff

```diff
- image: hashicorp/vault:latest
- command: vault server -dev -dev-root-token-id=root
+ image: hashicorp/vault:2.2.2
+ volumes:
+   - ./vault/config:/vault/config:ro
+   - ./vault/data:/vault/data
+   - ./vault/logs:/vault/logs
```

### Verification gates

```bash
vault status
# initialized=true, sealed=false after unseal

vault secrets list
# secret/ kv-v2 visible

vault policy list
# ci-deploy-dev visible

vault kv put secret/test/foo value=bar
vault kv get secret/test/foo
vault kv delete secret/test/foo

vault audit list
# file device enabled
```

---

## ✅ Topic 1 — Key Takeaways / Interview Questions

### Key takeaways

1. Dev mode in-memory, unsealed, fixed root token — real secrets ke liye invalid.
2. Server mode starts sealed; init + unseal ceremony mandatory.
3. Shamir 5-of-3 style custody: unseal keys distributed, root token revoked after setup.
4. KV v2 policy paths me `data/` aur `metadata/` prefix trap common hai.
5. Raft integrated storage single-node lab ke liye bhi better DR/snapshot story deta hai.
6. `tls_disable=true` sirf trusted lab boundary; second trust boundary = TLS mandatory.
7. Audit device file log useful hai, but single VM pe tamper-proof nahi; HMAC default redaction hai.
8. Auto-unseal out of scope for Day 6; manual unseal runbook rakho.

### Interview questions

**Q1. Vault dev mode production mein kyun nahi chahiye?**  
In-memory storage, fixed root token, no real seal/unseal, no persistence, weak audit story.

**Q2. Root token init ke baad kya karna chahiye?**  
Initial setup ke liye use karo, phir revoke karo. Emergency ke liye generate-root ceremony hai.

**Q3. KV v2 policy mein `secret/foo` kyun fail hota hai?**  
KV v2 API paths `secret/data/foo` aur `secret/metadata/foo` use karte hain.

**Q4. Single-node Vault mein raft ka kya fayda?**  
Built-in persistent storage, snapshot DR, future multi-node path.

**Q5. `disable_mlock=true` ka trade-off?**  
Docker/IPC_LOCK complexity kam, but sensitive memory swap ho sakta hai. Lab-only compromise.

---

# 📘 TOPIC 2 — GitLab CI → Vault Zero-Trust Handshake (JWT/OIDC)

## 2.1 Why JWT beats static Vault tokens

Threat model:

```text
Static VAULT_TOKEN in GitLab CI variable:
  - lives until rotated
  - visible to anyone with variable access/job debug
  - not bound to pipeline context
  - reusable if leaked
  - blast radius = token policies

GitLab id_token:
  - minted per job
  - short-lived
  - audience-bound
  - signed by GitLab
  - claims describe project/ref/protected/job
  - Vault exchanges it for short-lived Vault token
```

### Comparison

| Aspect | Static VAULT_TOKEN | GitLab id_token → Vault JWT auth |
|---|---|---|
| Lifetime | Long | Job lifetime / minutes |
| Audience | None | `aud` claim |
| Identity | Token value | GitLab job identity |
| Context | None | project_path, ref, ref_protected, job_id |
| Leakage blast radius | High | Lower, short-lived |
| Rotation | Manual | Automatic per job |
| Audit correlation | Weak | Strong if claims mapped |
| CE compatibility | Works but smelly | `id_tokens` available; manual Vault calls |

Principle:

> No static secrets in GitLab CI variables for Vault. Use job identity.

---

## 2.2 GitLab CE reality: `id_tokens` yes, `secrets: vault` no

Important tier distinction:

| Feature | GitLab CE / Free | Paid tiers |
|---|---|---|
| `id_tokens:` keyword | Available, verify exact version docs | Available |
| Native `secrets: vault` declarative integration | Not assumed / paid-side | Premium/Ultimate |
| Vault UI toggle | ❌ No native CE magic | Don’t claim |
| Manual Vault API/CLI from job | ✅ Works | Works |

CE job pattern:

```yaml
deploy-dev:
  id_tokens:
    VAULT_ID_TOKEN:
      aud: "http://vault:3200"
  script:
    - # manually call Vault JWT login
```

`CI_JOB_JWT`, `CI_JOB_JWT_V1`, `CI_JOB_JWT_V2` deprecated/removed in newer GitLab. Use `id_tokens`. Verify your GitLab version docs.

---

## 2.3 GitLab ID token claims anatomy

Decoded token ka conceptual shape:

```json
{
  "iss": "http://gitlab:3000",
  "aud": "http://vault:3200",
  "sub": "project_path:devsecops-platform/project-alpha/python-order-service:ref_type:branch:ref:main",
  "iat": 1796000000,
  "exp": 1796000120,
  "nbf": 1796000000
}
```

Additional claims may include:

```text
project_path
project_id
namespace_id
ref
ref_type
ref_protected
environment
environment_protected
deployment_tier
job_id
pipeline_id
user_id
user_email? (depends config/version)
```

Exact top-level claim set version-dependent hai. **Decode a real token and verify on docs.**

### Default `sub`

GitLab default `sub` often:

```text
project_path:{group}/{project}:ref_type:{type}:ref:{branch_name}
```

`sub` mein additional fields jaise `ref_protected` include ho sakte hain depending job/context. Verify.

### Least-privilege claims to bound

For deploy jobs:

| Claim | Why bound |
|---|---|
| `project_path` | Sirf authorized repo |
| `ref` | Sirf `main`/release tag |
| `ref_type` | branch/tag distinction |
| `ref_protected` | Prod secrets sirf protected refs pe |
| `environment` / `deployment_tier` | If used and available |
| `aud` | Vault-specific audience |
| `iss` | GitLab instance trust |

---

## 2.4 THE Day-6 trap: intranet HTTP GitLab + Vault JWT validation

Tumhari GitLab:

```text
http://gitlab:3000
```

Vault JWT/OIDC auth ko GitLab ke signing keys chahiye. Options:

| Method | Config key | Works over HTTP? | Notes |
|---|---|---|---|
| Local public key PEM | `jwt_validation_pubkeys` | ✅ Best for HTTP lab | Vault does not fetch JWKS at runtime |
| JWKS URL | `jwks_url` + optional `jwks_ca_pem` | ⚠️ Usually assumes HTTPS/TLS validation | Verify exact behavior on docs |
| OIDC discovery | `oidc_discovery_url` + optional `oidc_discovery_ca_pem` | ⚠️ Usually assumes HTTPS/TLS | Full discovery, more moving parts |
| Move GitLab to HTTPS | reverse proxy/TLS | ✅ Long-term clean | Best production story |

### Honest explanation

Standard OIDC/JWKS discovery ko often TLS pe assume kiya jata hai. Agar tum `http://gitlab:3000` pe `oidc_discovery_url` ya `jwks_url` use karne ki koshish karo, TLS/validation errors aa sakte hain. Exact Vault behavior pinned version pe depend karta hai — **verify on docs**.

Lab ke liye safest:

```text
jwt_validation_pubkeys with GitLab public key PEM
```

Isse Vault runtime pe GitLab JWKS endpoint fetch nahi karta. Signature locally verify hoti hai.

### How to get the public key?

Options:

1. GitLab admin se public signing key export karo. Verify exact procedure on GitLab docs.
2. Agar GitLab JWKS endpoint reachable hai and you trust the transport, fetch JWKS manually from admin shell and convert JWK to PEM. Endpoint name/version verify karo: older `/-/jwks`, newer `/oauth/discovery/keys` — exact CI ID token endpoint for your GitLab version verify on docs.
3. Private key kabhi Vault config mein mat daalo. Sirf public key.

### Vault config examples

#### Option A: HTTP lab, local PEM

```bash
vault auth enable jwt

vault write auth/jwt/config \
  bound_issuer="http://gitlab:3000" \
  jwt_validation_pubkeys=@/vault/config/gitlab-public.pem
```

`bound_issuer` exact GitLab `iss` claim se match karna chahiye. Agar GitLab custom issuer use karta hai, wahi value lo. Verify.

#### Option B: HTTPS with internal CA, OIDC discovery

```bash
vault write auth/jwt/config \
  bound_issuer="https://gitlab.example.internal" \
  oidc_discovery_url="https://gitlab.example.internal" \
  oidc_discovery_ca_pem=@/vault/config/internal-ca.pem
```

#### Option C: HTTPS JWKS URL

```bash
vault write auth/jwt/config \
  bound_issuer="https://gitlab.example.internal" \
  jwks_url="https://gitlab.example.internal/oauth/discovery/keys" \
  jwks_ca_pem=@/vault/config/internal-ca.pem
```

Exact endpoint aur key names verify on docs.

---

## 2.5 Vault JWT role design

Role = “kis JWT ko kis policy/ttl se Vault token do”.

### Example role for dev deploy

```bash
vault write auth/jwt/role/ci-gitlab-dev \
  role_type=jwt \
  user_claim=sub \
  bound_audiences="http://vault:3200" \
  bound_subject="project_path:devsecops-platform/project-alpha/python-order-service:ref_type:branch:ref:main" \
  token_policies="ci-deploy-dev" \
  ttl="15m" \
  max_ttl="15m"
```

But `bound_subject` exact string token ke `sub` claim pe depend karta hai. Pehle decode karo.

### Using bound_claims

Agar GitLab top-level claims expose karta hai:

```bash
vault write auth/jwt/role/ci-gitlab-dev \
  role_type=jwt \
  user_claim=sub \
  bound_audiences="http://vault:3200" \
  bound_claims='{"project_path":"devsecops-platform/project-alpha/python-order-service","ref":"main","ref_type":"branch","ref_protected":"true"}' \
  token_policies="ci-deploy-dev" \
  ttl="15m" \
  max_ttl="15m"
```

Exact claim names aur `bound_claims_type` behavior verify on docs. Some setups need glob/string/JSON pointer semantics.

### Claim mappings

```bash
claim_mappings='{"job_id":"gitlab_job_id","pipeline_id":"gitlab_pipeline_id","project_path":"gitlab_project_path"}'
```

Ye claims ko token metadata mein copy karta hai, audit/debug ke liye useful. Verify exact syntax.

---

## 2.6 Full handshake sequence

```text
GitLab Runner Job
      │
      │ 1. job declares id_tokens:
      │    VAULT_ID_TOKEN.aud = http://vault:3200
      ▼
GitLab Server
      │
      │ 2. mints signed JWT (iss=http://gitlab:3000, aud, sub, claims, exp)
      ▼
Job container
      │
      │ 3. POST /v1/auth/jwt/login
      │    { jwt: VAULT_ID_TOKEN, role: ci-gitlab-dev }
      ▼
Vault
      │
      │ 4. validate signature using jwt_validation_pubkeys/JWKS
      │    validate iss, aud, bound_subject/bound_claims
      │ 5. issue short-lived Vault token with policy ci-deploy-dev
      ▼
Job container
      │
      │ 6. read secret/ci/kubeconfig/dev
      │ 7. write kubeconfig to 0600 temp file
      │ 8. kubectl --kubeconfig ... apply/dry-run
      │ 9. revoke/delete token/kubeconfig
      ▼
Done
```

---

## 2.7 Failure modes in the wild

| Failure | Symptom | Root cause | Fix |
|---|---|---|---|
| Audience mismatch | Vault: invalid audience / role not found | Job `aud` != role `bound_audiences` | Same string use karo, e.g. `http://vault:3200` |
| Issuer mismatch | Vault: invalid issuer | `bound_issuer` != token `iss` | Decode token; set exact `iss` |
| Protected ref missing | Prod role denies | `ref_protected=false` on feature branch | Run prod deploy only on protected main/tag |
| Clock skew | JWT exp/nbf validation fails | VM/container time drift | NTP/chrony sync |
| JWKS rotation | Mid-job auth fails | Runtime JWKS fetch + key rotation | Use local PEM or reliable JWKS cache; verify docs |
| Vault sealed | Login fails 503/permission | Vault not unsealed | Unseal runbook |
| Bound claims typo | “claim not found” vs “no match” | Claim name/value wrong | Decode real token, test with non-protected role first |
| HTTP discovery TLS error | OIDC/JWKS fetch fails | Using discovery over HTTP | Use `jwt_validation_pubkeys` or move GitLab to HTTPS |
| Missing `id_tokens` block | `$VAULT_ID_TOKEN` empty | Job didn’t declare token | Add `id_tokens:` |
| Using deprecated CI_JOB_JWT | Works old, breaks new | GitLab 17+ removal | Migrate to `id_tokens` |

---

## 2.8 Secret hygiene in the job

Rules:

```text
1. Never echo VAULT_TOKEN.
2. Never print kubeconfig.
3. Never upload kubeconfig/vault-login.json as artifact.
4. Use set +x around secret handling.
5. Delete temp files after use.
6. Revoke Vault token at end if possible.
7. Keep Vault token TTL <= job expected runtime.
8. Use file permissions 0600.
9. Do not store kubeconfig in Git or CI variables.
```

### Conceptual job using internal toolbox image

Production pattern: ek pinned internal toolbox image banao jisme:

```text
vault CLI 2.2.2
kubectl 1.37.4
curl 8.23.0 or verified current
jq verified version
ca-certificates
```

Example:

```yaml
deploy-dev:
  stage: deploy
  tags: [docker, devsecops-net]
  image: gitlab:3050/devsecops-platform/central-ci-templates/ci-toolbox:v1.0.0
  id_tokens:
    VAULT_ID_TOKEN:
      aud: "http://vault:3200"
  variables:
    VAULT_ADDR: "http://vault:3200"
    VAULT_ROLE: "ci-gitlab-dev"
    KUBECONFIG_PATH: "$CI_PROJECT_DIR/.kubeconfig-dev"
  before_script:
    - set +x
    - umask 077
  script:
    - |
      set -eu

      # 1. Login to Vault using GitLab JWT
      vault login -method=jwt -role="$VAULT_ROLE" jwt="$VAULT_ID_TOKEN" # verify CLI flags

      # 2. Read kubeconfig from KV v2
      vault kv get -field=kubeconfig secret/ci/kubeconfig/dev > "$KUBECONFIG_PATH"
      chmod 600 "$KUBECONFIG_PATH"

      # 3. Validate RBAC boundary
      kubectl --kubeconfig "$KUBECONFIG_PATH" -n dev auth can-i create deployments
      kubectl --kubeconfig "$KUBECONFIG_PATH" -n dev auth can-i get secrets || true

      # 4. Dry-run deploy
      kubectl --kubeconfig "$KUBECONFIG_PATH" -n dev apply -f k8s/ --dry-run=server

      # 5. Cleanup
      rm -f "$KUBECONFIG_PATH"
      vault token revoke -self || true
  after_script:
    - rm -f "$KUBECONFIG_PATH" || true
  artifacts:
    when: never
```

CLI flags exact verify on docs. Agar `vault login` token local file mein likhta hai, ephemeral job container mein kam risk hai, but cleanup still good.

### Raw API alternative

```bash
curl -sS --fail-with-body -X POST \
  -H "Content-Type: application/json" \
  -d "{\"role\":\"$VAULT_ROLE\",\"jwt\":\"$VAULT_ID_TOKEN\"}" \
  "$VAULT_ADDR/v1/auth/jwt/login" > vault-login.json

export VAULT_TOKEN=$(jq -r '.auth.client_token' vault-login.json)
rm -f vault-login.json
```

Danger:

- `vault-login.json` artifact mat bano.
- `set -x` off rakho.
- `curl` output ko log mein mat daalo.

---

## 2.9 Auditability: “which deploy used which secret at what time?”

Vault audit log can show:

```text
auth/jwt/login request
secret/data/ci/kubeconfig/dev read
token accessor
policy applied
timestamp
```

Agar GitLab claims token metadata mein map kiye:

```text
gitlab_job_id
gitlab_pipeline_id
gitlab_project_path
```

to correlation easier hota hai. Exact audit fields verify on docs.

CE compliance story:

```text
GitLab CE: no native Vault dashboard.
Vault audit log: real evidence.
Job logs: should not contain secrets.
Correlation: claims + audit accessor.
```

Audit log shipping/SIEM Day 6/9 adjacency.

---

## 2.10 Policy-as-code: Vault policies in templates repo?

Decision:

```text
Yes, Vault policy HCL files live in central-ci-templates/policies/
```

Justification:

- Policy content non-secret hai.
- MR review milta hai.
- Semver tag pinning se controlled rollout.
- Same governance DNA as CI templates.

Layout:

```text
central-ci-templates/
├── templates/
│   ├── vault-jwt.yml
│   ├── deploy-kubectl.yml
├── policies/
│   ├── ci-deploy-dev.hcl
│   ├── ci-deploy-stage.hcl
│   ├── ci-deploy-prod.hcl
```

Application method:

| Method | Verdict |
|---|---|
| Manual `vault policy write` from admin shell | ✅ Day 6 lab |
| Bootstrap job with AppRole/admin token | ⚠️ secret management needed |
| Every consumer job writes policies | ❌ dangerous |
| Terraform/Vault provider later | ✅ Day 8+ |

Rule:

> Policy files Git mein. Policy application trusted admin/bootstrap path se. Consumer jobs policy write nahi karte.

---

## ✅ Topic 2 — Key Takeaways / Interview Questions

### Key takeaways

1. GitLab CE can use `id_tokens`, but don’t assume native `secrets: vault`.
2. HTTP GitLab + Vault JWKS/OIDC discovery is the Day-6 trap.
3. For HTTP lab, `jwt_validation_pubkeys` with PEM is safest.
4. Bound `iss`, `aud`, and project/ref/protected claims for least privilege.
5. Vault token from JWT login should be short-lived and revoked/expired.
6. Never ship kubeconfig/Vault token as artifact.
7. Audit log + claim mappings give deploy traceability.
8. Policy-as-code belongs in templates repo, but application must be governed.

### Interview questions

**Q1. GitLab CE mein Vault integration ka realistic pattern?**  
`id_tokens` se JWT mint karo, job manually Vault JWT login kare, short-lived token se KV read kare.

**Q2. `secrets: vault` use kar sakte ho CE pe?**  
Assume nahi. Native declarative Vault integration paid-side hai. Verify docs.

**Q3. HTTP GitLab issuer ke saath Vault kaise validate karega?**  
`jwt_validation_pubkeys` with public PEM, or move GitLab to HTTPS. Avoid runtime OIDC/JWKS discovery over HTTP unless verified.

**Q4. Audience mismatch kya karta hai?**  
Vault role match nahi karta; login fail.

**Q5. Prod secret feature branch se kyun na mile?**  
Role `ref_protected=true` bound karta hai; feature branch unprotected hai.

---

# 📘 TOPIC 3 — Kubernetes RBAC: Least-Privilege Access per Cluster

## 3.1 RBAC refresher — fast but precise

Kubernetes RBAC model:

```text
Subject ── Binding ── Role/ClusterRole ── Rules ── Resources/Verbs
```

| Object | Scope | Purpose |
|---|---|---|
| User | Cluster-wide identity | Human or external system |
| Group | Collection of users | LDAP/AD/OIDC groups |
| ServiceAccount | Namespace-scoped pod/automation identity | In-cluster or token-based automation |
| Role | Namespace-scoped permissions | What can be done in one namespace |
| ClusterRole | Cluster-scoped or reusable rules | Cluster resources or reusable namespace rules |
| RoleBinding | Grants Role/ClusterRole within namespace | Binds subject to role |
| ClusterRoleBinding | Grants ClusterRole cluster-wide | Dangerous if overused |

Key property:

```text
RBAC is allow-list only.
Permissions are unioned.
There is no native deny rule.
Restriction happens by omission.
```

### Verbs

Common verbs:

```text
get
list
watch
create
update
patch
delete
```

Special/dangerous verbs:

```text
escalate
bind
impersonate
*
```

CI deployer ko never do:

| Verb | Why dangerous |
|---|---|
| `escalate` | Role permissions badha sakta hai |
| `bind` | RoleBinding/ClusterRoleBinding create karke privilege attach kar sakta hai |
| `impersonate` | Dusri identity ban sakta hai |
| `*` wildcard | Least privilege dead |

---

## 3.2 Deployer ServiceAccount design for your lab

Decision:

```text
Per cluster:
  one ServiceAccount: gitlab-deployer
  located in dedicated namespace: ci

Per environment namespace:
  Role + RoleBinding granting only needed permissions
```

Example for dev cluster:

```text
Cluster: dev
├── Namespace: ci
│   └── ServiceAccount: gitlab-deployer
├── Namespace: dev
│   ├── Role: gitlab-deployer-dev
│   └── RoleBinding: gitlab-deployer-dev-binding
│       subject: ServiceAccount ci/gitlab-deployer
```

ASCII:

```text
                dev cluster
┌──────────────────────────────────────────┐
│                                          │
│  ns: ci                                  │
│  ┌────────────────────┐                  │
│  │ SA gitlab-deployer │                  │
│  └─────────┬──────────┘                  │
│            │                             │
│            │ RoleBinding                 │
│            ▼                             │
│  ns: dev                                 │
│  ┌────────────────────┐                  │
│  │ Role gitlab-deployer-dev             │
│  │ - deployments      │                  │
│  │ - services         │                  │
│  │ - configmaps       │                  │
│  │ - pods read        │                  │
│  └────────────────────┘                  │
└──────────────────────────────────────────┘
```

### Why not one SA per namespace?

| Pattern | Pros | Cons | Verdict |
|---|---|---|---|
| One SA per cluster, RoleBinding per namespace | Clean identity, easy kubeconfig, scalable | SA exists in `ci` ns | ✅ Recommended |
| SA in each env namespace | Namespace isolation | kubeconfig/token proliferation | Okay but messier |
| ClusterRoleBinding for deployer | Simple | Cluster-wide blast radius | ❌ Avoid |

---

## 3.3 Role rules for `kubectl apply` deployer

Tumhare apps:

```text
Python FastAPI
Java Spring Boot
Go static binary
```

Day 6 manifests likely:

```text
Deployment
Service
ConfigMap
maybe Ingress
maybe ServiceAccount for app? avoid unless needed
```

Example Role:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: gitlab-deployer-dev
  namespace: dev
rules:
  # Deployments and rollout status
  - apiGroups: ["apps"]
    resources: ["deployments", "replicasets"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]

  # Pods for rollout/status/debug read
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list", "watch"]

  # Core app objects
  - apiGroups: [""]
    resources: ["services", "configmaps"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]

  # Optional if manifests include Ingress
  - apiGroups: ["networking.k8s.io"]
    resources: ["ingresses"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
```

RoleBinding:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: gitlab-deployer-dev-binding
  namespace: dev
subjects:
  - kind: ServiceAccount
    name: gitlab-deployer
    namespace: ci
roleRef:
  kind: Role
  name: gitlab-deployer-dev
  apiGroup: rbac.authorization.k8s.io
```

### Delete decision

| Need | Grant? |
|---|---|
| `kubectl apply` create/update | No delete needed |
| Prune removed resources | Maybe delete, but prefer GitOps/ArgoCD later |
| Debug cleanup | Human admin, not CI |
| `deletecollection` | ❌ Avoid for CI |

Start without delete. Add only if concrete workflow demands.

### Secrets decision

Never grant CI deployer:

```yaml
resources: ["secrets"]
verbs: ["get", "list"]
```

unless unavoidable.

Blast radius:

```text
deployer kubeconfig leak
   + secrets get/list
   = all app secrets in namespace readable
```

If app needs secrets:

```text
Use Vault/K8s secret sync later, not CI kubectl reading secrets.
```

---

## 3.4 kubeconfig anatomy for automation

kubeconfig three main blocks:

```yaml
clusters:
  - name: dev
    cluster:
      server: https://gitlab:6443
      certificate-authority-data: <base64 CA>

users:
  - name: gitlab-deployer
    user:
      token: <SA token>

contexts:
  - name: dev
    context:
      cluster: dev
      user: gitlab-deployer
      namespace: dev
```

### CA embedding

Use:

```bash
kubectl config set-cluster dev \
  --server=https://gitlab:6443 \
  --certificate-authority=ca-dev.crt \
  --embed-certs=true
```

`--embed-certs` CA ko kubeconfig mein base64 daal deta hai. Single-file kubeconfig Vault KV ke liye convenient.

Verify exact CLI behavior for your kubectl version.

### User auth options

| Method | Pros | Cons | Verdict |
|---|---|---|---|
| SA token via TokenRequest | Simple, bounded TTL | Still a bearer secret | ✅ Phase 1 lab |
| Client certificate | Strong, can be short-lived with PKI | CSR/rotation complexity | Later |
| exec plugin / OIDC | Dynamic short-lived | Setup heavier | Day 9+ |
| Legacy Secret-mounted SA token | Easy | Never expires, no audience binding | ❌ Never recommend |

### Generate scoped kubeconfig

```bash
# From admin shell with cluster access
kubectl create namespace ci
kubectl create serviceaccount gitlab-deployer -n ci

# Apply Role/RoleBinding YAML

SA_TOKEN=$(kubectl create token gitlab-deployer \
  -n ci \
  --duration=24h \
  --audience=https://kubernetes.default.svc)

# Get CA from existing admin kubeconfig or cluster
kubectl config view --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > ca-dev.crt

kubectl config set-cluster dev \
  --server=https://gitlab:6443 \
  --certificate-authority=ca-dev.crt \
  --embed-certs=true

kubectl config set-credentials gitlab-deployer \
  --token="$SA_TOKEN"

kubectl config set-context dev \
  --cluster=dev \
  --user=gitlab-deployer \
  --namespace=dev

kubectl config use-context dev
kubectl config view --minify > dev-deployer.kubeconfig
chmod 600 dev-deployer.kubeconfig
```

Store in Vault:

```bash
vault kv put secret/ci/kubeconfig/dev kubeconfig="$(cat dev-deployer.kubeconfig)"
```

Agar CLI multiline issue de, use API/JSON pattern and verify docs.

### File layout in Vault

```text
secret/data/ci/kubeconfig/dev
secret/data/ci/kubeconfig/stage
secret/data/ci/kubeconfig/prod
```

One kubeconfig per cluster. Do not put all three contexts in one CI kubeconfig unless you want cross-env access. Least privilege:

```text
dev job reads dev kubeconfig only
prod job reads prod kubeconfig only
```

---

## 3.5 Token strategy reality check

Ideal:

```text
Job gets short-lived K8s credential directly, no stored kubeconfig.
```

Phase 1 reality:

```text
kubectl from CI needs some credential.
We store a kubeconfig in Vault.
That kubeconfig contains a token or cert.
It is still a secret.
```

Options:

| Strategy | Security | Operational simplicity | Day 6 verdict |
|---|---|---|---|
| Legacy SA Secret token | Weak, never expires | Easy | ❌ |
| TokenRequest token with TTL stored in Vault | Bounded, audience-scoped | Moderate | ✅ Lab/Phase 1 |
| Exec plugin generating token | Stronger | Needs admin credential/tooling | Later |
| Vault Kubernetes auth for pods | Strong for in-cluster | Not for external CI kubectl | Day 9 |
| Vault PKI short-lived client cert | Strong | PKI complexity | Later |

For Phase 1:

```text
Use kubectl create token with duration, store kubeconfig in Vault,
rotate before expiry, RBAC tightly scoped.
Document that this is a stepping stone.
```

Token rotation problem:

```text
Who rotates kubeconfig?
```

Day 6 answer:

```text
Manual/admin shell or trusted bootstrap job with AppRole.
Not consumer project jobs.
```

Day 7+/Day 9:

```text
Automate credential brokering more cleanly.
```

---

## 3.6 Namespace & cluster isolation model

Tumhara decision:

```text
3 separate clusters: dev/stage/prod
```

Why clusters > namespaces?

| Model | Blast radius if kubeconfig leaks | Isolation | Ops cost |
|---|---|---|---|
| 1 cluster, 3 namespaces | Namespace-scoped RBAC can still be misconfigured; cluster secrets risk | Medium | Low |
| 3 clusters | Dev kubeconfig leak ≠ prod access | High | Higher |

Phase 1 push-based deploy mein kubeconfig ek secret hai. Isliye cluster separation valuable hai.

Namespaces still use karo:

```text
dev cluster:
  namespaces: dev, security, argocd(future)

stage cluster:
  namespaces: stage, security, argocd

prod cluster:
  namespaces: prod, security, argocd
```

Labels:

```yaml
metadata:
  labels:
    env: dev
```

ResourceQuota/NetworkPolicy Day 9 adjacency.

---

## 3.7 RBAC debugging cheat-sheet

```bash
# Can deployer SA create deployments in dev?
kubectl auth can-i create deployments \
  --as=system:serviceaccount:ci:gitlab-deployer \
  -n dev

# Should be denied
kubectl auth can-i get secrets \
  --as=system:serviceaccount:ci:gitlab-deployer \
  -n dev

# Can it cluster-admin?
kubectl auth can-i create clusterrolebindings \
  --as=system:serviceaccount:ci:gitlab-deployer

# Inspect bindings
kubectl get rolebindings -n dev -o wide
kubectl describe role gitlab-deployer-dev -n dev

# Dry-run server-side validation
kubectl --kubeconfig dev-deployer.kubeconfig -n dev apply -f k8s/ --dry-run=server
```

`kubectl auth can-i` impersonation ke liye admin permission chahiye. CI deployer khud ko test karne ke liye admin shell use karo.

---

## 3.8 kind-cluster specifics

### Resource budget reality check

16GB VM shared:

| Component | Rough budget | Notes |
|---|---:|---|
| GitLab CE | 4–6 GB | Omnibus + Sidekiq + Gitaly |
| PostgreSQL/SonarQube | 2–3 GB | Heaps capped |
| Vault | 0.5–1 GB | Raft + audit |
| Runner | 1 GB | Depends concurrent jobs |
| kind dev cluster | 2–3 GB | 1 control-plane node |
| OS/Docker overhead | 1–2 GB | |
| Total | ~11–16 GB | Tight |

Conclusion:

```text
Day 6 lab: create ONE kind cluster, 1 control-plane node.
Do NOT start 3 clusters × 3 nodes on same 16GB VM.
Stage/prod clusters later on separate VMs or after resource upgrade.
```

### kind config with distinct API ports

Suggested ports:

```text
dev:   6443
stage: 6444
prod:  6445
```

Day 6 only dev:

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: dev
networking:
  apiServerAddress: "0.0.0.0"
  apiServerPort: 6443
nodes:
  - role: control-plane
containerdConfigPatches:
  - |-
    [plugins."io.containerd.grpc.v1.cri".registry.mirrors."gitlab:3050"]
      endpoint = ["http://gitlab:3050"]
```

Correct stale port:

```text
registry mirror = gitlab:3050
not 5050
```

Verify exact containerd config schema for pinned kind version. Newer kind/containerd may prefer `config_path`/`certs.d` style; traditional `containerdConfigPatches` still commonly used. Check current kind docs.

### apiServerAddress and kubeconfig server

kind default API server address often loopback. For VM/host reachability:

```yaml
apiServerAddress: "0.0.0.0"
```

But exported kubeconfig may still contain:

```text
server: https://127.0.0.1:6443
```

For Runner job containers on `devsecops-net`:

```text
gitlab -> host-gateway via extra_hosts
```

You may want:

```text
server: https://gitlab:6443
```

But API server certificate must include `gitlab` SAN. Verify kind cert behavior. Safer lab approach:

```text
server: https://<VM_IP>:6443
```

or ensure hostname SAN is correct.

### Registry mirror vs imagePullSecret

Mirror config:

```text
kind node containerd knows gitlab:3050 = http endpoint
```

Benefit:

```text
Pods can pull gitlab:3050/... without per-pod imagePullSecret.
```

If no mirror:

```text
Need Secret + serviceAccount imagePullSecrets
RBAC may need secrets? avoid
```

So mirror is cleaner for Day 6.

---

## 3.9 Phase 1 → Phase 2 bridge: kubectl push → ArgoCD pull

Phase 1:

```text
GitLab CI job
  -> Vault
  -> kubeconfig
  -> kubectl apply
```

Phase 2 Day 10:

```text
GitLab CI builds image + updates manifest Git repo
ArgoCD in cluster pulls Git
ArgoCD SA applies to cluster
```

What changes:

| Area | Phase 1 | Phase 2 |
|---|---|---|
| Direction | Push | Pull |
| Credential | CI kubeconfig in Vault | ArgoCD cluster SA |
| RBAC subject | `gitlab-deployer` SA | `argocd` SA/controller |
| Vault usage | kubeconfig storage | mostly app runtime secrets |
| GitOps source | CI job temp manifests | Git repo desired state |
| Audit | GitLab job + Vault audit | ArgoCD sync history + Git commits |

RBAC fundamentals carry over:

```text
least privilege verbs
namespace-scoped roles
no secrets get/list unless needed
no escalate/bind/impersonate
```

Phase 1 is stepping stone, not final state.

---

## ✅ Topic 3 — Key Takeaways / Interview Questions

### Key takeaways

1. Kubernetes RBAC allow-only hai; deny rules nahi. Restriction by omission.
2. CI deployer ko `escalate`, `bind`, `impersonate`, wildcard kabhi mat do.
3. Per-cluster `gitlab-deployer` SA + per-namespace RoleBinding clean pattern hai.
4. Secrets get/list CI deployer ko avoid karo unless unavoidable.
5. kubeconfig stored in Vault is still a secret; scope RBAC tightly and rotate.
6. TokenRequest tokens legacy SA Secret tokens se better hain.
7. kind registry mirror port 3050 hai, 5050 nahi.
8. 16GB VM pe 3×3 kind nodes realistic nahi; 1-node dev cluster se start karo.

### Interview questions

**Q1. Role vs ClusterRole?**  
Role namespace-scoped; ClusterRole cluster-scoped or reusable for cluster resources.

**Q2. RoleBinding vs ClusterRoleBinding?**  
RoleBinding namespace mein permissions grant karta hai; ClusterRoleBinding cluster-wide.

**Q3. CI deployer ko kaunse verbs nahi dene chahiye?**  
`escalate`, `bind`, `impersonate`, wildcard `*`, unnecessary delete/deletecollection.

**Q4. kubeconfig leak ka blast radius kya hai?**  
Token/cert ke scope aur RBAC pe depend. Per-cluster scoped kubeconfig + namespace Role = limited. ClusterRoleBinding = dangerous.

**Q5. Legacy SA token vs TokenRequest?**  
Legacy Secret token never expires/no audience. TokenRequest bounded TTL/audience.

---

# 🎯 Top 5 Interview Gotchas for Day 6

## Gotcha 1: GitLab CE can use `id_tokens`, but don’t assume native Vault integration

Wrong:

```text
GitLab has a Vault toggle / secrets:vault works everywhere
```

CE reality:

```text
id_tokens: available
secrets: vault native declarative integration: paid-side / verify
Job must manually call Vault JWT login
```

Interview answer:

> On CE, I use GitLab ID tokens as workload identity and manually exchange them with Vault JWT auth. I do not rely on native secrets:vault integration unless the tier/docs confirm it.

---

## Gotcha 2: HTTP GitLab + Vault JWKS/OIDC discovery is the real trap

Wrong:

```text
oidc_discovery_url = http://gitlab:3000
```

Risk:

```text
Discovery/JWKS fetch may assume TLS or fail validation.
```

Correct lab pattern:

```text
jwt_validation_pubkeys with GitLab public PEM
bound_issuer = exact iss claim
```

Long-term:

```text
Move GitLab to HTTPS with proper CA.
```

---

## Gotcha 3: Vault root token is bootstrap, not daily admin

Wrong:

```text
Keep root token in CI variable
```

Correct:

```text
init -> unseal -> setup -> revoke root token
Use JWT/AppRole/policies for operations
```

---

## Gotcha 4: KV v2 policy paths need `data/` and `metadata/`

Wrong:

```hcl
path "secret/ci/kubeconfig/dev" { capabilities = ["read"] }
```

Correct:

```hcl
path "secret/data/ci/kubeconfig/dev" { capabilities = ["read"] }
path "secret/metadata/ci/kubeconfig/" { capabilities = ["list"] }
```

---

## Gotcha 5: Stored kubeconfig is still a secret — scope RBAC and plan rotation

Wrong:

```text
Vault mein kubeconfig daal diya, problem solved
```

Reality:

```text
kubeconfig contains bearer token/cert.
If leaked, RBAC decides blast radius.
Rotate token.
Never grant secrets/cluster-admin.
Move to pull-based GitOps/short-lived credentials later.
```

---

# 🧪 30–45 Minute Lab Exercise

Goal:

1. Vault dev → server mode.
2. KV v2 + policy + audit.
3. ONE kind dev cluster + RBAC deployer.
4. GitLab CI job JWT → Vault → kubectl dry-run.
5. Deliberate RBAC deny.
6. Audit log verification.

---

## Part A — Vault dev → server (10 min)

### Step 1: Stop dev Vault

```bash
docker compose down vault
```

### Step 2: Add pinned server-mode compose + config

Use:

```yaml
image: hashicorp/vault:2.2.2
```

and `vault.hcl` from Topic 1.

### Step 3: Start and init

```bash
docker compose up -d vault
export VAULT_ADDR=http://localhost:3200

vault status
# expect initialized=false, sealed=true or error until up

vault operator init -key-shares=5 -key-threshold=3
```

Capture:

```text
5 unseal keys
1 initial root token
```

Store securely. Not in Git.

### Step 4: Unseal

```bash
vault operator unseal <key1>
vault operator unseal <key2>
vault operator unseal <key3>
vault status
```

### Step 5: Enable audit

```bash
vault audit enable file file_path=/vault/logs/audit.log
```

### Step 6: KV mount + policy

```bash
vault secrets enable -path=secret kv-v2 || true

vault policy write ci-deploy-dev - <<'EOF'
path "secret/data/ci/kubeconfig/dev" {
  capabilities = ["read"]
}

path "secret/metadata/ci/kubeconfig/" {
  capabilities = ["list"]
}

path "auth/token/lookup-self" {
  capabilities = ["read"]
}

path "auth/token/revoke-self" {
  capabilities = ["update"]
}
EOF
```

### Step 7: Revoke root token

```bash
vault login <root-token>
vault token revoke <root-token>
```

Now you need JWT/AppRole to login.

---

## Part B — kind dev cluster + registry mirror (10 min)

### Step 1: Create kind config

`kind-dev.yaml`:

```yaml
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: dev
networking:
  apiServerAddress: "0.0.0.0"
  apiServerPort: 6443
nodes:
  - role: control-plane
containerdConfigPatches:
  - |-
    [plugins."io.containerd.grpc.v1.cri".registry.mirrors."gitlab:3050"]
      endpoint = ["http://gitlab:3050"]
```

Pin kind CLI:

```text
kind v0.33.0
```

Verify node image/default Kubernetes on kind docs.

### Step 2: Create cluster

```bash
kind create cluster --config kind-dev.yaml
```

### Step 3: Export kubeconfig and fix server

```bash
kind export kubeconfig --name dev
kubectl cluster-info
```

If server is `127.0.0.1`, replace with reachable host IP or `gitlab` if cert SAN allows. Verify.

---

## Part C — RBAC deployer + kubeconfig to Vault (10 min)

### Step 1: Create namespaces and SA

```bash
kubectl create namespace ci
kubectl create namespace dev

kubectl create serviceaccount gitlab-deployer -n ci
```

### Step 2: Apply Role/RoleBinding

`rbac-dev.yaml`:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: gitlab-deployer-dev
  namespace: dev
rules:
  - apiGroups: ["apps"]
    resources: ["deployments", "replicasets"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["services", "configmaps"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: gitlab-deployer-dev-binding
  namespace: dev
subjects:
  - kind: ServiceAccount
    name: gitlab-deployer
    namespace: ci
roleRef:
  kind: Role
  name: gitlab-deployer-dev
  apiGroup: rbac.authorization.k8s.io
```

Apply:

```bash
kubectl apply -f rbac-dev.yaml
```

### Step 3: Create bounded token

```bash
SA_TOKEN=$(kubectl create token gitlab-deployer \
  -n ci \
  --duration=24h \
  --audience=https://kubernetes.default.svc)
```

### Step 4: Build scoped kubeconfig

```bash
kubectl config view --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > ca-dev.crt

SERVER=$(kubectl config view --raw -o jsonpath='{.clusters[0].cluster.server}')

kubectl config set-cluster dev \
  --server="$SERVER" \
  --certificate-authority=ca-dev.crt \
  --embed-certs=true

kubectl config set-credentials gitlab-deployer \
  --token="$SA_TOKEN"

kubectl config set-context dev \
  --cluster=dev \
  --user=gitlab-deployer \
  --namespace=dev

kubectl config use-context dev
kubectl config view --minify > dev-deployer.kubeconfig
chmod 600 dev-deployer.kubeconfig
```

### Step 5: Store in Vault

First login as admin via AppRole/manual token (not root daily). For lab, if root already revoked, create a temporary admin token before revoke or use AppRole bootstrap.

```bash
vault kv put secret/ci/kubeconfig/dev kubeconfig="$(cat dev-deployer.kubeconfig)"
```

Delete local file:

```bash
rm -f dev-deployer.kubeconfig ca-dev.crt
```

---

## Part D — GitLab CI JWT → Vault → kubectl (10 min)

Assumption:

- You have internal toolbox image with Vault CLI + kubectl pinned.
- Vault JWT auth configured with GitLab public key PEM.
- Role `ci-gitlab-dev` bound to project/main/protected.

### Consumer `.gitlab-ci.yml`

```yaml
stages:
  - deploy

deploy-dev-handshake:
  stage: deploy
  tags: [docker, devsecops-net]
  image: gitlab:3050/devsecops-platform/central-ci-templates/ci-toolbox:v1.0.0
  id_tokens:
    VAULT_ID_TOKEN:
      aud: "http://vault:3200"
  variables:
    VAULT_ADDR: "http://vault:3200"
    VAULT_ROLE: "ci-gitlab-dev"
    KUBECONFIG_PATH: "$CI_PROJECT_DIR/.kubeconfig-dev"
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  before_script:
    - set +x
    - umask 077
  script:
    - |
      set -eu

      echo "Logging into Vault using GitLab ID token"
      vault login -method=jwt -role="$VAULT_ROLE" jwt="$VAULT_ID_TOKEN"

      echo "Reading dev kubeconfig from Vault"
      vault kv get -field=kubeconfig secret/ci/kubeconfig/dev > "$KUBECONFIG_PATH"
      chmod 600 "$KUBECONFIG_PATH"

      echo "Positive RBAC check"
      kubectl --kubeconfig "$KUBECONFIG_PATH" -n dev auth can-i create deployments

      echo "Negative RBAC check: secrets should be denied"
      if kubectl --kubeconfig "$KUBECONFIG_PATH" -n dev get secrets >/dev/null 2>&1; then
        echo "ERROR: secrets readable"
        exit 1
      else
        echo "OK: secrets denied"
      fi

      echo "Server-side dry-run apply"
      kubectl --kubeconfig "$KUBECONFIG_PATH" -n dev apply -f k8s/ --dry-run=server

      echo "Cleanup"
      rm -f "$KUBECONFIG_PATH"
      vault token revoke -self || true
  after_script:
    - rm -f "$KUBECONFIG_PATH" || true
  artifacts:
    when: never
```

### Deliberate deny demo

Add a manifest or command that exceeds RBAC:

```bash
kubectl --kubeconfig "$KUBECONFIG_PATH" -n dev create clusterrolebinding hack --clusterrole=cluster-admin --serviceaccount=dev:default
```

Expected:

```text
Forbidden
```

Or negative check:

```bash
kubectl --kubeconfig "$KUBECONFIG_PATH" -n dev get secrets
```

Expected:

```text
Forbidden
```

---

## Part E — Vault audit verification (5 min)

On Vault host/container:

```bash
docker exec vault tail -n 50 /vault/logs/audit.log | jq .
```

Look for:

```text
auth/jwt/login
secret/data/ci/kubeconfig/dev
token accessor
policy ci-deploy-dev
```

Correlate:

```text
GitLab job URL / job_id
Vault audit timestamp
KV read path
```

---

## Lab cleanup

```bash
kind delete cluster --name dev
docker compose down vault
```

Persist:

```text
vault/data
vault/logs
unseal keys
```

---

# 🧠 Day 6 Final Mental Model

```text
Vault server mode =
  sealed by default
  + Shamir custody
  + root token revoke
  + KV v2 versioning
  + path policies
  + audit trail

GitLab CE zero-trust =
  id_tokens job identity
  + Vault JWT auth
  + bound iss/aud/claims
  + short-lived Vault token
  + no static VAULT_TOKEN

Kubernetes Phase 1 =
  per-cluster deployer SA
  + namespace Role/RoleBinding
  + scoped kubeconfig in Vault
  + TokenRequest bounded token
  + no secrets/escalate/bind/impersonate
  + honest rotation plan
```

One-liner to save:

> Day 6 replaces static CI secrets with cryptographic job identity: GitLab mints a short-lived JWT, Vault validates it and issues a scoped token, and Kubernetes RBAC ensures even that token can only touch the namespace and verbs it deserves.
