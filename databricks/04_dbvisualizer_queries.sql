-- ============================================================
-- NHS Waiting List Analytics - Databricks Query Suite
-- The Databricks versions of sql/analysis.sql, for the SQL Editor or DbVisualizer.
-- Question: when the waiting list moves, is it because more patients are being
--           treated, or because fewer are starting a pathway?
--
-- The waiting list is a balance: add it across providers, never across months.
-- ============================================================

USE CATALOG nhs_analysis;
USE SCHEMA nhs_waiting_list;


-- QUERY 1: National waiting list trend
SELECT
    period_date, financial_year, total_waiting,
    total_waiting - LAG(total_waiting)     OVER (ORDER BY period_date) AS mom_change,
    total_waiting - LAG(total_waiting, 12) OVER (ORDER BY period_date) AS yoy_change
FROM v_national_monthly
ORDER BY period_date;


-- QUERY 2: What moved the list? The roll-forward by financial year
-- balance_check should be zero.
SELECT
    financial_year,
    COUNT(*)                 AS months,
    SUM(new_rtt_periods)     AS new_clock_starts,
    SUM(total_completed)     AS completed_pathways,
    SUM(unreported_removals) AS unreported_removals,
    SUM(net_change)          AS change_in_list,
    SUM(net_change - (new_rtt_periods - total_completed - unreported_removals)) AS balance_check
FROM v_list_movement
WHERE net_change IS NOT NULL
GROUP BY financial_year
ORDER BY financial_year;


-- QUERY 3: The two times the list fell, compared with the period before each
WITH periods AS (
    SELECT 1 AS sort_order, 'Before COVID' AS period, DATE '2019-05-01' AS first_month, DATE '2020-02-01' AS last_month
    UNION ALL SELECT 2, 'First COVID fall',    DATE '2020-03-01', DATE '2020-05-01'
    UNION ALL SELECT 3, 'Rise to the peak',    DATE '2022-02-01', DATE '2023-08-01'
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
JOIN v_list_movement m ON m.period_date BETWEEN p.first_month AND p.last_month
GROUP BY p.sort_order, p.period
ORDER BY p.sort_order;


-- QUERY 4: Long waits
SELECT
    period_date, total_waiting, waiting_over_18wks, breach_rate_pct, waiting_over_52wks,
    ROUND(100.0 * waiting_over_52wks / total_waiting, 2) AS over_52wks_pct,
    waiting_over_52wks - LAG(waiting_over_52wks) OVER (ORDER BY period_date) AS over_52wks_mom_change
FROM v_national_monthly
ORDER BY period_date;


-- QUERY 5: Specialty position at the latest month end
SELECT
    treatment_function_name, specialty_group,
    SUM(total_waiting)                                                AS waiting,
    ROUND(100.0 * SUM(waiting_over_18wks) / SUM(total_waiting), 1)    AS breach_rate_pct,
    ROUND(100.0 * SUM(waiting_over_52wks) / SUM(total_waiting), 2)    AS over_52wks_pct
FROM v_monthly_summary
WHERE period_date = (SELECT MAX(period_date) FROM fact_rtt_incomplete)
GROUP BY treatment_function_name, specialty_group
HAVING SUM(total_waiting) > 0
ORDER BY waiting DESC;


-- QUERY 6: Regions by financial year
-- Totalled by month first, so the average is of month-end balances.
WITH monthly AS (
    SELECT financial_year, period_date, region_name,
           SUM(total_waiting)      AS waiting,
           SUM(waiting_over_18wks) AS over_18,
           SUM(waiting_over_52wks) AS over_52,
           SUM(new_rtt_periods)    AS starts
    FROM v_monthly_summary
    GROUP BY financial_year, period_date, region_name
)
SELECT
    financial_year, region_name,
    ROUND(AVG(waiting))                          AS avg_month_end_waiting,
    ROUND(100.0 * SUM(over_18) / SUM(waiting), 1) AS breach_rate_pct,
    ROUND(100.0 * SUM(over_52) / SUM(waiting), 2) AS over_52wks_pct,
    ROUND(AVG(starts))                           AS avg_new_clock_starts
FROM monthly
GROUP BY financial_year, region_name
ORDER BY financial_year, breach_rate_pct DESC;


-- QUERY 7: Provider league table at the latest month end
-- Lists under 1,000 patients are left out because their percentages are unstable.
WITH latest AS (
    SELECT region_name, provider_org_code, trust_name, provider_type,
           SUM(total_waiting) AS waiting, SUM(waiting_over_18wks) AS over_18
    FROM v_monthly_summary
    WHERE period_date = (SELECT MAX(period_date) FROM fact_rtt_incomplete)
    GROUP BY region_name, provider_org_code, trust_name, provider_type
    HAVING SUM(total_waiting) >= 1000
)
SELECT *,
    ROUND(100.0 * over_18 / waiting, 1)                                 AS breach_rate_pct,
    RANK() OVER (PARTITION BY region_name ORDER BY over_18 / waiting DESC) AS rank_in_region
FROM latest
ORDER BY region_name, rank_in_region;


-- QUERY 8: Recovery against 2019/20 (100 = the 2019/20 monthly average)
WITH base AS (
    SELECT AVG(new_rtt_periods) AS starts, AVG(total_completed) AS completed, AVG(total_waiting) AS waiting
    FROM v_national_monthly
    WHERE financial_year = '2019/20'
)
SELECT
    m.period_date,
    ROUND(100.0 * m.new_rtt_periods / b.starts, 1)    AS new_starts_index,
    ROUND(100.0 * m.total_completed / b.completed, 1) AS completed_index,
    ROUND(100.0 * m.total_waiting   / b.waiting, 1)   AS waiting_list_index
FROM v_national_monthly m
CROSS JOIN base b
ORDER BY m.period_date;
