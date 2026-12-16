# Day 6 Lab — Vault (dev → server) + GitLab JWT/OIDC → K8s RBAC (3 kind clusters)

**Goal:** replace the dev-mode Vault toy with a real server-mode Vault (Shamir seal, KV
v2, audit, policies), wire the intranet GitLab → Vault **zero-trust JWT handshake**
(`id_tokens` + `jwt_validation_pubkeys`), and land least-privilege K8s RBAC for the
`gitlab-deployer` SA on the three kind clusters created fresh here — with the digest
`sha256:fca2ee7c…` untouched for Day-7.

**Audience:** run on the lab host. **Every command below is executed by you; paste
outputs back per Part** — the run stops at each gate until verification passes.
**Not from this workspace.**

**Hard prerequisites (all ✅ as of Day-5 close, 2026-12-15):** Day-5 closed (templates v1.3.0,
trivy consumer hard gate green on pipeline #56, kubescape 95.00% no exceptions, DAY5-LAB-002
accepted → Day-9). Registry live at `:3050` (intranet host registry). Runner: Docker executor,
`network_mode = devsecops-net`, **untagged**. Compose stack up on the 3000-range ports (GitLab `:3000`,
SonarQube `:3100`, Vault `:3200`).

**Standing constraints honored here:** no static Vault token in GitLab CI variables; runner is
untagged (NO `tags:` anywhere); no deploy/roll happens in Day-6 (Day-7); nothing gets deleted
silently (Vault re-init is gated in Part 0); Vault token/kubeconfig never committed, never in
CI artifacts/logs; `seccompProfile` untouched (DAY5-LAB-002 stays open by decision).

## Verified pins (live checks 2026-12-15/16, Asia/Calcutta)

| Item | Value | Proof |
|---|---|---|
| Vault image | `hashicorp/vault:2.2.2` (latest/2.2 = 2.2.2, built 2026-11-12) | Docker Hub API 200 |
| – fallback | mirror into `<HOST_IP>:3050/hashicorp/vault:2.2.2` if runner Hub pull fails | one-liners in D/4 note below |
| kind node image | `kindest/node:v1.31.4` | Docker Hub 200 (Day-7 errata) |
| kind CLI | `v0.33.0` (runner host has it — verify in Part 0) | released |
| kubectl-in-CI (if needed later) | `alpine/k8s:1.31.4` (bitnami dead) | 404 verified 2026-12-15 |
| Vault from CI job (container DNS) | **`http://vault:8200`** — Compose publishes 3200→8200; container-to-container traffic uses the container port (8200), NOT the published 3200 | compose + runner config.toml (proven pattern: `sonarqube:9000`) |
| Vault from host (host shell) | `localhost:3200` (published) | compose |
| GitLab | v19.6.3 CE (`external_url` = `http://gitlab:3000` — confirm in `lab/config/gitlab.rb`) | ENVIRONMENT.md |
| Registry mirror from kind nodes | `<HOST_IP>:3050` plain HTTP via containerd patch | local-registry pattern (docs) |
| NodePorts (D9) | dev **31081** / stage **31082** / prod **31083** | today's decisions log |
| API ports | dev **6443** / stage **6444** / prod **6445** | decisions log |
| Handoff digest | `sha256:fca2ee7cdd962bd2f55957abe979f86d440e27b39dd9ce284d0463ce98c37447` (Day-7 input — do NOT rebuild) | Day-5 close-out |

`<HOST_IP>` = the lab host's primary IPv4 (`hostname -I | awk '{print $1}'`). Never hard-code
the hostname – note: no lab docs in this folder should assume one.

---

## Part 0 — Probes (READ-ONLY, ~10 min) ← YOU RUN

Nothing below mutates state. Paste outputs; gates decide whether re-init is safe.

```bash
# 0.1  Vault currently: dev mode, pinned? (expect :latest + server -dev)
docker inspect vault --format '{{.Config.Image}} | {{json .Config.Cmd}} | sealed={{.State.Health.Status}}' 2>/dev/null || docker ps --filter name=vault

# 0.2  Inventory of dev-mode data (the re-init destroys this; expect near-empty)
docker exec -e VAULT_TOKEN=dev-root-token vault vault secrets list
docker exec -e VAULT_TOKEN=dev-root-token vault vault kv list secret/ 2>&1 | tail -5 || true
# GATE: if anything meaningful exists → STOP, tell me; do not wipe.

# 0.3  Ports free?
for p in 6443 6444 6445 31081 31082 31083; do printf ":%s " "$p"; (ss -lnt | grep -q ":$p " && echo BUSY || echo free); done

# 0.4  kind + kubectl + compose on host
kind version; kubectl version --client=true | head -2; docker compose version | head -1

# 0.5  Existing clusters (expect: none named dev/stage/prod; a stale "devsecops" from Day 1 may exist — report it, don't delete yet)
kind get clusters 2>/dev/null

# 0.6  Compose vault env (confirm dev-root-token + :latest) & GitLab external_url
grep -n -E "vault|image:" lab/docker-compose.yml | grep -iE "vault|latest"
grep -n "external_url\|registry_external_url" lab/config/gitlab.rb

# 0.7  Registry reachable from host (expect 200 or 401 — either is GOOD)
curl -s -o /dev/null -w "registry :3050 → %{http_code}\n" http://localhost:3050/v2/

# 0.8  GitLab public-key discovery (unauthenticated, read-only)
curl -s http://gitlab:3000/.well-known/openid-configuration | head -c 1200; echo
curl -s http://gitlab:3000/oauth/discovery/keys | head -c 1200; echo
curl -s -o /dev/null -w "/-/jwks → %{http_code}\n" http://gitlab:3000/-/jwks
```

**Decision gates:**
- 0.2 shows anything real → stop; re-init needs your explicit ok after review.
- 0.3 any BUSY → free it or remap; report.
- 0.7 not 200/401 → registry story broken; fix before kind (mirror depends on it).
- 0.8 if openid-configuration or discovery keys returns JSON with `issuer` and a `keys` array → PEM path ready (Part D works offline via `lab/day-6/jwk2pem.py`). If both 404/error → paste; fallback is rails-console export (we'll adapt live).

**Do not proceed past this gate without pasting 0.1–0.8.**

---

## Part A — Vault dev → server mode (destructive re-init; gated)

**A1. Backup compose, swap the vault service block** (one-time edit in `lab/docker-compose.yml`).
Replace the whole current `vault:` service (image/command/env/ports/no volumes) with:

```yaml
  vault:
    image: hashicorp/vault:2.2.2     # D10 (2026-12-15/16) — Hub-pinned; never :latest again
    container_name: vault
    restart: unless-stopped
    cap_add:
      - IPC_LOCK                      # present today; enables mlock (no disable_mlock)
    volumes:
      - ./vault/config:/vault/config:ro
      - ./vault/data:/vault/data
      - ./vault/logs:/vault/logs
    ports:
      - "0.0.0.0:3200:8200"           # Vault UI/API → http://<host>:3200 (UNCHANGED externally)
    networks:
      - devsecops-net
```

**A2. Create host dirs + ownership (Vault uid 100):**

```bash
cd ~/DevSecOps-in-10days-GitLab   # or wherever the compose file lives on the host
mkdir -p vault/config vault/data vault/logs
sudo chown -R 100:100 vault/data vault/logs   # config stays root-owned, read-only mount
# vault/ dir may hold data after init — it is .gitignore'd (see repo root .gitignore); NEVER commit it
git status --porcelain | grep -E '^\?\? vault' && echo '"vault/" NOT ignored — fix .gitignore first' || echo 'vault/ ignored OK'
```

**A3. `vault/config/vault.hcl`** (single node, raft, TLS off — lab boundary only; second trust boundary ⇒ TLS mandatory):

```hcl
storage "raft" {
  path    = "/vault/data"
  node_id = "vault1"
}

listener "tcp" {
  address     = "0.0.0.0:8200"
  tls_disable = true    # documented lab compromise — intranet, single trusted VM
}

api_addr     = "http://vault:8200"
cluster_addr = "http://vault:8201"
ui           = true
# NO disable_mlock — IPC_LOCK cap is granted. If container fails on mlock SYSCALL,
# add `disable_mlock = true` HERE (documented compromise, note it in evidence).
```

**A4. Recreate + init (THE destructive step — Part 0 gate must be green):**

```bash
docker compose pull vault
docker compose up -d vault
sleep 3
docker exec vault vault status          # expect: sealed=true, Initialized=false

docker exec vault vault operator init -key-shares=5 -key-threshold=3 > ~/vault-init.txt
chmod 600 ~/vault-init.txt
# ^ contains 5 unseal keys + initial root token. NEVER commit. NEVER print.
```

**A5. Unseal (Shamir ceremony):**

```bash
docker exec -it vault vault operator unseal   # key 1
docker exec -it vault vault operator unseal   # key 2
docker exec -it vault vault operator unseal   # key 3
docker exec vault vault status
# GATE: Initialized=true, Sealed=false, Version 2.2.2
```

**A6. Bootstrap — audit, KV, policies. Initial root token used ONCE, then revoked.**

```bash
ROOT=$(grep 'Initial Root Token' ~/vault-init.txt | awk '{print $NF}')
docker exec -e VAULT_TOKEN="$ROOT" vault vault audit enable file file_path=/vault/logs/audit.log
docker exec -e VAULT_TOKEN="$ROOT" vault vault secrets enable -path=secret kv-v2 2>&1 | grep -v "already" || true

for env in dev stage prod; do
  docker exec -i -e VAULT_TOKEN="$ROOT" vault vault policy write ci-deploy-$env - <<EOF
path "secret/data/ci/kubeconfig/$env" { capabilities = ["read"] }
path "secret/metadata/ci/kubeconfig/" { capabilities = ["list"] }
path "auth/token/lookup-self"          { capabilities = ["read"] }
path "auth/token/revoke-self"          { capabilities = ["update"] }
EOF
done
docker exec -e VAULT_TOKEN="$ROOT" vault vault policy list    # expect: ci-deploy-dev/stage/prod + default
```

Notes: root token stays in `~/vault-init.txt` until **Part F** (KV writes need it); it is the
only place, cleaned then. Audit log = your 3 a.m. evidence; file device is fine single-node,
not tamper-proof, plan rotation later.

---

## Part B — kind clusters ×3 (~10–15 min)

```bash
cd <workspace>/lab/scripts
bash setup-kind-3.sh        # idempotent; skips existing dev/stage/prod
```
Expected:
```
==> clusters:
dev / stage / prod
nodes: [dev] dev-control-plane Ready ... (stage/prod likewise)
```
Then:

```bash
kubectl  --context kind-dev   get nodes
kubectl  --context kind-dev   get ns     # expect ci dev stage prod security argocd
kubectl  --context kind-stage get no
kubectl  --context kind-prod  get no
```
**Gates:** all Ready; contexts default to nothing (always pass `--context`); NodePorts
31081/31082/31083 bound on the host (`ss -lnt`); API ports 6443/6444/6445 answer
(`kubectl --context kind-dev cluster-info | head -1`).

> Do NOT delete an existing stale `devsecops` cluster yet — report it; recreation happens only
> with your go (nothing in Days 1–5 uses it; Day-1 namespaces only).

---

## Part C — Deployer RBAC + kubeconfig → Vault (per cluster, ~15 min)

Repeat for each env (`dev` | `stage` | `prod`), commands shown for **dev** with `$ENV`
loop-friendly hints:

```bash
for ENV in dev stage prod; do
  kubectl --context kind-$ENV create namespace ci  --dry-run=client -o yaml | kubectl --context kind-$ENV apply -f -
  kubectl --context kind-$ENV create namespace $ENV --dry-run=client -o yaml | kubectl --context kind-$ENV apply -f -
  kubectl --context kind-$ENV -n ci create serviceaccount gitlab-deployer \
    --dry-run=client -o yaml | kubectl --context kind-$ENV apply -f -
done
```

`rbac-$ENV.yaml` (example dev; stage/prod identically with names swapped):

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: { name: gitlab-deployer-dev, namespace: dev }
rules:
  - apiGroups: ["apps"]
    resources: ["deployments", "replicasets"]
    verbs: ["get","list","watch","create","update","patch"]
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get","list","watch"]
  - apiGroups: [""]
    resources: ["services","configmaps"]
    verbs: ["get","list","watch","create","update","patch"]
  # NO secrets get/list/watch. NO delete. NO escalate/bind/impersonate. NO *.
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: { name: gitlab-deployer-dev-binding, namespace: dev }
subjects:
  - { kind: ServiceAccount, name: gitlab-deployer, namespace: ci }
roleRef:
  { kind: Role, name: gitlab-deployer-dev, apiGroup: rbac.authorization.k8s.io }
```

```bash
kubectl --context kind-dev   apply -f rbac-dev.yaml
kubectl --context kind-stage apply -f rbac-stage.yaml
kubectl --context kind-prod  apply -f rbac-prod.yaml
```

**Bounded TokenRequest token + scoped kubeconfig → Vault KV** (token TTL 24h; rotate before expiry):

```bash
ROOT=$(grep 'Initial Root Token' ~/vault-init.txt | awk '{print $NF}')
for ENV in dev stage prod; do
  TOKEN=$(kubectl --context kind-$ENV create token gitlab-deployer -n ci --duration=24h)
  CA=$(kubectl --context kind-$ENV config view --raw -o jsonpath='{.clusters[0].cluster.certificate-authority-data}')
  EP=$(kubectl --context kind-$ENV config view --raw -o jsonpath='{.clusters[0].cluster.server}')
  # server URL from kind = https://127.0.0.1:<port> — replace with https://<HOST_IP>:<port>
  EP=$(echo "$EP" | sed -E "s|127\.0\.0\.1|<HOST_IP>|")
  cat > /tmp/kc-$ENV.yaml <<EOF2
apiVersion: v1
kind: Config
clusters: [{ name: $ENV, cluster: { server: "$EP", certificate-authority-data: "$CA" } }]
users:    [{ name: gitlab-deployer, user: { token: "$TOKEN" } }]
contexts: [{ name: $ENV, context: { cluster: $ENV, user: gitlab-deployer, namespace: $ENV } }]
current-context: $ENV
EOF2
  chmod 600 /tmp/kc-$ENV.yaml
  docker cp /tmp/kc-$ENV.yaml vault:/tmp/kc.yaml
  docker exec -e VAULT_TOKEN="$ROOT" vault sh -c 'vault kv put secret/ci/kubeconfig/'$ENV' kubeconfig=@/tmp/kc.yaml'
  docker exec vault rm -f /tmp/kc.yaml
  rm -f /tmp/kc-$ENV.yaml
  echo "stored secret/ci/kubeconfig/$ENV ($(docker exec -e VAULT_TOKEN="$ROOT" vault vault kv get -field=kubeconfig secret/ci/kubeconfig/$ENV | wc -c) bytes)"
done
```

**Verify RBAC from admin shell (impersonation):**

```bash
kubectl --context kind-dev auth can-i create deployments --as=system:serviceaccount:ci:gitlab-deployer -n dev   # expect: yes
kubectl --context kind-dev auth can-i get secrets       --as=system:serviceaccount:ci:gitlab-deployer -n dev   # expect: no
kubectl --context kind-dev auth can-i create clusterrolebindings --as=system:serviceaccount:ci:gitlab-deployer  # expect: no
```

Repeat deny checks on stage/prod (spot-check at least one).

**Gates:** all 3 tokens bounded TTL (check `kubectl create token` output nowhere printed),
kubeconfigs in Vault only, host copies deleted, negative can-i = `no` everywhere tested.
---

## Part D — GitLab → Vault JWT handshake (the Day-6 crux)

> DNS reality (verified against `lab/README.md` + `config/runner/config.toml` + sonar template):
> job containers resolve **`gitlab` → host-gateway** (extra_hosts wins), **`sonarqube`/`vault` → Docker DNS**.
> Therefore from jobs: GitLab at `gitlab:3000`/`gitlab:3050`, Vault at **`vault:8200`** (published `3200` is host-only).
> Host-side commands keep using `localhost:3200`. The `aud` value is a constant — it only needs to match the role's `bound_audiences`, so `http://vault:8200` it is.

D1. **Build GitLab's public key PEM** (intranet GitLab is HTTP ⇒ free TLS/JWKS discovery off
the table; we validate locally against the PEM — `jwt_validation_pubkeys`, not runtime JWKS):

```bash
# from Part 0.8: grab discovery keys (any ONE working endpoint is enough; keys array JSON)
curl -s http://gitlab:3000/oauth/discovery/keys > /tmp/gitlab-jwks.json || true
curl -s http://gitlab:3000/.well-known/openid-configuration > /tmp/gitlab-discovery.json || true
```

Extract the RS256 signing key (`"kty":"RSA","use":"sig"`, alg RS256) from the keys array —
it must carry `n` and `e`. If 0.8 only gave `openid-configuration`, take its `jwks_uri` field
and curl that instead. Then:

```bash
# jwk file: {"kty":"RSA","use":"sig","alg":"RS256","n":"...","e":"..."}
python3 lab/day-6/jwk2pem.py /tmp/gitlab-signing-key.jwk ./vault/config/gitlab-public.pem
openssl x509 -pubkey -noout < /dev/zero 2>/dev/null || true   # PEM format sanity handled by converter
head -1 ./vault/config/gitlab-public.pem                        # expect -----BEGIN PUBLIC KEY-----
```

(`jwk2pem.py` is committed with this lab — stdlib-only; **verified byte-identical to
`openssl rsa -pubout`** on a 2048-bit test key on 2026-12-16. If the JWK is an RSA modulus
padding (`n` starts with 00…, 257 bytes), trim leading zero before use — converter handles it
as-is because it re-derives `to_bytes`.)

If both endpoints 404 (older/never-enabled discovery): paste openid-configuration / discovery
results — plan-B is `docker exec gitlab gitlab-rails runner` key dump (we adapt live, no guessing).

D2. **Enable + configure JWT auth** (root token still valid at this point):

```bash
ROOT=$(grep 'Initial Root Token' ~/vault-init.txt | awk '{print $NF}')
docker exec -e VAULT_TOKEN="$ROOT" vault vault auth enable jwt || true

ISSUER=$(grep -m1 "external_url" lab/config/gitlab.rb | sed -E "s/.*'([^']+)'.*/\1/")
echo "issuer = $ISSUER"     # expect http://gitlab:3000
docker exec -e VAULT_TOKEN="$ROOT" vault vault write auth/jwt/config \
  bound_issuer="$ISSUER" \
  jwt_validation_pubkeys=@/vault/config/gitlab-public.pem
```

D3. **Bring-up role (temporary, broad audience binding, 15 min total lifetime):**

```bash
PROJECT_PATH=DevSecOps-Platform/project-alpha/python-order-service
docker exec -e VAULT_TOKEN="$ROOT" vault vault write auth/jwt/role/ci-gitlab-dev-broad \
  role_type=jwt user_claim=sub \
  bound_audiences="http://vault:8200" \
  bound_claims_type=glob \
  bound_subject="project_path:*" \
  token_policies=ci-deploy-dev ttl=15m
```

D4. **Learn the real `sub` claim WITHOUT logging the credential:** temporary debug job in the
consumer repo (metadata-only artifact, expires 1 hour, **explicitly temporary** — remove in D6):

```yaml
# append to python-order-service .gitlab-ci.yml — TEMPORARY, remove after Part D
debug-jwt-claims:
  stage: test
  image: mirror.gcr.io/library/python:3.12-slim
  id_tokens:
    VAULT_ID_TOKEN:
      aud: "http://vault:8200"
  script:
    - python3 - <<'EOF'
import base64, json, os
p = os.environ["VAULT_ID_TOKEN"].split(".")[1]
p += "=" * (-len(p) % 4)
print(json.dumps(json.loads(base64.urlsafe_b64decode(p)), indent=2))
EOF
  artifacts: { paths: [], when: always, expire_in: 1 hour }
```

Printing claims to the job log is fine here (metadata only: project path, ref, aud, iss — no
signature, no token). Simplest correct approach: print to log, read pipeline log, **then delete
the job**. Set `image: mirror.gcr.io/library/python:3.12-slim` explicitly (allowed egress, known-good).

Note expected `sub` (GitLab 19): `project_path:DevSecOps-Platform/project-alpha/python-order-service:ref_type:branch:ref:main`
and claims `ref: main`, `ref_type: branch`, `ref_protected: false|true` — **verify, don't assume**.

D5. **Strict role, drop the broad one:**

```bash
SUB='<paste exact sub from D4>'
docker exec -e VAULT_TOKEN="$ROOT" vault vault write auth/jwt/role/ci-gitlab-dev \
  role_type=jwt user_claim=sub \
  bound_audiences="http://vault:8200" \
  bound_subject="$SUB" \
  bound_claims='{"ref":"main","ref_type":"branch"}' \
  token_policies=ci-deploy-dev ttl=15m
docker exec -e VAULT_TOKEN="$ROOT" vault vault delete auth/jwt/role/ci-gitlab-dev-broad
```

Optional strictness: add `"ref_protected":"true"` to bound_claims ONLY after you protect `main`
in the project (Settings → Repository → Protected branches). Until then leave it out —
otherwise the handshake reds forever (this is the classic ref_protected footgun).

D6. **The handshake job (final state of the consumer `.gitlab-ci.yml` — append):**

```yaml
stages:
  - build
  - test
  - deploy        # Day 6 lane; Day-7 reuses it for rollout jobs

deploy-dev-handshake:
  stage: deploy
  image: hashicorp/vault:2.2.2     # vault CLI only. No tags: — runner is untagged.
  id_tokens:
    VAULT_ID_TOKEN:
      aud: "http://vault:8200"
  variables:
    VAULT_ADDR: "http://vault:8200"
    VAULT_ROLE: "ci-gitlab-dev"
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
  before_script:
    - set +x
    - umask 077
  script:
    - |
      set -eu
      VAULT_TOKEN=$(vault write -field=token auth/jwt/login role="$VAULT_ROLE" jwt="$VAULT_ID_TOKEN")
      export VAULT_TOKEN
      vault kv get -field=kubeconfig secret/ci/kubeconfig/dev > "$CI_JOB_DIR/kubeconfig"
      test -s "$CI_JOB_DIR/kubeconfig"
      echo "kubeconfig OK ($(wc -c < "$CI_JOB_DIR/kubeconfig") bytes; contents never printed)"
      # sanity: the file must parse as YAML kubeconfig
      grep -q "apiVersion: v1" "$CI_JOB_DIR/kubeconfig"
      rm -f "$CI_JOB_DIR/kubeconfig"
      vault token revoke -self || true
  artifacts:
    when: never
```

Remove the temporary `debug-jwt-claims` from D4 in the same commit.

Runner image-pull fallback (if `hashicorp/vault:2.2.2` can't be pulled by the runner):

```bash
docker pull hashicorp/vault:2.2.2
docker tag  hashicorp/vault:2.2.2 "<HOST_IP>:3050/hashicorp/vault:2.2.2"
docker push "<HOST_IP>:3050/hashicorp/vault:2.2.2"
# then set image: <HOST_IP>:3050/hashicorp/vault:2.2.2
```

Commit + push the consumer change on **main** → pipeline runs with the handshake job in the new `deploy` lane.
**GATE:** `deploy-dev-handshake` job green; log shows kubeconfig byte count only.

D7. **Audit correlation (on host):**

```bash
docker exec vault sh -c 'tail -n 400 /vault/logs/audit.log | grep -E "auth/jwt/login|secret/data/ci/kubeconfig/dev" | tail -20'
```
Expect `auth.type=jwt`, `path=auth/jwt/login`, `policy_results.granting[0].capabilities` and a
separate line `path=secret/data/ci/kubeconfig/dev` with `operation=read`. Timestamp + pipeline ID
(from the job log / URL) correlate the 360° evidence chain. If the log is empty/absent → fix
mkdir/permissions (A2/A3) before calling Day-6 done.

---

## Part E — Break-It (learn the failure modes on purpose)

E1. **Audience mismatch:** temporarily change job `id_tokens.VAULT_ID_TOKEN.aud` to
`http://vault:9999` → pipeline red, error `invalid audience (aud) claim` → revert.
(delete branch/MR flow or direct main revert per your git discipline; RED proof screenshot for evidence.)

E2. **Deployer RBAC deny (host-side, admin kubeconfig):**

```bash
kubectl --context kind-dev auth can-i get secrets -n dev --as=system:serviceaccount:ci:gitlab-deployer   # no
kubectl --context kind-dev get pods -n dev --as=system:serviceaccount:ci:gitlab-deployer                    # yes
kubectl --context kind-dev delete deploy nonexistent --context kind-dev --as=system:serviceaccount:ci:gitlab-deployer -n dev  # forbidden/no
```

E3. **Cross-env policy deny (via CI):** in the handshake job, temporarily read
`secret/ci/kubeconfig/prod` → `permission denied` (policy ci-deploy-dev has no prod path) →
revert. (This is the Ce-honest proof that per-env kubeconfigs are isolated.)

E4. **Sealed-Vault drill (optional but cheap):** `docker restart vault` → next login fails with
`Vault is sealed` → unseal ×3 → retry green. 30 seconds, teaches the 3 a.m. runbook by muscle.

---

## Part F — Evidence + close-out

**Capture into this file (final state), verbatim:**
- `vault status` output (Version 2.2.2, Initialized true, Sealed false)
- `docker exec vault vault policy list` output
- 3 × kubeconfig byte counts + `secret/ci/kubeconfig/{dev,stage,prod}` kv list
- `kubectl auth can-i` table (deployments yes / secrets no ×3 clusters)
- Green pipeline # for `deploy-dev-handshake` + audit-log excerpt lines
- Root token revoked? YES/no: `docker exec -e VAULT_TOKEN=$ROOT vault vault token revoke $ROOT && rm -f ~/vault-init.txt`
  (after revoke, Part C/D KV operations will 403 — all Vault work must finish BEFORE revoke.
  Day-7+ admin uses unseal keys + re-created temporary admin token when needed.)

**Close-out checklist:**
- [ ] Part 0 pasted, gates green (0.2 documented empty)
- [ ] Vault server-mode single node, raft, audit file device enabled, unseal runbook tested (E4-ish)
- [ ] Compose pinned `hashicorp/vault:2.2.2`; dev-root-token GONE from repo/compose; `./vault/{data,logs}` in place
- [ ] kind clusters dev/stage/prod Ready on 6443/6444/6445; NodePorts 31081/31082/31083; contexts `kind-dev|stage|prod`
- [ ] RBAC least-privilege verified (can-i matrix pasted); no secrets verb granted
- [ ] Kubeconfigs in Vault KV only; host scratch deleted (`/tmp/kc-*.yaml`, `kc.yaml`)
- [ ] GitLab JWT auth bound issuer/aud/subject(+ref/ref_type); broad role deleted; root token revoked
- [ ] Handshake pipeline green; audit shows jwt login + kv read; debug job removed
- [ ] Break-It E1–E3 observed (E4 optional)
- [ ] README: Day-6 Lab ✅; digest unchanged; date bumped

**Known loose ends deferred deliberately:** TLS for Vault (second trust boundary ⇒ mandatory);
24 h TokenRequest kubeconfig rotation automation (manual rotate before expiry — put a calendar
task); app-runtime `app-runtime-dev` Vault policy (Day-9); argocd trust/RBAC mapping (Day-10);
registry-mirrords on stage/prod app deploys (Day-7 will reuse the same kind config pattern).

*Last updated: 2026-12-16 · authored 2026-12-16 · execute on the lab host, paste per part.*
