# 📊 BigQuery Cost Tracking & Analytics

This repository contains a collection of production-ready SQL queries designed to track, attribute, and analyze BigQuery cost and usage at a granular level. 

While Google Cloud Billing exports provide overall cost metrics at the service or project level, they **do not** include user-level details for query executions. To bridge this gap, these queries leverage BigQuery's `INFORMATION_SCHEMA` tables to attribute on-demand query spend to specific human users, service accounts, projects, and individual query jobs.

---

## 📂 Repository Structure

The repository contains the following SQL scripts, organized by their tracking focus:

```
├── README.md                           # This documentation
├── bq_cost_by_principal.sql            # Per-identity spend attribution (Project-level)
├── bq_cost_by_principal_daily.sql      # Daily time series of cost per identity
├── bq_cost_by_principal_org_wide.sql   # Per-identity spend attribution (Organization-wide)
├── bq_top_expensive_queries.sql        # Pinpoint top N most expensive queries
└── bq_user_vs_service_account.sql      # Comparative analysis of interactive vs automated spend
```

---

## 🔍 High-Level Query Explanations

### 1. Project-Level Cost by Principal
* **File:** [`bq_cost_by_principal.sql`](./bq_cost_by_principal.sql)
* **Description:** Attributes BigQuery on-demand query spend to the specific identity (human user or service account email) that ran the job within the target project.
* **Key Metrics Analyzed:**
  * **Principal:** The email address of the user or service account.
  * **Principal Type:** Automatically categorized into `user` or `service_account`.
  * **Jobs Run & Cache Hits:** Total queries executed and how many benefited from free cached results.
  * **TiB Billed & Estimated Cost:** Bytes scanned converted to TiBs and multiplied by the standard on-demand price (configured via default variables, e.g., $6.25/TiB).
  * **Slot Hours:** Accumulation of slot time consumed by the queries.
* **GCP Source:** `INFORMATION_SCHEMA.JOBS_BY_PROJECT` (Regional view, e.g., `region-us`).

### 2. Daily Cost by Principal (Time Series)
* **File:** [`bq_cost_by_principal_daily.sql`](./bq_cost_by_principal_daily.sql)
* **Description:** Breaks down the estimated query costs per user/service account on a daily basis.
* **Use Case:** Drives stacked-area charts in BI dashboards (e.g., Looker, Looker Studio) to quickly identify sudden spikes in usage and correlate them with specific users or automated pipelines.
* **GCP Source:** `INFORMATION_SCHEMA.JOBS_BY_PROJECT`.

### 3. Organization-Wide Cost by Principal
* **File:** [`bq_cost_by_principal_org_wide.sql`](./bq_cost_by_principal_org_wide.sql)
* **Description:** A finance-grade, organization-wide version of the principal spend query. It aggregates query cost across *every* project in the entire Google Cloud Organization and details which projects each user is querying.
* **Important Requirements:**
  * Requires organization-level permissions (e.g., `roles/bigquery.resourceViewer` or `roles/bigquery.admin` granted at the Org level).
  * Must be run from a project residing in that organization.
* **GCP Source:** `INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION`.

### 4. Top N Most Expensive Queries
* **File:** [`bq_top_expensive_queries.sql`](./bq_top_expensive_queries.sql)
* **Description:** Identifies the costliest individual query jobs executed within the lookback window.
* **Key Features:** Extracts the Job ID, executing principal, project ID, date, query runtime, exact GiB billed, estimated cost in USD, and a cleaned snippet of the SQL query text.
* **Use Case:** This is the primary tool for finding "low-hanging fruit" optimization wins (e.g., runaway service accounts, scheduled queries running without date partitions, or massive unconstrained `SELECT *` statements).
* **GCP Source:** `INFORMATION_SCHEMA.JOBS_BY_PROJECT`.

### 5. Interactive vs. Automated Cost Breakdown
* **File:** [`bq_user_vs_service_account.sql`](./bq_user_vs_service_account.sql)
* **Description:** Groups total project costs into two high-level buckets: human interactive usage (`user`) versus automated service account pipelines (`service_account`).
* **Use Case:** Helps data platform and finance teams determine whether cost growth is driven by organic user exploration/ad-hoc querying or by systemic background workloads (such as scheduled BI refreshes, ETL syncs, or orchestrator tools).
* **GCP Source:** `INFORMATION_SCHEMA.JOBS_BY_PROJECT`.

---

## 💡 Cost Control Strategies & Best Practices

Managing BigQuery costs is a combination of **observability** (using the queries above) and **preventative guardrails**. Based on the Google Cloud article [Controlling your BigQuery costs](https://cloud.google.com/blog/topics/developers-practitioners/controlling-your-bigquery-costs?e=48754805), here are the key recommendations to put in place:

### 1. Implement Preventative Guardrails & Quotas
* **Set Daily Custom Quotas:** Configure custom project-level or user-level quotas (e.g., "Query usage per day" and "Query usage per day per user") on the **Quotas** page of the GCP Console. This places a hard stop on spending to prevent a runaway query from consuming your entire budget.
* **Leverage "Maximum Bytes Billed":** Set the `maximum_bytes_billed` limit at the query or connection level. If a query's estimated data scan exceeds this limit, BigQuery fails the job *before* running it, meaning you are never charged for it.

### 2. Optimize Query Design Patterns
* **Never Use `SELECT *`:** BigQuery is a columnar database; you are billed for the amount of data scanned in the columns you reference. Requesting only the columns you need reduces data transfer and cost significantly.
* **Utilize Partitioning and Clustering:** Always partition large tables (by ingestion time, transaction date, etc.) and cluster them by high-cardinality query keys (e.g., customer IDs, status flags). This ensures queries prune scanned partitions, dramatically reducing the billing footprint.
* **Leverage the Free Preview Option:** Use the **Preview** tab in the console to inspect table contents for free instead of running a `SELECT * LIMIT 10` query.
* **Perform Dry Runs:** Always do a dry run (either in the console or programmatically) to see how many bytes a query will scan before executing it.

### 3. Establish Continuous Cost Observability
* **Automate Alerts:** Build automated alerts using budget alerts or export these `INFORMATION_SCHEMA` query results to a centralized dashboard.
* **Monitor BI and Pipelines:** Use service account grouping (as shown in `bq_user_vs_service_account.sql`) to keep automated dashboards (such as Looker or Tableau) and scheduled pipelines under control. Ensure they are utilizing query caching effectively.

For more details on setting up these controls, read the full Google Cloud blog post:
👉 **[Controlling your BigQuery costs on the Google Cloud Blog](https://cloud.google.com/blog/topics/developers-practitioners/controlling-your-bigquery-costs?e=48754805)**
