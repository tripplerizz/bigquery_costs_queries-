-- =====================================================================
-- BigQuery cost by principal (user OR service account)
-- ---------------------------------------------------------------------
-- Purpose : Attribute BigQuery on-demand query spend to the identity that
--           ran it. In GCP, billing export does NOT carry a "user" field
--           for most services — INFORMATION_SCHEMA.JOBS is the one place
--           where per-user / per-service-account cost is available. The
--           user_email column holds both human users and service accounts.
-- Source  : <region>.INFORMATION_SCHEMA.JOBS_BY_PROJECT
-- Grain   : 1 row per principal
-- Params  : lookback_days, on_demand_price_per_tib
-- -----------------------------------------------------------------------
-- IMPORTANT
--  * JOBS views are REGIONAL. `region-us` covers the US multi-region where
--    this org's jobs run. Change the region for other locations.
--  * JOBS_BY_PROJECT only sees the project you run it in. For a finance-
--    wide view across every project, use the org-wide variant:
--    bq_cost_by_principal_org_wide.sql (needs an org-level role).
--  * Cost is ESTIMATED = billed_bytes * on-demand price. It excludes the
--    1 TiB/month free tier and assumes on-demand (no BigQuery Editions /
--    reservations). reservation_id was NULL for all jobs when authored.
--  * parent_job_id IS NULL de-duplicates multi-statement scripts (the
--    SCRIPT parent already rolls up its children's bytes).
-- =====================================================================

DECLARE lookback_days           INT64   DEFAULT 30;
DECLARE on_demand_price_per_tib FLOAT64 DEFAULT 6.25;   -- USD, US on-demand analysis price

SELECT
  user_email                                                     AS principal,
  CASE
    WHEN ENDS_WITH(user_email, '.gserviceaccount.com') THEN 'service_account'
    ELSE 'user'
  END                                                            AS principal_type,
  COUNT(*)                                                       AS jobs,
  COUNTIF(cache_hit)                                             AS cache_hits,
  ROUND(SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4), 4)   AS tib_billed,
  ROUND(
    SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4) * on_demand_price_per_tib
  , 2)                                                           AS est_cost_usd,
  ROUND(SUM(IFNULL(total_slot_ms, 0)) / 1000 / 3600, 2)         AS slot_hours
FROM `region-us`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL lookback_days DAY)
  AND job_type = 'QUERY'
  AND state = 'DONE'
  AND parent_job_id IS NULL
GROUP BY principal, principal_type
ORDER BY est_cost_usd DESC;
