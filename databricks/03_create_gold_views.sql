-- ============================================================
-- NHS Waiting List Analytics - Databricks Gold Views
-- The same views as sql/etl.sql in MySQL, built on the flat Delta tables.
-- Run after 02_create_delta_tables.sql
-- ============================================================

USE CATALOG nhs_analysis;
USE SCHEMA nhs_waiting_list;

-- ============================================================
-- v_monthly_summary: one row per month, provider and specialty
-- Completed pathways have two rows per provider and specialty (admitted and
-- non-admitted). Joining them to the waiting list would count every waiting patient
-- twice, so the facts are stacked with UNION ALL and then summed.
-- NULL means there is no figure for that month, which is different from nil.
-- ============================================================

CREATE OR REPLACE VIEW v_monthly_summary AS
SELECT
    m.period_date, d.financial_year,
    r.region_name,
    m.provider_org_code, t.trust_name, t.provider_type,
    tf.treatment_function_name, tf.specialty_group,
    SUM(m.total_waiting)          AS total_waiting,
    SUM(m.waiting_over_18wks)     AS waiting_over_18wks,
    SUM(m.waiting_over_52wks)     AS waiting_over_52wks,
    SUM(m.completed_admitted)     AS completed_admitted,
    SUM(m.completed_non_admitted) AS completed_non_admitted,
    SUM(m.new_rtt_periods)        AS new_rtt_periods
FROM (
    SELECT period_date, region_code, provider_org_code, treatment_function_code,
           total_waiting,
           total_waiting - band_0_5_wks - band_6_10_wks - band_11_15_wks - band_16_18_wks AS waiting_over_18wks,
           band_52_plus               AS waiting_over_52wks,
           CAST(NULL AS BIGINT)       AS completed_admitted,
           CAST(NULL AS BIGINT)       AS completed_non_admitted,
           CAST(NULL AS BIGINT)       AS new_rtt_periods
    FROM fact_rtt_incomplete
    UNION ALL
    SELECT period_date, region_code, provider_org_code, treatment_function_code, NULL, NULL, NULL,
           CASE WHEN pathway_type = 'Admitted'     THEN total_completed END,
           CASE WHEN pathway_type = 'Non-Admitted' THEN total_completed END,
           NULL
    FROM fact_rtt_completed
    UNION ALL
    SELECT period_date, region_code, provider_org_code, treatment_function_code, NULL, NULL, NULL, NULL, NULL,
           new_rtt_periods
    FROM fact_rtt_new_periods
) m
JOIN dim_date               d  ON d.full_date                = m.period_date
JOIN dim_region             r  ON r.region_code              = m.region_code
JOIN dim_trust              t  ON t.trust_code               = m.provider_org_code
JOIN dim_treatment_function tf ON tf.treatment_function_code = m.treatment_function_code
GROUP BY
    m.period_date, d.financial_year, r.region_name, m.provider_org_code, t.trust_name,
    t.provider_type, tf.treatment_function_name, tf.specialty_group;


-- ============================================================
-- v_national_monthly: one row per month for England
-- dim_date gives every month a row, so LAG compares with the right month.
-- ============================================================

CREATE OR REPLACE VIEW v_national_monthly AS
SELECT
    d.full_date AS period_date,
    d.financial_year,
    SUM(s.total_waiting)                                                   AS total_waiting,
    SUM(s.waiting_over_18wks)                                              AS waiting_over_18wks,
    SUM(s.waiting_over_52wks)                                              AS waiting_over_52wks,
    ROUND(100.0 * SUM(s.waiting_over_18wks) / SUM(s.total_waiting), 1)     AS breach_rate_pct,
    SUM(s.completed_admitted)                                              AS completed_admitted,
    SUM(s.completed_non_admitted)                                          AS completed_non_admitted,
    -- NULL when either pathway type is missing, so a part-month is not shown as a fall.
    SUM(s.completed_admitted) + SUM(s.completed_non_admitted)              AS total_completed,
    SUM(s.new_rtt_periods)                                                 AS new_rtt_periods
FROM dim_date d
LEFT JOIN v_monthly_summary s ON s.period_date = d.full_date
GROUP BY d.full_date, d.financial_year;


-- ============================================================
-- v_list_movement: the waiting list as a roll-forward, from the published totals
--     opening + new clock starts - completed - unreported removals = closing
-- Unreported removals are NHS England's balancing figure: people who left the list
-- without a reported treatment.
-- ============================================================

CREATE OR REPLACE VIEW v_list_movement AS
SELECT
    p.period_date, d.financial_year,
    LAG(p.total_waiting) OVER (ORDER BY p.period_date)                   AS opening_waiting,
    p.new_rtt_periods,
    p.completed_admitted + p.completed_non_admitted                      AS total_completed,
    p.unreported_removals,
    p.total_waiting                                                      AS closing_waiting,
    p.total_waiting - LAG(p.total_waiting) OVER (ORDER BY p.period_date) AS net_change
FROM ref_published_totals p
JOIN dim_date d ON d.full_date = p.period_date;


-- ============================================================
-- v_control_published: loaded less published. Every figure should be zero, or NULL
-- where the provider file for the month is not held.
-- ============================================================

CREATE OR REPLACE VIEW v_control_published AS
SELECT
    n.period_date,
    n.total_waiting          - p.total_waiting          AS diff_total_waiting,
    n.waiting_over_18wks     - p.waiting_over_18_wks    AS diff_over_18wks,
    n.waiting_over_52wks     - p.waiting_over_52_wks    AS diff_over_52wks,
    n.completed_admitted     - p.completed_admitted     AS diff_admitted,
    n.completed_non_admitted - p.completed_non_admitted AS diff_non_admitted,
    n.new_rtt_periods        - p.new_rtt_periods        AS diff_new_periods
FROM v_national_monthly n
JOIN ref_published_totals p ON p.period_date = n.period_date;

SELECT * FROM v_control_published ORDER BY period_date;
