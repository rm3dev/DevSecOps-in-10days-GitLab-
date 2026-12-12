# 🎧 DevSecOps Deep-Dive Study Guide — DAY 5 (V2)
### Kaniko (Daemonless Builds) • Trivy (CVE/IaC/Image) • Kubescape (K8s Manifest Pre-Deploy)

> **Errata — applied 2026-12-12 (v2, saved after in-session fact-check; v1 kept untouched):**
> 1. **Example Dockerfiles ≠ repo reality.** Repo (`lab/day-2/apps/*/Dockerfile`): Python `/deps` + `PYTHONPATH`, `EXPOSE 8080`, UID 10001; **Go app is stdlib-only, NO `go.sum`**, source at repo root (not `./cmd/server`), CI image `golang:1.24-alpine`; Java example here uses temurin-21 — repo pins temurin-17. Treat app Dockerfiles as illustrations; use repo Dockerfiles in Day 5 Lab.
> 2. **Trivy image-name drift across guides:** v1 pinned `aquasec/trivy:0.58.1`; this guide uses `aquasecurity/trivy:0.55.0`. Current Trivy docs reference **`aquasec/trivy`** on Docker Hub (mirrors: ghcr.io/aquasecurity/trivy, public.ecr.aws/aquasecurity/trivy) — `aquasecurity/trivy` unverified. Verify on docs and pick ONE verified tag before pinning in `templates/trivy.yml`.
> 3. **HTTP intranet registry + Trivy:** creds (`CI_JOB_TOKEN`) alone are NOT enough — plain-HTTP registries need Trivy's insecure flag (`--insecure` family — exact flag verify on pinned docs) or every image scan fails auth/TLS. Guide mentions token creds but omits this.
> 4. **Kubescape image host**: docs indicate `quay.io/kubescape/kubescape`; bare `kubescape/kubescape:v3.0.0` implies Docker Hub — unverified. And quay.io reachability on this egress-filtered server is UNKNOWN (Docker Hub OK; ghcr.io unknown). Test-pull; if blocked → mirror into `gitlab:3050` (crane/skopeo copy) or gate via Trivy `config` mode temporarily.
> 5. Kaniko flags self-flagged in-guide (`--snapshot-mode`, `--use-new-run`) — correct; keep. `v1.23.2-debug` is NOT for prod templates (guide caveat stands).
> 6. `--fail-threshold` semantics, framework list, `--exceptions` file format, `kubescape scan framework` CLI surface — all version-specific, verify on pinned docs (guide already hedges; repeated for discipline).
> 7. Go `GOPROXY` egress self-flagged — reinforced: stdlib app builds with zero proxy calls.
> 8. Kaniko artifacts: `/kaniko/digest.txt` lives INSIDE the build container — capture by copying to `$CI_PROJECT_DIR` (guide covers this correctly).
>
> **Assumed (Day 1-4 done):** Runner Docker executor on `devsecops-net`, Docker DNS + host-gateway extras, DAG orchestration (`needs: []` fail-fast placement), templates repo **`DevSecOps-Platform/central-ci-templates` v1.0.0** (semver pin, dot-prefixed reusable jobs, staged rollout), Gitleaks hard gate + SonarQube CE gate pattern (report-only → baseline → gate), variable precedence + masked/protected.
>
> **Your fixed context (Day 5 builds on this):** GitLab CE (16GB tuned) + built-in registry, intranet-only, ports: web **3000**, SSH **3001**, registry **3050**, SonarQube **3100**, Vault **3200**; `/etc/hosts` maps `gitlab` → server; job containers reach host via `gitlab:host-gateway` extra_hosts • **Egress-filtered:** pypi.org blocked (Python deps **vendored**, offline build works), Docker Hub + Maven Central OK, **ghcr.io reachability UNKNOWN — flag karo** • Build = Kaniko (daemonless, rootless) • TBD, Build Once • Day 5 = **build + scan only, NO deploy** (kind = Day 6/7) • Apps: Python FastAPI (vendored wheels), Java Spring Boot (Maven Central), **Go (stdlib, static binary, `FROM scratch`)**.
>
> **Accuracy notes throughout:** har image version-pinned (current stable tag deploy se pehle verify karo), Kaniko/Trivy/Kubescape flags version-specific hain — jahan unsure hai wahan **"verify on docs"** likha hai. Koi invented CVE/number/stat nahi.

---

## 📑 Table of Contents

1. [Kaniko — Daemonless Image Builds Deep Dive](#topic-1)
2. [Trivy — Dependency, Filesystem, Config & Image Scanning](#topic-2)
3. [Kubescape — K8s Manifest (IaC) Security Pre-Deploy](#topic-3)
4. [Top 5 Interview Gotchas for Day 5](#gotchas)
5. [Lab (30-45 min): Kaniko → Trivy → Kubescape End-to-End, Gate Break](#lab)

---

<a id="topic-1"></a>
# TOPIC 1: Kaniko — Daemonless Image Builds Deep Dive

---

## 1.1 What Kaniko Is and Isn't — The Security Argument

### Kya hai, kya nahi

| Statement | Sahi/Galat |
|---|---|
| Kaniko ek **Go binary** hai jo Dockerfile se image build karta hai **bina Docker daemon ke** | ✅ |
| Build **container ke userspace me** hota hai — rootfs ko extract karke har Dockerfile instruction execute + snapshot | ✅ |
| "Rootless" — **pure non-root** build | ⚠️ Nuanced: Kaniko process **root privileges ke bina daemon control nahi chahiye** — container ke andar process run hota hai; host root access **kabhi nahi milta** (socket nahi mount hota). Exact UID requirements pinned version ke docs me verify karo |
| `daemon.json` ke `insecure-registries` Kaniko pe apply hote hain | ❌ **Nahi.** Docker daemon build path me hi nahi hai — insecure/HTTP registry support **Kaniko-side flags** se aata hai (`--insecure` / `--insecure-registry` family — **exact flag set pinned version ke docs me verify karo**) |
| Kaniko `docker build` ka drop-in replacement hai (har Dockerfile feature) | ⚠️ Mostly, but niche features (build args edge cases, certain syntax) version-dependent — verify on docs |

### Security ladder — why Kaniko won

```
SECURITY COMPARISON (build-in-build options):

Docker Socket Binding              DinD                        KANIKO
─────────────────────              ────                        ──────
Job = host dockerd ka              Job ke andar dockerd        Koi daemon NAHI.
FULL-PRIVILEGE client              (privileged container)      Userspace snapshot
docker run -v /:/host →            Kernel privileges           host se interaction
HOST ROOT RCE                      = attack surface            sirf registry push
                                   chahiye                     hai (outbound)
Risk: SEVERE                       Risk: HIGH (isolated)       Risk: LOWEST
```

**The one-line interview answer:** "Kaniko me build container ke paas host ka docker socket nahi hai, privileged mode nahi chahiye — single Go binary Dockerfile ko userspace me execute karta hai aur seedha registry pe push karta hai. Host-root RCE (socket) aur kernel-privileged (DinD) dono attack surfaces eliminate."

**Tumhare egress context ka bonus:** Kaniko ka interaction model = **registry in (base images, cache) + registry out (push)** — bas. Egress-filtered intranet me yehi predictable footprint chahiye hota hai.

---

## 1.2 Architecture & Flow — Andar Kya Hota Hai

```
┌────────────────── KANIKO EXECUTOR CONTAINER ─────────────────────┐
│                                                                  │
│  1. ROOTFS EXTRACT: base image (e.g. python:3.12-slim) pull      │
│     → /kaniko me layers extract                                  │
│  2. DOCKERFILE PARSE: instructions → execution plan              │
│  3. PER-INSTRUCTION EXECUTE (userspace):                         │
│     RUN → chroot-style execute in extracted rootfs               │
│     COPY → files copy + content hash                             │
│  4. SNAPSHOT: filesystem diff (previous vs current state)        │
│     → changed/new files = new LAYER (content-addressed)          │
│  5. REPEAT per instruction                                       │
│  6. IMAGE CONFIG: entrypoint/env/labels assemble                 │
│  7. PUSH: layers + manifest → destination registry               │
│                                                                  │
│  Companion: kaniko WARMER (alag binary) — cache repo ko          │
│  proactively warm karne ke liye                                  │
└──────────────────────────────────────────────────────────────────┘
```

- **Executor** (`/kaniko/executor`) aur **warmer** (`/kaniko/warmer`) — executor image me dono hote hain. Warmer CI me rarely alag se chalate hain. (Warmer ke exact flags — verify on docs.)
- **Layer detection = content hashing:** file contents ka hash; sirf changed files naye layers me jaate hain. **COPY ordering** (1.4) itna bada performance lever hi isi wajah se hai.
- **Push semantics:** `--destination` multiple times = multi-tag push (same layers, alag manifests — cheap). Digest bhi generate hota hai — `--digest-file` se capture (1.5).
- **Provenance/attestation:** image signing/provenance ke liye alag tooling chahiye (cosign etc.); Kaniko core me SLSA-style attestation built-in **assume mat karo** — "verify on docs" for your pinned version.

---

## 1.3 Multi-Stage Deep Dive — Our Three Dockerfiles

### Python (FastAPI) — fully offline build

```dockerfile
# ── Builder stage ──
FROM python:3.12-slim AS builder
WORKDIR /build
COPY requirements.txt .
COPY vendor/ vendor/                      # ★ wheels pehle (cache-friendly)
RUN pip install --no-index --find-links=vendor \
      --prefix=/install -r requirements.txt
# --no-index = PyPI ko BILKUL touch nahi karta (pypi.org egress-blocked)

# ── Final stage ──
FROM python:3.12-slim
COPY --from=builder /install /usr/local
WORKDIR /app
COPY app/ app/
RUN useradd -u 10001 appuser && chown -R appuser /app   # ★ runAsNonRoot prep (Topic 3)
USER 10001
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
```

> Repo-truth reminder (errata #1): actual repo Dockerfile = `/deps` target install + `PYTHONPATH=/deps`, `EXPOSE 8080`. Illustrative numbers here ≠ repo.

- **Vendoring ≠ security invisibility:** `vendor/` me wheels hain, lekin un wheels me **purane vulnerable versions** ho sakte hain. Trivy wheels/requirements ko parse karta hai (Topic 2). Vendor refresh = security process ka hissa.

### Java (Spring Boot, Maven) — Maven Central reachable, first build slow

```dockerfile
FROM maven:3.9-eclipse-temurin-21 AS builder
WORKDIR /build
COPY pom.xml .
# ★ Dependency-only layer: pom change na ho to yeh CACHED
RUN mvn -B dependency:go-offline
COPY src/ src/
RUN mvn -B package -DskipTests

FROM eclipse-temurin:21-jre
COPY --from=builder /build/target/*.jar /app/app.jar
USER 10001
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
```

> Repo-truth (errata #1): repo pins `maven:3.9-eclipse-temurin-17` and `eclipse-temurin:17-jre`.

- `dependency:go-offline` trick: **pom-only layer** dependencies download — src change pe dependencies layer cache-hit.

### Go — `FROM scratch`, smallest attack surface

```dockerfile
FROM golang:1.23 AS builder
WORKDIR /src
# go.sum sirf dependencies ho to exist karta hai.
# stdlib-only app (our go-inventory-service): COPY go.mod only.
COPY go.mod go.sum ./
RUN go mod download                       # ★ GOPROXY egress verify karna!
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -o /server .

FROM scratch
COPY --from=builder /server /server
USER 10001
ENTRYPOINT ["/server"]
```

> Repo-truth (errata #1): our app has NO go.sum and `main.go` at repo root (`go build -o inventory-service .`), CI image `golang:1.24-alpine`.

- `CGO_ENABLED=0` → **static binary** → `scratch` me chal jaata hai. Final image **~5-15 MB**, no shell, no package manager, no libc CVE surface.

| Base | Attack surface | Debuggability | Kab |
|---|---|---|---|
| `FROM scratch` | Minimum — sirf binary | ❌ No shell | Pure Go static apps |
| `gcr.io/distroless/static` | ~Minimum + CA certs | Limited | Go + TLS/CA needs |
| `alpine` / slim distros | Medium | ✅ | General services |

**Interview line:** "Go static binary + scratch = OS layer ke OS CVEs hi nahi hote — Trivy ka OS-package scan practically empty. Trade-off: debugging shelleless — `kubectl debug` (ephemeral containers) se hota hai." (Distroless verify on docs.)

---

## 1.4 Layer Caching Done Right — `--cache` Mechanics

### Where cache lives & how it works

```
┌──────────── RUNNER A ────────────┐         ┌──────────── RUNNER B ────────────┐
│ kaniko: layer X content-hash     │         │ kaniko: layer X needed           │
│ cache miss?                      │         │ cache HIT from registry!         │
│ build karo → PUSH to cache repo  │         │ (content-addressed, no rebuild)  │
└──────────────┬───────────────────┘         └──────────────┬───────────────────┘
               │                                            │
               ▼                                            ▼
        ┌─────────────────────────────────────────────────────────┐
        │  gitlab:3050/DevSecOps-Platform/<project>/kaniko-cache  │
        │  (built-in registry ke andar hi cache blobs)            │
        │  content-addressed, SAARE RUNNERS share karte hain      │
        └─────────────────────────────────────────────────────────┘
```

```yaml
# kaniko flags (cache family) — pinned version ke docs se VERIFY karo:
--cache=true
--cache-repo=gitlab:3050/DevSecOps-Platform/<project>/kaniko-cache
--cache-ttl=168h                    # 7 din — stale cache auto-expire
# NOTE: Docker-style `--cache-from` kaniko me NAHI hota — cache repo khud
# lookup karta hai (content-addressed). `--cache-copy-layers` /
# `--cache-run-layers` (RUN layer caching default OFF) —
# exact flag set pinned version ke docs me verify karo.
```

### The 10x ordering principle

```
GALAT:                             SAHI:
COPY . .                           COPY pom.xml .           (rare change)
RUN mvn package                    RUN mvn dependency:go-offline   (CACHE-HIT)
COPY pom.xml .                     COPY src/ src/           (hamesha change)
RUN mvn dependency:go-offline      RUN mvn package          (sirf compile)
```

**Rule:** har Dockerfile layer ko "kitni baar badlega" ke hisaab se order karo — dependencies pehle (rare change), source last (frequent change).

### Cache failure modes

| Failure | Symptom | Fix |
|---|---|---|
| **Stale cache** | Purana base layer use hota hai | `--cache-ttl` tight; base image tag bump pe cache naturally invalidate |
| **Cache corruption** | Kaniko cache extract error | Cache repo cleanup ya nuke — MISS kabhi correctness nahi todta, sirf speed |
| **Cache repo bloat** | Registry storage full | Cleanup policy ya manual GC; TTL tight |
| **Concurrent same-key writes** | Last-writer-wins (harmless) | Kuch nahi — design strength hai |

---

## 1.5 Registry Auth Patterns & CI Job Design

### Auth: `CI_JOB_TOKEN` (built-in registry) vs `DOCKER_AUTH_CONFIG`

```
CI_JOB_TOKEN (job lifetime tak valid — Day 2 recall)
   username: gitlab-ci-token
   password: $CI_JOB_TOKEN
   → KANIKO ko .docker/config.json me:

mkdir -p /kaniko/.docker
echo "{\"auths\":{\"gitlab:3050\":{\"username\":\"gitlab-ci-token\",\"password\":\"$CI_JOB_TOKEN\"}}}" > /kaniko/.docker/config.json
```

| Pattern | Kab | Smell? |
|---|---|---|
| **`CI_JOB_TOKEN` + `gitlab-ci-token`** | Built-in registry apne project me push/pull — zero secrets, short-lived | ✅ Default (CE env-var names verify on docs) |
| **`DOCKER_AUTH_CONFIG`** (GitLab CI/CD variable) | External registries | OK, but secret-at-rest — masked+protected |
| **PAT / deploy-token pasted in CI** | Cross-project push | ⚠️ **Smell** — pehle job-token allowlist |

**Expired job token pe kya hota hai:** job ke end hote hi token invalid — external systems (k8s nodes) ko CI_JOB_TOKEN kaam nahi karega; unke liye deploy token/SA (Day 2 recall).

### Production-grade `templates/kaniko-push.yml` (Day 3 contract compliant)

```yaml
# DevSecOps-Platform/central-ci-templates/templates/kaniko-push.yml
# Contract: dot-prefixed reusable + ready-to-run job, pinned image, tags: [docker],
# NO workflow:, NO secrets (sirf variable references).

.kaniko-base:
  image:
    name: gcr.io/kaniko-project/executor:v1.23.2-debug     # ★ PINNED — verify latest stable
    entrypoint: [""]
  stage: build
  tags: [docker]
  variables:
    KANIKO_CACHE_REPO: "${CI_REGISTRY_IMAGE}/kaniko-cache"
    DOCKERFILE_PATH: "$CI_PROJECT_DIR/Dockerfile"
    KANIKO_EXTRA_ARGS: ""
    # Registry HTTP/self-signed (intranet 3050) — EXACT flags pinned version docs me verify karo
  before_script:
    - |
      mkdir -p /kaniko/.docker
      echo "{\"auths\":{\"$CI_REGISTRY\":{\"username\":\"gitlab-ci-token\",\"password\":\"$CI_JOB_TOKEN\"}}}" \
        > /kaniko/.docker/config.json
  script:
    - |
      /kaniko/executor \
        --context "$CI_PROJECT_DIR" \
        --dockerfile "$DOCKERFILE_PATH" \
        --destination "$CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA" \
        --destination "$CI_REGISTRY_IMAGE:main-latest" \
        --cache=true \
        --cache-repo "$KANIKO_CACHE_REPO" \
        --cache-ttl=168h \
        --digest-file /kaniko/digest.txt \
        --snapshot-mode=redo \
        --use-new-run \
        $KANIKO_EXTRA_ARGS
    # ★ FLAGS NOTE: --snapshot-mode / --use-new-run version-specific hain
  artifacts:
    when: on_success
    expire_in: 1 week
    paths:
      - digest.txt
  # Script me digest ko $CI_PROJECT_DIR/digest.txt me copy karo
  # (container andar ka path runner artifacts engine nahi utha sakta)

kaniko_build:
  # Ready-to-run job — job name = API contract
  extends: .kaniko-base
  needs: []                       # build ko kisi artifact ki zaroorat nahi
  rules:
    - if: '$CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH'
    # ★ MR pipelines me PUSH NAHI — TBD: merge ke baad build
```

**Digest capture (Build Once, Promote Anywhere):**

```
CI_REGISTRY_IMAGE:$CI_COMMIT_SHORT_SHA  ──digest──▶  sha256:abc123...
                                                        │
Day 7 promotion: skopeo/crane copy by DIGEST (tag se nahi!)
   digests.yml artifact (job artifacts me)
```

### Registry namespace caveat (CE built-in) — the path rule

```
✅ VALID:   gitlab:3050/DevSecOps-Platform/project-alpha/java-payment-service:v1.0
            gitlab:3050/DevSecOps-Platform/project-alpha/billing-api/kaniko-cache

❌ REJECTED: gitlab:3050/apps/foo:v1        (namespace/project prefix nahi hai)

RULE: repository path MUST start with <namespace>/<project> —
      uske BAAD extra path segments (multi-image-per-repo) allowed hain.
      (Exact rule CE built-in registry ke docs me verify karo.)
```

- **`CI_REGISTRY_IMAGE` warning:** ye variable **project ka base path** deta hai — iske aage `<service>` jodna TUMHARI job ki zimmedari.
- **`:latest`-vs-digest cardinality trap:** mutable tags **kabhi bhi deploy target mat banao**. Digest hi promotion currency hai.
- **Registry cleanup policy:** CE me project-level cleanup policies se old tags purge (pattern-based) — kaniko-cache pe aggressive policy. (CE feature scope — verify on docs.)

---

### ✅ Topic 1 — Key Takeaways

- Kaniko = Go binary, userspace rootfs snapshot, no daemon, no host socket, no privileged — socket-RCE aur DinD-privileged dono eliminated.
- `daemon.json` Kaniko pe NAHI chalta — insecure registry ke liye Kaniko-side flags (verify exact on pinned version).
- Layer detection content-hashing se; **COPY ordering = 10x lever**; `--cache-repo` same-registry cache, runners share.
- Docker-style `--cache-from` Kaniko me nahi — cache repo content-addressed lookup.
- Auth: `gitlab-ci-token` + `CI_JOB_TOKEN` default; PAT last resort = smell.
- **Digest capture = promotion currency**; registry path `namespace/project` prefix mandatory.
- Go `CGO_ENABLED=0` + `scratch` = ~5-15MB, OS CVE surface ~zero; trade-off = no shell debug.

### ❓ Topic 1 — Interview Questions

1. Kaniko docker-socket binding aur DinD se security me kaise behtar hai?
2. Kaniko layers detect kaise karta hai? COPY ordering se build time 10x kaise hota hai?
3. `--cache-repo` mechanics — cache blobs kahan, runners share kaise, corruption pe kya?
4. Kaniko me insecure registry kaise configure hota hai? daemon.json ka role?
5. `CI_JOB_TOKEN` se Kaniko auth kaise wire karte ho? PAT kab padta hai aur wo smell kyu?
6. Digest capture CI me kaise karte ho aur Day 7 promotion me kyu critical hai?
7. Registry path rule kya hai built-in GitLab registry me?
8. `scratch` vs distroless vs alpine — attack surface trade-offs?

---

<a id="topic-2"></a>
# TOPIC 2: Trivy — Dependency, Filesystem, Config & Image Scanning

---

## 2.1 What Trivy Is & the DB Delivery Problem

**Trivy = aquasecurity ka Go binary, single-shot scanner** — CI job me binary/image daalo, scan karo, exit code le jao.

### Vulnerability DB — kahan se aata hai, aur tumhara egress problem

- Trivy **vulnerability database** ko OCI artifact ke roop me download karta hai — **default source `ghcr.io`**. DB multiple times/day update hota hai (NVD + distro advisories + language advisories aggregate). (Exact sources/frequency — verify on docs.)
- ⚠️ **Tumhare network me `ghcr.io` reachability UNKNOWN hai.** Agar blocked → DB download fail → stale DB ya scan fail. **Day 5 lab se pehle verify karo** (lab me step 0).
- **Mirror options (verify exact mechanism on current docs):** `TRIVY_DB_REPOSITORY` env var (**name verify karo**) se kisi aur OCI location point kar sakte ho — e.g. GitLab registry me **trivy-db mirror repo** jo ek machine se periodically `oras`/`crane copy` se update hota hai. Ya offline: DB ko volume me pre-cache karke runner pe mount.
- Same story **Java DB** ke liye (`TRIVY_JAVA_DB_REPOSITORY` — verify on docs).
- ⚠️ **HTTP registry scan:** plain-HTTP `gitlab:3050` ke against `trivy image` chalate waqt creds ke SAATH insecure/plain-HTTP flag (`--insecure` family — exact flag verify) bhi chahiye; sirf auth kaafi nahi (errata #3).

```
Egress-filtered Trivy options:
Option A: ghcr.io reachable? (verify!) → kuch nahi karna
Option B: TRIVY_DB_REPOSITORY=gitlab:3050/<ns>/<project>/trivy-db   (mirrored OCI) + --insecure
Option C: cached DB volume runner pe + scheduled external refresh
Option D: scan-without-DB — ❌ NEVER (hollow green)
```

### Image pin (errata #2 — pick ONE verified tag)

```yaml
# Docs (Docker Hub): aquasec/trivy — verify current stable tag before pinning.
# Mirrors: ghcr.io/aquasecurity/trivy, public.ecr.aws/aquasecurity/trivy
image: aquasec/trivy:0.58.1   # ★ verify on docs
```

---

## 2.2 Scan Modes — When to Use Each

```
TRIVY MODES DECISION TREE:

Kya scan kar rahe ho?
│
├── SOURCE TREE (lockfiles, vendor/, requirements, pom)
│      └── trivy fs        ← MR pipeline me
│          • vendor/ wheels — VENDORED deps bhi scan hote hain!
├── BUILT IMAGE (OS packages + language packages + binary layers)
│      └── trivy image     ← main pipeline me, kaniko ke BAAD (digest ke against)
├── IaC / MISCONFIG (Dockerfile, k8s yaml, compose)
│      └── trivy config    ← MR + main, repo files pe
└── REMOTE REPO → trivy repo   ❌ CI me NOT needed
```

**Vendored-wheels nuance:** `pip install --no-index --find-links=vendor` se **build offline** hota hai, lekin Trivy ko PyPI access nahi chahiye — wo **local files** parse karta hai. **Vendoring se CVEs chhupe nahi rehte.**

---

## 2.3 CI Job Design — Three Jobs, Three Placements

```yaml
# DevSecOps-Platform/central-ci-templates/templates/trivy.yml
# Pin: aquasec/trivy (verified current stable) — see errata #2

.trivy-base:
  image:
    name: aquasec/trivy:0.58.1   # ★ verify
    entrypoint: [""]
  tags: [docker]
  variables:
    TRIVY_CACHE_DIR: "$CI_PROJECT_DIR/.trivy-cache"
    # DB source: TRIVY_DB_REPOSITORY — see 2.1, VERIFY on docs

trivy_deps:            # 1. fs scan — MR + main, test ke saath parallel
  extends: .trivy-base
  stage: test
  needs: []
  script:
    - trivy fs --exit-code 1 --severity HIGH,CRITICAL --ignore-unfixed
        --format json --output trivy-fs.json $CI_PROJECT_DIR
  allow_failure: true                          # rollout policy
  artifacts: {when: always, paths: [trivy-fs.json], expire_in: 1 week}

trivy_image:           # 2. image scan — SIRF main pipeline (image sirf wahan banti hai)
  extends: .trivy-base
  stage: scan
  needs:
    - job: kaniko_build
      artifacts: true                          # digest.txt artifact
  script:
    - DIGEST=$(cat digest.txt)
    # HTTP registry: --insecure family flag + CI_JOB_TOKEN creds (verify both)
    - trivy image --insecure --exit-code 1 --severity HIGH,CRITICAL --ignore-unfixed
        --format json --output trivy-image.json "gitlab:3050/$CI_PROJECT_PATH@$DIGEST"
  allow_failure: true
  artifacts: {when: always, paths: [trivy-image.json], expire_in: 1 week}

trivy_config:          # 3. config scan — Dockerfile/k8s yaml misconfig
  extends: .trivy-base
  stage: test
  needs: []
  script:
    - trivy config --exit-code 1 --format json --output trivy-config.json $CI_PROJECT_DIR
  allow_failure: true
  artifacts: {when: always, paths: [trivy-config.json], expire_in: 1 week}
```

**Key semantics:**

| Flag | Matlab | Trade-off |
|---|---|---|
| `--exit-code 1` | Findings → exit 1. **Without this Trivy always returns 0!** | Bhool gaye = hamesha green = hollow gate |
| `--severity HIGH,CRITICAL` | Noise control | LOW/MEDIUM report me rahenge (verify exit vs report behaviour) |
| `--ignore-unfixed` | No-fix-available CVEs skip | Hollow-green risk — ticket ke saath use karo |
| `--format json / table / sarif` | Output | **CE SARIF render NAHI karta** — JSON = evidence, table = human log |
| `--cache-dir` | DB + cache | Egress-limited network pe **sabse bada win** (bada DB) |

**Three jobs or one?** THREE — placements alag (fs pre-build, image post-kaniko, config MR), rollout phases independently flip honge.

---

## 2.4 Gate Policy & Noise Triage (Day 3/4 follow-through)

### Rollout mirror

```
PHASE 1 (report-only):   allow_failure: true                      → reports banti rahi
PHASE 2 (baseline):      allow_failure: true + --exit-code 1 + .trivyignore  → gate simulation
PHASE 3 (hard gate):     allow_failure: false + --exit-code 1     → merge block
                         (protected main + "Pipelines must succeed" — Day 2/4 CE pattern)
```

### Triage workflow — ek REAL HIGH/CRITICAL ka decision tree

```
FINDING: CVE-XXXX-XXXX, HIGH, package X v1.2.3 (Debian base me)
    │
    ▼ 1. REACHABLE hai? (runtime dep > test/build dep priority)
    ▼ 2. EXPLOIT known-in-wild? (advisory links: NVD/GHSA — numbers INVENT nahi karna)
    ▼ 3. FIXED VERSION available?
    │      HAAN → bump (base image tag / requirement / pom version)
    │             ★ .trivyignore MEIN MAT DAALO — fix karo
    │      NAHI → aage
    ▼ 4. UNFIXABLE → .trivyignore WITH: expiry + ticket + owner + reason
           (bare CVE line KABHI nahi) + weekly review
```

### `.trivyignore` discipline

```text
# .trivyignore — ek CVE ID per line. Policy: har entry me owner + expiry + ticket.

# CVE-2024-XXXXX  — Debian base lib, fix not yet available; reached via apt only
#   owner: @platform/ci-core, expires: 2027-01-15, ticket: SEC-123
CVE-2024-XXXXX
```

- **Package-family suppression kabhi nahi** — sirf specific CVE + context.
- **Hollow-green trap:** `--ignore-unfixed` + bina-expiry `.trivyignore` = zero dikhta hai while risk hai. Ignore counts track karo.

---

### ✅ Topic 2 — Key Takeaways

- Trivy DB OCI se aata hai (default ghcr.io) — filtered network pe mirror/cache mandatory (env var name verify on docs).
- `fs` = source/lockfiles (vendored wheels scanned); `image` = built artifact (kaniko ke baad, **digest ke against**); `config` = IaC misconfig.
- 3 jobs, 3 placements: deps (fs, needs []), image (post-kaniko, main-only), config.
- `--exit-code 1` bhoolna = hamesha green. `--ignore-unfixed` = informed trade-off with tracking.
- CE SARIF render nahi karta.
- `.trivyignore` = owner + expiry + ticket + reason.

### ❓ Topic 2 — Interview Questions

1. Trivy DB kahan se aata hai aur egress-filtered network me kya problem hoti hai?
2. fs vs image vs config scan — kahan kahan place honge aur kyu?
3. Vendored wheels wale Python app me Trivy CVEs kaise pakadta hai?
4. `--exit-code 1` bhool gaye to kya hota hai?
5. `--ignore-unfixed` ka rationale aur hollow-green trade-off?
6. `.trivyignore` ki policy kya honi chahiye?
7. Image scan digest ke against kyu karte ho, tag ke against nahi?

---

<a id="topic-3"></a>
# TOPIC 3: Kubescape — K8s Manifest (IaC) Security Pre-Deploy

---

## 3.1 What It Is — Frameworks-First Manifest Scanner

**Kubescape (OSS, ARMO se)** = Kubernetes manifests/Helm/kustomize/Dockerfiles ko **security frameworks ke against** scan karta hai. Frameworks: **NSA-CISA, MITRE ATT&CK, CIS Kubernetes Benchmark, compliance sets (SOC2, PCI)** — current list pinned version docs me verify karo. Controls ~200 ke aas-paas (verify count).

**Kya pakadta hai (jo code review miss karta hai):**

| Finding class | Example YAML mistake | Framework control |
|---|---|---|
| Privileged containers | `privileged: true` | NSA-CISA / CIS |
| Host filesystem access | `hostPath: /` mounts | NSA-CISA |
| Missing resource limits | `resources.limits` absent | DoS controls |
| Privilege escalation | `allowPrivilegeEscalation: true` (ya missing `false`) | NSA-CISA |
| Non-root violations | `runAsNonRoot` absent | CIS |
| Wildcard RBAC | `resources: ["*"]` | MITRE / least-privilege |
| Missing PDB / NetworkPolicy | absent | Resilience controls |

### Kubescape vs conftest/OPA/Checkov positioning

| Tool | DNA | Kab |
|---|---|---|
| **Kubescape** | K8s-first, frameworks baked-in, scoring built-in | Default — zero policy-authoring se ~80% coverage |
| **Checkov** | Multi-IaC | Multi-cloud IaC bhi hai to |
| **OPA/conftest/kyverno** | Custom policy engine | Org-specific rules jab frameworks kaafi na ho |

> ⚠️ **Image host + egress (errata #4):** docs point to `quay.io/kubescape/kubescape`; bare `kubescape/kubescape` unverified; **quay.io reachability UNKNOWN** — test-pull first; fallback: mirror to `gitlab:3050` or use Trivy `config` as interim.

---

## 3.2 How It Works & Exit-Code Semantics

```
MANIFEST PARSE FLOW:

k8s/ (yaml) ──▶ [ya Helm: helm template output]
      │
      ▼
Parse + expand → normalized resource objects
      │
      ▼
CONTROL MATCHING: ~200 controls (verify count)
      │
      ▼
SCORING: per-manifest + overall score
      │
      ▼
   JSON/HTML report + EXIT CODE
```

**Exit-code/flags — verify on pinned version docs:**

- `--fail-threshold`: score-based vs severity-based semantics — **exact semantics verify karo**, per-version alag ho sakta hai.
- `--format json` + `--output` report file.
- Exceptions mechanism (control-ID based) — verify exact file/flag on docs; concept: **control ko specific resources ke liye, expiry + ticket ke saath** exclude karna.

**Discipline Trivy/Gitleaks jaisi:** har suppression ke paas **owner + expiry + ticket** hona chahiye.

---

## 3.3 CI Job Design for Our Setup (Day 5 shape)

**Day 5 me `k8s/` dir exist nahi karti (Day 6/7 add karengi)** — job aaj shape me ready rakho:

```yaml
# DevSecOps-Platform/central-ci-templates/templates/kubescape.yml (shape)
# Pin: quay.io/kubescape/kubescape:v3.x — ★ exact tag docs pe verify karo

.kubescape-base:
  image:
    name: quay.io/kubescape/kubescape:v3.0.0   # ★ VERIFY current stable + quay.io egress
    entrypoint: [""]
  tags: [docker]
  variables:
    KUBESCAPE_MANIFEST_DIR: "$CI_PROJECT_DIR/k8s"

kubescape_scan:
  extends: .kubescape-base
  stage: test
  needs: []
  rules:
    - exists:                              # ★ k8s/ nahi to job skip (Day 6/7 ready)
        - "k8s/**/*"
  script:
    - |
      kubescape scan framework nsa \
        "$KUBESCAPE_MANIFEST_DIR" \
        --format json \
        --output kubescape-report.json \
        --fail-threshold 50        # ★ SEMANTICS VERIFY on docs
  allow_failure: true          # rollout mirror
  artifacts:
    when: always
    paths: [kubescape-report.json]
    expire_in: 1 week
```

**DAG placement:**

```
pipeline start ──▶ gitleaks_gate (needs: [], .pre)        ← Day 4 hard gate
             ──▶ trivy_deps (fs, needs: [])               ← source CVEs
             ──▶ kubescape_scan (needs: [], k8s/ exists)  ← IaC misconfig
             (teeno PARALLEL)
             ──▶ unit_tests, kaniko_build (main), sonar, trivy_image, …
```

- **Egress note:** Kubescape naye versions me cloud/ARMO backend se config/framework data pull kar sakte hain — **offline/standalone mode ka exact flag verify karo**, warna first-run hang/fail hoga.

### Findings people actually get wrong (the subtle ones)

| Confusion | Sahi understanding |
|---|---|
| `privileged: true` vs `allowPrivilegeEscalation: false` | **Dono** secure pod ke liye chahiye (`privileged: false` + `allowPrivilegeEscalation: false`) |
| `readOnlyRootFilesystem: true` | App ko writable paths chahiye to emptyDir/PVC — ise hata matna |
| `runAsNonRoot` vs actual UID | K8s check batata hai; **image me hi** non-root USER (10001) hona chahiye |
| PDB/NetworkPolicy "noise" | Resilience posture metrics; systematic absence = signal. Triage me reason ke saath SAFE vs fix decide karo |

---

## 3.4 Kubescape Operator Boundary — DO NOT Blur

```
┌──────────────────────────────────────────────────────────────┐
│ DAY 5 (aaj): PRE-DEPLOY SCAN                                 │
│   • kubescape scan on k8s/ YAML                              │
│   • CI job, needs: [], repo files pe                         │
│   • Failure mode: "manifest galat likha"                      │
│   • Catch window: merge se PEHLE                             │
├──────────────────────────────────────────────────────────────┤
│ DAY 9 (future): IN-CLUSTER OPERATOR                          │
│   • Live cluster me pods/runtime watch                       │
│   • Runtime posture, drift, running configs                  │
│   • Failure mode: "cluster me kuch galat chal raha hai"       │
│   • Catch window: runtime (defence-in-depth)                 │
└──────────────────────────────────────────────────────────────┘
```

**Interview line:** "Pre-deploy scan IaC correctness pakadta hai (shift-left, cheap); operator runtime posture pakadta hai (drift, live configs). Dono same vendor ka tool ho sakta hai but security program me alag layers hain."

---

## 3.5 Gate Integration & Exceptions Flow

```
FINDING FLOW (Kubescape):

kubescape_scan (allow_failure: true → later false)
      │
      ├─ CONTROL FAILED on resource X
      │      ▼
      │   Triage: real issue ya architecture choice?
      │      ├─ REAL → fix manifest (privileged false, limits, runAsNonRoot…)
      │      └─ ARCHITECTURE-CHOICE/FP → EXCEPTION:
      │              control-ID + resource + EXPIRY + TICKET (verify mechanism on docs)
      │              → weekly review: entries expire → re-triage
      │
      └─ Score/Gate: new-violations-zero policy (baseline — Day 4 Sonar philosophy)
```

**Gate on NEW violations, baseline known ones** — Day 4 SonarQube clean-as-you-code ka IaC counterpart. Purane findings pe hard gate = team revolt.

---

### ✅ Topic 3 — Key Takeaways

- Kubescape = K8s-first IaC scanner, frameworks baked-in (NSA-CISA, MITRE, CIS — verify list); ~200 controls (verify count).
- Scan = parse → control match → score → exit code; `--fail-threshold` semantics **version-specific — verify on docs**.
- Job: `needs: []`, `exists:` rule (k8s/ Day 6/7 me aayegi), artifacts, rollout mirror.
- Subtle findings: privileged vs allowPrivilegeEscalation (dono!), readOnlyRootFilesystem, runAsNonRoot needs image `USER 10001`.
- **Day 5 = pre-deploy; Day 9 = operator runtime** — complement, replacement nahi.
- Exceptions: control-ID + expiry + ticket; gate on NEW violations only.

### ❓ Topic 3 — Interview Questions

1. Kubescape kya scan karta hai aur kaunse frameworks ke against?
2. `--fail-threshold` ka semantics version ke hisaab se verify karoge?
3. `privileged: true` aur `allowPrivilegeEscalation: false` me kya farak hai?
4. `runAsNonRoot: true` kaam kyu nahi karta agar image root USER hai?
5. Kubescape vs conftest/OPA — kab kaunsa? Operator Day 5 scan se kaise different hai?
6. Exception mechanism ka policy kya hona chahiye?
7. "Gate on new violations, baseline known ones" — IaC me kaise?

---

<a id="gotchas"></a>
# 🔥 Top 5 Interview Gotchas for Day 5

| # | Gotcha | Ek line ka interview answer |
|---|---|---|
| **1** | **Kaniko `daemon.json` ignore karta hai** | "Docker daemon build path me hi nahi — insecure/HTTP registry support Kaniko-side flags se aata hai (exact flag pinned version docs me verify), aur registry URL ko match karna hota hai." |
| **2** | **Trivy DB delivery on egress-filtered networks** | "DB OCI artifact se aata hai (default ghcr.io) — filtered network pe pehle reachability verify, phir DB repository override ya cached volume + insecure flag for HTTP registry; bina DB ke scan = hollow green. Variable name current docs se verify karna." |
| **3** | **`--exit-code 1` bhool jaana (Trivy)** | "Trivy findings pe bhi 0 return karta hai by default — exit-code flag ke bina har scan green dikhega aur gate hollow ho jaayega." |
| **4** | **MR pipeline pe image push** | "MR me Kaniko job skip (rules: main-only) — MR me push nahi ho sakta, aur Build Once discipline bhi yehi hai; MR pe sirf fs/config scans." |
| **5** | **Registry path rule + digest promotion** | "Built-in registry me path `namespace/project` se start hona chahiye — standalone `apps/foo` reject; promotion currency **digest** hai (`--digest-file` capture), mutable tags kabhi deploy target nahi." |

---

<a id="lab"></a>
# 🧪 Lab (30-45 min): Kaniko → Trivy → Kubescape End-to-End

**Goal:** Ek app ka Kaniko build to `gitlab:3050` + digest capture, Trivy se real HIGH/CRITICAL triage, Kubescape flag + expiring exception, phir gate flip proof.

### Part 0 — Prerequisites check (5 min)

1. `ghcr.io` reachability verify karo (Trivy DB!): job container me curl — fail ho to 2.1 ke mirror options plan karo.
2. `quay.io` reachability bhi verify karo (Kubescape image!). Fail ho to mirror plan.
3. Kaniko pinned image ka current stable tag docs pe verify karo.

### Part A — Kaniko build ONE app (15 min)

3. Python app me `templates/kaniko-push.yml` include karo (semver pin), consumer variables set karo.
4. Push to main → pipeline dekho. **Note karo:** first build slow (cache cold — Java me ~10+ min expected), registry me image + `kaniko-cache` repo check karo.
5. Second run → cache HIT observe (build time compare — 10x lever feel karo).
6. `digest.txt` artifact kholo — **digest note karo**. Registry UI me digest verify karo.

### Part B — Trivy scan the built image (10-15 min)

7. `trivy_image` job wire karo (main pipeline, digest-based scan, `allow_failure: true` — report-only start).
8. **Expect real HIGH/CRITICAL** (Debian base me OS packages) — severity + package + fix version dekho.
9. **Triage honestly:** (a) fixed version available? → base image tag bump, re-scan; (b) unfixable? → `.trivyignore` entry **with expiry + ticket + reason**; (c) `--ignore-unfixed` ka impact dekho.
10. `--exit-code 1` + `--severity HIGH,CRITICAL`, `allow_failure: true` pe hi chalao.

### Part C — Kubescape + deliberately failing YAML (10-15 min)

11. `k8s/test-pod.yaml` banao:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: intentionally-bad
spec:
  containers:
    - name: bad
      image: gitlab:3050/<ns>/<project>:main-latest   # mutable tag — sirf test ke liye!
      securityContext:
        privileged: true            # ★ deliberately bad
```

12. `kubescape_scan` job wire karo → **observe finding**.
13. **Exception with expiry + ticket ref** add karo (mechanism docs me verify) → re-scan → clean.
14. Bonus: correct pod (`privileged: false`, `allowPrivilegeEscalation: false`, `runAsNonRoot: true`, `USER 10001`) → score improve.

### Part D — Gate flip proof (5 min)

15. `trivy_image` (ya kubescape) me `allow_failure: false` karo + CRITICAL-finding state create karo → pipeline **RED**.
16. Protected `main` + "Pipelines must succeed" ke saath merge block ho jaata hai — **verify in MR**.
17. Fix/exception se restore → green. Demo complete: "gate functional hai."

**Lab se seekhne wali 3 cheezein:** (1) Kaniko cache ka 10x effect real numbers me; (2) honest triage (fix > ignore-with-ticket > ignore-unfixed); (3) gate flip = protected branch + pipelines-must-succeed ka CE-native proof.

---

**Commute tip:** Pehla pass — Kaniko architecture + cache mechanics + registry path rule; doosra pass — Trivy modes decision tree + egress DB problem + exit-code semantics; teesra pass — Kubescape finding/exception flow + operator boundary; last 15 min — Top 5 Gotchas + lab mental walkthrough. Day 6/7 me kind clusters pe deploy (digest-pinned promotion) aayega — aaj ka digest artifact uska foundation hai. All the best! 🎧
