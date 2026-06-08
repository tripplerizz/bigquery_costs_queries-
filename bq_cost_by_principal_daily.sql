-- =====================================================================
-- BigQuery cost by principal, per day
-- ---------------------------------------------------------------------
-- Purpose : Daily time series of estimated BigQuery cost per principal.
--           Drives a stacked-area chart and makes it obvious when a
--           specific user / service account starts spending more.
-- Source  : <region>.INFORMATION_SCHEMA.JOBS_BY_PROJECT
-- Grain   : 1 row per (usage day, principal)
-- Params  : lookback_days, on_demand_price_per_tib
-- Notes   : See bq_cost_by_principal.sql for the cost-math caveats.
-- =====================================================================

DECLARE lookback_days           INT64   DEFAULT 30;
DECLARE on_demand_price_per_tib FLOAT64 DEFAULT 6.25;   -- USD

SELECT
  DATE(creation_time)                                           AS usage_date,
  user_email                                                    AS principal,
  COUNT(*)                                                      AS jobs,
  ROUND(SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4), 4)  AS tib_billed,
  ROUND(
    SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4) * on_demand_price_per_tib
  , 2)                                                          AS est_cost_usd
FROM `region-us`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL lookback_days DAY)
  AND job_type = 'QUERY'
  AND state = 'DONE'
  AND parent_job_id IS NULL
GROUP BY usage_date, principal
HAVING tib_billed > 0
ORDER BY usage_date, est_cost_usd DESC;
