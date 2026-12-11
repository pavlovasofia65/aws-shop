import os

class Settings:
    APP_PORT: int = int(os.getenv("WAREHOUSE_PORT", "8081"))
    DB_HOST: str = os.getenv("DB_HOST", "localhost")
    DB_PORT: int = int(os.getenv("DB_PORT", "3306"))
    DB_NAME: str = os.getenv("WAREHOUSE_DB_NAME", "warehouse")
    DB_USER: str = os.getenv("DB_USER", "admin")
    DB_PASSWORD: str = os.getenv("DB_PASSWORD", "changeme")

settings = Settings()