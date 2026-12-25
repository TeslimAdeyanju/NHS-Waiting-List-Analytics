-- ============================================================
-- NHS Waiting List Analytics - Databricks Star Schema Layer
-- Swaps the published codes in the flat tables for integer keys.
-- Run after 02_create_delta_tables.sql
--
-- LEFT JOIN is used on purpose. An unknown code then shows up as a NULL key in the
-- checks at the end, instead of quietly dropping patients out of the totals.
-- region_key comes from the fact row, because a few providers changed region.
-- ============================================================

USE CATALOG nhs_analysis;
USE SCHEMA nhs_waiting_list;

-- ============================================================
-- STEP 1: Waiting list, one row per month, provider and specialty
-- ============================================================

CREATE OR REPLACE TABLE fact_rtt_incomplete_star USING DELTA AS
SELECT
    d.date_key, t.trust_key, r.region_key, tf.treatment_function_key,
    f.total_waiting,
    f.median_wait_weeks,
    f.percentile_92_wait_weeks,
    f.band_0_5_wks,
    f.band_6_10_wks,
    f.band_11_15_wks,
    f.band_16_18_wks,
    f.band_19_23_wks,
    f.band_24_28_wks,
    f.band_29_33_wks,
    f.band_34_38_wks,
    f.band_39_43_wks,
    f.band_44_48_wks,
    f.band_49_52_wks,
    f.band_52_plus
FROM fact_rtt_incomplete f
LEFT JOIN dim_date               d  ON d.full_date                = f.period_date
LEFT JOIN dim_trust              t  ON t.trust_code               = f.provider_org_code
LEFT JOIN dim_region             r  ON r.region_code              = f.region_code
LEFT JOIN dim_treatment_function tf ON tf.treatment_function_code = f.treatment_function_code;

-- ============================================================
-- STEP 2: Completed pathways, with one row for each pathway type
-- ============================================================

CREATE OR REPLACE TABLE fact_rtt_completed_star USING DELTA AS
SELECT
    d.date_key, t.trust_key, r.region_key, tf.treatment_function_key,
    f.pathway_type,
    f.total_completed,
    f.completed_within_18_wks,
    f.completed_over_52_wks,
    f.unknown_clock_start,
    f.median_wait_weeks,
    f.percentile_95_wait_weeks
FROM fact_rtt_completed f
LEFT JOIN dim_date               d  ON d.full_date                = f.period_date
LEFT JOIN dim_trust              t  ON t.trust_code               = f.provider_org_code
LEFT JOIN dim_region             r  ON r.region_code              = f.region_code
LEFT JOIN dim_treatment_function tf ON tf.treatment_function_code = f.treatment_function_code;

-- ============================================================
-- STEP 3: New clock starts
-- ============================================================

CREATE OR REPLACE TABLE fact_rtt_new_periods_star USING DELTA AS
SELECT
    d.date_key, t.trust_key, r.region_key, tf.treatment_function_key,
    f.new_rtt_periods
FROM fact_rtt_new_periods f
LEFT JOIN dim_date               d  ON d.full_date                = f.period_date
LEFT JOIN dim_trust              t  ON t.trust_code               = f.provider_org_code
LEFT JOIN dim_region             r  ON r.region_code              = f.region_code
LEFT JOIN dim_treatment_function tf ON tf.treatment_function_code = f.treatment_function_code;

-- ============================================================
-- STEP 4: Waiting list by wait band
-- Turns the 12 band columns into rows so dim_wait_band can filter them.
-- ============================================================

CREATE OR REPLACE TABLE fact_rtt_wait_band_star USING DELTA AS
WITH unpivoted AS (
    SELECT period_date, region_code, provider_org_code, treatment_function_code, '0-5 weeks' AS band_label, band_0_5_wks AS waiting_count FROM fact_rtt_incomplete WHERE band_0_5_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '6-10 weeks', band_6_10_wks FROM fact_rtt_incomplete WHERE band_6_10_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '11-15 weeks', band_11_15_wks FROM fact_rtt_incomplete WHERE band_11_15_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '16-18 weeks', band_16_18_wks FROM fact_rtt_incomplete WHERE band_16_18_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '19-23 weeks', band_19_23_wks FROM fact_rtt_incomplete WHERE band_19_23_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '24-28 weeks', band_24_28_wks FROM fact_rtt_incomplete WHERE band_24_28_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '29-33 weeks', band_29_33_wks FROM fact_rtt_incomplete WHERE band_29_33_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '34-38 weeks', band_34_38_wks FROM fact_rtt_incomplete WHERE band_34_38_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '39-43 weeks', band_39_43_wks FROM fact_rtt_incomplete WHERE band_39_43_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '44-48 weeks', band_44_48_wks FROM fact_rtt_incomplete WHERE band_44_48_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '49-52 weeks', band_49_52_wks FROM fact_rtt_incomplete WHERE band_49_52_wks > 0
    UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '52+ weeks', band_52_plus FROM fact_rtt_incomplete WHERE band_52_plus > 0
)
SELECT
    d.date_key, t.trust_key, r.region_key, tf.treatment_function_key, wb.wait_band_key,
    f.waiting_count
FROM unpivoted f
LEFT JOIN dim_date               d  ON d.full_date                = f.period_date
LEFT JOIN dim_trust              t  ON t.trust_code               = f.provider_org_code
LEFT JOIN dim_region             r  ON r.region_code              = f.region_code
LEFT JOIN dim_treatment_function tf ON tf.treatment_function_code = f.treatment_function_code
LEFT JOIN dim_wait_band          wb ON wb.band_label              = f.band_label;

-- ============================================================
-- STEP 5: Checks. Both figures should be zero for every table.
-- ============================================================

SELECT 'fact_rtt_incomplete_star' AS table_name,
       SUM(CASE WHEN date_key IS NULL OR trust_key IS NULL OR region_key IS NULL
                  OR treatment_function_key IS NULL THEN 1 ELSE 0 END) AS rows_missing_a_key,
       SUM(total_waiting) - (SELECT SUM(total_waiting) FROM fact_rtt_incomplete) AS difference_from_flat_table
FROM fact_rtt_incomplete_star
UNION ALL
SELECT 'fact_rtt_completed_star',
       SUM(CASE WHEN date_key IS NULL OR trust_key IS NULL OR region_key IS NULL
                  OR treatment_function_key IS NULL THEN 1 ELSE 0 END),
       SUM(total_completed) - (SELECT SUM(total_completed) FROM fact_rtt_completed)
FROM fact_rtt_completed_star
UNION ALL
SELECT 'fact_rtt_new_periods_star',
       SUM(CASE WHEN date_key IS NULL OR trust_key IS NULL OR region_key IS NULL
                  OR treatment_function_key IS NULL THEN 1 ELSE 0 END),
       SUM(new_rtt_periods) - (SELECT SUM(new_rtt_periods) FROM fact_rtt_new_periods)
FROM fact_rtt_new_periods_star
UNION ALL
SELECT 'fact_rtt_wait_band_star',
       SUM(CASE WHEN date_key IS NULL OR trust_key IS NULL OR region_key IS NULL
                  OR treatment_function_key IS NULL OR wait_band_key IS NULL THEN 1 ELSE 0 END),
       SUM(waiting_count) - (SELECT SUM(total_waiting) FROM fact_rtt_incomplete)
FROM fact_rtt_wait_band_star;
