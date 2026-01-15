-- ========================================
-- MULTI-DIMENSION MONITORING QUERIES
-- ========================================

-- Multi-dimension match statistics by day
SELECT
    DATE_TRUNC('day', received_date) AS received_day,
    COUNT(*) AS total_sales,
    SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,

    -- Product dimension match stats
    SUM(CASE WHEN dimension_version_match_product = 'exact' THEN 1 ELSE 0 END) AS product_exact,
    SUM(CASE WHEN dimension_version_match_product LIKE '%fallback%' THEN 1 ELSE 0 END) AS product_fallback,
    SUM(CASE WHEN dimension_version_match_product = 'missing' THEN 1 ELSE 0 END) AS product_missing,

    -- Customer dimension match stats
    SUM(CASE WHEN dimension_version_match_customer = 'exact' THEN 1 ELSE 0 END) AS customer_exact,
    SUM(CASE WHEN dimension_version_match_customer LIKE '%fallback%' THEN 1 ELSE 0 END) AS customer_fallback,
    SUM(CASE WHEN dimension_version_match_customer = 'missing' THEN 1 ELSE 0 END) AS customer_missing,

    -- Store dimension match stats
    SUM(CASE WHEN dimension_version_match_store = 'exact' THEN 1 ELSE 0 END) AS store_exact,
    SUM(CASE WHEN dimension_version_match_store LIKE '%fallback%' THEN 1 ELSE 0 END) AS store_fallback,
    SUM(CASE WHEN dimension_version_match_store = 'missing' THEN 1 ELSE 0 END) AS store_missing,

    AVG(days_late) AS avg_days_late
FROM analytics.fact_sales
GROUP BY DATE_TRUNC('day', received_date)
ORDER BY received_day DESC
LIMIT 30;

-- Perfect match vs fallback analysis
SELECT
    CASE
        WHEN dimension_version_match_product = 'exact'
         AND dimension_version_match_customer = 'exact'
         AND dimension_version_match_store = 'exact'
            THEN 'All Exact (Perfect)'
        WHEN dimension_version_match_product = 'exact'
          OR dimension_version_match_customer = 'exact'
          OR dimension_version_match_store = 'exact'
            THEN 'Some Exact (Good)'
        WHEN dimension_version_match_product LIKE '%fallback%'
          OR dimension_version_match_customer LIKE '%fallback%'
          OR dimension_version_match_store LIKE '%fallback%'
            THEN 'Using Fallback (Acceptable)'
        ELSE 'Missing Dimensions (ERROR)'
    END AS match_quality,
    COUNT(*) AS sale_count,
    SUM(total_amount) AS total_revenue,
    AVG(days_late) AS avg_days_late,
    MIN(sale_date) AS earliest_sale,
    MAX(sale_date) AS latest_sale
FROM analytics.fact_sales
GROUP BY match_quality
ORDER BY sale_count DESC;

-- Dimension-specific match quality
WITH dim_quality AS (
    SELECT
        'Product' AS dimension_name,
        dimension_version_match_product AS match_type,
        COUNT(*) AS count,
        SUM(total_amount) AS revenue
    FROM analytics.fact_sales
    GROUP BY dimension_version_match_product

    UNION ALL

    SELECT
        'Customer',
        dimension_version_match_customer,
        COUNT(*),
        SUM(total_amount)
    FROM analytics.fact_sales
    GROUP BY dimension_version_match_customer

    UNION ALL

    SELECT
        'Store',
        dimension_version_match_store,
        COUNT(*),
        SUM(total_amount)
    FROM analytics.fact_sales
    GROUP BY dimension_version_match_store
)
SELECT
    dimension_name,
    match_type,
    count,
    revenue,
    ROUND(count::FLOAT / SUM(count) OVER (PARTITION BY dimension_name) * 100, 2) AS pct_of_dimension
FROM dim_quality
ORDER BY dimension_name, count DESC;

-- Late arrival impact by dimension
SELECT
    p.product_name,
    c.customer_name,
    s.store_name,
    COUNT(*) AS late_arrival_count,
    AVG(f.days_late) AS avg_days_late,
    SUM(f.total_amount) AS total_revenue,

    -- Show match quality for late arrivals
    SUM(CASE WHEN f.dimension_version_match_product = 'exact' THEN 1 ELSE 0 END) AS product_exact_match,
    SUM(CASE WHEN f.dimension_version_match_customer = 'exact' THEN 1 ELSE 0 END) AS customer_exact_match,
    SUM(CASE WHEN f.dimension_version_match_store = 'exact' THEN 1 ELSE 0 END) AS store_exact_match
FROM analytics.fact_sales f
JOIN analytics.dim_product p ON f.product_key = p.product_key
JOIN analytics.dim_customer c ON f.customer_key = c.customer_key
JOIN analytics.dim_store s ON f.store_key = s.store_key
WHERE f.is_late_arriving = TRUE
GROUP BY p.product_name, c.customer_name, s.store_name
ORDER BY late_arrival_count DESC;

-- Alert on dimension match issues
WITH metrics AS (
    SELECT
        COUNT(*) AS total_sales,
        SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
        SUM(CASE WHEN dimension_version_match_product = 'missing' THEN 1 ELSE 0 END) AS missing_products,
        SUM(CASE WHEN dimension_version_match_customer = 'missing' THEN 1 ELSE 0 END) AS missing_customers,
        SUM(CASE WHEN dimension_version_match_store = 'missing' THEN 1 ELSE 0 END) AS missing_stores,
        SUM(CASE WHEN days_late > 30 THEN 1 ELSE 0 END) AS very_late
    FROM analytics.fact_sales
    WHERE processed_date >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
)
SELECT
    CASE
        WHEN missing_products > 0 THEN 'ERROR: Missing product dimensions'
        WHEN missing_customers > 0 THEN 'ERROR: Missing customer dimensions'
        WHEN missing_stores > 0 THEN 'ERROR: Missing store dimensions'
        WHEN late_arrivals::FLOAT / NULLIF(total_sales, 0) > 0.20
            THEN 'ALERT: >20% late arrivals'
        WHEN very_late > 0
            THEN 'WARNING: Sales >30 days late'
        ELSE 'OK'
    END AS alert_status,
    total_sales,
    late_arrivals,
    missing_products,
    missing_customers,
    missing_stores,
    very_late,
    ROUND(late_arrivals::FLOAT / NULLIF(total_sales, 0) * 100, 2) AS late_arrival_pct
FROM metrics;

-- Revenue accuracy check (comparing historical vs current prices)
SELECT
    p_hist.product_name,
    COUNT(DISTINCT f.sale_id) AS sales_count,
    SUM(f.total_amount) AS revenue_at_historical_price,
    SUM(f.quantity * p_curr.price) AS revenue_at_current_price,
    SUM(f.quantity * p_curr.price) - SUM(f.total_amount) AS revenue_difference,
    ROUND(
        (SUM(f.quantity * p_curr.price) - SUM(f.total_amount)) / NULLIF(SUM(f.total_amount), 0) * 100,
        2
    ) AS pct_difference
FROM analytics.fact_sales f
JOIN analytics.dim_product p_hist ON f.product_key = p_hist.product_key
JOIN analytics.dim_product p_curr ON f.product_id = p_curr.product_id AND p_curr.is_current = TRUE
WHERE f.is_late_arriving = TRUE
  AND p_hist.price != p_curr.price
GROUP BY p_hist.product_name
ORDER BY ABS(revenue_difference) DESC;

-- Dimension version distribution
SELECT
    'Product' AS dimension_type,
    product_id AS business_key,
    product_name AS name,
    COUNT(*) AS version_count,
    MIN(valid_from) AS first_version_date,
    MAX(valid_from) AS latest_version_date,
    DATEDIFF(day, MIN(valid_from), MAX(valid_from)) AS days_tracked
FROM analytics.dim_product
GROUP BY product_id, product_name

UNION ALL

SELECT
    'Customer',
    customer_id,
    customer_name,
    COUNT(*),
    MIN(valid_from),
    MAX(valid_from),
    DATEDIFF(day, MIN(valid_from), MAX(valid_from))
FROM analytics.dim_customer
GROUP BY customer_id, customer_name

UNION ALL

SELECT
    'Store',
    store_id,
    store_name,
    COUNT(*),
    MIN(valid_from),
    MAX(valid_from),
    DATEDIFF(day, MIN(valid_from), MAX(valid_from))
FROM analytics.dim_store
GROUP BY store_id, store_name

ORDER BY dimension_type, version_count DESC;
