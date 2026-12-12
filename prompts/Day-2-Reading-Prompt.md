# 📝 Prompt Used — Day 2 Reading

> Saved for reference. For the Day 2 commute guide: GitLab CI/CD core, groups/subgroups, first real pipeline.

---

Act as a Senior DevSecOps Architect. Write a comprehensive, deep-dive study guide for my 2–3 hour commute. I already know the basics of GitLab CI (I completed Day 1: Git internals, GitLab Omnibus architecture, Runner executors, Docker networking), so skip those — but keep need-to-know context where it connects. Focus on internal architecture, workflows, ASCII diagrams, configuration examples, and real-world production pitfalls.

Language: Hinglish + technical English, easily understandable. Use tables for comparisons.

Context (do NOT contradict these — they are my final decisions):
- Self-hosted GitLab CE + built-in registry on 16GB VM (resource-optimized)
- GitLab Runner with Docker executor on custom network (devsecops-net)
- Trunk-based development — "Build Once, Promote Anywhere"
- Kaniko + multi-stage Dockerfiles + --cache for builds
- 3 kind clusters planned (dev/stage/prod), Vault JWT/OIDC later
- Apps will be Python (FastAPI) + Java (Spring Boot, Maven)
- I know Docker networking traps already (custom bridge, embedded DNS, network_mode)

Cover these 3 topics in detail:

### 1. GitLab CI/CD Core — Deep Dive
- **Pipeline anatomy:** stages vs jobs vs pipelines — how Sidekiq creates pipeline objects, job states (pending → created → running → success/failed), and the `include` evaluation order (local vs project vs remote includes)
- **`.gitlab-ci.yml` resolution order:** how GitLab parses the config, what "pipeline could not be created" means internally, CI_CONFIG_PATH vs default path
- **Variables & precedence hierarchy:** default job variables vs project/group CI/CD variables vs instance-level; masked vs protected vs unprotected; file-type variables (e.g. kubeconfig as a variable) — and why variable precedence bites in real pipelines
- **Artifacts vs cache — the real difference:** artifacts = passed between jobs/stages via the GitLab API/Object Store; cache = S3/local, best-effort optimization, cache keys, `cache:policy: pull/push`, `when: always` — what happens on cache corruption/miss

### 2. GitLab Groups, Subgroups & Project Structure for Platform Teams
- **Group → Subgroup → Project hierarchy:** permission inheritance, shared runners vs group runners, CI/CD variable inheritance down the hierarchy (where does a secret belong — group or project?)
- **Registry path mapping:** how `registry.host/group/subgroup/project:tag` works — and the implication for image promotion across dev/stage/prod (same path, different tags, or different paths?)
- **Protected branches & environments:** `main` protection (who can merge/push, allowed to merge = maintainers only), environment-specific approvals, merge request approval rules / approval policies
- **Project vs group-level `CI/CD job token allowlist`** (GitLab 16+ default restriction — cross-project registry pushes)

### 3. Writing Your First Real Pipeline (Hello-World → Maven/Pip build)
- **Minimal working pipeline anatomy:** `stages:`, `default:`, `workflow:rules` (how the whole pipeline is included/excluded), a job with `image:`, `script:`, `rules:` vs legacy `only/except`
- **Pipeline triggers:** push vs MR pipelines vs tags — `CI_PIPELINE_SOURCE` values (push, merge_request_event, tag, web, schedule, trigger) and reading them in `workflow:rules` to avoid duplicate/redundant pipelines
- **Maven/Pip jobs:** caching `~/.m2` and pip wheels correctly (cache keys on lock files), running tests inside CI, artifacts for test reports (JUnit XML shown in MRs)
- **`gitlab-ci.yml` validation & linting:** `/lint` endpoint and rules — the classic "locally valid but pipeline fails" cases

End the guide with:
- ASCII diagrams where valuable
- "Key Takeaways / Interview Questions" at the end of EACH topic
- A final "Top 5 Interview Gotchas for Day 2" section

---

*Saved on 2026-12-08*
