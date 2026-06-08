-- =====================================================================
-- BigQuery cost: human users vs service accounts
-- ---------------------------------------------------------------------
-- Purpose : Roll the per-principal detail up into two buckets — interactive
--           human usage vs automated service-account usage. Useful for
--           deciding whether spend is driven by people or by pipelines /
--           BI tools (e.g. a Looker service account can dominate).
-- Source  : <region>.INFORMATION_SCHEMA.JOBS_BY_PROJECT
-- Grain   : 1 row per principal_type
-- Params  : lookback_days, on_demand_price_per_tib
-- Notes   : See bq_cost_by_principal.sql for the cost-math caveats.
-- =====================================================================

DECLARE lookback_days           INT64   DEFAULT 30;
DECLARE on_demand_price_per_tib FLOAT64 DEFAULT 6.25;   -- USD

SELECT
  CASE
    WHEN ENDS_WITH(user_email, '.gserviceaccount.com') THEN 'service_account'
    ELSE 'user'
  END                                                            AS principal_type,
  COUNT(DISTINCT user_email)                                     AS distinct_principals,
  COUNT(*)                                                       AS jobs,
  ROUND(SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4), 4)   AS tib_billed,
  ROUND(
    SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4) * on_demand_price_per_tib
  , 2)                                                           AS est_cost_usd,
  ROUND(100 * SUM(IFNULL(total_bytes_billed, 0))
            / SUM(SUM(IFNULL(total_bytes_billed, 0))) OVER (), 1) AS pct_of_billed_bytes
FROM `region-us`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL lookback_days DAY)
  AND job_type = 'QUERY'
  AND state = 'DONE'
  AND parent_job_id IS NULL
GROUP BY principal_type
ORDER BY est_cost_usd DESC;
