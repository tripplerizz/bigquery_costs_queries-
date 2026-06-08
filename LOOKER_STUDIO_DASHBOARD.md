# 📈 Building a Daily BigQuery Cost Dashboard in Looker Studio (Data Studio)

This guide shows how to turn the cost queries in this repo into a fast, cheap, **daily-refreshing** dashboard in Looker Studio (formerly Google Data Studio).

The goal is **not** to point Looker Studio directly at the raw queries or at `INFORMATION_SCHEMA`. That works for a demo but is slow and re-bills you for a full scan on every page load and every viewer. Below is the most performant, lowest-cost architecture, the reasoning behind it, and copy-paste SQL/DDL to stand it up.

---

## TL;DR — The recommended architecture

```
INFORMATION_SCHEMA.JOBS_BY_PROJECT      (live, regional, can't be materialized)
        │
        │  Scheduled Query — runs once/day, incremental MERGE
        ▼
analytics.bq_cost_daily                 (date-PARTITIONED summary table — small)
        │
        │  Looker Studio "BigQuery" connector (table, NOT custom query)
        ▼
  Daily Cost Dashboard                   (fast, cheap, shared with many viewers)
```

**Use a Scheduled Query writing to a date-partitioned table — not a materialized view, and not a live custom query.** See [Why this design](#-why-this-design-mv-vs-scheduled-query-vs-live-query) for the reasoning.

---

## ⚠️ Why this design (MV vs Scheduled Query vs live query)

Three options are on the table. Here is the honest call:

| Option | Verdict | Why |
| --- | --- | --- |
| **Materialized View** | ❌ Not possible here | BigQuery **does not allow materialized views over `INFORMATION_SCHEMA`**, nor over queries using non-deterministic / time functions (`CURRENT_TIMESTAMP()`, `TIMESTAMP_SUB`, etc.). All of our source queries read `INFORMATION_SCHEMA.JOBS*` and use time functions, so an MV is off the table — `CREATE MATERIALIZED VIEW` will simply error. |
| **Live custom query in Looker Studio** | ❌ Avoid | Every dashboard load (and every viewer, and the auto-refresh) re-runs the full query against `INFORMATION_SCHEMA`, re-scanning the lookback window each time. It's slow (cold queries) and you pay repeatedly. `INFORMATION_SCHEMA.JOBS` also only retains **180 days**, so you can't build long-term trends from it directly. |
| **Scheduled Query → partitioned summary table** | ✅ Recommended | Runs **once a day**, computes only yesterday's slice, and `MERGE`s it into a tiny date-partitioned table. Looker Studio reads a pre-aggregated table that is kilobytes-to-megabytes, so dashboards are instant and nearly free. It also **retains history beyond the 180-day INFORMATION_SCHEMA window** because you persist each day permanently. |

> **Rule of thumb:** Materialized views are the right answer when you can build them on a *real* base table. Since our base is `INFORMATION_SCHEMA` (a meta-view that is ineligible), the equivalent "precompute once, read many" pattern is a **scheduled query into a partitioned table**. It gives you the same performance win an MV would, plus durable history.

---

## Step 1 — Create the summary table (run once)

A single date-partitioned, clustered table holds the daily roll-up. Partitioning by `usage_date` means Looker Studio date-range filters prune partitions; clustering by principal keeps per-user filtering cheap.

```sql
-- Run once. Pick a dataset that lives in the SAME region as your jobs (e.g. US).
CREATE SCHEMA IF NOT EXISTS analytics
OPTIONS (location = 'US');

CREATE TABLE IF NOT EXISTS analytics.bq_cost_daily
(
  usage_date      DATE      NOT NULL,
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
OPTIONS (
  description = 'Daily BigQuery on-demand cost per principal. Loaded by the bq_cost_daily_load scheduled query.',
  -- Optional: auto-drop partitions older than ~2 years to cap storage.
  partition_expiration_days = 730
);
```

---

## Step 2 — Create the daily Scheduled Query (the heart of it)

This is the incremental loader. It recomputes the **last 3 days** each run (a small, safe re-scan that backfills late-arriving jobs and any day the schedule missed) and `MERGE`s the result in, so re-runs are **idempotent** — no double counting.

In the BigQuery console: **Scheduled queries → Create scheduled query**, paste the SQL below, set schedule to **daily** (e.g. `every day 06:00 UTC`), and leave the destination blank (the `MERGE` writes directly).

```sql
-- Scheduled query: analytics.bq_cost_daily loader
-- Schedule: daily. Re-scans a small trailing window and MERGEs (idempotent).
DECLARE reload_days             INT64   DEFAULT 3;      -- trailing window to refresh
DECLARE on_demand_price_per_tib FLOAT64 DEFAULT 6.25;   -- USD, US on-demand price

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
    ROUND(
      SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4) * on_demand_price_per_tib
    , 2)                                                         AS est_cost_usd,
    ROUND(SUM(IFNULL(total_slot_ms, 0)) / 1000 / 3600, 2)       AS slot_hours
  FROM `region-us`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
  WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL reload_days DAY)
    AND job_type = 'QUERY'
    AND state    = 'DONE'
    AND parent_job_id IS NULL
  GROUP BY usage_date, project_id, principal, principal_type
) AS source
ON  target.usage_date     = source.usage_date
AND target.project_id     = source.project_id
AND target.principal      = source.principal
-- Only touch the trailing reload window so older partitions are never rewritten.
AND target.usage_date >= DATE_SUB(CURRENT_DATE(), INTERVAL reload_days DAY)
WHEN MATCHED THEN UPDATE SET
  principal_type = source.principal_type,
  jobs           = source.jobs,
  cache_hits     = source.cache_hits,
  tib_billed     = source.tib_billed,
  est_cost_usd   = source.est_cost_usd,
  slot_hours     = source.slot_hours
WHEN NOT MATCHED THEN INSERT ROW;
```

Notes:
- **Region:** `region-us` is regional. Run a copy per region your org uses (`region-eu`, …), all `MERGE`-ing into the same table.
- **Org-wide:** swap `JOBS_BY_PROJECT` for `JOBS_BY_ORGANIZATION` (needs an org-level role — see `bq_cost_by_principal_org_wide.sql`) to capture every project in one table.
- **Cost of the loader itself:** it only scans the trailing 3 days of job metadata, which is tiny. The expensive full scans your live dashboard would have done are gone.

> **First-time backfill (optional):** to seed history, run the `MERGE` once with `reload_days` set as high as `180` (the INFORMATION_SCHEMA retention limit) and drop the `target.usage_date >= …` line for that single manual run.

---

## Step 3 — (Optional) A reporting view for cleaner field names

Point Looker Studio at a thin view rather than the raw table. This lets you rename/derive fields and add a `cache_hit_rate` without re-modeling in the BI layer.

```sql
CREATE OR REPLACE VIEW analytics.v_bq_cost_daily AS
SELECT
  usage_date,
  project_id,
  principal,
  principal_type,
  jobs,
  cache_hits,
  SAFE_DIVIDE(cache_hits, jobs)            AS cache_hit_rate,
  tib_billed,
  est_cost_usd,
  slot_hours
FROM analytics.bq_cost_daily;
```

A view over a partitioned table still prunes partitions, so you keep the performance.

---

## Step 4 — Connect Looker Studio

1. Go to **[lookerstudio.google.com](https://lookerstudio.google.com)** → **Create → Data source → BigQuery**.
2. Choose **your project → `analytics` dataset → `bq_cost_daily`** (or the `v_bq_cost_daily` view). 
   - **Important:** select the **table/view**, *not* "Custom query". Picking the table lets Looker Studio push date filters down as partition pruning. A custom query is treated as an opaque subquery and prunes less reliably.
3. On the data source screen, set field types: `usage_date` → **Date**, `est_cost_usd` → **Number / Currency (USD)**.
4. **Turn on caching for speed & cost:**
   - **Data freshness:** set to **12 hours** (or 24h). The data only changes once a day, so there is no reason to let Looker Studio re-query BigQuery more often. This is the single biggest cost lever in the BI layer.
   - Leave Looker Studio's built-in cache enabled.

---

## Step 5 — Build the report pages

Suggested layout, each chart mapping to a query concept from this repo:

| Component | Chart type | Dimension(s) | Metric | Mirrors |
| --- | --- | --- | --- | --- |
| **Daily cost trend** | Time series (stacked area) | `usage_date`, `principal_type` | `est_cost_usd` | `bq_cost_by_principal_daily.sql` |
| **Top spenders** | Bar / Table | `principal` | `est_cost_usd` | `bq_cost_by_principal.sql` |
| **Users vs service accounts** | Pie / Donut | `principal_type` | `est_cost_usd` | `bq_user_vs_service_account.sql` |
| **Cost by project** | Bar | `project_id` | `est_cost_usd` | org-wide variant |
| **Scorecards** | Scorecard | — | `est_cost_usd`, `tib_billed`, `cache_hit_rate` | summary KPIs |
| **Date range control** | Date range control | `usage_date` | — | drives partition pruning |

Add a **Date range control** and a **Drop-down filter on `principal_type`** at the top so viewers can slice without editing anything.

### What about "top expensive queries"?

`bq_top_expensive_queries.sql` is **job-level** (one row per query, with SQL snippets) and doesn't roll up into the daily summary. Keep it as a separate, smaller scheduled query into its own table, e.g. `analytics.bq_top_queries_daily`, refreshed daily and capped at the top N per day. Wire it to a second Looker Studio page as a detail table. Don't merge it into `bq_cost_daily` — different grain.

---

## 💰 Cost & performance summary

| Layer | Without this design | With this design |
| --- | --- | --- |
| Per dashboard load | Full `INFORMATION_SCHEMA` scan, ×every viewer | Reads pre-aggregated partitioned table (cached) |
| Refresh frequency | Every page open / 15-min auto | Once/day loader + 12h BI cache |
| History | 180 days max (INFORMATION_SCHEMA limit) | Unlimited (persisted daily) |
| Query latency | Cold, seconds+ | Sub-second on a tiny table |

---

## ✅ Checklist

- [ ] `analytics.bq_cost_daily` created (partitioned by `usage_date`, clustered).
- [ ] Daily scheduled query created (one per region), idempotent `MERGE`.
- [ ] Optional first-time backfill run.
- [ ] Optional `v_bq_cost_daily` reporting view.
- [ ] Looker Studio connected to the **table/view** (not a custom query).
- [ ] Data freshness set to 12–24h.
- [ ] Date range + `principal_type` controls added.
- [ ] Separate top-expensive-queries table + detail page (optional).
