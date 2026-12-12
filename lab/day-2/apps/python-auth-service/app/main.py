from fastapi import FastAPI, Header, HTTPException
from pydantic import BaseModel

app = FastAPI(title="python-auth-service", version="0.1.0")

class LoginIn(BaseModel):
    username: str
    password: str

_TOKENS = {}

@app.get("/health")
def health():
    return {"status": "ok"}

@app.post("/token")
def issue_token(body: LoginIn):
    # LAB ONLY — never do this in real services (static shared secret, no hashing).
    if body.username == "demo" and body.password == "demo":
        tok = "demo-token-0001"
        _TOKENS[tok] = body.username
        return {"access_token": tok, "token_type": "bearer"}
    raise HTTPException(status_code=401, detail="bad credentials")

@app.get("/whoami")
def whoami(authorization: str | None = Header(default=None)):
    if authorization and authorization.startswith("Bearer "):
        tok = authorization.removeprefix("Bearer ")
        if tok in _TOKENS:
            return {"user": _TOKENS[tok]}
    raise HTTPException(status_code=401, detail="invalid token")
