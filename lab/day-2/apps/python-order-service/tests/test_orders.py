from fastapi.testclient import TestClient
from app.main import app

client = TestClient(app)

def test_health():
    assert client.get("/health").json() == {"status": "ok"}

def test_seed_order_present():
    r = client.get("/orders")
    assert r.status_code == 200
    assert any(o["id"] == 1000 for o in r.json())

def test_create_and_get_order():
    r = client.post("/orders", json={"sku": "SKU-123", "qty": 3})
    assert r.status_code == 201
    oid = r.json()["id"]
    assert client.get(f"/orders/{oid}").json()["sku"] == "SKU-123"

def test_get_missing_order_404():
    assert client.get("/orders/999999").status_code == 404
