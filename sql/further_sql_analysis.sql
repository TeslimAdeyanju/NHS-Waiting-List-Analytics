-- ============================================================
-- Further analysis on the Databricks star schema
-- (databricks/05_create_star_schema.sql). Databricks SQL, not MySQL.
-- ============================================================

USE CATALOG nhs_analysis;
USE SCHEMA nhs_waiting_list;

-- 1. The ten providers with the largest average waiting list in 2024/25
-- Specialties are added within each month first, then averaged across the months.
WITH monthly AS (
    SELECT f.trust_key, f.date_key, SUM(f.total_waiting) AS waiting
    FROM fact_rtt_incomplete_star f
    JOIN dim_date d ON d.date_key = f.date_key
    WHERE d.financial_year = '2024/25'
    GROUP BY f.trust_key, f.date_key
),
ranked AS (
    SELECT trust_key,
           ROUND(AVG(waiting))                             AS avg_waiting,
           RANK() OVER (ORDER BY AVG(waiting) DESC)        AS size_rank
    FROM monthly
    GROUP BY trust_key
)
SELECT r.size_rank, t.trust_name, r.avg_waiting
FROM ranked r
JOIN dim_trust t ON t.trust_key = r.trust_key
WHERE r.size_rank <= 10
ORDER BY r.size_rank;


-- 2. The longest median wait by specialty at the latest month end
-- A median cannot be added or averaged, so each one is shown at the level NHS England
-- published it. Lists under 1,000 patients are left out as too small to compare.
SELECT t.trust_name, tf.treatment_function_name, f.total_waiting, f.median_wait_weeks
FROM fact_rtt_incomplete_star f
JOIN dim_trust              t  ON t.trust_key               = f.trust_key
JOIN dim_treatment_function tf ON tf.treatment_function_key = f.treatment_function_key
WHERE f.date_key = (SELECT MAX(date_key) FROM fact_rtt_incomplete_star)
  AND f.total_waiting >= 1000
ORDER BY f.median_wait_weeks DESC
LIMIT 10;
