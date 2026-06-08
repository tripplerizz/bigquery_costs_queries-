-- =====================================================================
-- Top N most expensive BigQuery queries
-- ---------------------------------------------------------------------
-- Purpose : Find the individual queries burning the most money, with the
--           principal who ran them and a snippet of the SQL. This is where
--           finance + platform teams find quick wins (a single un-pruned
--           SELECT * scanning TBs, a runaway scheduled query, etc.).
-- Source  : <region>.INFORMATION_SCHEMA.JOBS_BY_PROJECT
-- Grain   : 1 row per job
-- Params  : lookback_days, top_n, on_demand_price_per_tib
-- Notes   : See bq_cost_by_principal.sql for the cost-math caveats.
-- =====================================================================

DECLARE lookback_days           INT64   DEFAULT 30;
DECLARE top_n                   INT64   DEFAULT 50;
DECLARE on_demand_price_per_tib FLOAT64 DEFAULT 6.25;   -- USD

SELECT
  job_id,
  user_email                                                   AS principal,
  project_id,
  DATE(creation_time)                                          AS run_date,
  statement_type,
  cache_hit,
  ROUND(IFNULL(total_bytes_billed, 0) / POW(1024, 3), 2)      AS gib_billed,
  ROUND(
    IFNULL(total_bytes_billed, 0) / POW(1024, 4) * on_demand_price_per_tib
  , 2)                                                         AS est_cost_usd,
  ROUND(IFNULL(total_slot_ms, 0) / 1000, 1)                   AS slot_seconds,
  TIMESTAMP_DIFF(end_time, start_time, SECOND)                AS elapsed_seconds,
  REGEXP_REPLACE(SUBSTR(IFNULL(query, ''), 0, 300), r'\s+', ' ') AS query_snippet
FROM `region-us`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL lookback_days DAY)
  AND job_type = 'QUERY'
  AND state = 'DONE'
  AND parent_job_id IS NULL
ORDER BY total_bytes_billed DESC NULLS LAST
LIMIT top_n;
