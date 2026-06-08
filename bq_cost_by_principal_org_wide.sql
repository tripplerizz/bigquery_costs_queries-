-- =====================================================================
-- BigQuery cost by principal — ORG-WIDE (all projects)
-- ---------------------------------------------------------------------
-- Purpose : The finance-grade version of bq_cost_by_principal.sql: one row
--           per principal across EVERY project in the organization, plus a
--           breakdown of which projects each principal spent in.
-- Source  : <region>.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION
-- Grain   : 1 row per principal
-- Params  : lookback_days, on_demand_price_per_tib
-- -----------------------------------------------------------------------
-- ACCESS REQUIRED
--   JOBS_BY_ORGANIZATION requires an organization-level role such as
--   roles/bigquery.resourceViewer (or Admin) granted at the ORG node, and
--   you must run it from a project that belongs to that org. Without it you
--   will get "Access Denied" (as the authoring account did) — fall back to
--   running bq_cost_by_principal.sql in each project.
--   Run it once per region your org uses (region-us, region-eu, ...).
-- =====================================================================

DECLARE lookback_days           INT64   DEFAULT 30;
DECLARE on_demand_price_per_tib FLOAT64 DEFAULT 6.25;   -- USD

SELECT
  user_email                                                     AS principal,
  CASE
    WHEN ENDS_WITH(user_email, '.gserviceaccount.com') THEN 'service_account'
    ELSE 'user'
  END                                                            AS principal_type,
  COUNT(DISTINCT project_id)                                     AS projects_used,
  STRING_AGG(DISTINCT project_id ORDER BY project_id LIMIT 10)   AS sample_projects,
  COUNT(*)                                                       AS jobs,
  ROUND(SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4), 4)   AS tib_billed,
  ROUND(
    SUM(IFNULL(total_bytes_billed, 0)) / POW(1024, 4) * on_demand_price_per_tib
  , 2)                                                           AS est_cost_usd
FROM `region-us`.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION
WHERE creation_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL lookback_days DAY)
  AND job_type = 'QUERY'
  AND state = 'DONE'
  AND parent_job_id IS NULL
GROUP BY principal, principal_type
ORDER BY est_cost_usd DESC;
