# Power BI: DAX Measures and Page Design

**Status: design only.** No report has been built and these measures have not been run in a Power BI model. Test them against the MySQL views before relying on them.

## Model

| Table | Source | Relationship |
| --- | --- | --- |
| `dim_date` | MySQL | Mark as the date table on `full_date` |
| `v_monthly_summary` | MySQL | `full_date` to `dim_date[full_date]`, many to one |
| `v_list_movement` | MySQL | `full_date` to `dim_date[full_date]`, one to one, filtering from `dim_date` only |

Region, provider and specialty are already columns in `v_monthly_summary`. `v_list_movement` is for England only, so do not slice it by region or specialty.

## The one rule that matters

The waiting list is a balance, like cash at bank. Adding January's balance to February's means nothing. Any measure of the list must therefore pick one month, while treatments and clock starts can be added across months.

## 1. Waiting list (balances)

```dax
-- The latest month in the filter that has waiting list data.
-- April 2023 has no provider file, so skip blanks instead of using the last date.
Last Waiting Month =
CALCULATE (
    MAX ( v_monthly_summary[full_date] ),
    NOT ISBLANK ( v_monthly_summary[total_waiting] )
)
```

```dax
-- The closing balance: a full year shows its last month, not twelve months added up.
Total Waiting =
VAR LastMonth = [Last Waiting Month]
RETURN
    CALCULATE (
        SUM ( v_monthly_summary[total_waiting] ),
        dim_date[full_date] = LastMonth
    )
```

```dax
Waiting Over 18 Weeks =
VAR LastMonth = [Last Waiting Month]
RETURN
    CALCULATE (
        SUM ( v_monthly_summary[waiting_over_18wks] ),
        dim_date[full_date] = LastMonth
    )
```

```dax
Waiting Over 52 Weeks =
VAR LastMonth = [Last Waiting Month]
RETURN
    CALCULATE (
        SUM ( v_monthly_summary[waiting_over_52wks] ),
        dim_date[full_date] = LastMonth
    )
```

```dax
-- Format as a percentage. The standard allows no more than 8%.
Breach Rate =
DIVIDE ( [Waiting Over 18 Weeks], [Total Waiting] )
```

```dax
-- Blank when either month is missing, so a gap is not shown as a fall to zero.
Waiting List YoY Change =
VAR ThisYear = [Total Waiting]
VAR LastYear = CALCULATE ( [Total Waiting], SAMEPERIODLASTYEAR ( dim_date[full_date] ) )
RETURN
    IF ( NOT ISBLANK ( ThisYear ) && NOT ISBLANK ( LastYear ), ThisYear - LastYear )
```

## 2. Activity (flows)

```dax
New Clock Starts = SUM ( v_monthly_summary[new_rtt_periods] )
```

```dax
-- Admitted figures are missing for May 2023, so 2023/24 is understated here.
-- Use the roll-forward measures below for an England total with no gap.
Completed Pathways =
SUM ( v_monthly_summary[completed_admitted] )
    + SUM ( v_monthly_summary[completed_non_admitted] )
```

```dax
-- Year to date for a financial year that ends on 31 March
Completed Pathways FYTD =
CALCULATE ( [Completed Pathways], DATESYTD ( dim_date[full_date], "31/3" ) )
```

## 3. Roll-forward (England only)

```dax
Closing List =
CALCULATE (
    SUM ( v_list_movement[closing_waiting] ),
    LASTNONBLANK ( dim_date[full_date], CALCULATE ( COUNTROWS ( v_list_movement ) ) )
)
```

```dax
Starts (England) = SUM ( v_list_movement[new_rtt_periods] )
```

```dax
Completed (England) = SUM ( v_list_movement[total_completed] )
```

```dax
Unreported Removals (England) = SUM ( v_list_movement[unreported_removals] )
```

```dax
-- Use in a waterfall. New starts less treatments alone would always look like growth.
Net Change (England) = SUM ( v_list_movement[net_change] )
```

## 4. Page design

| Page | Question it answers | Main visuals |
| --- | --- | --- |
| 1. Overview | How big is the list and is it falling? | KPI cards, waiting list trend |
| 2. What moved it | Were more people treated, or did fewer join? | Yearly waterfall: opening, starts, completed, unreported removals, closing |
| 3. Long waits | How many people wait over 18 and 52 weeks? | Trend lines, specialties by long waits |
| 4. Regions | Where are waits longest? | Region by financial year matrix |
| 5. Providers | How do providers compare? | League table with a minimum list size |

Notes for the page text:
- Say "pathways", not "patients". One person can have more than one.
- Mark February 2024, when community services left the data.
- Label April and May 2023 as missing where a provider level visual shows a gap.
