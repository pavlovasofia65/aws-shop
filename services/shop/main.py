import asyncio
import json
import os
import uuid
from datetime import datetime, timezone
from typing import Any, Optional

import boto3
from botocore.exceptions import BotoCoreError, ClientError
from fastapi import FastAPI, HTTPException, status
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
import httpx
import pymysql

from config import settings
from db import get_connection, init_db, reset_shop

UNIT_PRICE_P1 = 1000

app = FastAPI(title="Shop 2PC Coordinator")

_background_tasks: set[asyncio.Task] = set()


class CreateOrderRequest(BaseModel):
    user: str = Field(..., min_length=1)
    product: str = Field(..., min_length=1)
    qty: int = Field(..., gt=0)


def _get_s3_client():
    kwargs: dict[str, Any] = {"region_name": settings.AWS_REGION}
    return boto3.client("s3", **kwargs)


def upload_receipt_to_s3(order_id: str, user_id: str, product_id: str, qty: int, amount: int) -> None:
    if not settings.S3_BUCKET:
        return

    payload = {
        "order_id": order_id,
        "user": user_id,
        "product": product_id,
        "qty": qty,
        "amount": amount,
        "status": "CONFIRMED",
        "confirmed_at": datetime.now(timezone.utc).isoformat(),
    }
    key = f"receipts/{order_id}.json"
    client = _get_s3_client()
    client.put_object(
        Bucket=settings.S3_BUCKET,
        Key=key,
        Body=json.dumps(payload, ensure_ascii=False, indent=2).encode("utf-8"),
        ContentType="application/json",
    )


def _update_tx_log(
    tx_id: str,
    *,
    phase: Optional[str] = None,
    decision: Optional[str] = None,
    warehouse_ack: Optional[bool] = None,
    bank_ack: Optional[bool] = None,
) -> None:
    fields: list[str] = []
    params: list[Any] = []

    if phase is not None:
        fields.append("phase = %s")
        params.append(phase)
    if decision is not None:
        fields.append("decision = %s")
        params.append(decision)
    if warehouse_ack is not None:
        fields.append("warehouse_ack = %s")
        params.append(warehouse_ack)
    if bank_ack is not None:
        fields.append("bank_ack = %s")
        params.append(bank_ack)

    if not fields:
        return

    params.append(tx_id)
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                f"UPDATE tx_log SET {', '.join(fields)} WHERE tx_id = %s;",
                tuple(params),
            )
        conn.commit()
    finally:
        conn.close()


def _set_order_status(order_id: str, order_status: str) -> None:
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                "UPDATE orders SET status = %s WHERE order_id = %s;",
                (order_status, order_id),
            )
        conn.commit()
    finally:
        conn.close()


async def _call_prepare(client: httpx.AsyncClient, url: str, payload: dict[str, Any]) -> tuple[bool, Optional[str], bool]:
    try:
        resp = await client.post(url, json=payload)
        if resp.status_code >= 500:
            return False, "service_error", False
        data = resp.json()
        if resp.status_code == 200 and data.get("vote") == "YES":
            return True, None, True
        return False, data.get("reason", "rejected"), True
    except httpx.HTTPError:
        return False, "unreachable", False


async def _send_phase2_once(
    client: httpx.AsyncClient,
    tx_id: str,
    decision: str,
    need_wh: bool,
    need_bank: bool,
) -> tuple[bool, bool]:
    endpoint = "commit" if decision == "COMMIT" else "abort"
    wh_done = not need_wh
    bank_done = not need_bank

    async def _call_participant(base_url: str, path: str) -> bool:
        try:
            resp = await client.post(f"{base_url.rstrip('/')}{path}")
            return resp.status_code == 200
        except httpx.HTTPError:
            return False

    tasks = []
    if need_wh:
        tasks.append(("wh", _call_participant(settings.WAREHOUSE_URL, f"/tx/{tx_id}/{endpoint}")))
    if need_bank:
        tasks.append(("bank", _call_participant(settings.BANK_URL, f"/tx/{tx_id}/{endpoint}")))

    if tasks:
        results = await asyncio.gather(*(coro for _, coro in tasks))
        for (name, _), ok in zip(tasks, results):
            if name == "wh" and ok:
                wh_done = True
            if name == "bank" and ok:
                bank_done = True

    _update_tx_log(
        tx_id,
        warehouse_ack=True if wh_done else None,
        bank_ack=True if bank_done else None,
        phase="DONE" if (wh_done and bank_done) else "DECIDED",
    )
    return wh_done, bank_done


async def _retry_phase2_until_done(tx_id: str, decision: str) -> None:
    while True:
        conn = get_connection(use_db=True)
        try:
            with conn.cursor() as cur:
                cur.execute(
                    "SELECT warehouse_ack, bank_ack, phase FROM tx_log WHERE tx_id = %s;",
                    (tx_id,),
                )
                row = cur.fetchone()
        finally:
            conn.close()

        if not row or row["phase"] == "DONE" or (row["warehouse_ack"] and row["bank_ack"]):
            return

        async with httpx.AsyncClient(timeout=settings.HTTP_TIMEOUT_SEC) as client:
            wh_done, bank_done = await _send_phase2_once(
                client,
                tx_id=tx_id,
                decision=decision,
                need_wh=not bool(row["warehouse_ack"]),
                need_bank=not bool(row["bank_ack"]),
            )

        if wh_done and bank_done:
            return

        await asyncio.sleep(settings.RETRY_INTERVAL_SEC)


def _schedule_retry(tx_id: str, decision: str) -> None:
    task = asyncio.create_task(_retry_phase2_until_done(tx_id, decision))
    _background_tasks.add(task)
    task.add_done_callback(_background_tasks.discard)

# відновлення координатора
async def recover_transactions() -> None:
    conn = get_connection(use_db=True)
    # шукає не виконані замовлення
    try:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT tx_id, decision, phase, warehouse_ack, bank_ack
                FROM tx_log
                WHERE phase != 'DONE';
                """
            )
            rows = cur.fetchall()
    finally:
        conn.close()
    # якщо рішення немає, абортуємо замовлення
    for row in rows:
        tx_id = row["tx_id"]
        decision = row["decision"]
        if decision is None:
            decision = "ABORT"
            _update_tx_log(tx_id, decision=decision, phase="DECIDED")
            _set_order_status(tx_id, "FAILED")
        _schedule_retry(tx_id, decision)


@app.on_event("startup")
async def on_startup():
    init_db()
    await recover_transactions()


@app.post("/orders")
async def create_order(req: CreateOrderRequest):
    tx_id = str(uuid.uuid4())
    amount = req.qty * UNIT_PRICE_P1

    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                """
                INSERT INTO orders (order_id, user_id, product_id, qty, status)
                VALUES (%s, %s, %s, %s, 'PENDING');
                """,
                (tx_id, req.user, req.product, req.qty),
            )
            cur.execute(
                """
                INSERT INTO tx_log (tx_id, user_id, product_id, qty, amount, phase, decision)
                VALUES (%s, %s, %s, %s, %s, 'STARTED', NULL);
                """,
                (tx_id, req.user, req.product, req.qty, amount),
            )
        conn.commit()
    finally:
        conn.close()
    # перша фаза: підготовка, голоси від банку та складу
    async with httpx.AsyncClient(timeout=settings.HTTP_TIMEOUT_SEC) as client:
        wh_task = _call_prepare(
            client,
            f"{settings.WAREHOUSE_URL.rstrip('/')}/tx/{tx_id}/prepare",
            {"product": req.product, "qty": req.qty},
        )
        bank_task = _call_prepare(
            client,
            f"{settings.BANK_URL.rstrip('/')}/tx/{tx_id}/prepare",
            {"user": req.user, "amount": amount},
        )
        (wh_yes, wh_reason, wh_reachable), (bank_yes, bank_reason, bank_reachable) = await asyncio.gather(
            wh_task, bank_task
        )

    delay = int(os.getenv("DECISION_DELAY", "0"))
    if delay > 0:
        await asyncio.sleep(delay)
    # друга фаза: коміт або абортування
    both_reachable = wh_reachable and bank_reachable
    if both_reachable and wh_yes and bank_yes:
        decision = "COMMIT"
    else:
        decision = "ABORT"

    _update_tx_log(tx_id, decision=decision, phase="DECIDED")

    if decision == "COMMIT":
        final_order_status = "CONFIRMED"
        response_code = status.HTTP_201_CREATED
        response_body: dict[str, Any] = {"order_id": tx_id, "status": "CONFIRMED"}
    else:
        final_order_status = "FAILED"
        if not both_reachable:
            response_code = status.HTTP_503_SERVICE_UNAVAILABLE
            response_body = {"error": "service_unavailable", "order_id": tx_id}
        elif not wh_yes and wh_reason == "out_of_stock":
            response_code = status.HTTP_409_CONFLICT
            response_body = {"error": "out_of_stock", "order_id": tx_id}
        elif not bank_yes and bank_reason == "insufficient_funds":
            response_code = status.HTTP_402_PAYMENT_REQUIRED
            response_body = {"error": "insufficient_funds", "order_id": tx_id}
        else:
            response_code = status.HTTP_409_CONFLICT
            response_body = {"error": wh_reason or bank_reason or "aborted", "order_id": tx_id}

    _set_order_status(tx_id, final_order_status)

    if decision == "COMMIT":
        try:
            upload_receipt_to_s3(
                order_id=tx_id,
                user_id=req.user,
                product_id=req.product,
                qty=req.qty,
                amount=amount,
            )
        except (BotoCoreError, ClientError) as exc:
            print(f"[WARN] Failed to upload receipt for {tx_id} to S3: {exc}")

    async with httpx.AsyncClient(timeout=settings.HTTP_TIMEOUT_SEC) as client:
        wh_done, bank_done = await _send_phase2_once(
            client,
            tx_id=tx_id,
            decision=decision,
            need_wh=wh_reachable,
            need_bank=bank_reachable,
        )

    if not (wh_done and bank_done):
        _schedule_retry(tx_id, decision)

    return JSONResponse(status_code=response_code, content=response_body)


@app.get("/orders/{order_id}")
def get_order(order_id: str):
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                """
                SELECT order_id, user_id, product_id, qty, status
                FROM orders
                WHERE order_id = %s;
                """,
                (order_id,),
            )
            row = cur.fetchone()
            if not row:
                raise HTTPException(status_code=404, detail="Order not found")
            return {
                "order_id": row["order_id"],
                "user": row["user_id"],
                "product": row["product_id"],
                "qty": row["qty"],
                "status": row["status"],
            }
    finally:
        conn.close()


@app.get("/state")
async def get_state():
    async with httpx.AsyncClient(timeout=settings.HTTP_TIMEOUT_SEC) as client:
        try:
            wh_resp = await client.get(f"{settings.WAREHOUSE_URL.rstrip('/')}/stock")
            bank_resp = await client.get(f"{settings.BANK_URL.rstrip('/')}/balances")
            wh_resp.raise_for_status()
            bank_resp.raise_for_status()
        except httpx.HTTPError as exc:
            raise HTTPException(status_code=503, detail=f"Failed to fetch state from participants: {exc}")

    stock_data = wh_resp.json().get("stock", {})
    balances_data = bank_resp.json().get("balances", {})

    counts = {"CONFIRMED": 0, "FAILED": 0, "PENDING": 0}
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT status, COUNT(*) AS cnt FROM orders GROUP BY status;")
            for r in cur.fetchall():
                st = r["status"]
                if st in counts:
                    counts[st] = int(r["cnt"])
    finally:
        conn.close()

    return {
        "stock": stock_data,
        "balances": balances_data,
        "orders": counts,
    }


@app.post("/admin/reset")
async def admin_reset():
    async with httpx.AsyncClient(timeout=settings.HTTP_TIMEOUT_SEC) as client:
        try:
            r1 = await client.post(f"{settings.WAREHOUSE_URL.rstrip('/')}/reset")
            r2 = await client.post(f"{settings.BANK_URL.rstrip('/')}/reset")
            r1.raise_for_status()
            r2.raise_for_status()
        except httpx.HTTPError as exc:
            raise HTTPException(status_code=503, detail=f"Failed to reset participants: {exc}")

    reset_shop()
    return {"status": "ok"}