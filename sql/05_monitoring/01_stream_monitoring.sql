-- ========================================
-- STREAM & TASK MONITORING QUERIES
-- ========================================

-- Check for stale streams
SELECT
    table_schema,
    table_name AS stream_name,
    stale,
    stale_after
FROM information_schema.streams
WHERE table_schema = 'RAW'
  AND stale = 'TRUE';

-- Stream status
SELECT
    table_schema,
    table_name AS stream_name,
    CASE
        WHEN stale = 'TRUE' THEN 'STALE - REQUIRES ATTENTION'
        ELSE 'Active'
    END AS status,
    stale_after
FROM information_schema.streams
WHERE table_schema = 'RAW'
ORDER BY table_name;

-- Row counts
SELECT 'product_source' AS table_name, COUNT(*) AS row_count FROM raw.product_source
UNION ALL
SELECT 'dim_product (all versions)', COUNT(*) FROM analytics.dim_product
UNION ALL
SELECT 'dim_product (current only)', COUNT(*) FROM analytics.dim_product WHERE is_current = TRUE
UNION ALL
SELECT 'order_source', COUNT(*) FROM raw.order_source
UNION ALL
SELECT 'fact_orders', COUNT(*) FROM analytics.fact_orders;

-- Data quality checks
SELECT
    'Dimension versions' AS metric,
    product_name,
    COUNT(*) AS version_count
FROM analytics.dim_product
GROUP BY product_name
HAVING COUNT(*) > 1
ORDER BY version_count DESC;

-- ========================================
-- TASK MONITORING
-- ========================================

-- Query to estimate actual stream costs
SELECT
    t.name AS task_name,
    t.warehouse_name,
    SUM(th.credits_used) AS total_credits,
    COUNT(*) AS execution_count,
    AVG(th.credits_used) AS avg_credits_per_run,
    SUM(th.credits_used) * 2 AS total_cost_usd  -- $2/credit
FROM snowflake.account_usage.task_history th
JOIN snowflake.account_usage.tasks t
    ON th.name = t.name
WHERE t.name LIKE '%scd2%'
  AND th.scheduled_time >= DATEADD(day, -30, CURRENT_TIMESTAMP())
GROUP BY t.name, t.warehouse_name
ORDER BY total_credits DESC;

-- Compare to traditional batch processing
SELECT
    qh.query_text,
    qh.warehouse_name,
    COUNT(*) AS execution_count,
    SUM(qh.credits_used_cloud_services) AS total_credits,
    AVG(qh.execution_time / 1000) AS avg_seconds,
    SUM(qh.bytes_scanned) / 1024 / 1024 / 1024 AS total_gb_scanned
FROM snowflake.account_usage.query_history qh
WHERE qh.query_text ILIKE '%dim_product%UPDATE%'
  AND qh.start_time >= DATEADD(day, -30, CURRENT_TIMESTAMP())
GROUP BY qh.query_text, qh.warehouse_name
ORDER BY total_credits DESC;
