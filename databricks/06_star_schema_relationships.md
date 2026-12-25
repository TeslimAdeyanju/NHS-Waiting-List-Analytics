# Star Schema Relationships

The model built by `05_create_star_schema.sql` in `nhs_analysis.nhs_waiting_list`.

![Star schema: fact tables and five dimensions](../screenshots/star_schema.png)

## Fact tables

| Table | One row for each | Measures |
| --- | --- | --- |
| `fact_rtt_incomplete_star` | Month, provider and specialty | Pathways waiting, 12 band columns, median, 92nd percentile |
| `fact_rtt_wait_band_star` | Month, provider, specialty and wait band | Pathways waiting |
| `fact_rtt_completed_star` | Month, provider, specialty and pathway type | Completed, within 18 weeks, over 52 weeks, unknown clock start, median, 95th percentile |
| `fact_rtt_new_periods_star` | Month, provider and specialty | New clock starts |

The first two hold the same patients in two shapes. Use the band table to filter by wait, and the other for totals and medians. Never add them together.

In MySQL, `fact_rtt_incomplete` has the wait band shape and there is no separate wide table.

## Relationships

Every relationship is one to many, from the dimension to the fact.

| Dimension | Key | Used by |
| --- | --- | --- |
| `dim_date` | `date_key` (YYYYMM) | All facts |
| `dim_trust` | `trust_key` | All facts |
| `dim_region` | `region_key` | All facts |
| `dim_treatment_function` | `treatment_function_key` | All facts |
| `dim_wait_band` | `wait_band_key` | `fact_rtt_wait_band_star` only |

## Regions

| Code | Region |
| --- | --- |
| Y56 | London |
| Y58 | South West |
| Y59 | South East |
| Y60 | Midlands |
| Y61 | East of England |
| Y62 | North West |
| Y63 | North East and Yorkshire |

Join `dim_region` to the fact's own `region_key`. A few providers changed region, and the fact keeps the region of that month. `dim_trust` holds only the latest.

## Query rules

1. **Do not add the waiting list across months.** Pick a month end, or total each month and then average.
2. **Do not join two facts directly.** Total each one to the same level first. Otherwise the two pathway types in the completed table count each waiting patient twice.
3. **Do not average medians.** Show them at the level they were published.

```sql
-- Waiting list by region at the latest month end
SELECT r.region_name,
       SUM(f.waiting_count)                                                   AS waiting,
       ROUND(100.0 * SUM(f.waiting_count * b.is_breach) / SUM(f.waiting_count), 1) AS breach_rate_pct
FROM fact_rtt_wait_band_star f
JOIN dim_region    r ON r.region_key    = f.region_key
JOIN dim_wait_band b ON b.wait_band_key = f.wait_band_key
WHERE f.date_key = (SELECT MAX(date_key) FROM fact_rtt_wait_band_star)
GROUP BY r.region_name
ORDER BY breach_rate_pct DESC;
```

## Check

Step 5 of the script compares every star table with its flat table and counts rows with a missing key. Every figure should be zero.
