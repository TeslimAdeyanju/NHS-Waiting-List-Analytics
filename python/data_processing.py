"""
NHS Waiting List Analytics - Data Processing Script
====================================================
Reads the raw NHS England RTT provider workbooks and writes clean CSVs for MySQL,
Databricks and the notebook.

What each workbook looks like (checked on every file from April 2019 to March 2025):
    - Data sits on two sheets: "Provider" (NHS) and "IS Provider" (independent sector).
      Both are needed to reach the England total. The "with DTA" sheets are subsets.
    - Row 4 holds "Period:" and the month. Row 13 holds the column headers.
    - Each provider has one row per specialty plus a C_999 "Total" row.
    - Weekly bands run to "52 plus" until March 2021 and to "104 plus" from April 2021.
    - The waiting list publishes a 92nd percentile; completed pathways publish a 95th.

Controls (the run stops if any of the first five fails):
    1. The month inside the workbook agrees to the month in its file name.
    2. No month is loaded twice for the same file type.
    3. The weekly bands add up to the published total on every row.
    4. The specialties add up to the C_999 total row for every provider.
       C_999 is then dropped, because keeping it would count every patient twice.
    5. Each month agrees to NHS England's published England total
       (data/reference/published_totals.csv).
    6. Months with no source file are listed in data/processed/control_report.csv
       rather than being filled in.

Usage:
    python python/data_processing.py
    python python/data_processing.py --raw-dir path/to/raw
"""

import argparse
import logging
import re
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import pandas as pd

ROOT_DIR = Path(__file__).resolve().parent.parent
RAW_DIR = ROOT_DIR / "data" / "raw"
PROCESSED_DIR = ROOT_DIR / "data" / "processed"
PUBLISHED_TOTALS = ROOT_DIR / "data" / "reference" / "published_totals.csv"

logging.basicConfig(level=logging.INFO, format="%(asctime)s  %(levelname)-8s  %(message)s",
                    datefmt="%Y-%m-%d %H:%M:%S")
log = logging.getLogger(__name__)

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

SHEETS = {"Provider": "NHS", "IS Provider": "Independent sector"}
TOTAL_CODE = "C_999"

# The name is normalised first (lower case, punctuation to "_"), and the pattern is
# anchored at the start. A loose "*Admitted-Provider*" match also picks up
# NonAdmitted files, which is how non-admitted figures once ended up in the
# admitted output.
FILE_PATTERNS = {
    "incomplete": re.compile(r"^incomplete_provider_([a-z]{3})(\d{2})_"),
    "completed_admitted": re.compile(r"^admitted_provider_([a-z]{3})(\d{2})_"),
    "completed_non_admitted": re.compile(r"^non_?admitted_provider_([a-z]{3})(\d{2})_"),
    "new_periods": re.compile(r"^new_periods_provider_([a-z]{3})(\d{2})_"),
}

KEYS = ["period_date", "region_code", "provider_org_code", "treatment_function_code"]
RENAME = {
    "Region Code": "region_code",
    "Provider Code": "provider_org_code",
    "Provider Name": "provider_org_name",
    "Treatment Function Code": "treatment_function_code",
    "Treatment Function": "treatment_function_name",
}

# ">17-18" means over 17 and up to 18 weeks, so weeks 1-18 are within the standard.
BAND_COLUMN = re.compile(r"^>(\d+)-(\d+)$")
OPEN_BAND_COLUMN = re.compile(r"^(52|104) plus$")

# Our 12 reporting bands, by the upper edge of each weekly band.
BANDS = {
    "band_0_5_wks": (1, 5), "band_6_10_wks": (6, 10), "band_11_15_wks": (11, 15),
    "band_16_18_wks": (16, 18), "band_19_23_wks": (19, 23), "band_24_28_wks": (24, 28),
    "band_29_33_wks": (29, 33), "band_34_38_wks": (34, 38), "band_39_43_wks": (39, 43),
    "band_44_48_wks": (44, 48), "band_49_52_wks": (49, 52), "band_52_plus": (53, None),
}


class ControlError(Exception):
    """A control total does not agree, so the output cannot be trusted."""


# ---------------------------------------------------------------------------
# Finding and reading files
# ---------------------------------------------------------------------------

def classify(filename: str) -> tuple[str, str] | None:
    """Return (file type, 'YYYY-MM-01') from a file name, or None if it is not ours."""
    name = re.sub(r"[^a-z0-9]+", "_", filename.lower())
    for file_type, pattern in FILE_PATTERNS.items():
        found = pattern.match(name)
        if found:
            month = pd.to_datetime(" ".join(found.groups()), format="%b %y")
            return file_type, month.strftime("%Y-%m-01")
    return None


def parse_period(text) -> str:
    """Read the month label. Two files are typed differently: 'October21' and 'May-22'."""
    found = re.fullmatch(r"([A-Za-z]{3})[A-Za-z]*[\s-]*(?:20)?(\d{2})", str(text).strip())
    if not found:
        raise ControlError(f"cannot read the period label {text!r}")
    return pd.to_datetime(" ".join(found.groups()), format="%b %y").strftime("%Y-%m-01")


def read_sheet(book: pd.ExcelFile, sheet: str) -> tuple[str, pd.DataFrame]:
    """Return the period and the data table from one sheet, wherever the header sits."""
    raw = book.parse(sheet, header=None)
    top = raw.head(30)
    header = top.index[top.eq("Provider Code").any(axis=1)][0]
    row, col = next((r, c) for r in range(header) for c in range(raw.shape[1])
                    if str(raw.iat[r, c]).strip() == "Period:")
    data = raw.iloc[header + 1:].copy()
    data.columns = [str(c).strip() for c in raw.iloc[header]]
    data = data.rename(columns=RENAME).dropna(subset=["provider_org_code"])
    return parse_period(raw.iat[row, col + 1]), data


def to_count(values: pd.Series) -> pd.Series:
    """Blank cells are a true nil in these workbooks. Anything else must be a number."""
    return pd.to_numeric(values).fillna(0).astype("int64")


# ---------------------------------------------------------------------------
# Per file type
# ---------------------------------------------------------------------------

def sum_bands(data: pd.DataFrame) -> pd.DataFrame:
    """Collapse the weekly columns to 12 bands, for either published layout."""
    edges = {}                       # column name -> upper edge in weeks
    for column in data.columns:
        weekly, open_ended = BAND_COLUMN.match(column), OPEN_BAND_COLUMN.match(column)
        if weekly:
            edges[column] = int(weekly.group(2))
        elif open_ended:
            edges[column] = int(open_ended.group(1)) + 1
    # Either 52 weekly columns or 104, plus one open-ended column.
    if len(edges) not in (53, 105):
        raise ControlError(f"expected 53 or 105 week columns, found {len(edges)}")
    weeks = data[list(edges)].apply(to_count)
    return pd.DataFrame({
        band: weeks[[c for c, e in edges.items() if e >= low and (high is None or e <= high)]].sum(axis=1)
        for band, (low, high) in BANDS.items()
    })


def measures_for(file_type: str, data: pd.DataFrame) -> tuple[pd.DataFrame, pd.DataFrame]:
    """Return (counts, wait statistics). Only the counts can be added up."""
    if file_type == "new_periods":
        started = to_count(data["Number of new RTT clock starts during the month"])
        return pd.DataFrame({"new_rtt_periods": started}), pd.DataFrame(index=data.index)

    bands = sum_bands(data)
    median = pd.to_numeric(data["Average (median) waiting time (in weeks)"], errors="coerce")

    if file_type == "incomplete":
        total = to_count(data["Total number of incomplete pathways"])
        if (bands.sum(axis=1) != total).any():
            raise ControlError("the weekly bands do not add up to the published row total")
        p92 = pd.to_numeric(data["92nd percentile waiting time (in weeks)"], errors="coerce")
        return (bands.assign(total_waiting=total),
                pd.DataFrame({"median_wait_weeks": median, "percentile_92_wait_weeks": p92}))

    # Completed pathways: some have no known clock start, so they have no waiting time
    # and sit outside the weekly bands. They are still completed treatments.
    unknown = to_count(data["Patients with unknown clock start date"])
    total = to_count(data["Total number of completed pathways (all)"])
    if (bands.sum(axis=1) + unknown != total).any():
        raise ControlError("bands plus unknown clock starts do not add up to the published row total")
    within = bands[["band_0_5_wks", "band_6_10_wks", "band_11_15_wks", "band_16_18_wks"]].sum(axis=1)
    p95 = pd.to_numeric(data["95th percentile waiting time (in weeks)"], errors="coerce")
    counts = pd.DataFrame({"total_completed": total, "completed_within_18_wks": within,
                           "completed_over_52_wks": bands["band_52_plus"],
                           "unknown_clock_start": unknown})
    return counts, pd.DataFrame({"median_wait_weeks": median, "percentile_95_wait_weeks": p95})


def process_file(path: Path, file_type: str, period: str) -> tuple[pd.DataFrame, pd.DataFrame]:
    """Read one workbook, prove it adds up and return (facts, provider and specialty names)."""
    try:
        facts, names = [], []
        with pd.ExcelFile(path, engine="calamine") as book:
            for sheet, provider_type in SHEETS.items():
                label, data = read_sheet(book, sheet)
                if label != period:
                    raise ControlError(f"file name says {period} but the sheet says {label}")
                counts, waits = measures_for(file_type, data)

                # Specialties against each provider's own total row.
                is_total = data["treatment_function_code"].eq(TOTAL_CODE)
                by_provider = counts.groupby([data["provider_org_code"], is_total]).sum()
                detail = by_provider.xs(False, level=1).sort_index()
                stated = by_provider.xs(True, level=1).sort_index()
                if not detail.equals(stated):
                    raise ControlError("specialties do not add up to the C_999 total row")

                block = pd.concat([data[[k for k in KEYS if k != "period_date"]], counts, waits], axis=1)
                facts.append(block[~is_total])
                names.append(data.loc[~is_total, list(RENAME.values())].assign(provider_type=provider_type))

        fact = pd.concat(facts, ignore_index=True)
        fact.insert(0, "period_date", period)
        # A zero row says nothing that a missing row does not, and most rows are zero.
        fact = fact[fact[counts.columns].any(axis=1)]
        if fact.duplicated(KEYS).any():
            raise ControlError("a provider and specialty appear twice in the month")
        return fact, pd.concat(names).assign(period_date=period)
    except Exception as exc:
        # Name the file. A failed month must stop the run, not go quietly missing.
        raise ControlError(f"{path.name}: {exc}") from exc


# ---------------------------------------------------------------------------
# Agreeing to the published totals
# ---------------------------------------------------------------------------

def loaded_totals(file_type: str, fact: pd.DataFrame) -> pd.DataFrame:
    """Monthly England totals from our output, named as in published_totals.csv."""
    monthly = fact.groupby("period_date").sum(numeric_only=True)
    if file_type == "incomplete":
        within = monthly[["band_0_5_wks", "band_6_10_wks", "band_11_15_wks", "band_16_18_wks"]].sum(axis=1)
        return pd.DataFrame({"waiting_within_18_wks": within,
                             "waiting_over_18_wks": monthly["total_waiting"] - within,
                             "waiting_over_52_wks": monthly["band_52_plus"],
                             "total_waiting": monthly["total_waiting"]})
    if file_type == "new_periods":
        return monthly[["new_rtt_periods"]]
    return monthly[["total_completed"]].rename(columns={"total_completed": file_type})


def agree_to_published(loaded: pd.DataFrame, published: pd.DataFrame) -> pd.DataFrame:
    """One line per month and measure: ours, NHS England's, and the difference."""
    ours = loaded.reset_index().melt("period_date", var_name="measure", value_name="loaded")
    theirs = published[["period_date", *loaded.columns]].melt(
        "period_date", var_name="measure", value_name="published")
    report = ours.merge(theirs, on=["period_date", "measure"], how="left")
    report["difference"] = report["loaded"] - report["published"]
    return report


def missing_months(loaded: dict[str, pd.DataFrame]) -> pd.DataFrame:
    """Months inside the overall range that have no source file for a file type."""
    every = pd.concat([t.reset_index()["period_date"] for t in loaded.values()])
    months = pd.date_range(every.min(), every.max(), freq="MS").strftime("%Y-%m-%d")
    gaps = [{"period_date": m, "measure": c, "status": "no source file"}
            for t in loaded.values() for m in months if m not in t.index for c in t.columns]
    return pd.DataFrame(gaps, columns=["period_date", "measure", "status"])


# ---------------------------------------------------------------------------
# Orchestration
# ---------------------------------------------------------------------------

def find_files(raw_dir: Path) -> dict[str, dict[str, Path]]:
    """Group the raw files as {file type: {month: path}}, refusing duplicate months."""
    files: dict[str, dict[str, Path]] = {t: {} for t in FILE_PATTERNS}
    for path in sorted(p for p in raw_dir.rglob("*") if p.suffix.lower() in (".xls", ".xlsx")):
        kind = classify(path.name)
        if kind is None:
            log.warning("Ignored, not a provider file: %s", path.name)
            continue
        file_type, period = kind
        if period in files[file_type]:
            raise ControlError(f"two {file_type} files for {period}: "
                               f"{files[file_type][period].name} and {path.name}")
        files[file_type][period] = path
    return files


def main(raw_dir: Path, out_dir: Path, published_path: Path) -> None:
    files = find_files(raw_dir)
    empty = [t for t, months in files.items() if not months]
    if empty:
        raise ControlError(f"no raw files found for {', '.join(empty)}")

    published = pd.read_csv(published_path)
    facts, names, totals, reports = {}, [], {}, []
    with ProcessPoolExecutor() as pool:
        for file_type, months in files.items():
            log.info("Reading %d %s files", len(months), file_type)
            results = list(pool.map(process_file, months.values(), [file_type] * len(months), months))
            facts[file_type] = pd.concat([r[0] for r in results], ignore_index=True)
            names += [r[1] for r in results]
            totals[file_type] = loaded_totals(file_type, facts[file_type])
            reports.append(agree_to_published(totals[file_type], published))

    # The report is written before any stop, so a difference can be investigated.
    report = pd.concat(reports, ignore_index=True)
    report["status"] = "agreed"
    report.loc[report["published"].isna(), "status"] = "no published total"
    report.loc[report["difference"].fillna(0).ne(0), "status"] = "DIFFERENCE"
    report = pd.concat([report, missing_months(totals)], ignore_index=True)
    out_dir.mkdir(parents=True, exist_ok=True)
    report.sort_values(["measure", "period_date"]).to_csv(out_dir / "control_report.csv", index=False)
    log.info("Control report: %s", report["status"].value_counts().to_dict())
    if report["status"].eq("DIFFERENCE").any():
        raise ControlError("some months do not agree to the published totals; see control_report.csv")

    for file_type, pathway in (("completed_admitted", "Admitted"), ("completed_non_admitted", "Non-Admitted")):
        facts[file_type].insert(len(KEYS), "pathway_type", pathway)
    for file_type, fact in facts.items():
        folder = out_dir / file_type
        folder.mkdir(exist_ok=True)
        fact.sort_values(KEYS).round(2).to_csv(folder / "combined.csv", index=False)
        log.info("%s: %d months, %d providers", file_type,
                 fact["period_date"].nunique(), fact["provider_org_code"].nunique())

    # Providers are renamed and specialties reworded over time. Keep the latest version.
    latest = pd.concat(names).sort_values("period_date", kind="stable")
    (latest.drop_duplicates("provider_org_code", keep="last")
     [["provider_org_code", "provider_org_name", "provider_type", "region_code", "period_date"]]
     .rename(columns={"period_date": "last_reported"})
     .sort_values("provider_org_code").to_csv(out_dir / "providers.csv", index=False))
    (latest.drop_duplicates("treatment_function_code", keep="last")
     [["treatment_function_code", "treatment_function_name"]]
     .sort_values("treatment_function_code").to_csv(out_dir / "treatment_functions.csv", index=False))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Turn the raw NHS England RTT workbooks into clean CSVs.")
    parser.add_argument("--raw-dir", type=Path, default=RAW_DIR)
    parser.add_argument("--out-dir", type=Path, default=PROCESSED_DIR)
    parser.add_argument("--published", type=Path, default=PUBLISHED_TOTALS)
    args = parser.parse_args()
    main(args.raw_dir, args.out_dir, args.published)
