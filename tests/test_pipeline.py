"""
Tests for the data preparation. Each one covers an error this project has had before,
so it cannot come back unnoticed.

Run from the repository root:  python -m pytest tests
"""

import sys
from pathlib import Path

import pandas as pd
import pytest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "python"))

import data_processing as dp  # noqa: E402
import export_dimensions as ed  # noqa: E402

DATA = ROOT / "data" / "databricks_data"


def write_workbook(path, last_band=104, label="May-22", nhs_total=None):
    """A tiny waiting list workbook with one provider on each sheet, in the published layout."""
    weeks = [f">{i}-{i + 1}" for i in range(last_band)] + [f"{last_band} plus"]
    columns = ["Region Code", "Provider Code", "Provider Name", "Treatment Function Code",
               "Treatment Function", *weeks, "Total number of incomplete pathways",
               "Average (median) waiting time (in weeks)", "92nd percentile waiting time (in weeks)"]
    with pd.ExcelWriter(path, engine="openpyxl") as writer:
        for sheet, code, size in (("Provider", "R1H", 10), ("IS Provider", "NT999", 1)):
            def line(tf, multiple, total=None):
                counts = [0] * len(weeks)
                counts[17] = 3 * size * multiple      # ">17-18": the last week inside the standard
                counts[18] = 2 * size * multiple      # ">18-19": the first week outside it
                counts[52] = size * multiple          # over 52 weeks, in either layout
                return ["Y56", code, "NAME", tf, tf, *counts, total or sum(counts), 5.0, 20.0]
            forced = nhs_total if code == "R1H" else None
            rows = [line("C_100", 1), line("C_101", 1), line("C_999", 2)]
            if forced:                                 # a total row that disagrees with the specialties
                rows[-1] = line("C_999", 3)
            grid = [[None] * len(columns) for _ in range(13)]
            grid[4][:2] = ["Period:", label]
            pd.DataFrame(grid + [columns] + rows).to_excel(
                writer, sheet_name=sheet, header=False, index=False)
    return path


@pytest.mark.parametrize("name, expected", [
    ("Admitted-Provider-May22-revised-XLS-8590K.xls", "completed_admitted"),
    ("NonAdmitted-Provider-May22-revised-XLS-8580K.xls", "completed_non_admitted"),
    ("non_admitted_provider_may22_revised_xls_8580k.xls", "completed_non_admitted"),
    ("incomplete_provider_may22_revised_xls_17211k.xls", "incomplete"),
    ("New-Periods-Provider-May22-revised-XLS-1263K.xls", "new_periods"),
])
def test_admitted_and_non_admitted_files_are_told_apart(name, expected):
    assert dp.classify(name) == (expected, "2022-05-01")


def test_other_files_are_not_picked_up():
    assert dp.classify("Incomplete-Commissioner-May22-XLS.xls") is None


@pytest.mark.parametrize("label", ["May 2022", "May-22", "May22"])
def test_period_labels(label):
    assert dp.parse_period(label) == "2022-05-01"


def test_unreadable_period_stops_the_run():
    with pytest.raises(dp.ControlError):
        dp.parse_period("Unknown")


@pytest.mark.parametrize("last_band", [52, 104])
def test_both_layouts_include_the_independent_sector_and_drop_the_total_row(tmp_path, last_band):
    path = write_workbook(tmp_path / "incomplete_provider_may22_x.xlsx", last_band)
    fact, names = dp.process_file(path, "incomplete", "2022-05-01")
    assert set(fact["provider_org_code"]) == {"R1H", "NT999"}
    assert "C_999" not in set(fact["treatment_function_code"])
    totals = dp.loaded_totals("incomplete", fact).loc["2022-05-01"]
    # Two specialties, sizes 10 and 1: 2 x 11 x (3 within, 2 + 1 over, 1 over 52 weeks)
    assert totals.to_dict() == {"waiting_within_18_wks": 66, "waiting_over_18_wks": 66,
                                "waiting_over_52_wks": 22, "total_waiting": 132}


def test_total_row_that_disagrees_stops_the_run(tmp_path):
    path = write_workbook(tmp_path / "incomplete_provider_may22_x.xlsx", nhs_total=True)
    with pytest.raises(dp.ControlError, match="C_999"):
        dp.process_file(path, "incomplete", "2022-05-01")


def test_wrong_month_inside_the_file_stops_the_run(tmp_path):
    path = write_workbook(tmp_path / "incomplete_provider_jun22_x.xlsx")
    with pytest.raises(dp.ControlError, match="file name says"):
        dp.process_file(path, "incomplete", "2022-06-01")


def test_two_files_for_one_month_stop_the_run(tmp_path):
    for name in ("admitted_provider_may22_a.xls", "admitted_provider_may22_revised.xls"):
        (tmp_path / name).touch()
    with pytest.raises(dp.ControlError, match="two completed_admitted files"):
        dp.find_files(tmp_path)


def test_financial_year_and_quarter_labels():
    dates = ed.make_dim_date("2019-04-01", "2020-03-01").set_index("date_key")
    assert dates.loc[201904, ["financial_year", "financial_quarter"]].tolist() == ["2019/20", "Q1 1920"]
    assert dates.loc[202003, ["financial_year", "financial_quarter"]].tolist() == ["2019/20", "Q4 1920"]


def test_unknown_region_is_refused():
    providers = pd.DataFrame({"provider_org_code": ["X"], "provider_org_name": ["X"], "region_code": ["Y99"],
                              "provider_type": ["NHS"], "last_reported": ["2025-03-01"]})
    with pytest.raises(ValueError, match="Y99"):
        ed.make_dim_trust(providers, ed.make_dim_region())


@pytest.mark.parametrize("file_type, name", ed.FACTS.items())
def test_committed_data_agrees_to_the_published_totals(file_type, name):
    fact = pd.read_csv(DATA / name)
    assert "C_999" not in set(fact["treatment_function_code"])
    assert not fact.duplicated(dp.KEYS).any()
    report = dp.agree_to_published(dp.loaded_totals(file_type, fact),
                                   pd.read_csv(DATA / "ref_published_totals.csv"))
    assert report["difference"].eq(0).all()


def test_barts_health_is_in_london():
    trusts = pd.read_csv(DATA / "dim_trust.csv").merge(pd.read_csv(DATA / "dim_region.csv"), on="region_key")
    assert trusts.set_index("trust_code").loc["R1H", "region_name"] == "London"
