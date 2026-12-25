# NHS Waiting List Analytics

A falling waiting list looks like good news, but it can fall for two very different reasons: more people are treated, or fewer people join. I used NHS England's Referral to Treatment (RTT) data to find out which one it was, treating the waiting list the way an accountant treats a control account.

## The question and the short answer

> **When the NHS waiting list falls, is it because more patients are being treated, or because fewer are starting a pathway?**

**It depends on the period.** The two largest falls between April 2019 and March 2025 had different causes.

- **Early COVID (February to May 2020): fewer people joined.** The list fell from 4.42m to 3.85m while completed treatments dropped by 44%. It only fell because new pathways dropped even more, by 53%. That was not an improvement.
- **2024/25: more people were treated.** The list fell by about 120,000 over the year. New pathways rose by 2.0% and completed treatments rose by 4.0%. At England level I found no sign that fewer people were starting pathways.

![Line chart of the waiting list, April 2019 to March 2025](screenshots/waiting_list_trend.png)

![Change in new clock starts, completed pathways and unreported removals in the two falls](screenshots/two_falls_compared.png)

## Key figures

| Measure | February 2020 | May 2020 | August 2023 (peak) | March 2025 |
| --- | ---: | ---: | ---: | ---: |
| Pathways waiting | 4.42m | 3.85m | 7.75m | 7.42m |
| Waiting over 18 weeks | 16.8% | 37.8% | 42.0% | 40.2% |
| Waiting over 52 weeks | 1,613 | 26,717 | 395,170 | 180,243 |

These are month-end figures for England, before NHS England's estimates for providers that did not submit data. They count pathways, not people, because one person can be waiting for more than one treatment.

## How I worked it out

The waiting list works like a debtors ledger, so I rolled it forward each month:

`opening list + new clock starts - completed pathways - unreported removals = closing list`

The last line matters. New clock starts are higher than completed pathways in every year, even when the list falls, because some people leave the list without a reported treatment. Comparing only starts and treatments gives the wrong answer.

## How I know the data is right

- Weekly bands add up to the published total on every row.
- Specialties add up to each provider's own total row. That total row is then removed so nobody is counted twice.
- NHS and independent sector providers are both included.
- Every month loaded agrees exactly to NHS England's published England totals. The run stops if one does not.
- The MySQL database repeats the last check after loading.

## Limitations

- **Two provider files are missing:** the waiting list for April 2023 and admitted pathways for May 2023. They show as gaps, not estimates. The roll-forward uses the published totals, so it has no gaps.
- **The data shows what happened, not why.** Fewer clock starts can mean less illness, people not coming forward or people not being referred.
- **New clock starts are wider than GP referrals.**
- **Unreported removals are a balancing figure** that NHS England derives. They include list validation as well as unreported treatment.
- **February 2024 is a break in the series,** because community service pathways left the data.

## What is in the project

![Pipeline from NHS England files to MySQL, Databricks and the notebook](screenshots/nhs_waiting_list_work_flow.png)

- **[Python pipeline](python/):** reads the monthly workbooks, checks them and writes clean files. Tested.
- **[MySQL star schema](sql/):** dimensions, facts, reporting views and [analysis queries](sql/analysis.sql). Tested on MySQL 8.
- **[Databricks SQL](databricks/):** the same model on Delta tables. Tested on open-source Spark, not yet re-run in Databricks.
- **[Notebook](notebooks/01_referral_suppression_analysis.ipynb):** the analysis, charts and findings. Tested.
- **[Power BI measures](powerbi/measures.md):** DAX and a page design only. No report has been built yet.

[Project documentation](project_documentation.md) explains the data, the model and the definitions.

## Run it yourself

The clean data is in the repository, so the notebook runs without downloading anything:

```bash
pip install -r requirements.txt
python -m pytest tests
jupyter notebook notebooks/01_referral_suppression_analysis.ipynb
```

To build the MySQL database, copy `.env.example` to `.env`, add your details, then:

```bash
mysql -u root -p < sql/schema.sql      # drops and recreates the project's tables
mysql -u root -p < sql/etl.sql
python python/load_to_mysql.py
mysql -u root -p < sql/analysis.sql
```

Rebuilding from the raw NHS England files is covered in the [project documentation](project_documentation.md#rebuild-from-the-raw-files).

## Correction, December 2026

An earlier version of this project quoted figures that its data did not support. I rebuilt the pipeline and replaced them. [What was wrong and how I fixed it](project_documentation.md#what-i-corrected).

**Source:** [NHS England RTT Waiting Times](https://www.england.nhs.uk/statistics/statistical-work-areas/rtt-waiting-times/), Open Government Licence v3.0.

## Author

**Teslim Adeyanju** | [Portfolio](https://adeyanjuteslim.co.uk) | [LinkedIn](https://www.linkedin.com/in/adeyanjuteslimuthman)
