import os

class Settings:
    APP_PORT: int = int(os.getenv("BANK_PORT", "8082"))
    DB_HOST: str = os.getenv("DB_HOST", "localhost")
    DB_PORT: int = int(os.getenv("DB_PORT", "3306"))
    DB_NAME: str = os.getenv("BANK_DB_NAME", "bank")
    DB_USER: str = os.getenv("DB_USER", "admin")
    DB_PASSWORD: str = os.getenv("DB_PASSWORD", "changeme")

settings = Settings()