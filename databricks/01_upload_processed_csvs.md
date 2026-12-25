# Loading the Data into Databricks

The files are ready in `data/databricks_data`. If you rebuild them, run `python/data_processing.py` and then `python/export_dimensions.py`.

**What has been tested:** I ran the SQL in this folder on open-source Spark, with Parquet in place of Delta and direct CSV reads in place of `read_files`. The totals agreed to NHS England's published series. This version has not yet been run in a Databricks workspace.

## 1. Create the catalog, schema and volume

Run in the SQL Editor:

```sql
CREATE CATALOG IF NOT EXISTS nhs_analysis;
CREATE SCHEMA IF NOT EXISTS nhs_analysis.nhs_waiting_list;
CREATE VOLUME IF NOT EXISTS nhs_analysis.nhs_waiting_list.raw_csv;
```

If your workspace does not let you create a catalog, replace `nhs_analysis` with one you can use in every script.

## 2. Upload the files

Open **Catalog**, go to the `raw_csv` volume and upload every CSV from `data/databricks_data`. Keep the file names. Then check they arrived:

```sql
LIST '/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/';
```

## 3. Run the scripts in order

| Script | What it does | What to check |
| --- | --- | --- |
| `02_create_delta_tables.sql` | Dimensions, control totals and flat facts | First and last month for each table |
| `03_create_gold_views.sql` | Reporting views | Every difference in `v_control_published` is zero or NULL |
| `05_create_star_schema.sql` | Facts with integer keys | Both check columns are zero |
| `04_dbvisualizer_queries.sql` | The analysis | |

## 4. Connect other tools (optional)

- **DbVisualizer:** create a Databricks connection with the JDBC URL from your SQL Warehouse connection details. Enter the access token in the password box. Never save it in this repository.
- **Power BI:** use Get Data, Azure Databricks, and import `dim_date`, `v_monthly_summary` and `v_list_movement`.
