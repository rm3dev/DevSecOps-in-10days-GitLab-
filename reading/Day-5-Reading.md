# 📘 Day 5 Reading — Container Supply-Chain Security (Kaniko · Trivy · Kubescape)

> **Errata — applied 2026-12-12 (v1, saved after in-session fact-check):**
> 1. **Guide's example Dockerfiles ≠ repo reality.** Ours (`lab/day-2/apps/*/Dockerfile`): Python uses `--target=/deps` (not `--prefix=/install`), `EXPOSE 8080`, non-root UID 10001; **Go app is stdlib-only with NO `go.sum`** — `COPY go.mod go.sum ./` fails on it; CI uses `golang:1.24-alpine`. Use repo Dockerfiles, not the illustrative ones here.
> 2. **Part 1/2 consumer YAMLs `include: templates/gitleaks.yml` — does not exist yet** (Day 4 Lab pending). As pasted, consumers fail creation with "template not found". Drop that include (or run Day 4 Lab first).
> 3. **quay.io (Kubescape image) + ghcr.io (Trivy DB default source) reachability unknown on egress-filtered server.** Docker Hub & Maven Central work; pypi.org blocked; ghcr.io/quay.io must be test-pulled BEFORE wiring. If blocked → mirror to `gitlab:3050/...` (crane/skopeo copy) or pre-load Trivy DB.
> 4. Part 1 lab `pip install ... pytest` violates the vendored-deps rule — use vendored pytest (or the Day-2 `python-test` job pattern: `python -m pytest`).
> 5. `kubescape scan` flag surface changes across v3.x (`--framework` vs `--frameworks`, `--fail-threshold`, `--exceptions`) — every snippet below is illustrative; verify against the pinned release docs before running in CI.
> 6. Kaniko `--snapshot-mode=redo` and `--digest-file` are version-dependent — verify on the pinned executor's docs/release notes (the guide already flags these inline; repeated here for emphasis).
> 7. Guide's Python template preamble says `EXPOSE 8000`; repo uses **8080** — harmonize to 8080 when you write Day 5 Lab.
> 8. `.m2` CI cache vs Kaniko `--cache-repo` distinction, Kaniko-ignores-daemon.json, CE registry `namespace/project` prefix rule, `--ignore-unfixed` hollow-green warning, SARIF-not-rendered-on-CE — all correct as written and preserved.
>
> **Merge note:** the guide is otherwise faithful to final decisions (Kaniko not DinD/socket; Build Once + digest promotion; report-only → baseline → hard gate; Day 5 = pre-deploy YAML scan, Operator = Day 9). Hinglish preserved from the pasted draft.

---

Bhai, Day 5 ka focus hai: **daemonless image builds (Kaniko), vulnerability scanning (Trivy), aur K8s manifest pre-deploy security (Kubescape)** — teeno tumhare self-hosted GitLab CE + egress-filtered intranet + 16GB VM reality pe grounded.

Day 1–4 ke basics repeat nahi kar raha. Bas jahan connection banta hai, wahan reference dunga.

---

# 📘 TOPIC 1 — Kaniko: Daemonless Image Builds Deep Dive

## 1.1 Kaniko kya hai aur kya nahi hai

Kaniko ek Go binary hai jo Docker daemon ke bina container images build karta hai. Ye Google Cloud Build ke liye bana tha, lekin ab CNCF project hai.

```text
Traditional Docker Build:
┌──────────────────────────────────────────────────┐
│  Docker Daemon (root, long-running, privileged)  │
│  ┌────────────────────────────────────────────┐  │
│  │  dockerd → containerd → runc → kernel      │  │
│  │  (full root access to host)                │  │
│  └────────────────────────────────────────────┘  │
│  ▲                                               │
│  │ docker.sock / DinD / privileged               │
│  └── Job container talks to daemon               │
└──────────────────────────────────────────────────┘

Kaniko Build:
┌──────────────────────────────────────────────────┐
│  Kaniko Executor (Go binary, userspace)          │
│  ┌────────────────────────────────────────────┐  │
│  │  Parse Dockerfile                          │  │
│  │  → Snapshot rootfs per layer               │  │
│  │  → Hash content                            │  │
│  │  → Push layers to registry                 │  │
│  │  → Assemble manifest                       │  │
│  │  (NO daemon, NO runc, NO kernel escape)    │  │
│  └────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────┘
```

### Security argument — why Kaniko won the decision

| Approach | Privilege needed | Attack surface | Isolation | Verdict |
|---|---|---|---|---|
| Docker Socket Bind (`/var/run/docker.sock`) | No `privileged`, but socket = **root on host** | Full daemon control, any container/image | None — socket is root-equivalent | ❌ Worst for multi-tenant |
| Docker-in-Docker (DinD) | `privileged = true` | Nested daemon, kernel capabilities | Weak — privileged container | ❌ Kernel escape risk |
| Kaniko | Runs as container, **no daemon** | Userspace file operations only | Container-level isolation | ✅ Best for self-hosted CI |

Kaniko ka core security property:

> **Docker daemon build path mein nahi hai.** Iska matlab `/etc/docker/daemon.json` ke `insecure-registries` Kaniko ko affect nahi karte. Agar tumhara registry HTTP pe hai ya self-signed cert use karta hai, toh Kaniko-side flags chahiye — daemon.json se kaam nahi chalega. Verify exact flag names for your pinned Kaniko version on docs.

### Kaniko image structure

```text
gcr.io/kaniko-project/executor:v1.23.2
├── /kaniko/executor        ← main build binary
├── /kaniko/warmer          ← cache warming utility
├── /kaniko/executor_debug  ← debug variant with shell
└── /busybox                ← minimal utilities (in debug image)
```

Two image variants:

| Variant | Use | Caveat |
|---|---|---|
| `executor:v1.23.2` | Production builds, no shell | Cannot debug interactively |
| `executor:v1.23.2-debug` | Troubleshooting, has shell | Larger attack surface, not for prod templates |

**Pin to specific version.** Verify current stable tag on Kaniko releases page before adopting. Never use `:latest`.

### Kaniko internal flow

```text
Dockerfile
    │
    ▼
┌─────────────────────┐
│  Parse Dockerfile   │
│  → ordered commands │
│  → build context    │
└──────────┬──────────┘
           │
           ▼
┌─────────────────────┐
│  For each instruction│
│  ┌───────────────┐  │
│  │ Execute in    │  │
│  │ userspace     │  │
│  │ (no runc)     │  │
│  └───────┬───────┘  │
│          │          │
│          ▼          │
│  ┌───────────────┐  │
│  │ Snapshot      │  │
│  │ rootfs delta  │  │
│  │ (changed files│  │
│  │  from prev    │  │
│  │  layer)       │  │
│  └───────┬───────┘  │
│          │          │
│          ▼          │
│  ┌───────────────┐  │
│  │ Hash content  │  │
│  │ → layer digest│  │
│  └───────┬───────┘  │
│          │          │
│          ▼          │
│  ┌───────────────┐  │
│  │ Check cache   │  │
│  │ hit?          │  │
│  │ → skip push   │  │
│  │ → reuse layer │  │
│  └───────┬───────┘  │
│          │          │
│          ▼          │
│  ┌───────────────┐  │
│  │ Push layer    │  │
│  │ to registry   │  │
│  └───────────────┘  │
└──────────┬──────────┘
           │
           ▼
┌─────────────────────┐
│  Assemble manifest  │
│  + config blob      │
│  → push to          │
│    --destination    │
└─────────────────────┘
```

### Snapshot modes

Kaniko ke paas multiple snapshot strategies hain. Exact flag names aur behavior **verify on docs for your pinned version**:

| Mode | Concept | Trade-off |
|---|---|---|
| `full` | Har step pe poora rootfs snapshot | Accurate but slow, memory heavy |
| `time` | File modification time se changed files detect karo | Faster, but edge cases with same-second writes |
| `redo` | Previous layers re-apply, sirf current step snapshot | Balanced, commonly recommended |

Flag example (verify syntax):

```bash
--snapshot-mode=redo
```

### `--use-new-run` flag

Kuch Kaniko versions mein ek experimental flag hai jo `RUN` instructions ko alag tarike se execute karta hai. **Verify on docs** — ye flag version-specific hai aur behavior change ho sakta hai.

### Provenance / attestation

Kaniko ke paas SLSA-style provenance generation ka kuch support hai, lekin ye area rapidly evolving hai. **Overclaim mat karo.** Verify on docs whether your pinned version supports:

- `--attest` flags
- SLSA provenance attestations
- Build provenance in OCI annotations

Agar supported nahi hai, toh Day 5 scope mein provenance skip karo. Falco/Sigstore signing alag discussion hai (future Day).

---

## 1.2 Multi-stage Dockerfiles — our three apps

### Python FastAPI — vendored wheels, offline build

```dockerfile
# Dockerfile.python
FROM python:3.12-slim AS builder

# Vendor wheels are already in the repo
COPY vendor/ /tmp/vendor/
COPY requirements.txt .

# Offline install — pypi.org blocked from job containers
RUN pip install --no-index --find-links=/tmp/vendor \
    -r requirements.txt \
    --prefix=/install

FROM python:3.12-slim

COPY --from=builder /install /usr/local
COPY app/ /app/

EXPOSE 8000
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
```

> Repo truth (errata #1): actual repo Dockerfile uses `--target=/deps` + `PYTHONPATH=/deps` (user directive — not entrypoint-heavy), `EXPOSE 8080`, UID 10001. Example above is illustrative.

Kaniko build context:

```text
CI job container
    │
    ├── /builds/devsecops-platform/project-alpha/python-fastapi/
    │     ├── Dockerfile.python
    │     ├── vendor/          ← .whl files, committed to repo
    │     ├── requirements.txt
    │     └── app/
    │
    ▼
Kaniko executor
    ├── COPY vendor/ → builder stage
    ├── pip install --no-index --find-links=vendor → /install
    ├── COPY --from=builder /install → final stage
    └── Push layers to gitlab:3050/...
```

Key insight:

> **Vendoring doesn't hide what's inside.** Trivy `fs` scan on `vendor/` will parse `.whl` files and find CVEs in the actual packages. Vendoring solves the egress problem, not the vulnerability problem.

### Java Spring Boot — Maven Central reachable, cache mandatory

```dockerfile
# Dockerfile.java
FROM maven:3.9-eclipse-temurin-17 AS builder

WORKDIR /build
COPY pom.xml .
# Download dependencies first (cache-friendly layer ordering)
RUN mvn -B dependency:go-offline

COPY src/ src/
RUN mvn -B package -DskipTests

FROM eclipse-temurin:17-jre

COPY --from=builder /build/target/app.jar /app/app.jar

EXPOSE 8080
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
```

Kaniko + CI cache interaction:

```text
Problem:
  Maven Central se ~200+ JARs download
  First build: 10+ minutes
  Every subsequent build: re-download if cache missed

Solution:
  1. Kaniko --cache=true --cache-repo=...
     → layer with dependency:go-offline gets cached
     → if pom.xml unchanged, layer reused, 10 min → seconds

  2. CI-level .m2 cache (Day 2 pattern)
     → helps unit_tests job, NOT Kaniko build job
     → Kaniko build context doesn't see .m2 cache
     → Kaniko cache is registry-side, not filesystem-side

  3. Both together:
     unit_tests: .m2 cache → fast test
     kaniko_build: --cache-repo → fast dependency layer
```

Critical distinction:

> **CI `.m2` cache and Kaniko `--cache-repo` are different caching layers.** CI cache helps the test job. Kaniko cache helps the build job. Don't conflate them.

### Go — `FROM scratch`, statically linked

```dockerfile
# Dockerfile.go
FROM golang:1.22-alpine AS builder

WORKDIR /build
# go.sum only exists if you have dependencies.
# stdlib-only app (our go-inventory-service): just COPY go.mod.
COPY go.mod go.sum ./
RUN go mod download

COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o /app/server .

FROM scratch

COPY --from=builder /app/server /server

EXPOSE 8080
ENTRYPOINT ["/server"]
```

> Errata #1 again: repo's `go.mod` is stdlib-only (no go.sum); CI image is `golang:1.24-alpine`. The `COPY go.sum` line above fails on our repo.

Attack surface lesson:

```text
FROM scratch:
  ├── No OS packages
  ├── No package manager
  ├── No shell
  ├── No /etc/passwd
  ├── Trivy image scan finds: Go binary + maybe Go stdlib CVEs
  └── Final image: ~5–15 MB

vs distroless:
  ├── Minimal but has CA certs, timezone data
  ├── Trivy finds: distroless base CVEs (usually few)
  └── Final image: ~20–50 MB

vs alpine:
  ├── musl libc, apk package manager
  ├── Trivy finds: Alpine CVEs (can be many)
  └── Final image: ~30–80 MB
```

Practical trade-off:

| Base | Size | CVE surface | TLS certs | DNS resolution | Use when |
|---|---|---|---|---|---|
| `scratch` | Smallest | Near zero (binary only) | ❌ Must bundle | ❌ Must bundle or use static IPs | Pure API server, no outbound TLS |
| `distroless/static` | Small | Very low | ❌ | ❌ | Similar to scratch but with some structure |
| `distroless/base` | Medium | Low | ✅ | ✅ | Needs outbound HTTPS |
| `alpine` | Small-medium | Medium (Alpine CVEs) | ✅ | ✅ | Need shell for debugging |
| `debian-slim` | Medium | Higher (Debian CVEs) | ✅ | ✅ | Compatibility requirements |

Go app ke liye:

> Agar Go binary ko outbound TLS chahiye (e.g. calling external APIs), toh `scratch` mein CA certs bundle karna padega:
> ```dockerfile
> FROM scratch
> COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/
> COPY --from=builder /app/server /server
> ```
> Nahi toh `x509: certificate signed by unknown authority` milega. Verify on Go docs.

---

## 1.3 Registry auth patterns

### Same-project registry push — `CI_JOB_TOKEN`

GitLab built-in registry ke liye, same project ke pipeline se push:

```text
Username: gitlab-ci-token
Password: $CI_JOB_TOKEN
Registry: gitlab:3050
```

Kaniko auth setup:

```yaml
kaniko_build:
  stage: build
  image: gcr.io/kaniko-project/executor:v1.23.2  # verify current stable
  variables:
    REGISTRY: "gitlab:3050"
    IMAGE_NAME: "$CI_REGISTRY_IMAGE"
  before_script:
    - mkdir -p /kaniko/.docker
    - |
      AUTH=$(printf '%s:%s' "gitlab-ci-token" "$CI_JOB_TOKEN" | base64 | tr -d '\n')
      printf '{"auths":{"%s":{"auth":"%s"}}}' "$REGISTRY" "$AUTH" > /kaniko/.docker/config.json
  script:
    - /kaniko/executor
      --context "$CI_PROJECT_DIR"
      --dockerfile "$CI_PROJECT_DIR/Dockerfile"
      --destination "$IMAGE_NAME:$CI_COMMIT_SHORT_SHA"
      --cache=true
      --cache-repo "$IMAGE_NAME/kaniko-cache"
```

`CI_JOB_TOKEN` characteristics:

| Property | Detail |
|---|---|
| Lifetime | Job ke saath expire hota hai |
| Scope | Sirf us project ke registry path pe push/pull |
| Username | `gitlab-ci-token` |
| Cross-project | ❌ Default restricted (Day 2 job token allowlist) |
| Expiry during build | Agar build token expiry se zyada lamba hai, push fail hoga |

### External registries — `DOCKER_AUTH_CONFIG`

Agar Docker Hub ya ghcr.io se base images pull karni hain:

```yaml
variables:
  DOCKER_AUTH_CONFIG: '{"auths":{"https://index.docker.io/v1/":{"auth":"base64user:pass"}}}'
```

Lekin tumhare case mein:

```text
Docker Hub pulls: ✅ work (egress allows)
gcr.io: ❓ reachability unknown — flag it
Maven Central: ✅ work
pypi.org: ❌ blocked → vendored wheels
```

Kaniko base image pulls Docker Hub se karega agar `FROM python:3.12-slim` hai. Ye egress-filtered network pe kaam karega kyunki Docker Hub reachable hai. Lekin `gcr.io/kaniko-project/executor` khud Kaniko image hai — ye Runner host pe pull hota hai, job container ke andar nahi. Isliye egress filtering job containers pe apply hoti hai, Runner host pe nahi (typically).

### Cross-project pushes — when PAT/deploy token needed

```text
Scenario:
  Project A pipeline wants to push to Project B's registry path

Problem:
  CI_JOB_TOKEN scoped to Project A only
  Project B registry push = 401/403

Solution:
  1. Project B's CI/CD job token allowlist → add Project A
  2. Fine-grained permissions (verify CE availability)
  3. Project access token / deploy token (broader, more secret management)
```

> **Cross-project push with PAT is a smell.** Pehla choice: job token allowlist. PAT sirf tab jab allowlist insufficient ho. Verify exact allowlist configuration on your GitLab CE version docs.

---

## 1.4 Layer caching done right

### `--cache-repo` mechanics

```text
--cache=true --cache-repo=gitlab:3050/devsecops-platform/project-alpha/java-payment-service/kaniko-cache
```

Kaniko cache flow:

```text
Build step: RUN mvn dependency:go-offline
    │
    ▼
Compute layer content hash
    │
    ├── Cache HIT in --cache-repo?
    │     ├── Yes → skip execution, reuse cached layer
    │     └── No → execute, push layer to cache-repo
    │
    ▼
Next step: COPY src/ → always re-executes (source changed)
```

Cache blobs kahan rehte hain:

```text
gitlab:3050/<namespace>/<project>/kaniko-cache/<layer-hash>
```

Ye **registry-side** hai, filesystem-side nahi. Iska matlab:

- Multiple runners share the same cache (same registry)
- Cache survives runner container restarts
- Cache survives VM reboots (registry storage persists)
- Cache corruption = registry-side issue, not local

### Layer ordering — the 10x difference

```dockerfile
# BAD: source changes invalidate everything
COPY . .
RUN pip install -r requirements.txt
RUN mvn package

# GOOD: dependencies first, source last
COPY requirements.txt .
RUN pip install -r requirements.txt    ← cached if reqs unchanged
COPY app/ .                            ← changes here don't invalidate above
RUN uvicorn ...

# GOOD Java:
COPY pom.xml .
RUN mvn dependency:go-offline          ← cached if pom unchanged
COPY src/ src/
RUN mvn package                        ← re-executes on source change
```

Impact:

| Scenario | BAD ordering | GOOD ordering |
|---|---|---|
| Source-only change | Re-download all deps (~10 min Java) | Skip dep layer, only rebuild source (~1 min) |
| Dep change | Re-download all deps | Re-download all deps (unavoidable) |
| Cache cold | Full build | Full build |
| Cache warm + source change | Full build | Partial build |

### `--cache-ttl`

Verify on docs for your pinned Kaniko version. Concept:

```text
--cache-ttl=24h
→ Cache layers older than 24h are evicted
→ Prevents stale cache accumulation
→ Trade-off: more frequent cache misses
```

### Cache corruption / when to nuke

```text
Symptoms:
  - Build fails with unexpected layer mismatch
  - Image runs but behaves strangely
  - Cache hit but layer content seems wrong

Causes:
  - Registry GC partially deleted layers
  - Concurrent builds racing on same cache key
  - Kaniko version upgrade changed hashing

Fix:
  1. Delete cache repo tags:
     use GitLab registry UI/API to delete kaniko-cache tags.
  2. Build with --no-push --cache=false to verify clean build
  3. Re-enable cache after clean build succeeds
```

> **Nuke cache repo sirf tab jab clean build verify ho chuka ho.** Blindly deleting cache = next build slow for everyone.

---

## 1.5 CI job design — production-grade template

### `templates/kaniko-push.yml` for `central-ci-templates`

```yaml
# DevSecOps-Platform/central-ci-templates/templates/kaniko-push.yml

.kaniko-base:
  stage: build
  tags:
    - docker
  image: gcr.io/kaniko-project/executor:v1.23.2  # verify current stable tag
  interruptible: false
  variables:
    REGISTRY_HOST: "gitlab:3050"
    KANIKO_CACHE: "true"
    KANIKO_SNAPSHOT_MODE: "redo"  # verify on docs for pinned version
    DOCKERFILE_PATH: "Dockerfile"
    BUILD_CONTEXT: "$CI_PROJECT_DIR"
  before_script:
    - |
      set -eu
      mkdir -p /kaniko/.docker
      AUTH=$(printf '%s:%s' "gitlab-ci-token" "$CI_JOB_TOKEN" | base64 | tr -d '\n')
      printf '{"auths":{"%s":{"auth":"%s"}}}' "$REGISTRY_HOST" "$AUTH" > /kaniko/.docker/config.json
  script:
    - |
      set -eu

      DEST="${CI_REGISTRY_IMAGE}:${CI_COMMIT_SHORT_SHA}"
      CACHE_REPO="${CI_REGISTRY_IMAGE}/kaniko-cache"

      KANIKO_FLAGS="--context ${BUILD_CONTEXT}"
      KANIKO_FLAGS="${KANIKO_FLAGS} --dockerfile ${BUILD_CONTEXT}/${DOCKERFILE_PATH}"
      KANIKO_FLAGS="${KANIKO_FLAGS} --destination ${DEST}"

      if [ "${KANIKO_CACHE}" = "true" ]; then
        KANIKO_FLAGS="${KANIKO_FLAGS} --cache=true --cache-repo ${CACHE_REPO}"
      fi

      if [ -n "${KANIKO_SNAPSHOT_MODE:-}" ]; then
        KANIKO_FLAGS="${KANIKO_FLAGS} --snapshot-mode=${KANIKO_SNAPSHOT_MODE}"
      fi

      # Add --insecure or --insecure-registry if registry is HTTP
      # VERIFY exact flag for pinned Kaniko version
      # KANIKO_FLAGS="${KANIKO_FLAGS} --insecure-registry ${REGISTRY_HOST}"

      echo "Building: ${DEST}"
      echo "Cache repo: ${CACHE_REPO}"
      echo "Flags: ${KANIKO_FLAGS}"

      /kaniko/executor ${KANIKO_FLAGS}

      echo "Build complete. Digest should be in Kaniko output above."

kaniko_build:
  extends: .kaniko-base
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
    - if: $CI_COMMIT_TAG
    # MR pipelines must NOT push images (Build Once: only main/tag)
```

### Digest capture for Build Once promotion

```text
Problem:
  Kaniko pushes image with tag $CI_COMMIT_SHORT_SHA
  Day 7 deploy needs the DIGEST, not the tag
  Tags are mutable; digests are immutable

Solutions (verify which works with pinned Kaniko):

1. --digest-file=/kaniko/digest.txt (if flag exists)
   Then: cp /kaniko/digest.txt $CI_PROJECT_DIR/image-digest.txt
   artifacts: paths: [image-digest.txt]

2. Parse Kaniko stdout:
   Kaniko output typically includes the pushed digest
   grep + awk to extract

3. Post-build: crane digest $IMAGE_NAME:$CI_COMMIT_SHORT_SHA

4. Use $CI_COMMIT_SHORT_SHA as tag, resolve digest at deploy time
```

Recommended for Day 5:

```yaml
  after_script:
    - |
      DIGEST=$(grep -oP 'sha256:[a-f0-9]+' /kaniko/build.log 2>/dev/null || echo "")
      if [ -n "$DIGEST" ]; then
        echo "$DIGEST" > image-digest.txt
        echo "Captured digest: $DIGEST"
      else
        echo "WARNING: Could not capture digest. Check Kaniko output format."
      fi
  artifacts:
    when: always
    paths:
      - image-digest.txt
    expire_in: 30 days
```

> **Verify the exact digest capture mechanism for your pinned Kaniko version.**

### DAG placement

```text
unit_tests ──► kaniko_build ──► trivy_image_scan
    │              │                    │
    │              │                    ▼
    │              │              deploy-dev (Day 6/7)
    │              │
    │              ▼
    │         (push to registry)
    │
    ▼
(coverage artifacts for Sonar)
```

```yaml
kaniko_build:
  needs:
    - job: unit_tests
      artifacts: false  # ordering dependency, test artifacts not needed
```

### MR pipelines must NOT push

```yaml
rules:
  - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
  - if: $CI_COMMIT_TAG
```

Agar MR pe Dockerfile verify karna zaroori ho:

```yaml
kaniko_dry_run:
  extends: .kaniko-base
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
  script:
    - /kaniko/executor
      --context "$CI_PROJECT_DIR"
      --dockerfile "$CI_PROJECT_DIR/Dockerfile"
      --no-push
      --cache=false
      --snapshot-mode=redo
```

`--no-push` verify on docs. Ye Dockerfile parse + build verify karta hai bina registry push ke.

---

## 1.6 Registry namespace caveat — CE built-in registry

GitLab built-in registry path constraint:

```text
✅ Valid:
  gitlab:3050/devsecops-platform/project-alpha/java-payment-service:sha-abc123
  gitlab:3050/devsecops-platform/project-alpha/java-payment-service/kaniko-cache:layer-hash

❌ Invalid:
  gitlab:3050/apps/foo:latest
  gitlab:3050/my-random-image:v1
```

> Repository path must start with `<namespace>/<project>`. Standalone names rejected. Verify exact constraint on your GitLab CE version docs.

Multi-image-per-repo layout:

```text
Project: devsecops-platform/project-alpha
Registry paths:
  /devsecops-platform/project-alpha/java-payment-service:sha-abc123
  /devsecops-platform/project-alpha/java-payment-service/kaniko-cache:deadbeef
  /devsecops-platform/project-alpha/python-fastapi:sha-def456
  /devsecops-platform/project-alpha/go-service:sha-ghi789
```

Per-service path manually construct karo:

```yaml
variables:
  SERVICE_NAME: "java-payment-service"
  FULL_IMAGE: "$CI_REGISTRY_IMAGE/$SERVICE_NAME"
```

> ⚠️ **Verify:** kya GitLab CE built-in registry project ke andar sub-paths allow karta hai? Kuch versions mein `$CI_REGISTRY_IMAGE` hi maximum path hota hai. **Verify on docs.**

### `:latest` vs digest — cardinality trap

```text
:latest tag:
  - Mutable
  - Points to whatever was pushed last
  - Deploy using :latest = non-reproducible
  - Two builds pushing :latest concurrently = race

sha-abc123 tag:
  - Semi-immutable (convention: don't move)
  - Traceable to commit

sha256:digest:
  - Truly immutable
  - Content-addressed
  - Build Once: deploy by digest, not tag
```

### Registry cleanup

```text
Problem:
  Kaniko cache layers accumulate
  Old SHA tags pile up
  16GB VM disk fills

Solutions:
  1. GitLab registry retention policies (verify CE availability)
  2. Scheduled cleanup job: delete tags older than N days, GC registry storage
  3. Kaniko --cache-ttl (verify flag)
  4. Monitor disk: df -h, du -sh /var/opt/gitlab/gitlab-rails/shared/registry/
```

---

## ✅ Topic 1 — Key Takeaways / Interview Questions

### Key takeaways

1. Kaniko = daemonless, userspace build. No Docker daemon in path. `daemon.json` irrelevant.
2. Security: beats DinD (privileged) and socket bind (root-on-host).
3. Multi-stage + dependency-first layer ordering = 10x cache benefit.
4. `CI_JOB_TOKEN` + `gitlab-ci-token` = zero-secret same-project push.
5. Cross-project push = job token allowlist first, PAT is a smell.
6. Digest capture for Build Once promotion. Verify exact mechanism per Kaniko version.
7. MR pipelines must NOT push. `--no-push` for Dockerfile validation only.
8. Registry paths: `namespace/project/...` constraint. Verify on CE docs.
9. `--cache-repo` is registry-side, shared across runners. Different from CI `.m2` cache.
10. Pin Kaniko image. Verify flags against pinned docs. Never from memory.

### Interview questions

**Q1. Kaniko vs DinD vs socket bind — security comparison?**
Kaniko: no daemon, userspace only. DinD: privileged container, kernel escape risk. Socket bind: root-on-host equivalent. Kaniko wins for multi-tenant self-hosted CI.

**Q2. Kaniko `daemon.json` insecure-registries kyun ignore karta hai?**
Kyunki Docker daemon build path mein nahi hai. Kaniko registry se directly HTTP/HTTPS talk karta hai. Insecure/HTTP registry ke liye Kaniko-side flags chahiye — verify exact flag for pinned version.

**Q3. `--cache-repo` vs CI `.m2` cache — difference?**
`--cache-repo` registry-side layer cache, Kaniko build job ke liye. `.m2` cache filesystem-side, unit_tests job ke liye. Dono alag jobs, alag layers.

**Q4. Build Once promote anywhere — Kaniko se kaise ensure kare?**
Sirf main/tag pipelines push karte hain. Digest capture karo. Deploy mein digest pin karo, tag nahi. MR pipelines `--no-push` ya skip.

**Q5. Go `FROM scratch` image mein Trivy kya find karega?**
Bahut kam. No OS packages. Maybe Go stdlib CVEs in binary. Attack surface near zero. Lekin TLS certs nahi hain — outbound HTTPS break. Verify Go docs for cert bundling.

---

# 📘 TOPIC 2 — Trivy: Dependency, Filesystem, Config & Image Scanning

## 2.1 Trivy kya hai

Trivy ek Go binary hai (Aquasecurity) jo multiple targets scan karta hai:

```text
Trivy Scanner
├── Vulnerability DB (CVE/advisory data)
│     ├── Source: NVD, Debian, Red Hat, GitHub Advisories, etc.
│     ├── Updated multiple times per day
│     └── Delivered as OCI artifact (default: ghcr.io)
│
├── Scan Modes
│     ├── fs      — filesystem/source tree
│     ├── image   — container image (OS + language packages)
│     ├── config  — IaC/misconfig (Dockerfile, K8s YAML, Terraform)
│     ├── repo    — remote git repo (not needed in CI)
│     └── rootfs  — mounted rootfs
│
└── Output
      ├── table (human)
      ├── json (machine)
      ├── sarif (SARIF standard)
      └── gitlab (GitLab-specific report format — verify CE availability)
```

### Vulnerability DB delivery — egress filter problem

```text
Default behavior:
  Trivy downloads DB from ghcr.io/aquasecurity/trivy-db
  → Egress-filtered network: ghcr.io reachability UNKNOWN
  → If blocked: Trivy fails or uses stale cached DB

Mirror options:
  → TRIVY_DB_REPOSITORY env var (VERIFY exact variable name on current docs)
  → Pre-download DB and mount as volume
  → Internal OCI registry mirror
  → Cached DB in CI artifact

DO NOT assume the variable name from memory.
Verify on Trivy docs for your pinned version.
```

Production pattern for egress-filtered setup:

```text
Option A: Pre-download DB
  1. On a machine with internet access:
     trivy image --download-db-only
  2. Copy DB to internal location
  3. In CI: mount DB or set mirror env var
  4. Schedule weekly DB refresh from internal mirror

Option B: Internal registry mirror
  1. Mirror ghcr.io/aquasecurity/trivy-db to gitlab:3050/...
  2. Set Trivy to use internal mirror
  3. VERIFY exact configuration on docs

Option C: Accept stale DB with warning
  1. Trivy uses cached DB from previous run
  2. --skip-db-update if DB pre-loaded
  3. Risk: missing recent CVEs
```

> **Flag it in your architecture doc:** ghcr.io reachability is unknown. Before Day 5 lab, verify: `curl -sI https://ghcr.io/v2/` from a job container. If blocked, implement Option A or B.

### Pin Trivy image

```yaml
image: aquasec/trivy:0.58.1  # verify current stable version
```

Never `:latest`. Verify release notes for breaking changes between versions.

---

## 2.2 Scan modes — when to use each

| Mode | Target | When in CI | What it finds |
|---|---|---|---|
| `fs` | Source tree / lockfiles / vendored wheels | MR pipeline, pre-build | Dependency CVEs from `requirements.txt`, `pom.xml`, `go.sum`, vendored `.whl` files |
| `image` | Built container image | Post-Kaniko, pre-deploy | OS package CVEs + language package CVEs in final image |
| `config` | Dockerfile, K8s YAML, docker-compose, Terraform | Parallel to builds | Misconfigurations: root user, missing healthcheck, `privileged: true` |
| `repo` | Remote git repo | Not needed in CI | Same as `fs` but fetches remotely |

### Vendored wheels — Trivy parses them

```text
vendor/
  ├── fastapi-0.115.6-py3-none-any.whl
  ├── pydantic-2.14.4-py3-none-any.whl
  └── ...

Trivy fs scan on vendor/:
  → Parses .whl metadata
  → Identifies package names + versions
  → Matches against vulnerability DB
  → Reports CVEs
```

### `fs` vs `image` — different results

```text
fs scan (source tree):
  Finds: CVEs in declared dependencies
  Misses: CVEs in base image OS packages

image scan (built image):
  Finds: CVEs in OS packages + language packages IN the image
  Misses: CVEs in dependencies not in final image
```

---

## 2.3 CI job design — three jobs or one?

Recommended: THREE separate jobs (deps fs, config, image):

```text
MR Pipeline:
  trivy_deps (fs, .pre, needs []) | trivy_config (.pre, needs [])

Main/Tag Pipeline:
  trivy_deps + trivy_config
  → kaniko_build
  → trivy_image (needs kaniko_build)
```

### `trivy_deps` — filesystem scan

```yaml
trivy_deps:
  stage: .pre
  needs: []
  tags: [docker]
  image: aquasec/trivy:0.58.1  # verify current stable
  variables:
    TRIVY_DB_REPOSITORY: ""  # VERIFY: internal mirror if ghcr.io blocked
  script:
    - |
      set -eu
      trivy fs \
        --scanners vuln \
        --severity HIGH,CRITICAL \
        --ignore-unfixed \
        --format json \
        --output trivy-deps.json \
        --exit-code 1 \
        .
  artifacts:
    when: always
    paths: [trivy-deps.json]
    expire_in: 7 days
  allow_failure: true  # Day 3 policy: report-only initially
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

### `trivy_image` — post-build image scan

```yaml
trivy_image:
  stage: scan
  needs:
    - job: kaniko_build
      artifacts: false
  tags: [docker]
  image: aquasec/trivy:0.58.1
  before_script:
    - mkdir -p /trivy/.docker
    - |
      AUTH=$(printf '%s:%s' "gitlab-ci-token" "$CI_JOB_TOKEN" | base64 | tr -d '\n')
      printf '{"auths":{"%s":{"auth":"%s"}}}' "gitlab:3050" "$AUTH" > /trivy/.docker/config.json
  script:
    - |
      set -eu
      IMAGE="gitlab:3050/${CI_PROJECT_PATH}:${CI_COMMIT_SHORT_SHA}"
      echo "Scanning: ${IMAGE}"
      trivy image \
        --severity HIGH,CRITICAL \
        --ignore-unfixed \
        --format json \
        --output trivy-image.json \
        --exit-code 1 \
        "${IMAGE}"
  artifacts:
    when: always
    paths: [trivy-image.json]
    expire_in: 7 days
  allow_failure: true
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
    - if: $CI_COMMIT_TAG
```

### `trivy_config` — Dockerfile + K8s YAML misconfig scan

```yaml
trivy_config:
  stage: .pre
  needs: []
  tags: [docker]
  image: aquasec/trivy:0.58.1
  script:
    - |
      set -eu
      trivy config \
        --severity HIGH,CRITICAL \
        --format json \
        --output trivy-config.json \
        --exit-code 1 \
        .
  artifacts:
    when: always
    paths: [trivy-config.json]
    expire_in: 7 days
  allow_failure: true
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

### `--exit-code 1` semantics

| Exit code | Meaning |
|---|---|
| 0 | No findings at specified severity |
| 1 | Findings detected at specified severity |
| Other | Error (DB download fail, auth fail, etc.) |

### `--severity HIGH,CRITICAL`

Gate on HIGH,CRITICAL initially. Expand to MEDIUM after baseline stabilized.

### `--ignore-unfixed` — the silent norm problem

```text
--ignore-unfixed:
  Skips vulnerabilities where NO fix version is available

Rationale:
  Reduces noise. If upstream hasn't fixed it, you can't bump.

Trade-off:
  SILENT on unpatchable-but-known issues.
  A CRITICAL CVE with no fix → invisible in report.

Danger:
  If EVERYTHING is ignored-unfixed, your "green" scan is hollow.

Policy:
  Use --ignore-unfixed for gating.
  BUT also run a separate report WITHOUT --ignore-unfixed for visibility.
  Track unfixed CRITICALs in a separate baseline.
```

```yaml
# Gating job: ignore unfixed
trivy_image_gate:
  script:
    - trivy image --ignore-unfixed --severity HIGH,CRITICAL --exit-code 1 ...

# Visibility job: show everything
trivy_image_full:
  script:
    - trivy image --severity HIGH,CRITICAL --format json --output full-report.json ...
  allow_failure: true
```

### Output formats

| Format | Use | CE rendering |
|---|---|---|
| `table` | Human-readable in job logs | ✅ visible in CI log |
| `json` | Machine parsing, artifact storage | ❌ raw JSON, no UI |
| `sarif` | SARIF standard, IDE/tool integration | ❌ **GitLab CE does NOT natively render SARIF** |
| `gitlab` | GitLab-specific container scanning report | Verify CE availability |

> **GitLab CE reality:** Native SARIF display, container scanning dashboards = paid/Ultimate. CE mein Trivy report sirf JSON artifact hai. **Verify on docs** whether `--format gitlab` works on CE.

---

## 2.4 Gate policy — report-only → baseline → hard gate

```text
Phase 1: Report-only (Day 3/4 policy)
  allow_failure: true
  Reports uploaded as artifacts
  No pipeline blocking

Phase 2: Baseline
  Triage all HIGH/CRITICAL findings
  .trivyignore for confirmed false positives / accepted risks
  Unfixed CRITICALs tracked separately

Phase 3: Hard gate
  allow_failure: false
  --exit-code 1 blocks pipeline
  New HIGH/CRITICAL without ignore = pipeline fail
  Weekly review of ignore file
```

### `.trivyignore` format

```text
# .trivyignore
# Format: CVE ID or vulnerability ID, one per line. Comments start with #

# CVE-2024-XXXXX — flask 3.0.0 — fixed in 3.0.1 — ticket SEC-142 — expiry 2025-03-01
CVE-2024-XXXXX

# GHSA-xxxx-xxxx-xxxx — pydantic — unfixed upstream — ticket SEC-155 — expiry 2025-06-01
GHSA-xxxx-xxxx-xxxx
```

> **Do NOT invent CVE IDs.** Entries must have: ticket reference, expiry date, owner, reason.

### Suppression discipline

| Rule | Why |
|---|---|
| Never suppress whole package family | `flask*` ignore = blindfold |
| Path-level ignores > global | scope ignores narrowly |
| Every suppression has owner + expiry + reason | Accountability |
| Weekly review of `.trivyignore` | Entries expire, get fixed, or re-triaged |
| Count tracked ignores | If ignore file > 50 entries, baseline is broken |

### Noise triage workflow

```text
Trivy finds HIGH/CRITICAL
        │
        ▼
1. Is it REACHABLE?
   ├── Build-time only dep → lower priority
   ├── Test-only dep → lower priority
   └── Runtime dep (in final image) → HIGH priority
        │
        ▼
2. Is exploit KNOWN IN WILD?
   └── Check advisory (don't invent)
        │
        ▼
3. Is FIXED VERSION AVAILABLE?
   ├── Yes → bump dependency, rebuild
   └── No → .trivyignore with expiry + ticket
```

---

## 2.5 Template artifact: `templates/trivy.yml`

```yaml
# DevSecOps-Platform/central-ci-templates/templates/trivy.yml

.trivy-base:
  tags: [docker]
  image: aquasec/trivy:0.58.1  # verify current stable
  interruptible: true
  variables:
    TRIVY_SEVERITY: "HIGH,CRITICAL"
    TRIVY_IGNORE_UNFIXED: "true"
    TRIVY_DB_REPOSITORY: ""  # VERIFY: internal mirror if ghcr.io blocked
    TRIVY_CACHE_DIR: "$CI_PROJECT_DIR/.trivy-cache"
  cache:
    key:
      prefix: trivy
    paths:
      - $CI_PROJECT_DIR/.trivy-cache
  artifacts:
    when: always
    expire_in: 7 days

trivy_deps:
  extends: .trivy-base
  stage: .pre
  needs: []
  script:
    - |
      set -eu
      trivy fs \
        --scanners vuln \
        --severity "${TRIVY_SEVERITY}" \
        --ignore-unfixed="${TRIVY_IGNORE_UNFIXED}" \
        --cache-dir "${TRIVY_CACHE_DIR}" \
        --format json \
        --output trivy-deps.json \
        --exit-code 1 \
        .
  artifacts:
    paths: [trivy-deps.json]
  allow_failure: true
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH

trivy_image:
  extends: .trivy-base
  stage: scan
  needs:
    - job: kaniko_build
      artifacts: false
  before_script:
    - mkdir -p /trivy/.docker
    - |
      AUTH=$(printf '%s:%s' "gitlab-ci-token" "$CI_JOB_TOKEN" | base64 | tr -d '\n')
      printf '{"auths":{"%s":{"auth":"%s"}}}' "gitlab:3050" "$AUTH" > /trivy/.docker/config.json
  script:
    - |
      set -eu
      IMAGE="gitlab:3050/${CI_PROJECT_PATH}:${CI_COMMIT_SHORT_SHA}"
      trivy image \
        --severity "${TRIVY_SEVERITY}" \
        --ignore-unfixed="${TRIVY_IGNORE_UNFIXED}" \
        --cache-dir "${TRIVY_CACHE_DIR}" \
        --format json \
        --output trivy-image.json \
        --exit-code 1 \
        "${IMAGE}"
  artifacts:
    paths: [trivy-image.json]
  allow_failure: true
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
    - if: $CI_COMMIT_TAG

trivy_config:
  extends: .trivy-base
  stage: .pre
  needs: []
  script:
    - |
      set -eu
      trivy config \
        --severity "${TRIVY_SEVERITY}" \
        --cache-dir "${TRIVY_CACHE_DIR}" \
        --format json \
        --output trivy-config.json \
        --exit-code 1 \
        .
  artifacts:
    paths: [trivy-config.json]
  allow_failure: true
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

---

## ✅ Topic 2 — Key Takeaways / Interview Questions

### Key takeaways

1. Trivy DB comes from external infra (ghcr.io by default). Egress-filtered networks need mirror/pre-load. **Verify exact env var on docs.**
2. Three scan modes in CI: `fs` (deps), `image` (built artifact), `config` (Dockerfile/YAML).
3. Vendoring solves egress, not vulnerability. Trivy parses vendored wheels.
4. `--ignore-unfixed` reduces noise but hides unpatchable CRITICALs. Run separate full report.
5. Gate policy: report-only → baseline → hard gate. Same DNA as Day 4 Sonar rollout.
6. `.trivyignore` entries must have ticket ref + expiry + owner. Never bare CVE.
7. GitLab CE does NOT natively render SARIF or container scanning dashboards. Reports are JSON artifacts.
8. Pin Trivy image. Verify flags against pinned docs.

### Interview questions

**Q1. Trivy `fs` scan vs `image` scan — kya difference?**
`fs` source tree/lockfiles scan karta hai (declared deps). `image` built container scan karta hai (actual shipped packages + OS). Results can differ.

**Q2. Vendored wheels — Trivy pakadega?**
Haan. Trivy `.whl` metadata parse karta hai. Vendoring egress solve karta hai, vulnerability nahi.

**Q3. `--ignore-unfixed` ka danger?**
Unpatchable CRITICALs silently hidden. Green scan hollow ho jata hai. Separate full report rakho visibility ke liye.

**Q4. Trivy DB egress-filtered network pe kaise?**
Mirror/pre-load DB. Verify exact env var name on current Trivy docs. Don't assume.

**Q5. GitLab CE mein Trivy report kaise dikhega?**
JSON artifact. No native SARIF rendering. No security dashboard. Parse manually or use external tooling.

---

# 📘 TOPIC 3 — Kubescape: K8s Manifest (IaC) Security Pre-Deploy

## 3.1 Kubescape kya hai

Kubescape ek OSS scanner hai (ARMO) jo Kubernetes manifests, Helm charts, Kustomize overlays, aur Dockerfiles ko security frameworks ke against scan karta hai.

```text
Kubescape Scanner
├── Input
│     ├── K8s YAML manifests (k8s/ directory)
│     ├── Helm charts (helm template output)
│     ├── Kustomize overlays
│     ├── Dockerfiles
│     └── Live cluster (operator mode — NOT Day 5 scope)
│
├── Frameworks (verify current list on docs)
│     ├── NSA-CISA
│     ├── MITRE ATT&CK
│     ├── CIS Kubernetes Benchmark
│     ├── SOC2
│     └── PCI
│
├── Controls (~200+, verify exact count on docs)
│
└── Output
      ├── JSON report
      ├── HTML report
      └── Exit code based on --fail-threshold
```

> **Verify current framework list and control count on Kubescape docs for your pinned version.**

### Pin Kubescape image

```yaml
image: quay.io/kubescape/kubescape:v3.0.0  # verify current stable
```

> ⚠️ **Egress check needed:** quay.io reachability unverified on the shared server (Docker Hub OK, ghcr.io unknown, quay.io unknown). Test-pull the image on the runner/host before relying on it — if blocked, mirror it into `gitlab:3050/...` (e.g. with crane/skopeo) or use the Trivy `config` mode as the interim scanner.

Never `:latest`. Verify release notes.

---

## 3.2 How it works — manifest scanning flow

```text
k8s/
  ├── deployment.yaml
  ├── service.yaml
  ├── configmap.yaml
  ├── networkpolicy.yaml
  └── rbac/
        ├── role.yaml
        └── rolebinding.yaml

        │
        ▼
┌─────────────────────────┐
│  Kubescape CLI          │
│  Parse YAML manifests   │
│  → Identify resource    │
│    kinds                │
│  → Match against        │
│    framework controls   │
│  → Score each resource  │
│  → Aggregate score      │
└────────────┬────────────┘
             │
             ▼
┌─────────────────────────┐
│  --fail-threshold N     │
│  Score < N → exit 1     │
│  Score >= N → exit 0    │
└─────────────────────────┘
```

### `--fail-threshold` semantics

```text
--fail-threshold 80:
  Overall score < 80 → exit code 1 (fail)
  Overall score >= 80 → exit code 0 (pass)

This is WHOLE-RUN score, not per-severity.
Verify exact flag behavior on docs for pinned version.
```

### Exceptions mechanism

```text
Format: verify exact mechanism on docs
  → Could be --exceptions flag with YAML/JSON file
  → Could be inline annotations
  → Could be control-ID based exclusion

Every exception must have:
  - Control ID
  - Resource name/kind
  - Reason
  - Ticket reference
  - Expiry date
```

> **Verify exact exception file format and flag on Kubescape docs for your pinned version.**

---

## 3.3 CI job design — Day 5 scope

Day 5 = pre-deploy YAML scan only. NOT in-cluster operator.

```text
Day 5 (this guide):
  kubescape scan on k8s/ manifests
  needs: [] (pure repo scan)
  allow_failure: true (report-only initially)

Day 9 (NOT Day 5):
  Kubescape operator in-cluster
  Watches live pods, runtime drift
```

### Template: `templates/kubescape.yml`

```yaml
# DevSecOps-Platform/central-ci-templates/templates/kubescape.yml

.kubescape-base:
  tags: [docker]
  image: quay.io/kubescape/kubescape:v3.0.0  # verify current stable + egress
  interruptible: true
  variables:
    KUBESCAPE_FRAMEWORK: "nsa"  # verify framework identifier on docs
    KUBESCAPE_FAIL_THRESHOLD: "80"  # verify flag on docs
    KUBESCAPE_EXCEPTIONS_FILE: ""  # optional, verify format on docs
  artifacts:
    when: always
    expire_in: 7 days

kubescape_scan:
  extends: .kubescape-base
  stage: .pre
  needs: []
  script:
    - |
      set -eu
      K8S_DIR="k8s"
      if [ ! -d "$K8S_DIR" ]; then
        echo "No k8s/ directory found. Skipping Kubescape scan."
        exit 0
      fi
      EXCEPT_FLAG=""
      if [ -n "${KUBESCAPE_EXCEPTIONS_FILE:-}" ] && [ -f "$KUBESCAPE_EXCEPTIONS_FILE" ]; then
        EXCEPT_FLAG="--exceptions $KUBESCAPE_EXCEPTIONS_FILE"
      fi
      # VERIFY exact flags on docs for pinned version
      kubescape scan \
        --framework "${KUBESCAPE_FRAMEWORK}" \
        --fail-threshold "${KUBESCAPE_FAIL_THRESHOLD}" \
        --format json \
        --output kubescape-report.json \
        ${EXCEPT_FLAG} \
        "${K8S_DIR}/"
      echo "Kubescape scan complete. Report: kubescape-report.json"
  artifacts:
    paths: [kubescape-report.json]
  allow_failure: true
  rules:
    - if: $CI_PIPELINE_SOURCE == "merge_request_event"
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

### DAG placement

```text
Push / MR
    │
    ├──► gitleaks_gate (.pre, needs [])
    ├──► trivy_deps (.pre, needs [])
    ├──► trivy_config (.pre, needs [])
    ├──► kubescape_scan (.pre, needs [])  ← PARALLEL, pure repo scan
    │
    ▼
    lint → unit_tests → kaniko_build → trivy_image → sonar_scan
```

---

## 3.4 Findings people actually get wrong

### `allowPrivilegeEscalation: false` vs `privileged: true`

```yaml
# WRONG — people confuse these
securityContext:
  privileged: true               # ← FULL container privilege
  allowPrivilegeEscalation: false  # ← contradicts privileged: true
```

```text
privileged: true
  → Container gets ALL capabilities
  → Can access host devices
  → Seccomp/AppArmor disabled
  → Kubescape flags this as CRITICAL

allowPrivilegeEscalation: false
  → Prevents setuid/setgid binaries from escalating
  → Does NOT prevent privileged: true
  → Different control entirely
```

### `readOnlyRootFilesystem`

```yaml
# GOOD
securityContext:
  readOnlyRootFilesystem: true
  runAsNonRoot: true
  runAsUser: 10001
  allowPrivilegeEscalation: false
  capabilities:
    drop: ["ALL"]
```

App needs to write logs? → mount `emptyDir` for `/tmp` or `/var/log` — don't disable the read-only root fs.

### `runAsNonRoot` vs UID 10001 pattern

```dockerfile
FROM python:3.12-slim
RUN useradd -r -u 10001 appuser
USER appuser
```

```yaml
securityContext:
  runAsNonRoot: true
  runAsUser: 10001
```

Mismatch (Dockerfile UID 10001, manifest runAsUser: 0) = security context bypassed — Kubescape flags it.

### PodDisruptionBudget / NetworkPolicy — noise vs signal

```text
Day 5 (kind, single service): accept MEDIUM findings, track them.
Day 7+ (prod-like): elevate to hard gate.
Don't block Day 5 on PDB/NetworkPolicy.
```

### Kubescape vs OPA/conftest vs Checkov

| Tool | Primary focus | Strength | When to add |
|---|---|---|---|
| **Kubescape** | K8s manifests, frameworks baked in | Fast adoption, built-in controls | Day 5 — primary YAML scanner |
| **OPA/conftest** | Custom policy engine (Rego) | Flexible, custom rules | Day 8+ — when controls insufficient |
| **Checkov** | Terraform + K8s + Dockerfile + cloud | Broad coverage | If Terraform/cloud enters picture |
| **Trivy config** | Dockerfile + K8s YAML | Already in pipeline | Supplementary on K8s YAML |

---

## 3.5 Kubescape Operator boundary — do NOT blur

```text
Day 5 scope:
  ┌─────────────────────────────────┐
  │  kubescape scan (CLI)           │
  │  Input: k8s/ YAML files         │
  │  When: CI pipeline, pre-deploy  │
  │  Gate: --fail-threshold         │
  └─────────────────────────────────┘

Day 9 scope (NOT Day 5):
  ┌─────────────────────────────────┐
  │  kubescape operator (in-cluster)│
  │  Input: live pods, nodes, RBAC  │
  │  When: continuous, post-deploy  │
  │  Failure modes: operator crash, │
  │  drift-detection lag, API reach │
  └─────────────────────────────────┘
```

---

## 3.6 Gate policy — report-only → baseline → hard gate

```text
Phase 1: Report-only
  allow_failure: true; review findings; no blocking

Phase 2: Baseline
  Triage; exceptions with ticket refs + expiry
  --fail-threshold tuned to current score

Phase 3: Hard gate
  allow_failure: false
  Threshold raised; new violations fail the pipeline
  Weekly exception review
```

### "Gate on NEW violations, baseline known ones"

```text
Problem: legacy manifests have 30 findings; hard gate = instant fail.
Solution:
  1. Run scan, note current score (e.g. 72)
  2. Set --fail-threshold 70 (baseline)
  3. New violations drag score below 70 → fail
  4. Gradually raise as team fixes issues
  5. Exceptions for accepted risks with expiry
```

---

## 3.7 Finding → exception flow

```text
Kubescape finds: "Container runs as root"
        │
        ▼
1. Verify: real?
   ├── Yes → FIX the manifest
   └── No (false positive) → step 2
        │
        ▼
2. Acceptable risk?
   ├── Yes → exceptions file: control ID + resource + reason + ticket + expiry + owner
   └── No → FIX
        │
        ▼
3. Weekly exception review: expired entries re-triaged; fixed resources cleaned
```

> **Verify exact exception file format and flag on Kubescape docs for your pinned version.**

---

## ✅ Topic 3 — Key Takeaways / Interview Questions

### Key takeaways

1. Kubescape Day 5 = pre-deploy YAML scan only. NOT operator. NOT runtime.
2. Frameworks: NSA-CISA, MITRE ATT&CK, CIS, SOC2, PCI — verify list on docs.
3. `--fail-threshold` = whole-run score gate. Verify per-severity options on docs.
4. Common findings: `privileged: true`, missing `readOnlyRootFilesystem`, `runAsNonRoot` inconsistency.
5. Gate policy: report-only → baseline → hard gate.
6. Exceptions must have control ID + ticket + expiry + owner.
7. Kubescape vs OPA/conftest: Kubescape = K8s-first baked frameworks; OPA = custom policy engine.
8. Trivy config overlaps with Kubescape on K8s YAML. Run both, gate on Kubescape.

### Interview questions

**Q1. Kubescape operator vs CLI scan — difference?**
CLI = pre-deploy YAML scan, deterministic, CI-friendly. Operator = in-cluster, watches live pods, runtime drift. Day 5 = CLI only.

**Q2. `privileged: true` vs `allowPrivilegeEscalation: false` — confuse kyun hote hain?**
Different controls. `privileged: true` = full kernel access. `allowPrivilegeEscalation: false` = prevents setuid escalation.

**Q3. Legacy manifests mein 30 findings hain. Hard gate kaise introduce karoge?**
Baseline approach: current score pe threshold set karo, new violations block karo, gradually raise.

**Q4. Kubescape vs Checkov vs OPA — positioning?**
Kubescape = K8s-first. Checkov = broad IaC. OPA = custom policy engine.

**Q5. `readOnlyRootFilesystem: true` lagane se app break ho gayi. Kya karoge?**
App writes → mount `emptyDir` for write paths. Don't disable readOnlyRootFilesystem.

---

# 🎯 Top 5 Interview Gotchas for Day 5

## Gotcha 1: Kaniko ignores `/etc/docker/daemon.json`

```text
Junior assumption:
  Registry HTTP pe hai → daemon.json mein insecure-registries → Kaniko kaam karega

Reality:
  Kaniko mein Docker daemon nahi hai.
  daemon.json build path mein nahi hai.
  Insecure/HTTP registry → Kaniko-side flags chahiye.
  Verify exact flag for pinned Kaniko version on docs.
```

Interview answer: Kaniko daemonless hai. Docker daemon configuration irrelevant hai. Registry connectivity Kaniko ke apne flags se handle hoti hai.

---

## Gotcha 2: Trivy `--ignore-unfixed` se green scan hollow ho sakta hai

```text
Junior assumption:
  --ignore-unfixed lagao → noise khatam → green pipeline → done

Reality:
  Unpatchable CRITICAL CVEs silently hidden.
  Green ka matlab kuch nahi agar sab ignore hai.
  Separate full report rakho visibility ke liye.
```

Interview answer: `--ignore-unfixed` gating ke liye useful hai, lekin visibility ke liye bina iske report bhi chahiye. Unfixed CRITICALs ko track karo.

---

## Gotcha 3: Vendored wheels don't hide vulnerabilities from Trivy

```text
Junior assumption:
  pypi.org blocked → vendor/ wheels commit kar do → Trivy kya karega?

Reality:
  Trivy fs scan vendor/ ko parse karta hai.
  .whl metadata se package name + version nikalta hai.
  CVE matching hota hai.
  Vendoring egress solve karta hai, vulnerability nahi.
```

Interview answer: Vendoring supply chain ka egress problem solve karta hai. Vulnerability problem nahi. Trivy vendored wheels parse karta hai.

---

## Gotcha 4: GitLab CE built-in registry path = `namespace/project` prefix

```text
Junior assumption:
  kaniko --destination gitlab:3050/apps/foo:v1

Reality:
  Built-in registry paths must start with <namespace>/<project>.
  Standalone names rejected. Verify on your CE version docs.
```

Interview answer: `gitlab:3050/devsecops-platform/project-alpha/service-name:tag` valid hai. `gitlab:3050/apps/foo` invalid hai. Project prefix mandatory hai.

---

## Gotcha 5: Kubescape `--fail-threshold` whole-run score hai, per-severity nahi

```text
Junior assumption:
  --fail-threshold 80 → CRITICAL findings ignore ho jayenge agar score 80+ hai

Reality:
  Ek CRITICAL misconfig score girata hai.
  100 MEDIUM findings + score 85 + ek naya CRITICAL → 75 → fail.

Per-severity gating: verify on docs for pinned version.
```

Interview answer: `--fail-threshold` whole-run score hai. Per-severity gates verify karo pinned docs pe. Day 5 mein report-only se shuru karo.

---

# 🧪 30–45 Minute Lab Exercise

> ⚠️ Errata fixes applied to the lab below (see top): (a) remove `templates/gitleaks.yml` includes until Day 4 Lab exists; (b) `pip install ... pytest` → use vendored pytest / `python -m pytest`; (c) repo Dockerfiles ≠ examples; (d) `quay.io` / `ghcr.io` test-pull FIRST.

## Part 1 — Kaniko build + digest capture (10 min)

### Step 1: Pick ONE app

Python FastAPI recommended (lightest, vendored deps, fastest build).

### Step 2: Ensure template is available

Commit `templates/kaniko-push.yml` to central-ci-templates (Topic 1). Tag `v1.1.0`, push the tag.

### Step 3: Consumer `.gitlab-ci.yml`

```yaml
include:
  - project: DevSecOps-Platform/central-ci-templates
    ref: v1.1.0
    file:
      - templates/kaniko-push.yml

stages:
  - test
  - build

unit_tests:
  stage: test
  image: python:3.12-slim
  script:
    - pip install --no-index --find-links=vendor -r requirements.txt
    - python -m pytest -q

kaniko_build:
  extends: .kaniko-base
  needs:
    - job: unit_tests
      artifacts: false
```

Push to `main`. Observe kaniko_build push to `gitlab:3050/...` and note the digest from the job log.

---

## Part 2 — Trivy image scan (10 min)

### Step 1: Verify ghcr.io reachability

```yaml
trivy_reachability_check:
  stage: test
  needs: []
  image: curlimages/curl:8.9.1  # verify tag
  script:
    - curl -sI --connect-timeout 5 https://ghcr.io/v2/ || echo "ghcr.io BLOCKED"
  allow_failure: true
```

If blocked → mirror DB (Option A/B from Topic 2) and set the mirror variable (verify exact name on docs).

### Step 2: Add Trivy template

Commit `templates/trivy.yml` (Topic 2.5). Tag v1.1.0. Update consumer includes.

### Step 3: Run `trivy_image`

Push to `main`. Expect Debian base findings (python:3.12-slim = Debian bookworm) + vendored package findings. Triage ONE real finding honestly (bump base image vs `.trivyignore` + ticket).

### Step 4: Test `--ignore-unfixed`

Run with and without the flag; compare reports; understand what disappears.

---

## Part 3 — Kubescape manifest scan (10 min)

### Step 1: Deliberately-failing `k8s/deployment.yaml`

```yaml
securityContext:
  privileged: true          # ← DELIBERATELY BAD
  runAsUser: 0              # ← root
  # readOnlyRootFilesystem missing
  # allowPrivilegeEscalation missing
  # capabilities not dropped
```

### Step 2: Add `templates/kubescape.yml`, push, observe report

### Step 3: Exception or fix

Either add an exception with control ID + ticket + expiry (verify format on docs), or fix the manifest properly:

```yaml
securityContext:
  privileged: false
  runAsNonRoot: true
  runAsUser: 10001
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities:
    drop: ["ALL"]
  seccompProfile:
    type: RuntimeDefault
```

### Step 4: Flip `allow_failure` and prove the build blocks

Set `allow_failure: false` → push bad manifest → pipeline FAILS (CE: protected main + Pipelines must succeed). Restore to report-only.

---

## Part 4 — Integrate all three apps (10 min)

Repeat Parts 1–3 for Java and Go apps. Go is the interesting one: `FROM scratch` image → Trivy finds (near) nothing OS-level; `go.sum` absent; `go build` offline. Base image choice = attack surface = scan results.

---

# 🧠 Day 5 Final Mental Model

```text
Kaniko = daemonless build, registry-side cache, digest for promotion
Trivy = multi-mode scanner, DB reachability is YOUR problem on filtered nets
Kubescape = pre-deploy YAML gate, NOT operator, framework-scored

Build Once:
  main/tag → kaniko push → digest captured
  dev/stage/prod → deploy same digest, never rebuild

Gate maturity:
  Gitleaks = hard gate day 1
  Trivy / Kubescape / SonarQube = report-only → baseline → hard gate

Egress reality:
  pypi.org blocked → vendor wheels
  ghcr.io unknown → verify Trivy DB mirror
  quay.io unknown → verify Kubescape image pull
  Docker Hub OK / Maven Central OK

CE reality:
  No SARIF rendering; reports = JSON artifacts; gate = pipeline status + protected branches
```

Save-worthy one-liner:

> **Kaniko builds without a daemon, Trivy scans without assuming internet, Kubescape gates without touching the cluster — and all three report into a CE pipeline that blocks via status, not dashboards.**
