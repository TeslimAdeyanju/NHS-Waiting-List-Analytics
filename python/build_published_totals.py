"""
NHS Waiting List Analytics - Published control totals
=====================================================
Turns NHS England's own RTT time series workbook into a small CSV of monthly
England totals. data_processing.py agrees every month it loads to this file.

Why: in accounting terms the provider workbooks are the ledger and the published
time series is the control account. If the two do not agree, something was left
out or counted twice, and the figures should not be used.

The "before estimates" columns are used on purpose. NHS England also publishes
totals with estimates for providers that did not submit, but those estimates are
not in the provider files, so they can never agree.

Source workbook: "RTT Overview Timeseries Including Estimates for Missing Trusts",
linked from
https://www.england.nhs.uk/statistics/statistical-work-areas/rtt-waiting-times/

Usage:
    python python/build_published_totals.py path/to/time_series.xlsx
"""

import argparse
import re
from pathlib import Path

import pandas as pd

ROOT_DIR = Path(__file__).resolve().parent.parent
OUT_PATH = ROOT_DIR / "data" / "reference" / "published_totals.csv"

SHEET = "Full Time Series"
FIRST_MONTH = "2019-04-01"      # first month this project covers

# (section heading on the upper header row, label on the lower one) -> our name.
# Both levels are needed because "No. within 18 weeks" appears once per section.
COLUMNS = {
    ("Incomplete RTT pathways", "No. within 18 weeks"): "waiting_within_18_wks",
    ("Incomplete RTT pathways", "No. > 18 weeks"): "waiting_over_18_wks",
    ("Incomplete RTT pathways", "No. > 52 weeks"): "waiting_over_52_wks",
    ("Incomplete RTT pathways", "Total waiting (mil)"): "total_waiting",
    ("Completed admitted (unadjusted) RTT pathways", "No. of pathways (all)"): "completed_admitted",
    ("Completed non-admitted RTT pathways", "No. of pathways (all)"): "completed_non_admitted",
    ("New RTT periods", "No. of new RTT periods"): "new_rtt_periods",
    ("Derived unreported completed pathways and removals",
     "Total unreported completed pathways and removals"): "unreported_removals",
}


def parse_month(value) -> pd.Timestamp | None:
    """Most months are real dates; February 2024 is typed as '* Feb-24' (footnoted)."""
    if isinstance(value, str):
        found = re.search(r"([A-Za-z]{3})-(\d{2})$", value.strip())
        return pd.to_datetime(" ".join(found.groups()), format="%b %y") if found else None
    stamp = pd.to_datetime(value, errors="coerce")
    return None if pd.isna(stamp) else stamp


def build(workbook: Path) -> pd.DataFrame:
    raw = pd.read_excel(workbook, sheet_name=SHEET, header=None, engine="calamine")
    is_header = raw.apply(lambda r: r.astype(str).str.strip().eq("No. within 18 weeks").any(), axis=1)
    header = int(is_header.idxmax())

    # Section headings sit in merged cells, so carry each one across its columns.
    sections = raw.iloc[header - 1].ffill().astype(str).str.strip()
    labels = raw.iloc[header].astype(str).str.strip()
    position = {(s, l): c for c, (s, l) in enumerate(zip(sections, labels))}
    missing = [k for k in COLUMNS if k not in position]
    if missing:
        raise ValueError(f"Time series layout has changed; cannot find {missing}")

    body = raw.iloc[header + 1:]
    out = pd.DataFrame({"period_date": body[2].map(parse_month)})
    for key, name in COLUMNS.items():
        out[name] = pd.to_numeric(body[position[key]], errors="coerce")
    out = out.dropna(subset=["period_date", "total_waiting"])
    out = out[out["period_date"] >= FIRST_MONTH].sort_values("period_date")
    if out["period_date"].duplicated().any():
        raise ValueError("The time series holds the same month twice")
    counts = [c for c in out.columns if c != "period_date"]
    out[counts] = out[counts].astype("Int64")
    return out


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("workbook", type=Path)
    totals = build(parser.parse_args().workbook)
    OUT_PATH.parent.mkdir(parents=True, exist_ok=True)
    totals.to_csv(OUT_PATH, index=False, date_format="%Y-%m-%d")
    print(f"{len(totals)} months written, {totals.period_date.min():%b %Y} to {totals.period_date.max():%b %Y}")
