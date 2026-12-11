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
                CREATE TABLE IF NOT EXISTS products (
                    product_id VARCHAR(64) PRIMARY KEY,
                    name VARCHAR(255) NOT NULL,
                    price INT NOT NULL,
                    stock INT NOT NULL,
                    CHECK (stock >= 0)
                ) ENGINE=InnoDB;
                """
            )
            cur.execute(
                """
                CREATE TABLE IF NOT EXISTS tx_reservations (
                    tx_id VARCHAR(64) PRIMARY KEY,
                    product_id VARCHAR(64) NOT NULL,
                    qty INT NOT NULL,
                    state VARCHAR(32) NOT NULL,
                    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
                ) ENGINE=InnoDB;
                """
            )
            cur.execute("SELECT COUNT(*) AS cnt FROM products;")
            if cur.fetchone()["cnt"] == 0:
                cur.execute(
                    """
                    INSERT INTO products (product_id, name, price, stock)
                    VALUES ('p1', 'Зарядна станція', 1000, 10);
                    """
                )
        conn.commit()
    finally:
        conn.close()


def reset_warehouse():
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute("DELETE FROM tx_reservations;")
            cur.execute(
                """
                INSERT INTO products (product_id, name, price, stock)
                VALUES ('p1', 'Зарядна станція', 1000, 10)
                ON DUPLICATE KEY UPDATE
                    name = VALUES(name),
                    price = VALUES(price),
                    stock = VALUES(stock);
                """
            )
        conn.commit()
    finally:
        conn.close()