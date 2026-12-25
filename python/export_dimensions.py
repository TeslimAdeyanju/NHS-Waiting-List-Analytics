"""
NHS Waiting List Analytics - Dimension and Load File Exporter
=============================================================
Builds the five dimension tables and puts every load file in one folder,
data/databricks_data. MySQL and Databricks both load from that folder, so the two
models share the same keys and cannot drift apart.

dim_date                Every month of each financial year the data covers
dim_region              The seven NHS England regions
dim_wait_band           The 12 waiting time bands
dim_trust               Every provider, with its latest name and region
dim_treatment_function  Every specialty, with its latest name

Usage (after python/data_processing.py):
    python python/export_dimensions.py
"""

import shutil
from pathlib import Path

import pandas as pd

ROOT_DIR = Path(__file__).resolve().parent.parent
PROCESSED = ROOT_DIR / "data" / "processed"
REFERENCE = ROOT_DIR / "data" / "reference"
OUT_DIR = ROOT_DIR / "data" / "databricks_data"

FACTS = {
    "incomplete": "fact_rtt_incomplete.csv",
    "completed_admitted": "fact_rtt_completed_admitted.csv",
    "completed_non_admitted": "fact_rtt_completed_non_admitted.csv",
    "new_periods": "fact_rtt_new_periods.csv",
}

# Checked against the providers in each region: Barts Health sits under Y56 (London),
# Royal Devon under Y58 (South West) and Manchester University under Y62 (North West).
REGIONS = [
    (1, "Y56", "London"),
    (2, "Y58", "South West"),
    (3, "Y59", "South East"),
    (4, "Y60", "Midlands"),
    (5, "Y61", "East of England"),
    (6, "Y62", "North West"),
    (7, "Y63", "North East and Yorkshire"),
]

# The numbers count weeks of waiting, so week 18 is "over 17 and up to 18 weeks".
# Anything from week 19 is outside the 18-week standard. Week 53 onwards is over a year.
WAIT_BANDS = [
    (1, "0-5 weeks", 1, 5), (2, "6-10 weeks", 6, 10), (3, "11-15 weeks", 11, 15),
    (4, "16-18 weeks", 16, 18), (5, "19-23 weeks", 19, 23), (6, "24-28 weeks", 24, 28),
    (7, "29-33 weeks", 29, 33), (8, "34-38 weeks", 34, 38), (9, "39-43 weeks", 39, 43),
    (10, "44-48 weeks", 44, 48), (11, "49-52 weeks", 49, 52), (12, "52+ weeks", 53, None),
]

# My own grouping for reporting. NHS England does not publish one for these codes.
SURGICAL = {"C_100", "C_101", "C_110", "C_120", "C_130", "C_140", "C_150", "C_160", "C_170", "C_502", "X05"}
OTHER_GROUPS = {"X01": "Other", "X06": "Other", "X03": "Mental Health", "X04": "Paediatric"}


def financial_year_start(d: pd.Timestamp) -> int:
    """The NHS year runs from April to March."""
    return d.year if d.month >= 4 else d.year - 1


def make_dim_date(first: str, last: str) -> pd.DataFrame:
    """Whole financial years, so year-to-date measures have every month to work with."""
    start = pd.Timestamp(financial_year_start(pd.Timestamp(first)), 4, 1)
    end = pd.Timestamp(financial_year_start(pd.Timestamp(last)) + 1, 3, 1)
    df = pd.DataFrame({"full_date": pd.date_range(start, end, freq="MS")})
    d = df["full_date"].dt
    fy = df["full_date"].map(financial_year_start)
    df["date_key"] = d.strftime("%Y%m").astype(int)
    df["year"], df["quarter"], df["month"] = d.year, d.quarter, d.month
    df["month_name"] = d.month_name()
    df["financial_year"] = [f"{y}/{(y + 1) % 100:02d}" for y in fy]
    df["financial_quarter"] = [f"Q{(m - 4) % 12 // 3 + 1} {y % 100:02d}{(y + 1) % 100:02d}"
                               for m, y in zip(df["month"], fy)]
    df["is_covid_period"] = df["full_date"].between("2020-03-01", "2022-03-01").astype(int)
    return df[["date_key", "full_date", "year", "quarter", "month", "month_name",
               "financial_year", "financial_quarter", "is_covid_period"]]


def make_dim_region() -> pd.DataFrame:
    return pd.DataFrame(REGIONS, columns=["region_key", "region_code", "region_name"])


def make_dim_wait_band() -> pd.DataFrame:
    df = pd.DataFrame(WAIT_BANDS, columns=["wait_band_key", "band_label", "lower_weeks", "upper_weeks"])
    df["upper_weeks"] = df["upper_weeks"].astype("Int64")      # keeps 5, not 5.0, beside a blank
    df["is_breach"] = (df["lower_weeks"] > 18).astype(int)
    df["is_long_waiter"] = (df["lower_weeks"] > 52).astype(int)
    return df


def make_dim_trust(providers: pd.DataFrame, regions: pd.DataFrame) -> pd.DataFrame:
    """One row per provider. The region is the latest one; facts keep the region of the month."""
    df = providers.merge(regions[["region_code", "region_key"]], on="region_code", how="left")
    if df["region_key"].isna().any():
        # Never default to a region: a wrong region is worse than a stopped run.
        raise ValueError(f"unknown region codes: {sorted(df.loc[df.region_key.isna(), 'region_code'].unique())}")
    df = df.sort_values("provider_org_code").reset_index(drop=True)
    df["trust_key"] = df.index + 1
    df["region_key"] = df["region_key"].astype(int)
    df["is_active"] = df["last_reported"].eq(df["last_reported"].max()).astype(int)
    return df.rename(columns={"provider_org_code": "trust_code", "provider_org_name": "trust_name"})[
        ["trust_key", "trust_code", "trust_name", "provider_type", "region_key", "is_active"]]


def make_dim_treatment_function(names: pd.DataFrame) -> pd.DataFrame:
    df = names.sort_values("treatment_function_code").reset_index(drop=True)
    df.insert(0, "treatment_function_key", df.index + 1)
    df["specialty_group"] = [OTHER_GROUPS.get(c, "Surgical" if c in SURGICAL else "Medical")
                             for c in df["treatment_function_code"]]
    return df


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    months = pd.read_csv(PROCESSED / "new_periods" / "combined.csv", usecols=["period_date"])["period_date"]
    regions = make_dim_region()
    dims = {
        "dim_date": make_dim_date(months.min(), months.max()),
        "dim_region": regions,
        "dim_wait_band": make_dim_wait_band(),
        "dim_trust": make_dim_trust(pd.read_csv(PROCESSED / "providers.csv"), regions),
        "dim_treatment_function": make_dim_treatment_function(
            pd.read_csv(PROCESSED / "treatment_functions.csv")),
    }
    for name, df in dims.items():
        df.to_csv(OUT_DIR / f"{name}.csv", index=False)
    for folder, name in FACTS.items():
        shutil.copyfile(PROCESSED / folder / "combined.csv", OUT_DIR / name)
    # The control totals travel with the data so either database can check itself.
    shutil.copyfile(REFERENCE / "published_totals.csv", OUT_DIR / "ref_published_totals.csv")
    print(f"{len(dims) + len(FACTS) + 1} files written to {OUT_DIR.relative_to(ROOT_DIR)}")


if __name__ == "__main__":
    main()
