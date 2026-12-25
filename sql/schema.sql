-- ============================================================
-- NHS Waiting List Analytics - Star Schema
-- Database: nhs_waiting_list_db (MySQL 8)
-- Source:   NHS England RTT Statistics
--           https://www.england.nhs.uk/statistics/statistical-work-areas/rtt-waiting-times/
--
-- WARNING: this script drops and recreates every table. Nothing is lost that
-- cannot be rebuilt, because every row comes from data/databricks_data.
--
-- The dimensions are not seeded here. python/export_dimensions.py builds them once
-- and both MySQL and Databricks load the same files, so there is one version of
-- each region, band and specialty rather than two that can disagree.
-- ============================================================

CREATE DATABASE IF NOT EXISTS nhs_waiting_list_db
    CHARACTER SET utf8mb4
    COLLATE utf8mb4_unicode_ci;

USE nhs_waiting_list_db;

-- Facts first, because they hold the foreign keys.
DROP TABLE IF EXISTS fact_rtt_incomplete, fact_rtt_completed, fact_rtt_new_periods;
DROP TABLE IF EXISTS dim_trust;
DROP TABLE IF EXISTS dim_date, dim_region, dim_treatment_function, dim_wait_band, ref_published_totals;


-- ============================================================
-- DIMENSION TABLES
-- ============================================================

CREATE TABLE dim_date (
    date_key            INT          PRIMARY KEY COMMENT 'YYYYMM',
    full_date           DATE         NOT NULL UNIQUE COMMENT 'First day of the reporting month',
    year                SMALLINT     NOT NULL,
    quarter             TINYINT      NOT NULL,
    month               TINYINT      NOT NULL,
    month_name          VARCHAR(10)  NOT NULL,
    financial_year      VARCHAR(7)   NOT NULL COMMENT 'April to March, e.g. 2023/24',
    financial_quarter   VARCHAR(7)   NOT NULL COMMENT 'e.g. Q1 2324',
    is_covid_period     TINYINT(1)   NOT NULL COMMENT '1 = March 2020 to March 2022'
) COMMENT='One row per month';

CREATE TABLE dim_region (
    region_key          INT          PRIMARY KEY,
    region_code         VARCHAR(10)  NOT NULL UNIQUE,
    region_name         VARCHAR(100) NOT NULL
) COMMENT='The seven NHS England regions';

CREATE TABLE dim_trust (
    trust_key           INT          PRIMARY KEY,
    trust_code          VARCHAR(10)  NOT NULL UNIQUE COMMENT 'ODS code, e.g. R1H = Barts Health',
    trust_name          VARCHAR(200) NOT NULL,
    provider_type       VARCHAR(30)  NOT NULL COMMENT 'NHS or Independent sector',
    region_key          INT          NOT NULL COMMENT 'Latest region; facts hold the region of the month',
    is_active           TINYINT(1)   NOT NULL COMMENT '1 = listed in the latest month loaded',
    FOREIGN KEY (region_key) REFERENCES dim_region (region_key)
) COMMENT='Every provider, NHS and independent sector';

CREATE TABLE dim_treatment_function (
    treatment_function_key  INT          PRIMARY KEY,
    treatment_function_code VARCHAR(10)  NOT NULL UNIQUE COMMENT 'As published, e.g. C_100',
    treatment_function_name VARCHAR(200) NOT NULL,
    specialty_group         VARCHAR(30)  NOT NULL
) COMMENT='Specialties. The published C_999 total row is never loaded.';

CREATE TABLE dim_wait_band (
    wait_band_key       INT          PRIMARY KEY,
    band_label          VARCHAR(30)  NOT NULL UNIQUE,
    lower_weeks         SMALLINT     NOT NULL COMMENT 'First week of waiting in the band',
    upper_weeks         SMALLINT     NULL     COMMENT 'Last week in the band; NULL = open-ended',
    is_breach           TINYINT(1)   NOT NULL COMMENT '1 = over 18 weeks',
    is_long_waiter      TINYINT(1)   NOT NULL COMMENT '1 = over 52 weeks'
) COMMENT='Waiting time bands';

-- NHS England's own England totals: the control account the facts must agree to.
CREATE TABLE ref_published_totals (
    period_date             DATE PRIMARY KEY,
    waiting_within_18_wks   INT NOT NULL,
    waiting_over_18_wks     INT NOT NULL,
    waiting_over_52_wks     INT NOT NULL,
    total_waiting           INT NOT NULL,
    completed_admitted      INT NOT NULL,
    completed_non_admitted  INT NOT NULL,
    new_rtt_periods         INT NOT NULL,
    unreported_removals     INT NOT NULL COMMENT 'Left the list without a reported treatment'
) COMMENT='Published totals before estimates for providers that did not submit';


-- ============================================================
-- FACT TABLES
-- region_key is the provider's region in that month. A few providers changed region.
-- The unique keys stop a month being loaded twice.
-- ============================================================

-- The waiting list is a balance at each month end, like a debtors ledger split by age.
-- It can be added across providers, but never across months.
CREATE TABLE fact_rtt_incomplete (
    date_key                INT NOT NULL,
    trust_key               INT NOT NULL,
    region_key              INT NOT NULL,
    treatment_function_key  INT NOT NULL,
    wait_band_key           INT NOT NULL,
    patients_waiting        INT NOT NULL CHECK (patients_waiting > 0),
    PRIMARY KEY (date_key, trust_key, treatment_function_key, wait_band_key),
    FOREIGN KEY (date_key)               REFERENCES dim_date (date_key),
    FOREIGN KEY (trust_key)              REFERENCES dim_trust (trust_key),
    FOREIGN KEY (region_key)             REFERENCES dim_region (region_key),
    FOREIGN KEY (treatment_function_key) REFERENCES dim_treatment_function (treatment_function_key),
    FOREIGN KEY (wait_band_key)          REFERENCES dim_wait_band (wait_band_key)
) COMMENT='Month-end waiting list by wait band';

-- Completed pathways are a flow, so months can be added together.
CREATE TABLE fact_rtt_completed (
    date_key                 INT         NOT NULL,
    trust_key                INT         NOT NULL,
    region_key               INT         NOT NULL,
    treatment_function_key   INT         NOT NULL,
    pathway_type             VARCHAR(12) NOT NULL COMMENT 'Admitted or Non-Admitted',
    total_completed          INT         NOT NULL CHECK (total_completed > 0),
    completed_within_18_wks  INT         NOT NULL,
    completed_over_52_wks    INT         NOT NULL,
    unknown_clock_start      INT         NOT NULL COMMENT 'Completed, but with no known waiting time',
    median_wait_weeks        DECIMAL(7,2) NULL COMMENT 'Do not average: medians cannot be combined',
    percentile_95_wait_weeks DECIMAL(7,2) NULL COMMENT 'NHS England publishes the 95th here, not the 92nd',
    PRIMARY KEY (date_key, trust_key, treatment_function_key, pathway_type),
    FOREIGN KEY (date_key)               REFERENCES dim_date (date_key),
    FOREIGN KEY (trust_key)              REFERENCES dim_trust (trust_key),
    FOREIGN KEY (region_key)             REFERENCES dim_region (region_key),
    FOREIGN KEY (treatment_function_key) REFERENCES dim_treatment_function (treatment_function_key)
) COMMENT='Pathways completed in the month, admitted and non-admitted';

-- A clock start is not the same as a GP referral, but it is the closest published measure.
CREATE TABLE fact_rtt_new_periods (
    date_key                INT NOT NULL,
    trust_key               INT NOT NULL,
    region_key              INT NOT NULL,
    treatment_function_key  INT NOT NULL,
    new_rtt_periods         INT NOT NULL CHECK (new_rtt_periods > 0),
    PRIMARY KEY (date_key, trust_key, treatment_function_key),
    FOREIGN KEY (date_key)               REFERENCES dim_date (date_key),
    FOREIGN KEY (trust_key)              REFERENCES dim_trust (trust_key),
    FOREIGN KEY (region_key)             REFERENCES dim_region (region_key),
    FOREIGN KEY (treatment_function_key) REFERENCES dim_treatment_function (treatment_function_key)
) COMMENT='New RTT clock starts in the month';
