from fastapi import FastAPI, HTTPException
from pydantic import BaseModel
import itertools, threading

app = FastAPI(title="python-order-service", version="0.1.0")

class OrderIn(BaseModel):
    sku: str
    qty: int

_lock = threading.Lock()
_seq = itertools.count(1001)
_orders = [
    {"id": 1000, "sku": "SKU-DEMO", "qty": 2},
]

@app.get("/health")
def health():
    return {"status": "ok"}

@app.get("/orders")
def list_orders():
    return _orders

@app.post("/orders", status_code=201)
def create_order(order: OrderIn):
    with _lock:
        rec = {"id": next(_seq), "sku": order.sku, "qty": order.qty}
        _orders.append(rec)
    return rec

@app.get("/orders/{order_id}")
def get_order(order_id: int):
    for o in _orders:
        if o["id"] == order_id:
            return o
    raise HTTPException(status_code=404, detail="order not found")
