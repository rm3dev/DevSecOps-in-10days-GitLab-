# =============================================================================
# GitLab Omnibus config — DevSecOps Lab (shared-server / "3000 port range" edition)
# Intranet-only. HTTP (no TLS). Access name: gitlab (via /etc/hosts)
# =============================================================================

external_url 'http://gitlab:3000'

# --- SSH of git shell ---------------------------------------------------------
gitlab_rails['gitlab_shell_ssh_port'] = 3001

# --- Built-in Container Registry ----------------------------------------------
registry_external_url 'http://gitlab:3050'
gitlab_rails['registry_enabled'] = true
gitlab_rails['registry_host'] = 'gitlab'
gitlab_rails['registry_port'] = '3050'
gitlab_rails['registry_api_url'] = 'http://gitlab:3050'
gitlab_rails['registry_issuer'] = 'gitlab-issuer'

# --- Memory tuning (saves ~2-3 GB vs defaults) --------------------------------
puma['workers'] = 2            # default 3
puma['min_threads'] = 1
puma['max_threads'] = 5        # default 16
sidekiq['max_concurrency'] = 5 # default 20
prometheus_monitoring['enable'] = false

# --- Intranet-hardening note ---------------------------------------------------
# No TLS here (intranet HTTP lab). Do NOT port-forward 3000/3050 to the internet.
# gitlab_rails['initial_root_password'] is intentionally NOT set here;
# GITLAB_ROOT_PASSWORD env on first boot is what seeds root (see docker-compose.yml).
