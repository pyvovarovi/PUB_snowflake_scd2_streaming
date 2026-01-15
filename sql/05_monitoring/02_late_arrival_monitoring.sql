-- ========================================
-- LATE-ARRIVAL MONITORING & DATA QUALITY QUERIES
-- ========================================

-- Late arrival statistics
SELECT
    DATE_TRUNC('day', received_date) AS received_day,
    COUNT(*) AS total_orders,
    SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
    AVG(days_late) AS avg_days_late,
    MAX(days_late) AS max_days_late,
    SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) AS exact_matches,
    SUM(CASE WHEN dimension_version_match LIKE '%fallback%' THEN 1 ELSE 0 END) AS fallback_matches,
    SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) AS missing_dimensions
FROM analytics.fact_orders
GROUP BY DATE_TRUNC('day', received_date)
ORDER BY received_day DESC;

-- Dimension version distribution for late arrivals
SELECT
    p.product_name,
    f.dimension_version_match,
    COUNT(*) AS order_count,
    SUM(f.total_amount) AS total_revenue,
    AVG(f.days_late) AS avg_days_late
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.is_late_arriving = TRUE
GROUP BY p.product_name, f.dimension_version_match
ORDER BY p.product_name, f.dimension_version_match;

-- Revenue impact of late arrivals (comparing historical vs current price)
SELECT
    f.order_id,
    f.order_date,
    f.received_date,
    p_historical.price AS price_at_order_time,
    p_current.price AS current_price,
    f.quantity,
    f.total_amount AS revenue_historical,
    f.quantity * p_current.price AS revenue_if_current_price,
    (f.quantity * p_current.price) - f.total_amount AS revenue_difference
FROM analytics.fact_orders f
JOIN analytics.dim_product p_historical ON f.product_key = p_historical.product_key
JOIN analytics.dim_product p_current
    ON f.product_id = p_current.product_id
    AND p_current.is_current = TRUE
WHERE f.is_late_arriving = TRUE
  AND p_historical.price != p_current.price
ORDER BY ABS(revenue_difference) DESC;

-- ========================================
-- ALERTING QUERY FOR ANOMALIES
-- ========================================

-- Alert on excessive late arrivals or missing dimensions
WITH late_arrival_metrics AS (
    SELECT
        COUNT(*) AS total_recent_orders,
        SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
        SUM(CASE WHEN days_late > 30 THEN 1 ELSE 0 END) AS very_late_arrivals,
        SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) AS missing_dims
    FROM analytics.fact_orders
    WHERE processed_date >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
)
SELECT
    CASE
        WHEN late_arrivals::FLOAT / NULLIF(total_recent_orders, 0) > 0.10
            THEN 'ALERT: >10% late arrivals in last 24h'
        WHEN very_late_arrivals > 0
            THEN 'WARNING: Orders arriving >30 days late'
        WHEN missing_dims > 0
            THEN 'ERROR: Orders with missing dimension references'
        ELSE 'OK'
    END AS alert_status,
    total_recent_orders,
    late_arrivals,
    very_late_arrivals,
    missing_dims,
    ROUND(late_arrivals::FLOAT / NULLIF(total_recent_orders, 0) * 100, 2) AS late_arrival_pct
FROM late_arrival_metrics;

-- ========================================
-- PERFORMANCE OPTIMIZATION FOR TEMPORAL LOOKUPS
-- ========================================

-- Create materialized view for faster late-arrival processing
CREATE OR REPLACE VIEW analytics.v_dim_product_temporal_lookup AS
SELECT
    product_id,
    product_key,
    price,
    valid_from,
    valid_to,
    version_number,
    -- Pre-compute date range for faster filtering
    DATE_TRUNC('day', valid_from) AS valid_from_date,
    DATE_TRUNC('day', valid_to) AS valid_to_date
FROM analytics.dim_product;

-- Alternative: Clustering for large dimensions
ALTER TABLE analytics.dim_product
CLUSTER BY (product_id, valid_from);

-- Monitor clustering effectiveness
SELECT
    SYSTEM$CLUSTERING_INFORMATION('analytics.dim_product', '(product_id, valid_from)');
