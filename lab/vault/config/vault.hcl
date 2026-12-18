storage "raft" {
  path    = "/vault/data"
  node_id = "vault1"
}

listener "tcp" {
  address     = "0.0.0.0:8300"
  tls_disable = true
}

disable_mlock = true
api_addr     = "http://vault:8300"
cluster_addr = "http://vault:8301"
ui           = true

# HCSEC-2026-08 / Vault 2.x: allow unauthenticated generate-root (recovery only; remove at close-out)
enable_unauthenticated_access = ["generate-root"]
