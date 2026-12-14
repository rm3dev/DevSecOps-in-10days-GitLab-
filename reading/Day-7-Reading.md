# 🎧 DevSecOps Deep-Dive Study Guide — DAY 7
### Build Once, Promote Anywhere — Digest-Pinned Promotion Across Dev → Stage → Prod on GitLab CE

Bhai, Day 7 ka focus hai: **Build Once, Promote Anywhere ko real multi-environment pipeline mein utarna** — same image digest dev → stage → prod, GitLab CE ki reality ke saath, HTTP registry ke saath, Vault handshake ke saath, aur 3 kind clusters ke saath.

Day 1–6 repeat nahi kar raha. Bas jahan connection banta hai, wahan reference dunga.

---

# ⚠️ Day-7 Pre-flight: Errata, Prerequisites, aur Reality Checks

## 1. Day-6 Lab Dependency

Agar tumne Day-6 lab actually execute nahi kiya — Vault server mode, JWT auth, kind cluster, RBAC, kubeconfig Vault KV — toh yeh guide **design reference** ki tarah valid hai, lekin lab section execute karne se pehle ye prerequisites complete karne padenge:

```text
Prerequisite A: Vault server mode + KV v2 + policies + audit device
Prerequisite B: GitLab id_tokens → Vault JWT auth handshake working
Prerequisite C: At least ONE kind cluster + gitlab-deployer SA + Role/RoleBinding
Prerequisite D: Per-env kubeconfig stored in Vault KV:
                secret/data/ci/kubeconfig/dev
                secret/data/ci/kubeconfig/stage
                secret/data/ci/kubeconfig/prod
```

Agar Day-6 lab ho chuka hai, toh Day-7 seedha promotion DAG + 3-cluster deploy pe jaata hai.

---

## 2. Resource Budget Errata: stale "16GB VM" mat maano

Purane guides mein jo **16GB VM** budget tha, woh ab stale hai.

Tumhari current reality:

```text
Server: 62 GB RAM / 16 cores
Workloads:
  GitLab CE Omnibus 19.x
  SonarQube CE + PostgreSQL
  Vault server mode
  GitLab Runner
  3 kind clusters, 1 control-plane node each
```

Honest resource math:

| Component | Approx budget | Notes |
|---|---:|---|
| GitLab CE | 6–10 GB | Omnibus + Sidekiq + Gitaly + Registry |
| SonarQube + PostgreSQL | 3–5 GB | Heaps capped, analysis queue sensitive |
| Vault | 0.5–1 GB | Single-node raft, audit file |
| Runner | 1–2 GB | Depends concurrent jobs |
| kind dev cluster | 1.5–2.5 GB | 1 control-plane node |
| kind stage cluster | 1.5–2.5 GB | 1 control-plane node |
| kind prod cluster | 1.5–2.5 GB | 1 control-plane node |
| OS/Docker/headroom | 4–8 GB | Important |

Conclusion:

> 3 kind clusters, 1 control-plane node each, 62GB/16-core server pe coexist kar sakte hain.
> Stale "16GB VM pe 3×3 nodes" wali baat errata hai.
> Lab mein 1 control-plane node per cluster sufficient hai. Worker nodes sirf tab agar real workload demanding ho.

---

## 3. kind / kindest / tool version pins

Guardrail ke hisaab se:

| Tool | Pin / rule |
|---|---|
| kind node image | `kindest/node:v1.31.4` — verified exists |
| kind CLI | Pin to a verified stable release, e.g. `v0.33.0`; **verify current stable on kind docs** |
| kubectl image | `alpine/k8s:1.31.4` — verify tag exists on Docker Hub |
| Vault CLI/image | `hashicorp/vault:2.2.2` |
| curl image | `curlimages/curl:8.24.0` or verified current; never `:latest` |
| crane | Pin to verified release, e.g. `gcr.io/go-containerregistry/crane:v0.22.1` (**verified exists** — tag list checked 2026-12-14; `v0.20.2`/`v0.20.6` do **not** exist, 404; `v0.20.3` is the closest v0.20.x); **verify exact insecure/plain-HTTP flags on docs for the pinned version** |
| skopeo | Pin to verified release; **verify exact plain-HTTP/creds flags on docs** |
| jq/envsubst | Pin inside internal toolbox image; verify package versions |

Production pattern:

> Ek internal pinned `ci-toolbox` image rakho jisme `kubectl`, `vault`, `crane`/`skopeo`, `jq`, `curl`, `envsubst` sab fixed versions mein hon.
> Example: `gitlab:3050/DevSecOps-Platform/central-ci-templates/ci-toolbox:v1.3.0`.

---

## 4. Vault audience errata: HTTP vs HTTPS ko mix mat karo

Day-6 lab examples mein Vault HTTP pe chal raha tha:

```text
VAULT_ADDR=http://vault:3200
aud=http://vault:3200
```

Tumhari Day-7 final decision kehta hai:

```text
id_tokens:
  aud: https://vault.internal
```

Ye ek **migration boundary** hai. Rule:

```text
GitLab job ka id_tokens.aud,
Vault JWT role ka bound_audiences,
aur job ka VAULT_ADDR
— teeno exact match karne chahiye.
```

Agar abhi bhi Vault HTTP pe hai, toh ya toh:

```text
aud = http://vault:3200
VAULT_ADDR = http://vault:3200
```

use karo, ya Vault ko HTTPS/internal TLS pe migrate karo.

**Don't mix** `https://vault.internal` audience ke saath `http://vault:3200` API endpoint unless tumne verify kiya ho ki Vault role aur client config consistent hain.

---

## 5. kind API server HTTPS hai, registry HTTP hai — conflate mat karo

| Endpoint | Protocol | Reason |
|---|---|---|
| `gitlab:3050` registry | HTTP | Intranet lab, plain-HTTP registry |
| kind API server | HTTPS with self-signed CA | Kubernetes API server default TLS |
| Vault | HTTP lab or HTTPS internal | Day-6/7 decision dependent |
| GitLab web | HTTP intranet, port 3000 | Your stack |

Important:

> kind kubeconfig must embed the API server CA using `--embed-certs`.
> HTTP registry ka kind API se koi relation nahi hai.

---

## 6. setup-kind.sh errata #1

Purana/stale setup script agar ye karta hai:

```text
registry mirror port 5050
apiServerAddress default loopback
multiple worker nodes unnecessarily
no containerd HTTP mirror for gitlab:3050
kubeconfig server 127.0.0.1 without host-reachability fix
```

to wo galat hai.

Correct Day-7 shape:

```text
3 clusters: dev/stage/prod
API ports: 6443/6444/6445
apiServerAddress: 0.0.0.0
1 control-plane node each
kindest/node:v1.31.4
containerd mirror: gitlab:3050 → http://<host-ip>:3050
kubeconfig server: reachable host IP or hostname with correct cert SAN
CA embedded in kubeconfig
```

---

# 📘 TOPIC 1 — Promotion Model & Registry Mechanics: Build Once, Promote Anywhere

## 1.1 Digest vs tag — formally

Ye Day-7 ka core invariant hai:

```text
Tag = mutable pointer
Digest = immutable content hash
```

Example:

```text
Tag:
  gitlab:3050/devsecops-platform/project-alpha/python-order-service:sha-abc123

Digest:
  gitlab:3050/devsecops-platform/project-alpha/python-order-service@sha256:abcdef...
```

| Property | Tag | Digest |
|---|---|---|
| Mutability | Mutable | Immutable |
| Can be moved? | Yes | No |
| Content-addressed? | No | Yes |
| Safe for prod promotion? | Only as convenience label | ✅ Yes |
| Registry cleanup risk | Tag can disappear | Digest can be GC'd if unreferenced |
| Build Once proof | Weak | Strong |

Cardinal rule:

> Stage/prod manifests must accept **digest**.
> Tag sirf human convenience ke liye ho sakta hai, promotion source of truth nahi.

---

## 1.2 CI handoff: `KANIKO_DIGEST` via dotenv artifact

Day-5 Kaniko build ne digest capture kiya. Day-7 ko us digest ko downstream jobs tak reliably pahunchana hai.

Mechanism:

```text
kaniko_build
   │
   ├── pushes image
   ├── writes digest to file
   └── uploads dotenv artifact
          │
          ▼
deploy_dev / trivy_image / deploy_stage / deploy_prod
   │
   └── receives KANIKO_DIGEST as env var
```

Build job example:

```yaml
kaniko_build:
  stage: build
  needs:
    - job: gitleaks_gate
      artifacts: false
  image: gcr.io/kaniko-project/executor:v1.23.2  # verify pinned Day-5 version
  variables:
    APP_IMAGE_NAME: python-order-service
  script:
    - |
      set -eu

      DEST="${CI_REGISTRY_IMAGE}/${APP_IMAGE_NAME}:${CI_COMMIT_SHORT_SHA}"

      /kaniko/executor \
        --context "${CI_PROJECT_DIR}" \
        --dockerfile "${CI_PROJECT_DIR}/Dockerfile" \
        --destination "${DEST}" \
        --cache=true \
        --cache-repo "${CI_REGISTRY_IMAGE}/kaniko-cache" \
        --digest-file /kaniko/digest.txt \
        --insecure  # verify exact Kaniko flag for pinned version

  after_script:
    - |
      set -eu

      DIGEST="$(cat /kaniko/digest.txt)"

      # Normalize: verify digest file format on Kaniko docs
      case "${DIGEST}" in
        sha256:*) ;;
        *) DIGEST="sha256:${DIGEST}" ;;
      esac

      echo "KANIKO_DIGEST=${DIGEST}" > image-digest.env
      echo "Built digest: ${DIGEST}"

  artifacts:
    reports:
      dotenv: image-digest.env
    expire_in: 30 days
```

Downstream jobs ko `KANIKO_DIGEST` environment variable milta hai.

Important:

> Digest job log mein print karo. Digest secret nahi hai.
> Ye auditability ke liye zaroori hai: "kaunsa digest dev/stage/prod gaya?"

---

## 1.3 Build-Once invariants aur reproducibility drift

Ideal Build Once:

```text
Same commit SHA
+ same base image digest
+ same lockfile / dependency set
+ same Dockerfile
+ same build args
= same image digest
```

Reality:

```text
Same inputs often produce same digest,
but not always.
```

Drift causes:

| Cause | Effect |
|---|---|
| Timestamps in build | Different layer content |
| Unpinned `apt-get update/install` | Different package versions |
| Random file ordering | Different tar metadata |
| Toolchain non-determinism | Different binary bytes |
| Base image tag moved | Different base digest |
| Locale/timezone/umask differences | Layer drift |

Architectural response:

```text
Build once, capture digest, promote that digest.
Do not try to rebuild "identical" image in stage/prod.
```

Matlab:

```text
Reproducibility goal = nice
Promotion goal = mandatory
Digest handoff = mandatory
```

---

## 1.4 Retag vs pin — do valid promotion styles

### Style A: Digest-pin everywhere — cleanest

```text
dev manifest:
  image: gitlab:3050/.../python-order-service@sha256:abc...

stage manifest:
  image: gitlab:3050/.../python-order-service@sha256:abc...

prod manifest:
  image: gitlab:3050/.../python-order-service@sha256:abc...
```

Promotion time pe koi registry write nahi.

Pros:

| Benefit | Why |
|---|---|
| No mutation during promotion | Digest already exists |
| Strong audit | Same digest in all envs |
| Less registry auth surface | Promotion job only reads/pulls |
| ArgoCD-friendly later | Git commit can contain digest |
| GC risk manageable | Environments reference digest |

Cons:

| Downside | Mitigation |
|---|---|
| Human-readable tag less convenient | Print tag + digest in job log |
| Rollback needs old digest | Environment history stores digest |

Verdict:

> Tumhara default: **dev/stage/prod sab digest-pin**.
> Retag optional convenience.

---

### Style B: Registry-side retag with crane/skopeo

```text
Build:
  python-order-service:sha-abc123
  digest sha256:abc...

Promote stage:
  crane copy src@sha256:abc... dst:stage-v1.4.0

Promote prod:
  crane copy src@sha256:abc... dst:prod-v1.4.0
```

Retag does not rebuild layers. It creates a new tag pointing to same manifest/digest.

Pros:

| Benefit | Why |
|---|---|
| Human-friendly tags | `stage-v1.4.0`, `prod-v1.4.0` |
| Easier rollback references | Tag name readable |
| Some teams prefer tag-based manifests | Convenience |

Cons:

| Risk | Why |
|---|---|
| Tags mutable | Someone can move tag |
| Registry write during promotion | More auth/audit surface |
| False sense of immutability | Manifest may still be digest-pinned |
| GC complexity | Need retain promoted tags |

Verdict:

> Retag convenience layer ho sakta hai, lekin deployment source of truth digest hi rahe.

---

## 1.5 crane vs skopeo for retag/promotion

Both can do registry-side copy. Exact flags **verify on docs** for pinned versions.

| Tool | Strength | HTTP/plain-registry concern | Auth pattern |
|---|---|---|---|
| crane | Simple Go CLI, good for copy/tag/manifest ops | Needs insecure/plain-HTTP option or config; verify flag | Docker config file |
| skopeo | Robust container image tool, explicit creds/TLS flags | `--src-tls-verify=false`, `--dest-tls-verify=false` style; verify | `--src-creds`, `--dest-creds` |

### crane conceptual command

```bash
export DOCKER_CONFIG="${CI_PROJECT_DIR}/.docker"
mkdir -p "${DOCKER_CONFIG}"

AUTH="$(printf '%s:%s' "gitlab-ci-token" "${CI_JOB_TOKEN}" | base64 | tr -d '\n')"

cat > "${DOCKER_CONFIG}/config.json" <<EOF
{
  "auths": {
    "gitlab:3050": {
      "auth": "${AUTH}"
    }
  }
}
EOF

SRC="gitlab:3050/${CI_PROJECT_PATH}/python-order-service@${KANIKO_DIGEST}"
DST="gitlab:3050/${CI_PROJECT_PATH}/python-order-service:stage-${CI_COMMIT_SHORT_SHA}"

# Verify exact insecure/plain-HTTP flag for pinned crane version
crane copy --insecure "${SRC}" "${DST}"
```

### skopeo conceptual command

```bash
SRC="docker://gitlab:3050/${CI_PROJECT_PATH}/python-order-service@${KANIKO_DIGEST}"
DST="docker://gitlab:3050/${CI_PROJECT_PATH}/python-order-service:stage-${CI_COMMIT_SHORT_SHA}"

# Verify exact flags for pinned skopeo version
skopeo copy --all \
  --src-tls-verify=false \
  --dest-tls-verify=false \
  --src-creds "gitlab-ci-token:${CI_JOB_TOKEN}" \
  --dest-creds "gitlab-ci-token:${CI_JOB_TOKEN}" \
  "${SRC}" \
  "${DST}"
```

Guardrail:

> `daemon.json` insecure-registries crane/skopeo ke liye primary solution nahi hai.
> Tool-side flags ya tool config use karo. Verify exact flag names on current docs.

---

## 1.6 HTTP registry + auth decision matrix

Tumhara registry:

```text
gitlab:3050
plain HTTP
built-in GitLab registry
path rule: gitlab:3050/<namespace>/<project>/<image>
```

| Scenario | Preferred auth | Notes |
|---|---|---|
| Same project push/pull | `gitlab-ci-token` + `$CI_JOB_TOKEN` | Zero static secret |
| Cross-project pull | Target project CI/CD job token allowlist | Prefer over PAT |
| Cross-project push | Allowlist + fine-grained permission if available | Verify CE tier |
| External tooling/human | Deploy token/PAT | Smell; rotate, scope narrowly |
| Promotion retag same project | `$CI_JOB_TOKEN` | Plain-HTTP flags needed |
| Kaniko cache repo | `$CI_JOB_TOKEN` | Cache repo excluded from promotion |

Important:

> `CI_JOB_TOKEN` job lifetime ke liye hota hai.
> Cross-project promotion karni hai toh target project ka allowlist zaroori hai.
> Prefer same project/group mein promotion rakho.

---

## 1.7 Registry path & cleanup discipline

Tumhara image path:

```text
gitlab:3050/<namespace>/<project>/<image>
```

Example:

```text
gitlab:3050/devsecops-platform/project-alpha/python-order-service
```

Kaniko cache:

```text
gitlab:3050/devsecops-platform/project-alpha/kaniko-cache
```

Promotion rules:

| Path | Promotable? | Reason |
|---|---:|---|
| `python-order-service@sha256:...` | ✅ | Real app image |
| `python-order-service:sha-abc123` | Convenience | Mutable tag |
| `python-order-service:stage-v1.4.0` | Optional convenience | Retag |
| `python-order-service:prod-v1.4.0` | Optional convenience | Retag |
| `kaniko-cache:*` | ❌ | Build cache, not promotable artifact |

Cleanup discipline:

```text
1. Promoted digests ko retain karo.
2. kaniko-cache tags ko separate retention do.
3. Old SHA tags ko N days ke baad cleanup karo.
4. Rollback ke liye last N good digests retain karo.
5. Registry storage monitor karo: du, df, GitLab registry stats.
```

CE caveat:

> GitLab container registry cleanup policies ka exact tier/availability verify on docs.
> Agar CE mein native cleanup limited hai, toh scheduled API/script cleanup rakho.

Storage math:

```text
Layers content-addressed hain.
Retag karna naya layers copy nahi karta, sirf manifest reference add karta hai.
Lekin cache repo aur old tags disk le lete hain.
```

---

## 1.8 Supply-chain continuity: scanned digest = promoted digest

Day-5:

```text
Kaniko builds digest
Trivy scans image digest
Kubescape scans manifests
```

Day-7:

```text
Deploy same digest to dev/stage/prod
```

Proof chain:

```text
kaniko_build emits KANIKO_DIGEST
        │
        ├── trivy_image scans @KANIKO_DIGEST
        ├── kubescape_scan validates manifests
        ├── deploy_dev applies @KANIKO_DIGEST
        ├── deploy_stage applies @KANIKO_DIGEST
        └── deploy_prod applies @KANIKO_DIGEST
```

Agar tum retag karte ho, toh retag source digest hi hona chahiye:

```text
BAD:
  rebuild stage image
  rebuild prod image

GOOD:
  promote same digest
  optional tag points to same digest
```

Signing story:

```text
Cosign/SLSA attestation = post-Day-10 backlog.
Day-7 mein digest continuity hi hamara supply-chain control hai.
Attestation ko ab bolt-on mat karo.
```

---

## 1.9 Immutability enforcement options

Tags mutable hain. Isliye enforcement chahiye.

| Control | What it protects | CE reality |
|---|---|---|
| Digest pin in manifests | Prevents tag movement affecting deploy | ✅ Primary |
| Protected tag patterns | Prevents moving `prod-v*` tags | Verify CE support |
| Restricted Maintainer role | Prevents unauthorized manual clicks | Partial |
| Vault policy bound claims | Prevents wrong project/ref reading kubeconfig | ✅ Strong |
| K8s RBAC namespace scope | Limits blast radius of kubeconfig leak | ✅ Strong |
| Protected environments/approvals | Formal env approval | Premium, not CE |

Promotion button rule:

> Jo image build nahi karta, usko prod promote ka right nahi hona chahiye.
> CE mein ye strictly enforce karna mushkil hai unless protected environments/approvals use karo.
> CE answer: protected refs, least-privilege roles, Vault claim binding, audit, manual process discipline.

---

## ✅ Topic 1 — Key Takeaways / Interview Questions

### Key takeaways

1. Digest immutable hai, tag mutable.
2. Build Once ka matlab hai same digest promote karna, rebuild nahi.
3. `KANIKO_DIGEST` dotenv artifact se downstream jobs tak jana chahiye.
4. Retag optional convenience hai; digest pin primary promotion contract hai.
5. HTTP registry pe crane/skopeo ke tool-side plain-HTTP/insecure flags verify karo.
6. `CI_JOB_TOKEN` same-project ke liye; cross-project allowlist preferred.
7. Kaniko cache promotable artifact nahi hai.
8. Signing/attestation Day-10+ backlog hai; Day-7 control digest continuity hai.

### Interview questions

**Q1. Tag vs digest mein promotion ke liye kya use karoge?**
Digest. Tag sirf convenience.

**Q2. Build Once ka invariant kya hai?**
Same commit/base/locks se bana digest dev/stage/prod jata hai; rebuild nahi hota.

**Q3. Reproducible build guaranteed hai?**
Nahi. Timestamps, unpinned packages, toolchain non-determinism se drift ho sakta hai. Isliye digest capture aur promote karna zaroori hai.

**Q4. Retag kaise karoge HTTP registry pe?**
crane/skopeo ke tool-side insecure/plain-HTTP flags ya config se. Verify exact flags on docs.

**Q5. Cross-project registry push ka clean pattern?**
Target project CI/CD job token allowlist. PAT/deploy token last resort.

---

# 📘 TOPIC 2 — Multi-Environment CI/CD Gates in GitLab CE: Dev → Stage → Prod

## 2.1 The canonical DAG for your apps

Day-7 mein hamara canonical pipeline DAG yahi hai:

```text
gitleaks_gate (.pre)
        │
        ▼
build (kaniko)                 ← image build + digest capture
        │
        ▼
trivy_image (test)             ← image CVE scan on the digest
        │
        ▼
kubescape_scan (test)          ← manifest NSA hardening scan
        │
        ▼
deploy_dev (auto)              ← auto on default branch
        │
        ▼
deploy_stage (manual)          ← manual gate
        │
        ▼
deploy_prod (manual)           ← manual gate + pre-release checklist
```

Key wiring rules:

1. **`needs:` pe har downstream job declare karega ki uska source kaun hai.** No implicit stage ordering mein bharosa nahi.
2. Deploy jobs **ALL gates ke baad** aane chahiye: gitleaks → build → trivy → kubescape → dev → stage → prod.
3. Digest handoff `needs:` + dotenv ke through: deploy jobs ko `KANIKO_DIGEST` milna hi chahiye, warna woh galat image promote kar dete hain.
4. Deploy jobs **MR pipelines pe kabhi nahi** chalenge — sirf default branch (`main`) aur tags.

Reference YAML:

```yaml
stages:
  - .pre
  - build
  - test
  - deploy

gitleaks_gate:
  stage: .pre
  # Day 4 template — unchanged

kaniko_build:
  stage: build
  needs:
    - job: gitleaks_gate
      artifacts: false
  # ... digest-file + dotenv from Topic 1

trivy_image:
  stage: test
  needs:
    - job: kaniko_build
      artifacts: true        # needs image-digest.env
  allow_failure: true        # Day-5 posture; flip per Part E plan

kubescape_scan:
  stage: test
  needs:
    - job: kaniko_build
      artifacts: true
  allow_failure: true        # flip to false once hardened

deploy_dev:
  stage: deploy
  needs:
    - job: kaniko_build
      artifacts: true
    - job: trivy_image
      artifacts: false
    - job: kubescape_scan
      artifacts: false
  environment:
    name: dev
    url: http://<server>:31081/   # verify actual NodePort
  resource_group: dev
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

deploy_stage:
  stage: deploy
  needs:
    - job: deploy_dev
      artifacts: false
  environment:
    name: stage
    url: http://<server>:31082/
  resource_group: stage
  when: manual
  allow_failure: false       # manual fail = pipeline red
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

deploy_prod:
  stage: deploy
  needs:
    - job: deploy_stage
      artifacts: false
  environment:
    name: prod
    url: http://<server>:31083/
  resource_group: prod
  when: manual
  allow_failure: false
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
    - if: $CI_COMMIT_TAG =~ /^v/
```

---

## 2.2 `environment:` keyword deep dive

Ye Day-7 ka under-rated weapon hai. GitLab iska deployment history UI, environment folder view, aur rollback re-run sab build karta hai.

| Key | Purpose | Notes |
|---|---|---|
| `name:` | Environment name | Static `dev`/`stage`/`prod` preferred; dynamic `$CI_ENVIRONMENT_SLUG` for MR review apps |
| `url:` | Link shown in environment UI | Optional in kind lab; harmless to set |
| `action:` | `start` (default), `prepare`, `stop` | `stop` triggers on stop button / auto-stop |
| `auto_stop_in:` | Auto-stop timer | MR review apps ke liye useful |
| `on_stop:` | Stop-job reference | MR review cleanup |
| `deployment_tier:` | `production`/`staging`/`testing` | CE 17.x+ — verify on docs; affects UI labeling |

Behavior:

```text
Deploy clicks → GitLab records deployment:
  - who clicked
  - which pipeline / commit / digest
  - which environment
  - start/finish/status
```

Environment folder view:

```text
Operate → Environments
  ├── dev      (latest deploy: sha-abc123, digest sha256:aaa…)
  ├── stage    (latest deploy: sha-abc123, digest sha256:aaa…)
  └── prod     (latest deploy: sha-abc123, digest sha256:aaa…)
```

Ek glance mein pata chalta hai: kya dev aur prod alag-alag digests pe hain ya nahi.

Verify on docs:

> Exact keys/behaviors CE 19.x ke liye GitLab docs pe verify karo — `deployment_tier`, auto-stop syntax, aur environment UI availability version se badal sakte hain.

---

## 2.3 Manual gates = CE's approval model (honest callout)

GitLab CE mein **protected environments + environment-level approval rules nahi hain** — woh Premium feature hai.

CE ka "approval model" yeh hai:

```text
1. deploy_stage / deploy_prod jobs: when: manual, allow_failure: false
2. Protected main branch
3. "Pipelines must succeed" merge setting (if using MRs)
4. Least-privilege GitLab roles (Developer can't trigger manual on protected? verify; Maintainer can click)
5. Audit events
```

Brutal honesty:

> `when: manual` **security boundary nahi hai**.
> Koi bhi user jisse job trigger kar sakta hai (Maintainer+), woh click karke deploy hoga.
> Agar tumhe true 2-person approval chahiye, toh ya toh GitLab Premium le lo, ya procedural gate lagao:
> - prod deploy sirf named people ke paas ho
> - manual step ke saath **pre-release checklist** (signed, Slack-thread approval)
> - audit events samaye review

Isliye Day-7 guide CE pe honest rehti hai:

```text
CE approval = manual job + protected refs + role hygiene + audit
NOT = Premium-style environment approvals
```

---

## 2.4 `resource_group:` — deploy serialization

Problem:

```text
Two MRs merge karo → two pipelines → dono deploy_prod manual click → race
```

`resource_group: prod` se GitLab ek time pe sirf **one active job** per resource group allow karta hai.

Rules:

| Behavior | Detail |
|---|---|
| One active at a time | Dosra job dev → can start after first finishes/cancels |
| `resource_group` + `when: manual` | Manual jobs queued, not parallel |
| Cancel-in-progress semantics | Limit how many pending allowed; verify `process_mode` on docs |
| Unprotected vs protected | Protected resource groups: only protected refs can enter — verify CE support |

Why this matters:

```text
Without resource_group:
  Pipeline A: applies digest A to prod
  Pipeline B: applies digest B to prod — "last write wins", A rollback tools confused

With resource_group: prod
  A finishes → B starts → linear order
```

Caveat:

> `resource_group` deadlock ho sakta hai agar pipeline stuck/cancelled job active mark ho.
> Fix: pipeline cancel karke job clear, ya `gitlab-rails` admin se reset — last resort, not routine.
> Better: `process_mode: newest_ready_first` / `oldest_ready_first` — verify exact key on CE docs.

---

## 2.5 Environment-scoped CI/CD variables

Rule:

> Environment scope sirf **non-secret** config ke liye.
> Kubeconfig, tokens, passwords → **Vault only**, CI variables mein kabhi nahi.

Example:

| Variable | Scope | Masked | Protected |
|---|---|---|---|
| `DEPLOY_NAMESPACE=dev` | environment: dev | No | No |
| `SMOKE_URL=http://<server>:31081/health` | environment: dev | No | No |
| `DEPLOY_NAMESPACE=stage` | environment: stage | No | No |
| `SMOKE_URL=http://<server>:31082/health` | environment: stage | No | No |
| `DEPLOY_NAMESPACE=prod` | environment: prod | No | No |
| `SMOKE_URL=http://<server>:31083/health` | environment: prod | No | No |

Masked vs protected:

| Flag | Meaning |
|---|---|
| Masked | Log lines mein `[MASKED]` dikhta hai; format restrictions apply (base64-ish, no newlines) |
| Protected | Sirf protected branches/tags pe available; MR pipelines ko nahi milta |

Procedure:

```text
Project → Settings → CI/CD → Variables
  → Add variable
  → Environment scope: dev / stage / prod
  → Keep kubeconfigs OUT of this page
```

---

## 2.6 Tag-driven vs branch-driven promotion

Tumhari trunk-based reality:

```text
Single main branch
  → one pipeline carries image through dev/stage/prod
  → stage/prod are manual clicks in the same pipeline
```

Alternative: tag-driven releases

```text
Protected tag v* pushed
  → release pipeline runs
  → prod deploy job triggers on tag pipeline only
```

Comparison:

| Style | When to use | CE mechanics |
|---|---|---|
| Branch-driven main | Internal services, frequent deploys | Manual stage/prod jobs on main pipeline |
| Tag-driven `v*` | External releases, formal versioning | Protected tag `v*`; `rules: if: $CI_COMMIT_TAG =~ /^v/` |

Hybrid (recommended):

```text
main → dev auto, stage manual (same digest)
prod → manual click on main pipeline, OR tag v* for external release
Both end with digest-pinned deploy
```

Prod pre-release checklist:

```text
1. trivy_image green (0 HIGH/CRITICAL)
2. kubescape_scan green (or exception ticket still valid)
3. deploy_stage green + smoke test green
4. Vault audit: deploy_stage ne sahi kubeconfig read kiya
5. Rollback digest noted (previous prod digest)
6. Manual click on deploy_prod
7. Smoke + rollout status green
8. Deployment history mein digest verify
```

---

## 2.7 Rollback — two complementary implementations

### Option A: "Re-run job" on older pipeline

GitLab mein har deployment environment history dikhata hai. Old pipeline ka `deploy_prod` re-run karo → woh old digest re-apply karega.

```text
Environment history = runbook
Old pipeline → deploy_prod → re-run
```

Pros: zero config, official UI path.
Cons: old pipeline data (digest dotenv artifact) must still exist; artifacts expiry check karo.

### Option B: Dedicated rollback job with explicit digest

```yaml
deploy_prod_rollback:
  stage: deploy
  when: manual
  environment:
    name: prod
  resource_group: prod
  variables:
    KUBE_IMAGE_DIGEST: ""     # explicit override — user fills at click time
  script:
    - test -n "${KUBE_IMAGE_DIGEST}" || { echo "KUBE_IMAGE_DIGEST required"; exit 1; }
    - # same handshake + kubectl set image with $KUBE_IMAGE_DIGEST
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

Pros: explicit digest, independent of old pipeline artifacts.
Cons: user must paste digest correctly — log mein verify.

Document both. Practice Option B karo jab tak registry cleanup safe na ho.

---

## 2.8 Smoke tests & auto-rollback

python-order-service: `/health` endpoint hai? **Verify** — agar nahi, toh `/` pe fallback. Lab mein `curl -fsS` assertion lagao.

```yaml
smoke_prod:
  stage: deploy
  needs:
    - job: deploy_prod
  script:
    - |
      set -eu
      URL="${SMOKE_URL}"   # environment-scoped variable
      for i in 1 2 3 4 5; do
        if curl -fsS --max-time 5 "${URL}" > /dev/null; then
          echo "smoke OK: ${URL}"
          exit 0
        fi
        echo "attempt ${i} failed — retrying in 5s"
        sleep 5
      done
      echo "smoke FAILED — triggering rollback"
      exit 1
```

Auto-rollback wiring:

```text
Approach 1 (simple): smoke job fails → pipeline red → human re-runs old pipeline
Approach 2 (aggressive): smoke job on_failure → kubectl rollout undo
  Design: deploy_prod keeps a "previous digest" variable in Vault or environment history;
  on smoke failure, an `on_failure` job applies the previous digest.
```

Honest note:

> True auto-rollback in CE without external controllers = pipeline-driven (`on_failure` job). It works but it's blunt: it can't distinguish "app broken" from "smoke endpoint flaky".
> Thresholds: `kubectl rollout status --timeout=120s` + 5 retries.
> If prod breaks at 3 a.m., the fastest reliable move is re-run of the last good pipeline (Option A).

---

## 2.9 Auditability — the 3 a.m. compliance story

| Layer | What it records | Where |
|---|---|---|
| GitLab audit events | Who clicked which manual job, when | Admin → Audit events / group audit events |
| Environment deployment history | Which digest went where, when, by whom | Operate → Environments |
| Vault audit log | Which CI job read which kubeconfig, when | Vault server audit device (file) |
| Pipeline logs | Digest printed, smoke output | CI/CD → Pipelines |

Retention settings (verify on docs):

```text
GitLab:
  Settings → CI/CD → General pipelines → Keep latest artifacts / expiry
  Audit events retention — instance admin, version dependent
Vault:
  Audit log rotation — logrotate on the Vault host
```

Ek line mein:

> Compliance answer = GitLab deployment history + audit events + Vault audit log.
> "Kisne, kya, kab, kaunse cluster pe" — teeno layers milke prove karte hain.

---

## 2.10 Failure modes in the wild

| Failure | Symptom | Fix |
|---|---|---|
| dotenv not consumed | Deploy job builds wrong/no image | `needs: artifacts: true` + correct dotenv path |
| Digest drift in log vs actual pull | Prod ran different digest than built | Print digest in every job; compare |
| Manual click on stale pipeline | Stage/prod deployed old code | Verify commit before click; prod pre-release checklist |
| Registry 3050 auth storm | Intermittent 401/429 on pulls | Check CI_JOB_TOKEN scope; registry token TTL; avoid hammering |
| `resource_group` deadlock | Job stuck "waiting" forever | Cancel pipeline; check for zombie active jobs; verify `process_mode` |
| Skipped stage/prod jobs pollute history | Environment shows ghost deployments | Skip deploy jobs cleanly with rules; don't leave "skipped" manual jobs clickable forever |
| Registry GC deleted promoted digest | Rollback re-run fails "manifest unknown" | Retention policy: keep last N promoted digests; protect rollback window |
| Smoke flakes → false rollback | Prod rolled back unnecessarily | 5 retries + timeout; distinguish app-down vs network flake |
| Vault KV path drift | Deploy job 403 on kubeconfig read | Path `secret/data/ci/kubeconfig/<env>` exact; policy path match |

---

## ✅ Topic 2 — Key Takeaways / Interview Questions

### Key takeaways

1. CE ka approval model = manual job + `allow_failure: false` + protected refs + roles + audit — **not** Premium environments.
2. `resource_group: prod` race conditions se bachata hai; zaroor lagao.
3. `environment:` keyword se GitLab deployment history milti hai — audit ka backbone.
4. Environment-scoped variables sirf non-secret; secrets Vault mein.
5. Rollback dono rakho: re-run old pipeline + explicit digest rollback job.
6. Smoke test with retries; on_failure rollback pipeline-driven hai, blunt hai, but works at 3 a.m.
7. MR pipelines pe deploy jobs kabhi nahi.

### Interview questions

**Q1. GitLab CE mein prod approvals kaise implement karoge?**
Manual job + protected main + `allow_failure: false` + least-privilege roles + audit events. Premium wala environment-approval nahi.

**Q2. `when: manual` + `allow_failure: true` ka matlab?**
Manual job optional hai; pipeline pass ho sakta hai bina click kiye. `allow_failure: false` mein manual fail = pipeline fail.

**Q3. `resource_group` kya problem solve karta hai?**
Parallel deploys ki race — ek time pe ek active job per resource group.

**Q4. dotenv artifact ka role promotion mein?**
`KANIKO_DIGEST` ko build se deploy jobs tak safely pahunchana — بغیر इसके digest drift ka risk.

**Q5. Prod rollback ka fastest reliable path?**
Environment history se last good pipeline re-run — ya explicit digest rollback job.

---

# 📘 TOPIC 3 — Same Digest → Three kind Clusters: Deploy Jobs, Manifests & Isolation (Phase 1)

## 3.1 Per-env deploy job template

Decision:

> Day-7 pe deploy template consumer-level rakho (python-order-service repo mein), central template mein nahi.
> Reason: pehla real use-case pe prove karo, phir Day-8/9 pe central templates mein promote karo.
> "Centralize after it works" — premature centralization debug karna mushkil karti hai.

But design so that promotion to central template is mechanical:

```text
.deploy-base (hidden job, consumer mein)
   │
   ├── deploy_dev   (environment: dev)
   ├── deploy_stage (environment: stage)
   └── deploy_prod  (environment: prod)
```

Reference template (consumer-level):

```yaml
.deploy-base:
  stage: deploy
  image: alpine/k8s:1.31.4          # verified exists on Docker Hub — kubectl baked in
  variables:
    NAMESPACE: ""                    # overridden per env
    ENVIRONMENT_NAME: ""
    VAULT_PATH: ""                   # secret/data/ci/kubeconfig/<env>
  id_tokens:
    VAULT_ID_TOKEN:
      aud: https://vault.internal    # MUST match Day-6 Vault JWT role bound_audiences
                                     # if Vault still HTTP: aud = http://vault:3200
  before_script:
    - |
      set -eu
      apk add --no-cache curl jq > /dev/null   # pin version? verify alpine/k8s pkg pins

      # Vault JWT handshake — Day-6 pattern
      VAULT_ADDR="${VAULT_ADDR:-http://vault:3200}"   # verify your actual Vault URL
      JWT="${VAULT_ID_TOKEN}"

      VAULT_TOKEN=$(curl -sS --request POST \
        --data "{\"jwt\":\"${JWT}\",\"role\":\"ci-gitlab\"}" \
        "${VAULT_ADDR}/v1/auth/jwt/login" | jq -r '.auth.client_token')

      [ "${VAULT_TOKEN}" = "null" ] && { echo "Vault login failed"; exit 1; }

      # Pull kubeconfig for THIS env only
      curl -sS --header "X-Vault-Token: ${VAULT_TOKEN}" \
        "${VAULT_ADDR}/v1/${VAULT_PATH}" \
        | jq -r '.data.data.kubeconfig' > /tmp/kubeconfig

      chmod 600 /tmp/kubeconfig
      export KUBECONFIG=/tmp/kubeconfig

      # Pre-flight
      kubectl config view --minify > /dev/null
      kubectl auth can-i create deployments -n "${NAMESPACE}"
  script:
    - |
      set -eu
      IMAGE="gitlab:3050/${CI_PROJECT_PATH}/python-order-service@${KANIKO_DIGEST}"
      echo "Deploying ${IMAGE} to ${ENVIRONMENT_NAME} (ns=${NAMESPACE})"

      envsubst '${IMAGE}' < k8s/deploy.yaml > /tmp/deploy-rendered.yaml
      kubectl apply -f /tmp/deploy-rendered.yaml -n "${NAMESPACE}"

      kubectl set image deployment/python-order-service \
        app="${IMAGE}" -n "${NAMESPACE}"

      kubectl rollout status deployment/python-order-service \
        -n "${NAMESPACE}" --timeout=180s
  after_script:
    - rm -f /tmp/kubeconfig /tmp/deploy-rendered.yaml

deploy_dev:
  extends: .deploy-base
  variables:
    NAMESPACE: dev
    ENVIRONMENT_NAME: dev
    VAULT_PATH: secret/data/ci/kubeconfig/dev
  needs:
    - job: kaniko_build
      artifacts: true
    - job: trivy_image
      artifacts: false
    - job: kubescape_scan
      artifacts: false
  environment:
    name: dev
    url: http://<lab-host>:31081/
  resource_group: dev
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

deploy_stage:
  extends: .deploy-base
  variables:
    NAMESPACE: stage
    ENVIRONMENT_NAME: stage
    VAULT_PATH: secret/data/ci/kubeconfig/stage
  needs:
    - job: deploy_dev
  environment:
    name: stage
    url: http://<lab-host>:31082/
  resource_group: stage
  when: manual
  allow_failure: false
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

deploy_prod:
  extends: .deploy-base
  variables:
    NAMESPACE: prod
    ENVIRONMENT_NAME: prod
    VAULT_PATH: secret/data/ci/kubeconfig/prod
  needs:
    - job: deploy_stage
  environment:
    name: prod
    url: http://<lab-host>:31083/
  resource_group: prod
  when: manual
  allow_failure: false
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
    - if: $CI_COMMIT_TAG =~ /^v/
```

Zero-static-secrets checklist:

```text
✅ id_tokens = short-lived OIDC JWT, aud-bound
✅ Vault token = 15 min TTL
✅ kubeconfig = fetched per job, rm -f after
✅ No kubeconfig in artifacts (after_script rm + artifacts: paths: none)
✅ No kubeconfig in CI variables
✅ No kubeconfig in logs (echo mat karo)
```

---

## 3.2 Manifest strategy: envsubst vs Kustomize

| Approach | How | Pros | Cons |
|---|---|---|---|
| `envsubst` + single `deploy.yaml` | CI templates `${IMAGE}` placeholder | Simple, no extra tooling | Drift: envs differ only by image; hard to scale to per-env replicas/resources |
| Kustomize `base/` + `overlays/{dev,stage,prod}/` | `kubectl apply -k k8s/overlays/prod` | Per-env patches (replicas, resources, env vars); ArgoCD-compatible (Day 10); GitOps-friendly | Slightly more structure; kustomize binary ya kubectl built-in needed |

Recommendation:

```text
Now (Phase 1, kubectl push):
  Single manifest + envsubst  →  theek hai, 3 envs identical hain except namespace
Later (Day 10, ArgoCD pull):
  Kustomize overlays          →  promotion = PR bumping digest in overlay kustomization.yaml
```

Digest per env via overlay (the end-state):

```yaml
# k8s/overlays/prod/kustomization.yaml
images:
  - name: gitlab:3050/devsecops-platform/project-alpha/python-order-service
    digest: sha256:abc...
```

ConfigMap vs Secret:

```text
ConfigMap  → non-secret config (APP_ENV, LOG_LEVEL) — in k8s manifests, fine
Secret     → DB password, API keys — NEVER in manifests; app reads from Vault at runtime
             (Day 9/10 adjacency — do not inline secrets anywhere)
```

---

## 3.3 RBAC wiring recap (Day 6 interplay)

Same `gitlab-deployer` SA per cluster, same Role/RoleBinding shape, three clusters:

```text
Cluster dev    ns: dev    SA: gitlab-deployer  Role: deploy (get/list/apply deployments, rollout)
Cluster stage  ns: stage  SA: gitlab-deployer  Role: deploy
Cluster prod   ns: prod   SA: gitlab-deployer  Role: deploy (+ tighter?)
```

Kubeconfig contexts: `dev`, `stage`, `prod` — job uses the one for its env.

Job end pe: `rm -f /tmp/kubeconfig` — kubeconfig file dies with the job container.

Pre-flight per job:

```bash
kubectl auth can-i create deployments -n "${NAMESPACE}"
# expected: yes
```

Blast radius principle:

> Prod kubeconfig leak → sirf prod cluster compromise.
> Stage kubeconfig leak → sirf stage.
> Union of permissions kabhi shared nahi — teeno kubeconfigs ek hi file mein mat rakho Vault mein; alag-alag KV paths (`secret/data/ci/kubeconfig/{dev,stage,prod}`) + alag-alag Vault policies se CI role bind karo.

Vault policy sketch (verify exact HCL on Vault docs):

```hcl
path "secret/data/ci/kubeconfig/prod" {
  capabilities = ["read"]
}
```

Bind per-env policies to separate JWT roles (`ci-gitlab-prod`) if you want per-env claim binding; Day-6 lab ka single `ci-gitlab` role + env-scoped path matching kaam karta hai agar policy mein paths enumerated hon.

---

## 3.4 kind realities on <lab-host>

```text
Server: <lab-host> — 62 GB RAM, 16 cores, Ubuntu

Clusters:
  kind-dev    API :6443   1 control-plane node   kindest/node:v1.31.4
  kind-stage  API :6444   1 control-plane node   kindest/node:v1.31.4
  kind-prod   API :6445   1 control-plane node   kindest/node:v1.31.4

apiServerAddress: 0.0.0.0   ← job containers reach API via host-gateway
```

`setup-kind.sh` errata (call out, don't copy):

```text
ERRATA #1: script shows gitlab:5050 mirror        → should be gitlab:3050
ERRATA #2: stale single cluster                    → should be 3 clusters (dev/stage/prod)
ERRATA #3: apiServerAddress default (127.0.0.1)    → must be 0.0.0.0 for job-container reach
ERRATA #4: containerd HTTP mirror missing          → kindest-node needs:
           [plugins."io.containerd.grpc.v1.cri".registry.mirrors."gitlab:3050"]
             endpoint = ["http://<host-ip>:3050"]
           (kind v0.20+: containerdConfigPatches — verify exact key for your kind version)
ERRATA #5: kubeconfig server 127.0.0.1             → kind get kubeconfig server address must be
           reachable from job containers (host-gateway IP or /etc/hosts-consistent name + cert SAN)
ERRATA #6: --embed-certs                           → kubeconfig must embed CA; system truststore
           does NOT work for kind's self-signed CA
```

HTTP registry vs HTTPS API — repeat:

```text
gitlab:3050        → plain HTTP (registry)
kind API :6443/4/5 → HTTPS, self-signed CA embedded via --embed-certs
Don't conflate the two.
```

Resource math per cluster: ~1.5–2 GB + 1 GB headroom → ~9 GB total for 3 clusters. Fine on 62 GB.

Runner: `concurrent = 2` (verify in /etc/gitlab-runner/config.toml). Don't co-locate heavy jobs during deploys.

`kindest/node:v1.31.4` — verified exists. kind CLI — pin to verified stable, verify current on kind docs (v0.33.0 at time of writing; verify).

ImagePullSecrets:

> **NOT needed.** The containerd HTTP mirror on each node handles `gitlab:3050` pulls without per-image secrets.
> Mirror is per-node config — consistent across sandbox-to-sandbox.
> Har naya kind cluster banate hi mirror apply karo, warna pods ImagePullBackOff mein ruk jayenge.

---

## 3.5 Smoke test stage per env

```bash
# dev — verbose
curl -fsS -w "\nHTTP %{http_code} in %{time_total}s\n" http://<lab-host>:31081/health

# stage — standard
curl -fsS http://<lab-host>:31082/health > /dev/null && echo OK

# prod — minimal, output masked in logs
curl -fsS http://<lab-host>:31083/health > /dev/null && echo "prod smoke OK"
```

Rollout gate:

```bash
kubectl rollout status deployment/python-order-service -n <ns> --timeout=180s
# non-zero → pipeline red → rollback path (Topic 2.7)
```

Failed smoke → red → auto-rollback per Section 2.8.

---

## 3.6 Isolation & blast radius

```text
dev kubeconfig   → dev cluster ONLY
stage kubeconfig → stage cluster ONLY
prod kubeconfig  → prod cluster ONLY
```

| Leak scenario | Impact |
|---|---|
| dev kubeconfig leaked | dev namespace/cluster compromised — prod safe |
| Stage kubeconfig leaked | stage blast radius only |
| Prod kubeconfig leaked | prod — but ONLY prod |
| GitLab CI variable leaked | nothing, because secrets never live there |

Day-9 pointers (don't implement now): OPA/Gatekeeper admission control, Kubescape operator on prod cluster, NetworkPolicies. Prod cluster hardening = Day 9.

---

## 3.7 Phase 1 → Phase 2 bridge (Day 10)

Day 10 ArgoCD pull model mein:

```text
CI responsibility shrinks: build → digest → open PR to deploy/ repo
ArgoCD responsibility grows: sync digest from git → apply to clusters
RBAC swap: CI gitlab-deployer SA → ArgoCD service account (in-cluster)
Promotion becomes: merge a PR bumping the digest in k8s/overlays/prod/kustomization.yaml
```

Point, once:

> Aaj jo digest-everything wiring ban rahi hai — `KANIKO_DIGEST`, digest-pinned deploys, Vault-held kubeconfigs, per-env RBAC — woh exactly wahi hai jo ArgoCD GitOps consume karega. Digest pipeline ko throwaway nahi hai; woh Day-10 ka foundation hai.

---

## 3.8 Observability adjacency — the 3 a.m. screens

| Screen | What you look at |
|---|---|
| GitLab → Operate → Environments | Which digest is live in dev/stage/prod; deployment history per env |
| Vault audit log | Which job read `secret/data/ci/kubeconfig/prod` and when |
| kubectl logs/events | Pod crashloops, image pull errors, probe failures |

kind clusters ephemeral hain — pod logs/events restart ke baad gaye.
Isliye incident ke time pe pehle GitLab deployment history + Vault audit dekho, phir kind mein live pods.

Day 8 pointer: ZAP dynamic scan against live dev/stage endpoint.

---

## ✅ Topic 3 — Key Takeaways / Interview Questions

### Key takeaways

1. Deploy jobs Vault JWT handshake se kubeconfig lete hain — zero static secrets.
2. Per-env isolation: 3 kubeconfigs, 3 Vault paths, 3 namespaces — leak blast radius = 1 cluster.
3. `alpine/k8s:1.31.4` kubectl image verified; verify pkg pins if installing curl/jq.
4. Plain manifest + envsubst now; Kustomize overlays for Day-10 ArgoCD.
5. ImagePullSecrets NOT needed — containerd mirror on each kind node.
6. `--embed-certs` mandatory — kind CA self-signed hai.
7. 3 clusters on 62 GB fine; Runner concurrency 2.
8. Deploy jobs never on MR pipelines — main and tags only.

### Interview questions

**Q1. Job container kind API tak kaise pahunchta hai jab API HTTPS self-signed hai?**
`--embed-certs` wala kubeconfig — CA embedded, so TLS verifies against embedded CA.

**Q2. Registry HTTP hai, API HTTPS hai — kind mein image pull kaise hoga?**
containerd `hosts.toml`/mirror patch with `http://gitlab:3050` endpoint; no ImagePullSecret needed.

**Q3. Kubeconfig kahan store hoga?**
Vault KV v2: `secret/data/ci/kubeconfig/{dev,stage,prod}` — never GitLab variables/artifacts/logs.

**Q4. `kubectl auth can-i` pre-flight ka kya fayda?**
RoleBinding galat hone pe job fail-fast — deploy attempt se pehle, clear error.

**Q5. Prod kubeconfig leak hone pe blast radius?**
Sirf prod cluster — dev/stage separate kubeconfigs, separate Vault paths, separate RBAC.

---

# 🗺️ ASCII Diagrams

## Diagram 1 — Promotion flow: build once → dev auto → stage/prod manual

```text
                ┌────────────────────────┐
                │  main branch commit    │
                │  python-order-service  │
                └───────────┬────────────┘
                            │
                            ▼
                ┌────────────────────────┐
                │ gitleaks_gate (.pre)   │  hard gate — red = stop
                └───────────┬────────────┘
                            │
                            ▼
                ┌────────────────────────┐
                │ kaniko_build (build)   │  pushes gitlab:3050/…/python-order-service:sha-<sha>
                │  --digest-file         │  digest → image-digest.env (dotenv artifact)
                └───────────┬────────────┘
                            │  KANIKO_DIGEST=sha256:…
                            ▼
                ┌────────────────────────┐
                │ trivy_image (test)     │  scans @digest
                │ kubescape_scan (test)  │  scans manifests
                └───────────┬────────────┘
                            │
                            ▼
                ┌────────────────────────┐
                │ deploy_dev (auto)      │  same digest
                └───────────┬────────────┘
                            │  smoke test ✅
                            ▼
                ┌────────────────────────┐
                │ deploy_stage (manual)  │  same digest — button click
                └───────────┬────────────┘
                            │  smoke test ✅
                            ▼
                ┌────────────────────────┐
                │ deploy_prod (manual)   │  same digest — checklist + button
                └────────────────────────┘

Legend:
  sha-<sha>  = human-friendly tag (mutable)
  sha256:…   = immutable digest — stage/prod ke liye yehi contract hai
```

## Diagram 2 — Deploy job DAG (needs wiring)

```text
 kaniko_build (dotenv: image-digest.env)
      │ KANIKO_DIGEST
      ├──────────────┬────────────────┐
      ▼              ▼                ▼
 trivy_image    kubescape_scan   deploy_dev ◄── also needs trivy + kubescape green
      │              │                │
      ▼              ▼                ▼
      └──────needs:─────────────┬────┘
                                ▼
                          deploy_stage (manual)
                                │
                                ▼
                          deploy_prod (manual)
                                │
                                ▼
                      (optional) deploy_prod_rollback (manual, KUBE_IMAGE_DIGEST override)
```

## Diagram 3 — Three clusters isolation map

```text
<lab-host> — 62 GB RAM / 16 cores / Ubuntu
│
│  GitLab CE :3000 (web)  gitlab:3050 (HTTP registry)
│  SonarQube :3100        Vault :3200
│  Runner (Docker executor, devsecops-net)
│
├── kind-dev     API :6443   ns: dev     SA: gitlab-deployer
│      Vault KV: secret/data/ci/kubeconfig/dev
│      Deploy: http://<lab-host>:31081  (NodePort)
│
├── kind-stage   API :6444   ns: stage   SA: gitlab-deployer
│      Vault KV: secret/data/ci/kubeconfig/stage
│      Deploy: http://<lab-host>:31082
│
└── kind-prod    API :6445   ns: prod    SA: gitlab-deployer
       Vault KV: secret/data/ci/kubeconfig/prod
       Deploy: http://<lab-host>:31083

Job container (per deploy):
  id_token (aud=https://vault.internal)
     → POST /v1/auth/jwt/login (role ci-gitlab)
     → 15-min Vault token
     → KV read secret/data/ci/kubeconfig/<env>
     → chmod 600 → kubectl → rm -f
```

---

# ⚠️ Top 5 Interview Gotchas for Day 7

1. **Tag mutability trap** — "stage-v1.4.0 tag promote kiya" sounds fine, but agar koi tag move kar de toh prod silently naya image run karega. Digest pin is the only contract.
2. **`resource_group` race** — do parallel prod clicks bina resource_group ke → "last write wins" deploy corruption. `resource_group: prod` lagao.
3. **Retag without digest pin** — `crane copy` karke manifest mein tag likha toh tag-move risk wapas aa gaya. Retag sirf convenience; deployment manifest digest pe hi.
4. **Rollback digest GC'd** — registry cleanup policy ne promoted digest delete kar diya → rollback impossible. Retention mein last N good digests always retain.
5. **Manual job ≠ approval control** — CE mein `when: manual` security boundary nahi hai; koi Maintainer click kar sakta hai. Real answer: protected refs + roles + audit events + (Premium? environment approvals).

---

# 🧪 30–45 Minute Lab Exercise — "Promote Your First Image Across Three Clusters"

> Precondition: Day-6 lab state — Vault server mode + JWT handshake + kind clusters + per-env kubeconfigs in Vault — either complete, or run this lab as design rehearsal and note the gap.
> python-order-service wired; java/go services not yet.

1. **Template wiring (5–10 min):** python-order-service `.gitlab-ci.yml` mein Topic-2/3 wala promotion DAG paste karo (`deploy_dev` auto, `deploy_stage`/`deploy_prod` manual). `git diff` review karo; verify digest dotenv flows (`needs: artifacts: true`). Verify: pipeline graph mein DAG order dikhe.

2. **Fix `lab/scripts/setup-kind.sh` (5–10 min):** stale `gitlab:5050` → `gitlab:3050`; single cluster → 3 clusters; `apiServerAddress: 0.0.0.0`; containerd HTTP mirror for `gitlab:3050`; `--embed-certs`; 1 control-plane node each; ports 6443/6444/6445. Run script; `kind get clusters` shows 3; kubeconfigs embed CA.

3. **Vault KV upload (5 min):** teeno kubeconfigs Vault mein upload karo:
   ```bash
   vault kv put secret/ci/kubeconfig/dev   @kind-dev/kubeconfig
   vault kv put secret/ci/kubeconfig/stage @kind-stage/kubeconfig
   vault kv put secret/ci/kubeconfig/prod  @kind-prod/kubeconfig
   ```
   (paths match the JWT role policy — verify against your Day-6 policy document)

4. **Pipeline run — promote (10–15 min):** commit on main → pipeline → dev auto-deploys → smoke green (`kubectl rollout status` + curl /health) → click deploy_stage → smoke green → click deploy_prod → smoke green. Open Environments page: teeno envs same digest dikhate hain.

5. **Break-It drill (5–10 min):** push a deliberately-broken change (e.g. app crashes on boot / bad readiness probe) to main → pipeline → dev smoke fails → observe red → manually `kubectl rollout undo deployment/python-order-service -n dev` (or re-apply previous digest) → verify pods recover. Restore via re-run of previous green pipeline; confirm Environments page shows correct digest kembali.

6. **Audit verification (5 min):** GitLab → Operate → Environments: teeno deploys with digests, timestamps, clickers. Vault audit log: `grep kubeconfig` entries for the three deploy jobs. Record both in your lab notes — yahi compliance evidence hai.

---

*Rebuilt 2026-12-14: the original Day-7 commute guide pasted earlier was not recoverable verbatim when the session context was compacted, so this file was reconstructed from the saved Day-7 prompt (`prompts/Day-7-Reading-Prompt.md`) with verified corrections: crane pinned to v0.22.1 (v0.20.2/v0.20.6 do not exist — 404; v0.20.3 is closest v0.20.x), setup-kind.sh errata (:5050→:3050, single-cluster→3-cluster), 16 GB→62 GB/16-core reality. All unverifiable tier/version/flag details are marked "verify on docs" rather than guessed.*
