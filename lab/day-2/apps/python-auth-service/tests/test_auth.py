from fastapi.testclient import TestClient
from app.main import app

client = TestClient(app)

def test_health():
    assert client.get("/health").json() == {"status": "ok"}

def test_login_ok_and_whoami():
    r = client.post("/token", json={"username": "demo", "password": "demo"})
    assert r.status_code == 200
    tok = r.json()["access_token"]
    w = client.get("/whoami", headers={"Authorization": f"Bearer {tok}"})
    assert w.json() == {"user": "demo"}

def test_login_rejected():
    assert client.post("/token", json={"username": "demo", "password": "nope"}).status_code == 401
