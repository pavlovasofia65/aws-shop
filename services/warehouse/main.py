from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field
import pymysql
from db import get_connection, init_db, reset_warehouse

app = FastAPI(title="Warehouse 2PC Participant")


class PrepareRequest(BaseModel):
    product: str = Field(..., min_length=1)
    qty: int = Field(..., gt=0)


@app.on_event("startup")
def on_startup():
    init_db()


@app.post("/tx/{tx_id}/prepare")
def prepare_tx(tx_id: str, req: PrepareRequest):
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT state FROM tx_reservations WHERE tx_id = %s FOR UPDATE;",
                (tx_id,),
            )
            existing = cur.fetchone()
            if existing:
                if existing["state"] == "PREPARED":
                    conn.commit()
                    return {"vote": "YES"}
                conn.commit()
                return {"vote": "NO", "reason": "already_finalized"}
            #атомарне списання якщо достатньо на складі
            updated = cur.execute(
                """
                UPDATE products
                SET stock = stock - %s
                WHERE product_id = %s AND stock >= %s;
                """,
                (req.qty, req.product, req.qty),
            )
            # якщо не вистачає - абортування, голосуємо NO
            if updated == 0:
                cur.execute(
                    """
                    INSERT INTO tx_reservations (tx_id, product_id, qty, state)
                    VALUES (%s, %s, %s, 'ABORTED');
                    """,
                    (tx_id, req.product, req.qty),
                )
                conn.commit()
                return {"vote": "NO", "reason": "out_of_stock"}
            # резервація товару
            cur.execute(
                """
                INSERT INTO tx_reservations (tx_id, product_id, qty, state)
                VALUES (%s, %s, %s, 'PREPARED');
                """,
                (tx_id, req.product, req.qty),
            )
        conn.commit()
        return {"vote": "YES"}
    except pymysql.MySQLError as exc:
        conn.rollback()
        raise HTTPException(status_code=500, detail=f"DB error during prepare: {exc}")
    finally:
        conn.close()


@app.post("/tx/{tx_id}/commit")
def commit_tx(tx_id: str):
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT state FROM tx_reservations WHERE tx_id = %s FOR UPDATE;",
                (tx_id,),
            )
            row = cur.fetchone()
            if not row:
                conn.rollback()
                raise HTTPException(status_code=404, detail="Transaction not found")

            if row["state"] == "COMMITTED":
                conn.commit()
                return {"state": "COMMITTED"}

            if row["state"] != "PREPARED":
                conn.commit()
                return {"state": row["state"]}

            cur.execute(
                "UPDATE tx_reservations SET state = 'COMMITTED' WHERE tx_id = %s;",
                (tx_id,),
            )
        conn.commit()
        return {"state": "COMMITTED"}
    except HTTPException:
        raise
    except pymysql.MySQLError as exc:
        conn.rollback()
        raise HTTPException(status_code=500, detail=f"DB error during commit: {exc}")
    finally:
        conn.close()


@app.post("/tx/{tx_id}/abort")
def abort_tx(tx_id: str):
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT product_id, qty, state FROM tx_reservations WHERE tx_id = %s FOR UPDATE;",
                (tx_id,),
            )
            row = cur.fetchone()
            if not row:
                conn.rollback()
                raise HTTPException(status_code=404, detail="Transaction not found")

            if row["state"] == "ABORTED":
                conn.commit()
                return {"state": "ABORTED"}

            if row["state"] == "PREPARED":
                cur.execute(
                    """
                    UPDATE products
                    SET stock = stock + %s
                    WHERE product_id = %s;
                    """,
                    (row["qty"], row["product_id"]),
                )
                cur.execute(
                    "UPDATE tx_reservations SET state = 'ABORTED' WHERE tx_id = %s;",
                    (tx_id,),
                )
        conn.commit()
        return {"state": "ABORTED"}
    except HTTPException:
        raise
    except pymysql.MySQLError as exc:
        conn.rollback()
        raise HTTPException(status_code=500, detail=f"DB error during abort: {exc}")
    finally:
        conn.close()


@app.get("/tx/{tx_id}")
def get_tx_state(tx_id: str):
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                "SELECT state FROM tx_reservations WHERE tx_id = %s;",
                (tx_id,),
            )
            row = cur.fetchone()
            if not row:
                raise HTTPException(status_code=404, detail="Transaction not found")
            return {"state": row["state"]}
    finally:
        conn.close()


@app.get("/stock")
def get_stock():
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT product_id, stock FROM products;")
            rows = cur.fetchall()
            return {"stock": {r["product_id"]: r["stock"] for r in rows}}
    finally:
        conn.close()


@app.post("/reset")
def reset_endpoint():
    reset_warehouse()
    return {"status": "ok"}