# Daily BigQuery Cost Dashboard in Looker Studio

Use a **daily scheduled query → date-partitioned summary table → Looker Studio**. Do not point Looker Studio at `INFORMATION_SCHEMA` or a live custom query. (Materialized views are not an option — BigQuery forbids them over `INFORMATION_SCHEMA` and time functions.)

```
INFORMATION_SCHEMA.JOBS_BY_PROJECT
   └─ daily scheduled query (idempotent MERGE)
        └─ analytics.bq_cost_daily (partitioned table)
             └─ Looker Studio
```

## 1. Create the summary table (once)

```sql
CREATE SCHEMA IF NOT EXISTS analytics OPTIONS (location = 'US');

CREATE TABLE IF NOT EXISTS analytics.bq_cost_daily
(
  usage_date      DATE NOT NULL,
  project_id      STRING,
  principal       STRING,
  principal_type  STRING,
  jobs            INT64,
  cache_hits      INT64,
  tib_billed      FLOAT64,
  est_cost_usd    FLOAT64,
  slot_hours      FLOAT64
)
PARTITION BY usage_date
CLUSTER BY principal_type, principal
OPTIONS (partition_expiration_days = 730);
```

## 2. Create the daily scheduled query

BigQuery console → **Scheduled queries → Create** → paste below → schedule **daily** → leave destination blank.

```sql
DECLARE reload_days             INT64   DEFAULT 3;
DECLARE on_demand_price_per_tib FLOAT64 DEFAULT 6.25;

MERGE analytics.bq_cost_daily AS target
USING (
  SELECT
    DATE(creation_time)                                          AS usage_date,
    project_id,
    user_email                                                   AS principal,
    CASE
      WHEN ENDS_WITH(user_email, '.gserviceaccount.com') THEN 'service_account'
      ELSE 'user'
    END                                                          AS principal_type,
    COUNT(*)                                                     AS jobs,
    COUNTIF(cache_hit)                                           AS cache_hits,
    ROUND(SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4), 6) AS tib_billed,
    ROUND(SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4) * on_demand_price_per_tib, 2) AS est_cost_usd,
    ROUND(SUM(IFNULL(total_slot_ms, 0)) / 1000 / 3600, 2)       AS slot_hours
  FROM `region-us`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
  WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL reload_days DAY)
    AND job_type = 'QUERY' AND state = 'DONE' AND parent_job_id IS NULL
  GROUP BY usage_date, project_id, principal, principal_type
) AS source
ON  target.usage_date = source.usage_date
AND target.project_id = source.project_id
AND target.principal  = source.principal
AND target.usage_date >= DATE_SUB(CURRENT_DATE(), INTERVAL reload_days DAY)
WHEN MATCHED THEN UPDATE SET
  principal_type = source.principal_type, jobs = source.jobs, cache_hits = source.cache_hits,
  tib_billed = source.tib_billed, est_cost_usd = source.est_cost_usd, slot_hours = source.slot_hours
WHEN NOT MATCHED THEN INSERT ROW;
```

- Run one copy per region you use (`region-eu`, …), all merging into the same table.
- Org-wide: swap `JOBS_BY_PROJECT` for `JOBS_BY_ORGANIZATION` (needs an org-level role).
- First-time backfill: run once with `reload_days = 180` and delete the `target.usage_date >= …` line.

## 3. Connect Looker Studio

1. [lookerstudio.google.com](https://lookerstudio.google.com) → **Create → Data source → BigQuery** → select the **`bq_cost_daily` table** (not Custom query).
2. Set `usage_date` → **Date**, `est_cost_usd` → **Currency (USD)**.
3. Set **Data freshness → 12 hours**.

## 4. Build the report

Add a **Date range control** and a **`principal_type` filter**, then:

| Chart | Type | Dimension | Metric |
| --- | --- | --- | --- |
| Daily cost trend | Stacked area | `usage_date`, `principal_type` | `est_cost_usd` |
| Top spenders | Table | `principal` | `est_cost_usd` |
| Users vs service accounts | Donut | `principal_type` | `est_cost_usd` |
| Cost by project | Bar | `project_id` | `est_cost_usd` |
| KPIs | Scorecards | — | `est_cost_usd`, `tib_billed` |

For `bq_top_expensive_queries.sql` (job-level, different grain): create a separate daily scheduled query into `analytics.bq_top_queries_daily` and add it as a second detail page.
