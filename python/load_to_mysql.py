"""
NHS Waiting List Analytics - MySQL Loader
=========================================
Loads data/databricks_data into the nhs_waiting_list_db star schema.

Steps:
    1. Empty the tables, so a re-run replaces the data rather than doubling it
    2. Load the dimensions and NHS England's published totals
    3. Load each fact file into staging, then call its stored procedure
    4. Agree every month in the database to the published totals

Run sql/schema.sql and sql/etl.sql first, then:
    python python/load_to_mysql.py

Connection settings come from environment variables or a .env file (see .env.example):
    DB_HOST, DB_PORT, DB_USER, DB_PASSWORD, DB_NAME
"""

import logging
import os
from pathlib import Path

import mysql.connector
import pandas as pd
from dotenv import load_dotenv

ROOT_DIR = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT_DIR / "data" / "databricks_data"
BATCH_ROWS = 10_000

logging.basicConfig(level=logging.INFO, format="%(asctime)s  %(levelname)-8s  %(message)s",
                    datefmt="%Y-%m-%d %H:%M:%S")
log = logging.getLogger(__name__)

# Load order matters: dim_trust points at dim_region.
DIMENSIONS = ["dim_date", "dim_region", "dim_trust", "dim_treatment_function",
              "dim_wait_band", "ref_published_totals"]
FACT_TABLES = ["fact_rtt_incomplete", "fact_rtt_completed", "fact_rtt_new_periods"]

# staging table -> (CSV files, stored procedure)
STAGING = {
    "stg_rtt_incomplete": (["fact_rtt_incomplete"], "sp_load_fact_incomplete"),
    "stg_rtt_completed": (["fact_rtt_completed_admitted", "fact_rtt_completed_non_admitted"],
                          "sp_load_fact_completed"),
    "stg_rtt_new_periods": (["fact_rtt_new_periods"], "sp_load_fact_new_periods"),
}


def connect():
    load_dotenv(ROOT_DIR / ".env")
    return mysql.connector.connect(
        host=os.getenv("DB_HOST", "localhost"),
        port=int(os.getenv("DB_PORT", "3306")),
        user=os.getenv("DB_USER", "root"),
        password=os.getenv("DB_PASSWORD", ""),
        database=os.getenv("DB_NAME", "nhs_waiting_list_db"),
        charset="utf8mb4",
    )


def insert_csv(cursor, name: str, table: str) -> None:
    """Insert a CSV by column name, so a renamed column fails instead of loading zeros."""
    df = pd.read_csv(DATA_DIR / f"{name}.csv")
    columns = ", ".join(df.columns)
    marks = ", ".join(["%s"] * df.shape[1])
    # MySQL needs None for a blank; pandas uses NaN.
    rows = df.astype(object).where(df.notna(), None).values.tolist()
    for start in range(0, len(rows), BATCH_ROWS):
        cursor.executemany(f"INSERT INTO {table} ({columns}) VALUES ({marks})",
                           rows[start:start + BATCH_ROWS])
    log.info("%-32s -> %-24s %9d rows", f"{name}.csv", table, len(rows))


def check_against_published(cursor) -> None:
    """The final control: the database itself must agree to NHS England, month by month."""
    cursor.execute("SELECT * FROM v_control_published")
    names = cursor.column_names
    differences, agreed = [], 0
    for row in cursor.fetchall():
        for name, value in zip(names[1:], row[1:]):
            if value is None:
                log.info("Not checked, no provider file: %s %s", row[0], name)
            elif value != 0:
                differences.append(f"{row[0]} {name} {value}")
            else:
                agreed += 1
    if differences:
        raise SystemExit("Does not agree to the published totals:\n  " + "\n  ".join(differences))
    log.info("%d monthly totals agree to NHS England's published figures", agreed)


def main() -> None:
    conn = connect()
    cursor = conn.cursor()
    try:
        # DELETE, not TRUNCATE: MySQL will not truncate a table that a foreign key points to.
        for table in FACT_TABLES + list(STAGING) + ["dim_trust"] + [d for d in DIMENSIONS if d != "dim_trust"]:
            cursor.execute(f"DELETE FROM {table}")
        for name in DIMENSIONS:
            insert_csv(cursor, name, name)
        for table, (files, procedure) in STAGING.items():
            for name in files:
                insert_csv(cursor, name, table)
            cursor.callproc(procedure)
            log.info("%s finished", procedure)
        check_against_published(cursor)
        # One transaction for everything: a failed load leaves the previous data in place.
        conn.commit()
    finally:
        cursor.close()
        conn.close()


if __name__ == "__main__":
    main()
