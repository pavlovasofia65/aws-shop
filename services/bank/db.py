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
                CREATE TABLE IF NOT EXISTS accounts (
                    user_id VARCHAR(64) PRIMARY KEY,
                    balance INT NOT NULL,
                    CHECK (balance >= 0)
                ) ENGINE=InnoDB;
                """
            )
            cur.execute(
                """
                CREATE TABLE IF NOT EXISTS tx_holds (
                    tx_id VARCHAR(64) PRIMARY KEY,
                    user_id VARCHAR(64) NOT NULL,
                    amount INT NOT NULL,
                    state VARCHAR(32) NOT NULL,
                    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
                ) ENGINE=InnoDB;
                """
            )
            cur.execute("SELECT COUNT(*) AS cnt FROM accounts;")
            if cur.fetchone()["cnt"] == 0:
                users = [(f"u{i}", 1500) for i in range(1, 21)]
                cur.executemany(
                    "INSERT INTO accounts (user_id, balance) VALUES (%s, %s);",
                    users,
                )
        conn.commit()
    finally:
        conn.close()

def reset_bank():
    conn = get_connection(use_db=True)
    try:
        with conn.cursor() as cur:
            cur.execute("DELETE FROM tx_holds;")
            users = [(f"u{i}", 1500) for i in range(1, 21)]
            cur.executemany(
                """
                INSERT INTO accounts (user_id, balance)
                VALUES (%s, %s)
                ON DUPLICATE KEY UPDATE balance = VALUES(balance);
                """,
                users,
            )
        conn.commit()
    finally:
        conn.close()