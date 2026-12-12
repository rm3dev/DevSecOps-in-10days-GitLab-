# =============================================================================
# GitLab Omnibus config — DevSecOps Lab
# Memory-tuned for a 16 GB VM + Built-in Container Registry enabled
# =============================================================================

external_url 'http://gitlab'

# --- Built-in Container Registry -------------------------------------------
registry_external_url 'http://gitlab:5050'
gitlab_rails['registry_enabled'] = true
gitlab_rails['registry_host'] = 'gitlab'
gitlab_rails['registry_port'] = '5050'
gitlab_rails['registry_api_url'] = 'http://gitlab:5050'
gitlab_rails['registry_issuer'] = 'gitlab-issuer'

# --- Memory tuning (saves ~2-3 GB vs defaults) ------------------------------
puma['workers'] = 2            # default 3
puma['min_threads'] = 1
puma['max_threads'] = 5        # default 16
sidekiq['max_concurrency'] = 5 # default 20
prometheus_monitoring['enable'] = false
gitlab_rails['env'] = 'production'
