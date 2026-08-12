import hashlib
from pathlib import Path
import os
import re

from sqlalchemy import create_engine, text


SCHEMA_PATH = Path(__file__).resolve().parent / "sql" / "0001_positions.sql"
MIGRATION_NAME = "0001_positions"


def _checksum(schema_path: Path) -> str:
    return hashlib.sha256(schema_path.read_bytes()).hexdigest()


def _make_idempotent(statement: str) -> str:
    stripped = statement.lstrip()
    if stripped.upper().startswith("CREATE TABLE ") and " IF NOT EXISTS " not in stripped.upper():
        return re.sub(r"^CREATE TABLE\s+", "CREATE TABLE IF NOT EXISTS ", statement, count=1, flags=re.IGNORECASE)
    return statement


def bootstrap_database(db_url: str | None = None, schema_path: Path = SCHEMA_PATH) -> None:
    target_url = db_url or os.getenv("DB_URL")
    if target_url is None:
        raise RuntimeError("DB_URL environment variable is not set")

    checksum = _checksum(schema_path)
    sql_text = schema_path.read_text(encoding="utf-8")
    statements = [_make_idempotent(statement.strip()) for statement in sql_text.split(";") if statement.strip()]

    engine = create_engine(target_url)
    with engine.begin() as connection:
        connection.execute(
            text(
                """
                CREATE TABLE IF NOT EXISTS schema_migrations (
                    name TEXT PRIMARY KEY,
                    checksum TEXT NOT NULL,
                    applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
                )
                """
            )
        )

        applied_checksum = connection.execute(
            text("SELECT checksum FROM schema_migrations WHERE name = :name"),
            {"name": MIGRATION_NAME},
        ).scalar_one_or_none()

        if applied_checksum == checksum:
            return

        if applied_checksum is not None and applied_checksum != checksum:
            raise RuntimeError(f"Migration {MIGRATION_NAME} has changed; manual intervention required")

        for statement in statements:
            connection.exec_driver_sql(statement)

        connection.execute(
            text(
                """
                INSERT INTO schema_migrations (name, checksum)
                VALUES (:name, :checksum)
                ON CONFLICT (name) DO UPDATE SET checksum = EXCLUDED.checksum, applied_at = NOW()
                """
            ),
            {"name": MIGRATION_NAME, "checksum": checksum},
        )


if __name__ == "__main__":
    bootstrap_database()