-- ============================================================
-- NHS Waiting List Analytics - Databricks Delta Tables
-- Catalog and schema: nhs_analysis.nhs_waiting_list
-- Source: the files in data/databricks_data, uploaded to a volume
--         (see 01_upload_processed_csvs.md)
-- Creates the dimensions, the published control totals and the flat fact tables.
-- ============================================================

CREATE CATALOG IF NOT EXISTS nhs_analysis;
USE CATALOG nhs_analysis;
CREATE SCHEMA IF NOT EXISTS nhs_waiting_list;
USE SCHEMA nhs_waiting_list;

-- ============================================================
-- Dimensions and control totals
-- ============================================================

CREATE OR REPLACE TABLE dim_date USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/dim_date.csv', format => 'csv', header => true);

CREATE OR REPLACE TABLE dim_region USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/dim_region.csv', format => 'csv', header => true);

CREATE OR REPLACE TABLE dim_trust USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/dim_trust.csv', format => 'csv', header => true);

CREATE OR REPLACE TABLE dim_treatment_function USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/dim_treatment_function.csv', format => 'csv', header => true);

CREATE OR REPLACE TABLE dim_wait_band USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/dim_wait_band.csv', format => 'csv', header => true);

CREATE OR REPLACE TABLE ref_published_totals USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/ref_published_totals.csv', format => 'csv', header => true);

-- ============================================================
-- Flat facts, one row per month, provider and specialty
-- The published C_999 total rows were removed in Python, so these can be added up.
-- ============================================================

CREATE OR REPLACE TABLE fact_rtt_incomplete USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/fact_rtt_incomplete.csv', format => 'csv', header => true);

-- pathway_type tells admitted and non-admitted rows apart.
CREATE OR REPLACE TABLE fact_rtt_completed USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/fact_rtt_completed_admitted.csv', format => 'csv', header => true)
UNION ALL
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/fact_rtt_completed_non_admitted.csv', format => 'csv', header => true);

CREATE OR REPLACE TABLE fact_rtt_new_periods USING DELTA AS
SELECT * EXCEPT (_rescued_data)
FROM read_files('/Volumes/nhs_analysis/nhs_waiting_list/raw_csv/fact_rtt_new_periods.csv', format => 'csv', header => true);

-- ============================================================
-- Coverage check: months loaded for each table
-- ============================================================

SELECT 'fact_rtt_incomplete' AS table_name, MIN(period_date) AS first_month,
       MAX(period_date) AS last_month, COUNT(DISTINCT period_date) AS months
FROM fact_rtt_incomplete
UNION ALL
SELECT 'fact_rtt_completed ' || pathway_type, MIN(period_date), MAX(period_date), COUNT(DISTINCT period_date)
FROM fact_rtt_completed GROUP BY pathway_type
UNION ALL
SELECT 'fact_rtt_new_periods', MIN(period_date), MAX(period_date), COUNT(DISTINCT period_date)
FROM fact_rtt_new_periods;
