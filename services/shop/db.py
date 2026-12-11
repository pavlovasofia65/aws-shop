import pymysql
from pymysql.cursors import DictCursor
from config import settings


def get_connection(use_db: bool = True):
    return pymysql.connect(
        host=settings.DB_HOST,
        port=settings.DB_PORT,
        user=settings.DB_USER,
        password=settings.DB_PASSWORD,
        database=settings.DB_NAME if use_db else None,
        charset="utf8mb4",
        cursorclass=DictCursor,
        autocommit=False,
    )

def init_db():
    conn = get_connection(use_db=False)
    try:
        with conn.cursor() as cur:
            cur.execute(
                f"CREATE DATABASE IF NOT EXISTS `{settings.DB_NAME}` "
                "CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
            )
        conn.commit()
    finally:
        conn.close()

    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute(
                """
                CREATE TABLE IF NOT EXISTS orders (
                    order_id VARCHAR(64) PRIMARY KEY,
                    user_id VARCHAR(64) NOT NULL,
                    product_id VARCHAR(64) NOT NULL,
                    qty INT NOT NULL,
                    status VARCHAR(32) NOT NULL,
                    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
                ) ENGINE=InnoDB;
                """
            )
            cur.execute(
                """
                CREATE TABLE IF NOT EXISTS tx_log (
                    tx_id VARCHAR(64) PRIMARY KEY,
                    user_id VARCHAR(64) NOT NULL,
                    product_id VARCHAR(64) NOT NULL,
                    qty INT NOT NULL,
                    amount INT NOT NULL,
                    phase VARCHAR(32) NOT NULL,
                    decision VARCHAR(16) NULL,
                    warehouse_ack BOOLEAN NOT NULL DEFAULT FALSE,
                    bank_ack BOOLEAN NOT NULL DEFAULT FALSE,
                    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
                ) ENGINE=InnoDB;
                """
            )
        conn.commit()
    finally:
        conn.close()

def reset_shop():
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute("DELETE FROM orders;")
            cur.execute("DELETE FROM tx_log;")
        conn.commit()
    finally:
        conn.close()