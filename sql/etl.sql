-- ============================================================
-- NHS Waiting List Analytics - ETL
-- Database: nhs_waiting_list_db (MySQL 8)
-- Creates the staging tables, the load procedures and the reporting views.
-- Run after schema.sql. python/load_to_mysql.py then fills the tables.
-- ============================================================

USE nhs_waiting_list_db;

-- ============================================================
-- STEP 1: Staging tables, one column per CSV column
-- ============================================================

DROP TABLE IF EXISTS stg_rtt_incomplete, stg_rtt_completed, stg_rtt_new_periods;

CREATE TABLE stg_rtt_incomplete (
    period_date             DATE        NOT NULL,
    region_code             VARCHAR(10) NOT NULL,
    provider_org_code       VARCHAR(10) NOT NULL,
    treatment_function_code VARCHAR(10) NOT NULL,
    band_0_5_wks            INT NOT NULL,
    band_6_10_wks           INT NOT NULL,
    band_11_15_wks          INT NOT NULL,
    band_16_18_wks          INT NOT NULL,
    band_19_23_wks          INT NOT NULL,
    band_24_28_wks          INT NOT NULL,
    band_29_33_wks          INT NOT NULL,
    band_34_38_wks          INT NOT NULL,
    band_39_43_wks          INT NOT NULL,
    band_44_48_wks          INT NOT NULL,
    band_49_52_wks          INT NOT NULL,
    band_52_plus            INT NOT NULL,
    total_waiting           INT NOT NULL,
    median_wait_weeks       DECIMAL(7,2) NULL,
    percentile_92_wait_weeks DECIMAL(7,2) NULL
);

CREATE TABLE stg_rtt_completed (
    period_date              DATE        NOT NULL,
    region_code              VARCHAR(10) NOT NULL,
    provider_org_code        VARCHAR(10) NOT NULL,
    treatment_function_code  VARCHAR(10) NOT NULL,
    pathway_type             VARCHAR(12) NOT NULL,
    total_completed          INT NOT NULL,
    completed_within_18_wks  INT NOT NULL,
    completed_over_52_wks    INT NOT NULL,
    unknown_clock_start      INT NOT NULL,
    median_wait_weeks        DECIMAL(7,2) NULL,
    percentile_95_wait_weeks DECIMAL(7,2) NULL
);

CREATE TABLE stg_rtt_new_periods (
    period_date              DATE        NOT NULL,
    region_code              VARCHAR(10) NOT NULL,
    provider_org_code        VARCHAR(10) NOT NULL,
    treatment_function_code  VARCHAR(10) NOT NULL,
    new_rtt_periods          INT NOT NULL
);


-- ============================================================
-- STEP 2: Staging to facts
-- Each procedure swaps the published codes for keys. An unknown code would silently
-- drop out of an inner join, so each one compares the total before and after and
-- raises an error if anything is lost.
-- ============================================================

DROP PROCEDURE IF EXISTS sp_load_fact_incomplete;
DROP PROCEDURE IF EXISTS sp_load_fact_completed;
DROP PROCEDURE IF EXISTS sp_load_fact_new_periods;

DELIMITER $$

CREATE PROCEDURE sp_load_fact_incomplete()
BEGIN
    -- Turn the 12 band columns into rows so dim_wait_band can filter them.
    INSERT INTO fact_rtt_incomplete
        (date_key, trust_key, region_key, treatment_function_key, wait_band_key, patients_waiting)
    SELECT d.date_key, t.trust_key, r.region_key, tf.treatment_function_key, wb.wait_band_key, u.patients
    FROM (
        SELECT period_date, region_code, provider_org_code, treatment_function_code, '0-5 weeks' AS band_label, band_0_5_wks AS patients FROM stg_rtt_incomplete WHERE band_0_5_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '6-10 weeks', band_6_10_wks FROM stg_rtt_incomplete WHERE band_6_10_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '11-15 weeks', band_11_15_wks FROM stg_rtt_incomplete WHERE band_11_15_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '16-18 weeks', band_16_18_wks FROM stg_rtt_incomplete WHERE band_16_18_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '19-23 weeks', band_19_23_wks FROM stg_rtt_incomplete WHERE band_19_23_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '24-28 weeks', band_24_28_wks FROM stg_rtt_incomplete WHERE band_24_28_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '29-33 weeks', band_29_33_wks FROM stg_rtt_incomplete WHERE band_29_33_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '34-38 weeks', band_34_38_wks FROM stg_rtt_incomplete WHERE band_34_38_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '39-43 weeks', band_39_43_wks FROM stg_rtt_incomplete WHERE band_39_43_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '44-48 weeks', band_44_48_wks FROM stg_rtt_incomplete WHERE band_44_48_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '49-52 weeks', band_49_52_wks FROM stg_rtt_incomplete WHERE band_49_52_wks > 0
        UNION ALL SELECT period_date, region_code, provider_org_code, treatment_function_code, '52+ weeks', band_52_plus FROM stg_rtt_incomplete WHERE band_52_plus > 0
    ) u
    JOIN dim_date               d  ON d.full_date                = u.period_date
    JOIN dim_trust              t  ON t.trust_code               = u.provider_org_code
    JOIN dim_region             r  ON r.region_code              = u.region_code
    JOIN dim_treatment_function tf ON tf.treatment_function_code = u.treatment_function_code
    JOIN dim_wait_band          wb ON wb.band_label              = u.band_label;

    IF (SELECT SUM(total_waiting) FROM stg_rtt_incomplete)
       <> (SELECT SUM(patients_waiting) FROM fact_rtt_incomplete) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'fact_rtt_incomplete does not agree to staging';
    END IF;
END$$

CREATE PROCEDURE sp_load_fact_completed()
BEGIN
    INSERT INTO fact_rtt_completed
        (date_key, trust_key, region_key, treatment_function_key, pathway_type, total_completed,
         completed_within_18_wks, completed_over_52_wks, unknown_clock_start,
         median_wait_weeks, percentile_95_wait_weeks)
    SELECT d.date_key, t.trust_key, r.region_key, tf.treatment_function_key, s.pathway_type, s.total_completed,
           s.completed_within_18_wks, s.completed_over_52_wks, s.unknown_clock_start,
           s.median_wait_weeks, s.percentile_95_wait_weeks
    FROM stg_rtt_completed s
    JOIN dim_date               d  ON d.full_date                = s.period_date
    JOIN dim_trust              t  ON t.trust_code               = s.provider_org_code
    JOIN dim_region             r  ON r.region_code              = s.region_code
    JOIN dim_treatment_function tf ON tf.treatment_function_code = s.treatment_function_code;

    IF (SELECT SUM(total_completed) FROM stg_rtt_completed)
       <> (SELECT SUM(total_completed) FROM fact_rtt_completed) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'fact_rtt_completed does not agree to staging';
    END IF;
END$$

CREATE PROCEDURE sp_load_fact_new_periods()
BEGIN
    INSERT INTO fact_rtt_new_periods
        (date_key, trust_key, region_key, treatment_function_key, new_rtt_periods)
    SELECT d.date_key, t.trust_key, r.region_key, tf.treatment_function_key, s.new_rtt_periods
    FROM stg_rtt_new_periods s
    JOIN dim_date               d  ON d.full_date                = s.period_date
    JOIN dim_trust              t  ON t.trust_code               = s.provider_org_code
    JOIN dim_region             r  ON r.region_code              = s.region_code
    JOIN dim_treatment_function tf ON tf.treatment_function_code = s.treatment_function_code;

    IF (SELECT SUM(new_rtt_periods) FROM stg_rtt_new_periods)
       <> (SELECT SUM(new_rtt_periods) FROM fact_rtt_new_periods) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'fact_rtt_new_periods does not agree to staging';
    END IF;
END$$

DELIMITER ;


-- ============================================================
-- STEP 3: Reporting views
-- ============================================================

-- v_monthly_summary: one row per month, provider and specialty.
-- The three facts have different grains (12 bands, 2 pathway types, 1 row), so joining
-- them directly would repeat rows and overstate every total. They are stacked with
-- UNION ALL and summed instead, like posting three journals to one ledger account.
-- NULL means "no figure for that month", which is different from nil.
CREATE OR REPLACE VIEW v_monthly_summary AS
SELECT
    d.date_key, d.full_date, d.year, d.financial_year, d.financial_quarter, d.month_name, d.is_covid_period,
    r.region_name,
    t.trust_code, t.trust_name, t.provider_type,
    tf.treatment_function_name, tf.specialty_group,
    SUM(m.total_waiting)          AS total_waiting,
    SUM(m.waiting_over_18wks)     AS waiting_over_18wks,
    SUM(m.waiting_over_52wks)     AS waiting_over_52wks,
    SUM(m.completed_admitted)     AS completed_admitted,
    SUM(m.completed_non_admitted) AS completed_non_admitted,
    SUM(m.new_rtt_periods)        AS new_rtt_periods
FROM (
    SELECT f.date_key, f.trust_key, f.region_key, f.treatment_function_key,
           f.patients_waiting                      AS total_waiting,
           f.patients_waiting * wb.is_breach       AS waiting_over_18wks,
           f.patients_waiting * wb.is_long_waiter  AS waiting_over_52wks,
           NULL AS completed_admitted, NULL AS completed_non_admitted, NULL AS new_rtt_periods
    FROM fact_rtt_incomplete f
    JOIN dim_wait_band wb ON wb.wait_band_key = f.wait_band_key
    UNION ALL
    SELECT date_key, trust_key, region_key, treatment_function_key, NULL, NULL, NULL,
           CASE WHEN pathway_type = 'Admitted'     THEN total_completed END,
           CASE WHEN pathway_type = 'Non-Admitted' THEN total_completed END,
           NULL
    FROM fact_rtt_completed
    UNION ALL
    SELECT date_key, trust_key, region_key, treatment_function_key, NULL, NULL, NULL, NULL, NULL,
           new_rtt_periods
    FROM fact_rtt_new_periods
) m
JOIN dim_date               d  ON d.date_key                = m.date_key
JOIN dim_trust              t  ON t.trust_key               = m.trust_key
JOIN dim_region             r  ON r.region_key              = m.region_key
JOIN dim_treatment_function tf ON tf.treatment_function_key = m.treatment_function_key
GROUP BY
    d.date_key, d.full_date, d.year, d.financial_year, d.financial_quarter, d.month_name, d.is_covid_period,
    r.region_name, t.trust_code, t.trust_name, t.provider_type,
    tf.treatment_function_name, tf.specialty_group;


-- v_national_monthly: one row per month for England, straight from the facts.
-- total_completed stays NULL when either pathway type is missing, so a part-month
-- is never shown as a fall in activity.
CREATE OR REPLACE VIEW v_national_monthly AS
SELECT
    d.date_key, d.full_date, d.year, d.financial_year, d.financial_quarter, d.is_covid_period,
    w.total_waiting, w.waiting_over_18wks, w.waiting_over_52wks,
    ROUND(100 * w.waiting_over_18wks / w.total_waiting, 1) AS breach_rate_pct,
    c.completed_admitted, c.completed_non_admitted,
    c.completed_admitted + c.completed_non_admitted        AS total_completed,
    n.new_rtt_periods
FROM dim_date d
LEFT JOIN (
    -- STRAIGHT_JOIN reads the fact table once in month order. Left to itself, MySQL
    -- starts from the 12 bands and looks up millions of rows one at a time.
    SELECT STRAIGHT_JOIN f.date_key,
           SUM(f.patients_waiting)                     AS total_waiting,
           SUM(f.patients_waiting * wb.is_breach)      AS waiting_over_18wks,
           SUM(f.patients_waiting * wb.is_long_waiter) AS waiting_over_52wks
    FROM fact_rtt_incomplete f
    JOIN dim_wait_band wb ON wb.wait_band_key = f.wait_band_key
    GROUP BY f.date_key
) w ON w.date_key = d.date_key
LEFT JOIN (
    SELECT date_key,
           SUM(CASE WHEN pathway_type = 'Admitted'     THEN total_completed END) AS completed_admitted,
           SUM(CASE WHEN pathway_type = 'Non-Admitted' THEN total_completed END) AS completed_non_admitted
    FROM fact_rtt_completed
    GROUP BY date_key
) c ON c.date_key = d.date_key
LEFT JOIN (
    SELECT date_key, SUM(new_rtt_periods) AS new_rtt_periods
    FROM fact_rtt_new_periods
    GROUP BY date_key
) n ON n.date_key = d.date_key;


-- v_list_movement: the waiting list as a roll-forward, like a debtors control account.
--     opening + new clock starts - completed - unreported removals = closing
-- It uses the published totals, so it also covers the months with no provider file.
-- Unreported removals are NHS England's own balancing figure: people who left the list
-- without a reported treatment. The movement therefore always balances by construction.
CREATE OR REPLACE VIEW v_list_movement AS
SELECT
    d.date_key, d.full_date, d.financial_year,
    LAG(p.total_waiting) OVER (ORDER BY p.period_date)                    AS opening_waiting,
    p.new_rtt_periods,
    p.completed_admitted + p.completed_non_admitted                       AS total_completed,
    p.unreported_removals,
    p.total_waiting                                                       AS closing_waiting,
    p.total_waiting - LAG(p.total_waiting) OVER (ORDER BY p.period_date)  AS net_change
FROM ref_published_totals p
JOIN dim_date d ON d.full_date = p.period_date;


-- v_control_published: loaded less published for every month. Every difference should be
-- zero, or NULL where NHS England's provider file for the month is not held.
CREATE OR REPLACE VIEW v_control_published AS
SELECT
    n.full_date,
    n.total_waiting          - p.total_waiting          AS diff_total_waiting,
    n.waiting_over_18wks     - p.waiting_over_18_wks    AS diff_over_18wks,
    n.waiting_over_52wks     - p.waiting_over_52_wks    AS diff_over_52wks,
    n.completed_admitted     - p.completed_admitted     AS diff_admitted,
    n.completed_non_admitted - p.completed_non_admitted AS diff_non_admitted,
    n.new_rtt_periods        - p.new_rtt_periods        AS diff_new_periods
FROM v_national_monthly n
JOIN ref_published_totals p ON p.period_date = n.full_date;
