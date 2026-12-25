# NHS Waiting List Analytics: Project Documentation

This page explains the data, the model, the checks and the definitions. The [README](README.md) has the question and the answer.

- [The data](#the-data)
- [The pipeline](#the-pipeline)
- [The checks](#the-checks)
- [The data model](#the-data-model)
- [The analysis](#the-analysis)
- [Findings](#findings)
- [Power BI](#power-bi)
- [Rebuild from the raw files](#rebuild-from-the-raw-files)
- [What I corrected](#what-i-corrected)
- [Glossary](#glossary)

---

## The data

NHS England publishes Referral to Treatment (RTT) statistics every month. RTT tracks the time from referral to the start of treatment for planned, consultant-led care. The standard is that 92% of people waiting should have waited no more than 18 weeks. On the published series, England last met it in February 2016.

I use four provider files a month, from April 2019 to March 2025:

| File | What it counts | Accounting equivalent |
| --- | --- | --- |
| Incomplete pathways | Pathways still open at the month end, by weeks waited | Closing balance, split by age |
| New periods | Clock starts in the month | Additions |
| Completed admitted | Pathways that ended with a hospital admission | Reductions |
| Completed non-admitted | Pathways that ended without an admission | Reductions |

A balance can be added across providers but never across months. The other three are flows, so months can be added together.

**Things to know about the files**

- Each workbook has a sheet for NHS providers and another for independent sector providers. The England total needs both.
- Each provider has a row per specialty and a `C_999` total row. Adding them all together counts everyone twice.
- Weekly bands ran to "52 plus" until March 2021 and to "104 plus" from April 2021.
- The waiting list gives a 92nd percentile wait. Completed pathways give a 95th.
- In April 2021 the "Other" specialty (`X01`) was split into five (`X02` to `X06`), so those are not comparable across that date.

**Files I do not have:** incomplete pathways for April 2023 and admitted pathways for May 2023.

---

## The pipeline

![Pipeline from NHS England files to MySQL, Databricks and the notebook](screenshots/nhs_waiting_list_work_flow.png)

| Step | Script | What it does |
| --- | --- | --- |
| 1 | `python/data_download.py` | Downloads the provider workbooks for each financial year |
| 2 | `python/build_published_totals.py` | Turns NHS England's time series workbook into monthly control totals |
| 3 | `python/data_processing.py` | Reads the workbooks, runs the checks and writes clean CSVs |
| 4 | `python/export_dimensions.py` | Builds the dimensions and puts every load file in `data/databricks_data` |
| 5 | `python/load_to_mysql.py` | Loads MySQL and agrees it to the published totals |

MySQL, Databricks and the notebook all read `data/databricks_data`, so they share the same keys and figures.

The weekly columns are grouped into 12 bands. The numbers are weeks of waiting: the published `>17-18` column is the 18th week, which is still inside the standard.

| Bands | 18-week standard |
| --- | --- |
| 0-5, 6-10, 11-15, 16-18 weeks | Within |
| 19-23, 24-28, 29-33, 34-38, 39-43, 44-48, 49-52 weeks | Over |
| 52+ weeks | Over, and a long wait |

---

## The checks

A month that fails any of checks 1 to 5 stops the run. Nothing is skipped quietly.

| Check | Accounting equivalent |
| --- | --- |
| 1. The month inside the file matches the file name | Posting to the right period |
| 2. No month is loaded twice | No duplicate journals |
| 3. Weekly bands add up to the row total | Casting the aged listing |
| 4. Specialties add up to the provider's total row | Subledger to control account |
| 5. England totals agree to the published series | Agreeing to an external statement |
| 6. Months with no file are listed as missing | Listing the gaps |

Step 3 writes the result for every month to `data/processed/control_report.csv`. In MySQL and Databricks, the view `v_control_published` shows the same comparison.

The comparison uses NHS England's figures *before* estimates for providers that did not submit data, because those estimates are not in the provider files.

---

## The data model

![Star schema: three fact tables and five dimensions](screenshots/star_schema.png)

| Fact table | One row for each | Measures |
| --- | --- | --- |
| `fact_rtt_incomplete` | Month, provider, specialty and wait band | Pathways waiting |
| `fact_rtt_completed` | Month, provider, specialty and pathway type | Completed, within 18 weeks, over 52 weeks, unknown clock start, median, 95th percentile |
| `fact_rtt_new_periods` | Month, provider and specialty | New clock starts |

**Design choices**

- **Region is on the fact tables.** A few providers changed region, so each fact keeps the region of that month. `dim_trust` holds the latest one.
- **Facts are never joined to each other directly.** They have different numbers of rows for the same provider and month, so a direct join repeats rows and overstates totals. The views stack them with `UNION ALL` and then sum.
- **An unknown code stops the load.** The stored procedures compare totals before and after swapping codes for keys.
- **Medians are not added or averaged.** They are stored at the level NHS England published them and only used there.

| View | Purpose |
| --- | --- |
| `v_monthly_summary` | All measures by month, provider and specialty |
| `v_national_monthly` | England by month. A missing file shows as NULL, not zero |
| `v_list_movement` | The monthly roll-forward, from the published totals |
| `v_control_published` | Loaded less published |

The Databricks version follows the same design. See [databricks/06_star_schema_relationships.md](databricks/06_star_schema_relationships.md).

---

## The analysis

The main method is a roll-forward:

```text
opening list + new clock starts - completed pathways - unreported removals = closing list
```

NHS England derives **unreported removals** as the balancing figure. They are pathways that left the list without a reported treatment, for example because the list was validated, the person no longer needed care or the treatment was not reported. Because it is a balancing figure, the roll-forward always balances. That proves the arithmetic, not the cause.

`sql/analysis.sql` holds eight queries, and `databricks/04_dbvisualizer_queries.sql` has the Databricks versions:

| Query | Question |
| --- | --- |
| 1 | How has the waiting list moved? |
| 2 | What moved it each year? |
| 3 | How do the two largest falls compare with the periods before them? |
| 4 | What happened to long waits? |
| 5 | Which specialties have the largest lists and the longest waits? |
| 6 | How do the regions compare? |
| 7 | How do providers rank within their region? |
| 8 | Have starts and treatments recovered to 2019/20 levels? |

---

## Findings

The [notebook](notebooks/01_referral_suppression_analysis.ipynb) calculates every figure here from the data.

**1. The early COVID fall came from fewer people joining.** From February to May 2020 the list fell from 4.42m to 3.85m. Against the ten months before, new clock starts were down 53.3% a month and completed pathways were down 44.3%.

**2. The 2024/25 fall came with more treatment.** Compared with 2023/24, new clock starts were up 2.0%, completed pathways up 4.0% and unreported removals up 0.9%. The list fell by 120,232 over the year.

**3. Long waits came down but remain high.** Waits over 52 weeks peaked at 436,127 in March 2021 and were 180,243 in March 2025. In February 2020 there were 1,613.

**4. The 18-week position has barely moved since 2022/23.** In March 2025, 40.2% of pathways had waited over 18 weeks. The standard allows 8%.

**What these figures cannot show:** why clock starts changed. This data cannot separate people who needed less care from people who did not come forward or were not referred.

---

## Power BI

No Power BI report has been built yet. [powerbi/measures.md](powerbi/measures.md) holds the DAX and the page design. The measures have not been run in a model.

---

## Rebuild from the raw files

The raw workbooks are large, so they are not in the repository.

```bash
pip install -r requirements.txt

# 1. Download the provider workbooks into data/raw
python python/data_download.py --start-year 2019 --end-year 2024

# 2. Optional: refresh the control totals from the time series workbook
python python/build_published_totals.py path/to/time_series.xlsx

# 3. Clean, check and export
python python/data_processing.py
python python/export_dimensions.py
python -m pytest tests
```

- NHS England's web pages can block scripts. If step 1 finds no links, download the files in a browser and save them under `data/raw`. Keep the original file names, because the file type and month are read from them.
- `data/raw` must hold one file per type and month. The run stops if it finds both an original and a revised file.

Then load MySQL using the steps in the [README](README.md#run-it-yourself), or Databricks using [databricks/01_upload_processed_csvs.md](databricks/01_upload_processed_csvs.md).

---

## What I corrected

In December 2026 I checked this project against NHS England's published totals and found errors in it.

| What was wrong | Effect | Fix |
| --- | --- | --- |
| The script failed on the layout used from April 2021, and only logged it | Waiting list data stopped at March 2021, while the README quoted figures for 2024/25 | Reads both layouts, and a failed file stops the run |
| The `C_999` total rows were kept | Notebook totals were doubled | Used as a check, then removed |
| The independent sector sheet was not read | Totals were too low | Both sheets are read |
| A loose file name match also picked up non-admitted files | Admitted figures for May 2022 and May 2023 were really non-admitted | Exact matching, and the month is checked |
| Region codes had the wrong names | London providers showed as North East and Yorkshire | Corrected against the providers in each region |
| Every provider defaulted to region 1 | Regional figures were meaningless | Region comes from the source, and an unknown code stops the run |
| The MySQL loader looked for column names that did not exist | It could not have loaded the figures | Loads by column name and agrees to published totals |
| Views joined the fact tables directly | Totals were overstated | Facts are stacked, then summed |
| Starts divided by treatments was used to explain the list | It ignored unreported removals, so it pointed the wrong way | Replaced by the roll-forward |
| Early COVID was quoted as 3.2m waiting, and 2024/25 as over 300,000 waiting more than 52 weeks | The lowest month was 3.85m. Long waits were over 300,000 only at the start of 2024/25 | Figures now come from the notebook |

---

## Glossary

| Term | Meaning |
| --- | --- |
| **Admitted pathway** | A pathway that ends with treatment as an inpatient or day case |
| **Breach rate** | Share of pathways on the list that have waited over 18 weeks |
| **Clock start** | The point when an RTT waiting time begins. Wider than GP referrals |
| **Financial year** | April to March |
| **Incomplete pathway** | A pathway still open at the month end. Together these are the waiting list |
| **Long wait** | Over 52 weeks |
| **Non-admitted pathway** | A pathway that ends without an admission, for example in an outpatient clinic |
| **ODS code** | The code for each NHS organisation, for example `R1H` for Barts Health |
| **Treatment function** | The specialty, for example `C_110` for trauma and orthopaedics |
| **Unreported removals** | Pathways that left the list without a reported treatment |

*Source: NHS England RTT Waiting Times Statistics, Open Government Licence v3.0.*
