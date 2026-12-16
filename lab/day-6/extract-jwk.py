#!/usr/bin/env python3
"""Pick GitLab's RS256 signing key from JWKS and write a single-key JWK file."""
import json, sys

src = sys.argv[1] if len(sys.argv) > 1 else "/tmp/gitlab-jwks.json"
dst = sys.argv[2] if len(sys.argv) > 2 else "/tmp/gitlab-signing-key.jwk"
doc = json.load(open(src))
keys = doc.get("keys", doc if isinstance(doc, list) else [])

cands = [k for k in keys
         if k.get("kty") == "RSA"
         and k.get("use", "sig") in ("sig", None)
         and k.get("alg", "RS256").upper() == "RS256"
         and "n" in k and "e" in k]
if not cands:
    sys.exit("NO usable RS256 RSA signing key in " + src + " — paste what the endpoint returned")
chosen = cands[0]
out = {"kty": "RSA", "use": "sig", "alg": "RS256", "n": chosen["n"], "e": chosen["e"]}
if chosen.get("kid"):
    out["kid"] = chosen["kid"]
json.dump(out, open(dst, "w"), indent=1)
print(f"wrote {dst}  kid={chosen.get('kid')}  n_bytes={(len(chosen['n'])*6)//8}")
