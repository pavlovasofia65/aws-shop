import os

class Settings:
    APP_PORT: int = int(os.getenv("SHOP_PORT", "8080"))
    DB_HOST: str = os.getenv("DB_HOST", "localhost")
    DB_PORT: int = int(os.getenv("DB_PORT", "3306"))
    DB_NAME: str = os.getenv("SHOP_DB_NAME", "shop")
    DB_USER: str = os.getenv("DB_USER", "admin")
    DB_PASSWORD: str = os.getenv("DB_PASSWORD", "changeme")

    WAREHOUSE_URL: str = os.getenv("WAREHOUSE_URL", "http://localhost:8081")
    BANK_URL: str = os.getenv("BANK_URL", "http://localhost:8082")

    S3_BUCKET: str = os.getenv("S3_BUCKET", "")
    AWS_REGION: str = os.getenv("AWS_REGION", "us-east-1")

    RETRY_INTERVAL_SEC: int = int(os.getenv("RETRY_INTERVAL_SEC", "5"))
    HTTP_TIMEOUT_SEC: float = float(os.getenv("HTTP_TIMEOUT_SEC", "3.0"))

    @property
    def decision_delay(self) -> int:
        return int(os.getenv("DECISION_DELAY", "0"))


settings = Settings()