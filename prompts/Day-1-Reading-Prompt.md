# 📝 Prompt Used — Day 1 Reading

> Saved for reference. Used to generate Day-1-Reading.md.

---

Act as a Senior DevSecOps Architect. Write a comprehensive, deep-dive study guide for my 2–3 hour commute. I already know bit basic Git and intermediate Linux/Docker, so skip beginner definitions but keep need to know basis and focus on internal architecture, workflows, ASCII diagrams, configuration examples, and real-world production pitfalls.

language keep hinglish/ techbical english easily understandable use tables for comparisosn

Cover these 4 topics in detail:

### 1. Git for Enterprise CI/CD & DevSecOps

- **Trunk-Based Development vs. GitFlow:** Why enterprise CI/CD prefers short-lived feature branches and a single `main` branch for "Build Once, Promote Anywhere."

- **Git Internals & Commit History:** How Git stores blobs/trees/commits by SHA, and why deleting a hardcoded secret in a new commit still leaves it exposed in Git history (how tools like Gitleaks catch this).

- **`git merge` vs. `git rebase`:** How each affects the commit graph and CI triggers before a Merge Request (MR).

- **Git Tags:** How annotated/lightweight tags work and how pipelines use them to trigger production promotions.

### 2. Self-Hosted GitLab CE & Built-in Container Registry Internals

- **GitLab Omnibus Architecture:** Explain how Nginx, Puma, Sidekiq, Gitaly, Redis, and PostgreSQL interact inside the GitLab container when a developer pushes code or triggers a pipeline.

- **Memory Optimization (`gitlab.rb`):** Why GitLab consumes so much RAM by default, and how tuning Puma workers, Sidekiq concurrency, and Prometheus reduces memory usage from 6GB+ down to ~2.5GB.

- **Built-in Container Registry:** How image paths map to GitLab Groups/Subgroups/Projects, and how `CI_JOB_TOKEN` handles authentication automatically during a pipeline run.

### 3. GitLab Runner Architecture & Executors

- **Runner Communication Flow:** Explain the long-polling (pull) mechanism between GitLab Runner and GitLab Server, and how `config.toml` manages runner registration and concurrency.

- **Executors Compared:** Shell vs. Docker vs. Kubernetes executors.

- **Under the Hood of the Docker Executor:** Explain step-by-step what happens when a job starts (how the Runner container uses the host Docker daemon to spawn helper and build containers, mount volumes, and share workspaces).

- **Building Containers in CI:** Compare Docker-in-Docker (`dind`), Docker Socket Binding (`/var/run/docker.sock`), and Kaniko (daemonless/rootless)—focusing on security risks and performance.

### 4. Docker Networking Traps in Self-Hosted CI/CD

- **Custom Bridge Networks & DNS:** How Docker's embedded DNS resolves container names (`gitlab`, `sonarqube`, `vault`).

- **The "Spawned Job Container" Network Trap:** Explain why a GitLab Runner on a custom Docker network can reach `http://gitlab`, but the ephemeral job container it spawns fails to resolve `gitlab`, `sonarqube`, or `vault` (defaulting to the `bridge` network).

- **The Fix:** Show the exact `config.toml` (`network_mode`, `extra_hosts`, and `volumes`) configurations needed so all CI jobs seamlessly communicate with self-hosted services and the Container Registry.

Format the guide clearly with ASCII architecture diagrams, code/config blocks, and a "Key Takeaways / Interview Questions" summary at the end of each section.

---

*Saved on 2026-12-08*
