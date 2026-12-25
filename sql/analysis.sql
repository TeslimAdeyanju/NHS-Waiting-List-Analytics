-- ============================================================
-- NHS Waiting List Analytics - Core Analytical Queries
-- Database: nhs_waiting_list_db (MySQL 8)
-- Question: when the waiting list moves, is it because more patients are being
--           treated, or because fewer are starting a pathway?
--
-- Two rules run through every query:
--   1. The waiting list is a balance. Add it across providers, never across months;
--      over a year, use an average or the closing figure.
--   2. New clock starts and completed pathways are flows, so months can be added.
-- Each fact is totalled to the reporting grain before joining, to avoid double counting.
-- ============================================================

USE nhs_waiting_list_db;


-- ============================================================
-- QUERY 1: National waiting list trend
-- dim_date supplies a row for every month, so LAG still compares with the right
-- month when one is missing. The change is then NULL rather than wrong.
-- ============================================================

SELECT
    full_date AS reporting_month,
    financial_year,
    total_waiting,
    total_waiting - LAG(total_waiting)     OVER (ORDER BY full_date) AS mom_change,
    total_waiting - LAG(total_waiting, 12) OVER (ORDER BY full_date) AS yoy_change
FROM v_national_monthly
ORDER BY full_date;


-- ============================================================
-- QUERY 2: What moved the list? The roll-forward by financial year
-- opening + new clock starts - completed - unreported removals = closing
-- New starts exceed completed treatments in every year, even when the list falls,
-- because some people leave without a reported treatment. Comparing starts with
-- treatments alone would therefore give the wrong direction.
-- ============================================================

SELECT
    financial_year,
    COUNT(*)                 AS months,
    SUM(new_rtt_periods)     AS new_clock_starts,
    SUM(total_completed)     AS completed_pathways,
    SUM(unreported_removals) AS unreported_removals,
    SUM(net_change)          AS change_in_list,
    -- Should be zero: proves the roll-forward balances.
    SUM(net_change - (new_rtt_periods - total_completed - unreported_removals)) AS balance_check
FROM v_list_movement
WHERE net_change IS NOT NULL            -- the first month has no opening balance
GROUP BY financial_year
ORDER BY financial_year;


-- ============================================================
-- QUERY 3: The two times the list fell, compared with the period before each
-- Averages per month are used because the periods differ in length.
-- ============================================================

WITH periods AS (
    SELECT 1 AS sort_order, 'Before COVID'     AS period, DATE '2019-05-01' AS first_month, DATE '2020-02-01' AS last_month
    UNION ALL SELECT 2, 'First COVID fall',  DATE '2020-03-01', DATE '2020-05-01'
    UNION ALL SELECT 3, 'Rise to the peak',  DATE '2022-02-01', DATE '2023-08-01'
    UNION ALL SELECT 4, 'Fall since the peak', DATE '2023-09-01', DATE '2025-03-01'
)
SELECT
    p.period,
    COUNT(*)                          AS months,
    SUM(m.net_change)                 AS change_in_list,
    ROUND(AVG(m.new_rtt_periods))     AS avg_new_clock_starts,
    ROUND(AVG(m.total_completed))     AS avg_completed,
    ROUND(AVG(m.unreported_removals)) AS avg_unreported_removals
FROM periods p
JOIN v_list_movement m ON m.full_date BETWEEN p.first_month AND p.last_month
GROUP BY p.sort_order, p.period
ORDER BY p.sort_order;


-- ============================================================
-- QUERY 4: Long waits
-- ============================================================

SELECT
    full_date AS reporting_month,
    total_waiting,
    waiting_over_18wks,
    breach_rate_pct,
    waiting_over_52wks,
    ROUND(100 * waiting_over_52wks / total_waiting, 2) AS over_52wks_pct,
    waiting_over_52wks - LAG(waiting_over_52wks) OVER (ORDER BY full_date) AS over_52wks_mom_change
FROM v_national_monthly
ORDER BY full_date;


-- ============================================================
-- QUERY 5: Specialty position at the latest month end
-- The balance is taken at one date, like an aged debtors report.
-- ============================================================

SELECT
    tf.treatment_function_name,
    tf.specialty_group,
    SUM(f.patients_waiting) AS total_waiting,
    ROUND(100 * SUM(f.patients_waiting * wb.is_breach)      / SUM(f.patients_waiting), 1) AS breach_rate_pct,
    ROUND(100 * SUM(f.patients_waiting * wb.is_long_waiter) / SUM(f.patients_waiting), 2) AS over_52wks_pct
FROM fact_rtt_incomplete f
JOIN dim_treatment_function tf ON tf.treatment_function_key = f.treatment_function_key
JOIN dim_wait_band          wb ON wb.wait_band_key          = f.wait_band_key
WHERE f.date_key = (SELECT MAX(date_key) FROM fact_rtt_incomplete)
GROUP BY tf.treatment_function_name, tf.specialty_group
ORDER BY total_waiting DESC;


-- ============================================================
-- QUERY 6: Regions by financial year
-- Average month-end list, with rates weighted by patients. New starts are shown per
-- month because some years have a missing file for another measure.
-- ============================================================

WITH waiting AS (
    -- STRAIGHT_JOIN reads the fact table once instead of row by row through an index.
    SELECT STRAIGHT_JOIN d.financial_year, f.region_key,
           SUM(f.patients_waiting) / COUNT(DISTINCT f.date_key)                       AS avg_waiting,
           100 * SUM(f.patients_waiting * wb.is_breach)      / SUM(f.patients_waiting) AS breach_rate,
           100 * SUM(f.patients_waiting * wb.is_long_waiter) / SUM(f.patients_waiting) AS long_rate
    FROM fact_rtt_incomplete f
    JOIN dim_date      d  ON d.date_key       = f.date_key
    JOIN dim_wait_band wb ON wb.wait_band_key = f.wait_band_key
    GROUP BY d.financial_year, f.region_key
),
starts AS (
    SELECT d.financial_year, f.region_key,
           SUM(f.new_rtt_periods) / COUNT(DISTINCT f.date_key) AS avg_starts
    FROM fact_rtt_new_periods f
    JOIN dim_date d ON d.date_key = f.date_key
    GROUP BY d.financial_year, f.region_key
)
SELECT
    w.financial_year,
    r.region_name,
    ROUND(w.avg_waiting)    AS avg_month_end_waiting,
    ROUND(w.breach_rate, 1) AS breach_rate_pct,
    ROUND(w.long_rate, 2)   AS over_52wks_pct,
    ROUND(s.avg_starts)     AS avg_new_clock_starts
FROM waiting w
JOIN starts     s ON s.financial_year = w.financial_year AND s.region_key = w.region_key
JOIN dim_region r ON r.region_key     = w.region_key
ORDER BY w.financial_year, breach_rate_pct DESC;


-- ============================================================
-- QUERY 7: Provider league table at the latest month end
-- Small lists give unstable percentages, so providers under 1,000 patients are left
-- out. Rank 1 is the highest share waiting over 18 weeks in the region.
-- ============================================================

WITH latest AS (
    SELECT f.trust_key, f.region_key,
           SUM(f.patients_waiting)                AS total_waiting,
           SUM(f.patients_waiting * wb.is_breach) AS over_18wks
    FROM fact_rtt_incomplete f
    JOIN dim_wait_band wb ON wb.wait_band_key = f.wait_band_key
    WHERE f.date_key = (SELECT MAX(date_key) FROM fact_rtt_incomplete)
    GROUP BY f.trust_key, f.region_key
    HAVING SUM(f.patients_waiting) >= 1000
)
SELECT
    r.region_name,
    t.trust_code,
    t.trust_name,
    t.provider_type,
    l.total_waiting,
    ROUND(100 * l.over_18wks / l.total_waiting, 1) AS breach_rate_pct,
    RANK() OVER (PARTITION BY l.region_key ORDER BY l.over_18wks / l.total_waiting DESC) AS rank_in_region
FROM latest l
JOIN dim_trust  t ON t.trust_key  = l.trust_key
JOIN dim_region r ON r.region_key = l.region_key
ORDER BY r.region_name, rank_in_region;


-- ============================================================
-- QUERY 8: Recovery against 2019/20 (100 = the 2019/20 monthly average)
-- The base year includes March 2020, when COVID had already cut activity.
-- ============================================================

WITH base AS (
    SELECT AVG(new_rtt_periods) AS starts, AVG(total_completed) AS completed, AVG(total_waiting) AS waiting
    FROM v_national_monthly
    WHERE financial_year = '2019/20'
)
SELECT
    m.full_date AS reporting_month,
    ROUND(100 * m.new_rtt_periods / b.starts, 1)    AS new_starts_index,
    ROUND(100 * m.total_completed / b.completed, 1) AS completed_index,
    ROUND(100 * m.total_waiting   / b.waiting, 1)   AS waiting_list_index
FROM v_national_monthly m
CROSS JOIN base b
ORDER BY m.full_date;
