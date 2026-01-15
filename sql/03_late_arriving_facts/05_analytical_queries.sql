-- ========================================
-- ANALYTICAL QUERIES FOR LATE-ARRIVING FACTS
-- ========================================

-- ========================================
-- 1. DIMENSION MATCH QUALITY ANALYSIS
-- ========================================

-- Query 1: Overall match quality summary
SELECT
    dimension_version_match,
    COUNT(*) AS order_count,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS pct_of_total,
    AVG(days_late) AS avg_days_late,
    SUM(total_amount) AS total_revenue,
    MIN(order_date) AS earliest_order,
    MAX(order_date) AS latest_order
FROM analytics.fact_orders
GROUP BY dimension_version_match
ORDER BY order_count DESC;

-- Query 2: Match quality trend over time
SELECT
    DATE_TRUNC('day', processed_date) AS process_date,
    dimension_version_match,
    COUNT(*) AS order_count,
    AVG(days_late) AS avg_days_late,
    SUM(total_amount) AS daily_revenue
FROM analytics.fact_orders
WHERE processed_date >= DATEADD(day, -30, CURRENT_TIMESTAMP())
GROUP BY DATE_TRUNC('day', processed_date), dimension_version_match
ORDER BY process_date DESC, order_count DESC;

-- Query 3: Match quality by source system
SELECT
    f.source_system,
    f.dimension_version_match,
    COUNT(*) AS order_count,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (PARTITION BY f.source_system), 2) AS pct_within_source,
    AVG(f.days_late) AS avg_days_late,
    SUM(f.total_amount) AS total_revenue
FROM analytics.fact_orders f
JOIN raw.order_source os ON f.order_id = os.order_id
GROUP BY f.source_system, f.dimension_version_match
ORDER BY f.source_system, order_count DESC;

-- Query 4: Critical issues - Missing dimensions
SELECT
    f.order_id,
    f.product_id,
    f.order_date,
    f.received_date,
    f.processed_date,
    f.days_late,
    f.dimension_version_match,
    'Missing dimension - requires immediate action' AS issue
FROM analytics.fact_orders f
WHERE f.dimension_version_match = 'missing'
ORDER BY f.processed_date DESC;

-- Query 5: Fallback usage analysis
SELECT
    f.order_id,
    f.product_id,
    p.product_name,
    f.order_date,
    f.received_date,
    f.days_late,
    f.dimension_version_match,
    f.unit_price,
    p.version_number AS matched_version,
    p.valid_from AS version_valid_from,
    p.valid_to AS version_valid_to,
    CASE
        WHEN f.order_date < p.valid_from THEN 'Order predates dimension tracking'
        WHEN f.order_date >= p.valid_to THEN 'Order after dimension validity'
        ELSE 'Within validity period'
    END AS temporal_relationship
FROM analytics.fact_orders f
LEFT JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.dimension_version_match LIKE '%fallback%'
ORDER BY f.order_date, f.order_id;

-- ========================================
-- 2. LATE ARRIVAL ANALYSIS
-- ========================================

-- Query 6: Late arrival distribution
SELECT
    CASE
        WHEN days_late = 0 THEN '0 days (same day)'
        WHEN days_late BETWEEN 1 AND 1 THEN '1 day'
        WHEN days_late BETWEEN 2 AND 7 THEN '2-7 days'
        WHEN days_late BETWEEN 8 AND 14 THEN '8-14 days'
        WHEN days_late BETWEEN 15 AND 30 THEN '15-30 days'
        WHEN days_late BETWEEN 31 AND 60 THEN '31-60 days'
        ELSE '60+ days'
    END AS late_arrival_bucket,
    COUNT(*) AS order_count,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 2) AS pct_of_total,
    AVG(days_late) AS avg_days_late,
    SUM(total_amount) AS total_revenue,
    SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) AS exact_matches,
    ROUND(SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS exact_match_pct
FROM analytics.fact_orders
GROUP BY
    CASE
        WHEN days_late = 0 THEN '0 days (same day)'
        WHEN days_late BETWEEN 1 AND 1 THEN '1 day'
        WHEN days_late BETWEEN 2 AND 7 THEN '2-7 days'
        WHEN days_late BETWEEN 8 AND 14 THEN '8-14 days'
        WHEN days_late BETWEEN 15 AND 30 THEN '15-30 days'
        WHEN days_late BETWEEN 31 AND 60 THEN '31-60 days'
        ELSE '60+ days'
    END
ORDER BY MIN(days_late);

-- Query 7: Most delayed orders
SELECT
    f.order_id,
    f.product_id,
    p.product_name,
    f.order_date,
    f.received_date,
    f.processed_date,
    f.days_late,
    f.dimension_version_match,
    f.total_amount,
    os.source_system
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
JOIN raw.order_source os ON f.order_id = os.order_id
WHERE f.is_late_arriving = TRUE
ORDER BY f.days_late DESC
LIMIT 20;

-- Query 8: Late arrival trend by source system
SELECT
    os.source_system,
    DATE_TRUNC('week', f.received_date) AS week,
    COUNT(*) AS total_orders,
    SUM(CASE WHEN f.is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
    ROUND(SUM(CASE WHEN f.is_late_arriving THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS pct_late,
    AVG(f.days_late) AS avg_days_late,
    MAX(f.days_late) AS max_days_late
FROM analytics.fact_orders f
JOIN raw.order_source os ON f.order_id = os.order_id
WHERE f.received_date >= DATEADD(day, -90, CURRENT_TIMESTAMP())
GROUP BY os.source_system, DATE_TRUNC('week', f.received_date)
ORDER BY os.source_system, week DESC;

-- ========================================
-- 3. TEMPORAL ACCURACY VALIDATION
-- ========================================

-- Query 9: Verify all facts match correct dimension versions
SELECT
    f.order_id,
    f.product_id,
    f.order_date,
    f.dimension_version_match,
    p.version_number,
    p.valid_from,
    p.valid_to,
    CASE
        WHEN f.order_date >= p.valid_from AND f.order_date < p.valid_to THEN 'VALID'
        WHEN f.dimension_version_match LIKE '%fallback%' THEN 'FALLBACK (acceptable)'
        ELSE 'ERROR: Temporal mismatch'
    END AS validation_status
FROM analytics.fact_orders f
LEFT JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.product_key IS NOT NULL
ORDER BY
    CASE
        WHEN f.order_date >= p.valid_from AND f.order_date < p.valid_to THEN 0
        WHEN f.dimension_version_match LIKE '%fallback%' THEN 1
        ELSE 2
    END,
    f.order_id;

-- Query 10: Orders with potential pricing inaccuracies
WITH price_validation AS (
    SELECT
        f.order_id,
        f.product_id,
        p.product_name,
        f.order_date,
        f.unit_price AS fact_price,
        p.price AS dimension_price,
        ABS(f.unit_price - p.price) AS price_difference,
        f.dimension_version_match,
        p.version_number
    FROM analytics.fact_orders f
    JOIN analytics.dim_product p ON f.product_key = p.product_key
)
SELECT
    order_id,
    product_id,
    product_name,
    order_date,
    fact_price,
    dimension_price,
    price_difference,
    dimension_version_match,
    version_number,
    CASE
        WHEN price_difference = 0 THEN 'Exact match'
        WHEN price_difference < 1 THEN 'Minor difference (< $1)'
        WHEN dimension_version_match LIKE '%fallback%' THEN 'Expected (fallback used)'
        ELSE 'REVIEW: Significant price difference'
    END AS validation_status
FROM price_validation
WHERE price_difference > 0
ORDER BY price_difference DESC;

-- ========================================
-- 4. REVENUE ANALYSIS
-- ========================================

-- Query 11: Revenue impact of late arrivals
SELECT
    is_late_arriving,
    COUNT(*) AS order_count,
    SUM(total_amount) AS total_revenue,
    AVG(total_amount) AS avg_order_value,
    SUM(quantity) AS total_units_sold
FROM analytics.fact_orders
GROUP BY is_late_arriving
ORDER BY is_late_arriving;

-- Query 12: Revenue by dimension match quality
SELECT
    dimension_version_match,
    COUNT(DISTINCT product_id) AS unique_products,
    COUNT(*) AS order_count,
    SUM(total_amount) AS total_revenue,
    AVG(total_amount) AS avg_order_value,
    ROUND(SUM(total_amount) * 100.0 / SUM(SUM(total_amount)) OVER (), 2) AS pct_of_revenue
FROM analytics.fact_orders
GROUP BY dimension_version_match
ORDER BY total_revenue DESC;

-- Query 13: Revenue accuracy assessment
WITH revenue_comparison AS (
    SELECT
        f.order_id,
        f.order_date,
        f.quantity,
        f.unit_price AS recorded_price,
        p_correct.price AS correct_price,
        f.total_amount AS recorded_revenue,
        f.quantity * p_correct.price AS correct_revenue,
        f.dimension_version_match
    FROM analytics.fact_orders f
    -- Find the "correct" dimension version based on order_date
    LEFT JOIN analytics.dim_product p_correct
        ON f.product_id = p_correct.product_id
        AND f.order_date >= p_correct.valid_from
        AND f.order_date < p_correct.valid_to
)
SELECT
    dimension_version_match,
    COUNT(*) AS order_count,
    SUM(recorded_revenue) AS total_recorded_revenue,
    SUM(correct_revenue) AS total_correct_revenue,
    SUM(correct_revenue - recorded_revenue) AS revenue_variance,
    ROUND(AVG((correct_revenue - recorded_revenue) / NULLIF(correct_revenue, 0) * 100), 4) AS avg_pct_variance
FROM revenue_comparison
GROUP BY dimension_version_match
ORDER BY ABS(SUM(correct_revenue - recorded_revenue)) DESC;

-- ========================================
-- 5. DIMENSION VERSION USAGE ANALYSIS
-- ========================================

-- Query 14: Which dimension versions are being used?
SELECT
    p.product_id,
    p.product_name,
    p.version_number,
    p.price,
    p.valid_from,
    p.valid_to,
    p.is_current,
    DATEDIFF(day, p.valid_from, COALESCE(NULLIF(p.valid_to, '9999-12-31'::TIMESTAMP_NTZ), CURRENT_TIMESTAMP())) AS days_active,
    COUNT(f.order_id) AS orders_matched,
    SUM(f.total_amount) AS revenue_at_this_version,
    AVG(f.days_late) AS avg_days_late
FROM analytics.dim_product p
LEFT JOIN analytics.fact_orders f ON p.product_key = f.product_key
GROUP BY
    p.product_id,
    p.product_name,
    p.version_number,
    p.price,
    p.valid_from,
    p.valid_to,
    p.is_current
ORDER BY p.product_id, p.version_number;

-- Query 15: Unused dimension versions (potential data quality issue)
SELECT
    p.product_id,
    p.product_name,
    p.version_number,
    p.price,
    p.valid_from,
    p.valid_to,
    p.is_current,
    DATEDIFF(day, p.valid_from, COALESCE(NULLIF(p.valid_to, '9999-12-31'::TIMESTAMP_NTZ), CURRENT_TIMESTAMP())) AS days_active,
    'No orders matched to this version' AS issue
FROM analytics.dim_product p
LEFT JOIN analytics.fact_orders f ON p.product_key = f.product_key
WHERE f.product_key IS NULL
  AND p.valid_from < CURRENT_TIMESTAMP()
ORDER BY p.product_id, p.version_number;

-- ========================================
-- 6. REPROCESSING ANALYSIS
-- ========================================

-- Query 16: Orders that were reprocessed/corrected
SELECT
    f.order_id,
    f.product_id,
    p.product_name,
    f.order_date,
    f.original_product_key,
    f.product_key AS current_product_key,
    f.reprocessed_count,
    f.dimension_version_match,
    f.updated_at AS last_correction_date,
    DATEDIFF(day, f.inserted_at, f.updated_at) AS days_until_correction
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.reprocessed_count > 0
ORDER BY f.reprocessed_count DESC, f.order_id;

-- Query 17: Correction history details
SELECT
    f.order_id,
    f.product_id,
    p_original.version_number AS original_version,
    p_original.price AS original_price,
    p_current.version_number AS corrected_version,
    p_current.price AS corrected_price,
    f.quantity,
    f.quantity * p_original.price AS original_revenue,
    f.total_amount AS corrected_revenue,
    f.total_amount - (f.quantity * p_original.price) AS revenue_adjustment,
    f.reprocessed_count
FROM analytics.fact_orders f
JOIN analytics.dim_product p_current ON f.product_key = p_current.product_key
LEFT JOIN analytics.dim_product p_original ON f.original_product_key = p_original.product_key
WHERE f.original_product_key IS NOT NULL
ORDER BY ABS(f.total_amount - (f.quantity * p_original.price)) DESC;

-- ========================================
-- 7. POINT-IN-TIME ANALYSIS
-- ========================================

-- Query 18: Orders as they were recorded on a specific date
-- Example: View all orders as of February 1, 2024
DECLARE
    analysis_date TIMESTAMP_NTZ DEFAULT '2024-02-01 23:59:59'::TIMESTAMP_NTZ;
BEGIN
    RETURN TABLE(
        SELECT
            f.order_id,
            f.product_id,
            p.product_name,
            f.order_date,
            f.received_date,
            f.processed_date,
            f.dimension_version_match,
            f.unit_price,
            f.total_amount,
            p.version_number
        FROM analytics.fact_orders f
        JOIN analytics.dim_product p ON f.product_key = p.product_key
        WHERE f.processed_date <= :analysis_date
        ORDER BY f.order_date, f.order_id
    );
END;

-- Simplified version:
SELECT
    f.order_id,
    f.product_id,
    p.product_name,
    f.order_date,
    f.received_date,
    f.processed_date,
    f.dimension_version_match,
    f.unit_price,
    f.total_amount,
    p.version_number
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.processed_date <= '2024-02-01 23:59:59'::TIMESTAMP_NTZ
ORDER BY f.order_date, f.order_id;

-- Query 19: Revenue comparison - when recorded vs actual transaction date
SELECT
    DATE_TRUNC('day', order_date) AS transaction_date,
    DATE_TRUNC('day', processed_date) AS processing_date,
    COUNT(*) AS order_count,
    SUM(total_amount) AS total_revenue,
    AVG(days_late) AS avg_days_late
FROM analytics.fact_orders
GROUP BY
    DATE_TRUNC('day', order_date),
    DATE_TRUNC('day', processed_date)
HAVING DATE_TRUNC('day', order_date) != DATE_TRUNC('day', processed_date)
ORDER BY transaction_date, processing_date;

-- ========================================
-- 8. DATA QUALITY MONITORING
-- ========================================

-- Query 20: Daily data quality scorecard
SELECT
    DATE_TRUNC('day', processed_date) AS process_date,
    COUNT(*) AS total_orders,

    -- Match quality metrics
    SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) AS exact_matches,
    SUM(CASE WHEN dimension_version_match LIKE '%fallback%' THEN 1 ELSE 0 END) AS fallback_matches,
    SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) AS missing_dimensions,

    -- Percentages
    ROUND(SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS pct_exact,
    ROUND(SUM(CASE WHEN dimension_version_match LIKE '%fallback%' THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS pct_fallback,
    ROUND(SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) * 100.0 / COUNT(*), 2) AS pct_missing,

    -- Late arrival metrics
    SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
    AVG(days_late) AS avg_days_late,
    MAX(days_late) AS max_days_late,

    -- Revenue
    SUM(total_amount) AS total_revenue,

    -- Quality score (0-100)
    ROUND(
        (SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) * 100.0 / COUNT(*)) * 0.7 +  -- 70% weight on exact matches
        ((1 - SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) * 1.0 / COUNT(*)) * 100) * 0.3,  -- 30% weight on no missing
        2
    ) AS quality_score
FROM analytics.fact_orders
WHERE processed_date >= DATEADD(day, -30, CURRENT_TIMESTAMP())
GROUP BY DATE_TRUNC('day', processed_date)
ORDER BY process_date DESC;

-- Query 21: Alerts - Quality issues requiring attention
SELECT
    'Missing Dimensions' AS alert_type,
    COUNT(*) AS issue_count,
    'CRITICAL' AS severity,
    'Investigate missing product_ids and backfill dimension data' AS recommended_action
FROM analytics.fact_orders
WHERE dimension_version_match = 'missing'
  AND processed_date >= DATEADD(day, -1, CURRENT_TIMESTAMP())
HAVING COUNT(*) > 0

UNION ALL

SELECT
    'High Fallback Rate' AS alert_type,
    COUNT(*) AS issue_count,
    'WARNING' AS severity,
    'Review dimension load frequency and coverage' AS recommended_action
FROM analytics.fact_orders
WHERE dimension_version_match LIKE '%fallback%'
  AND processed_date >= DATEADD(day, -1, CURRENT_TIMESTAMP())
HAVING COUNT(*) > (SELECT COUNT(*) * 0.1 FROM analytics.fact_orders WHERE processed_date >= DATEADD(day, -1, CURRENT_TIMESTAMP()))

UNION ALL

SELECT
    'Very Late Arrivals' AS alert_type,
    COUNT(*) AS issue_count,
    'INFO' AS severity,
    'Monitor source system for delays' AS recommended_action
FROM analytics.fact_orders
WHERE days_late > 30
  AND processed_date >= DATEADD(day, -1, CURRENT_TIMESTAMP())
HAVING COUNT(*) > 0;

-- ========================================
-- USAGE NOTES
-- ========================================

/*
These queries demonstrate advanced analytical patterns for late-arriving facts:

1. Match Quality Analysis - Track exact vs fallback vs missing dimension matches
2. Late Arrival Patterns - Understand delay distribution and source system reliability
3. Temporal Accuracy - Validate facts are matched to correct dimension versions
4. Revenue Impact - Assess financial accuracy of late-arriving data
5. Dimension Usage - Identify which versions are being used and detect gaps
6. Reprocessing Tracking - Monitor corrections and adjustments
7. Point-in-Time Analysis - Compare data as recorded vs actual transaction dates
8. Data Quality Monitoring - Daily scorecard and automated alerting

Key Metrics to Monitor:
- Target: 95%+ exact dimension matches
- Alert: >5% fallback matches
- Critical: Any missing dimensions (dimension_version_match = 'missing')
- Monitor: Late arrival trends by source system
- Validate: Revenue accuracy for fallback matches

Best Practices:
- Run quality scorecard daily (Query 20)
- Set up automated alerts (Query 21)
- Review reprocessing patterns weekly (Query 16-17)
- Validate temporal accuracy regularly (Query 9-10)
- Track late arrival trends by source (Query 8)
*/
