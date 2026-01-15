-- ========================================
-- ANALYTICAL QUERIES FOR CUSTOMER DIMENSION
-- ========================================

-- ========================================
-- 1. CURRENT STATE QUERIES
-- ========================================

-- Query 1: Current snapshot of all customers
SELECT
    customer_id,
    customer_name,
    email,
    city,
    status,
    valid_from,
    inserted_at
FROM analytics.dim_customer
WHERE is_current = TRUE
ORDER BY customer_id;

-- Query 2: Count of current customers by status
SELECT
    status,
    COUNT(*) AS customer_count
FROM analytics.dim_customer
WHERE is_current = TRUE
GROUP BY status
ORDER BY customer_count DESC;

-- Query 3: Current customers by city
SELECT
    city,
    COUNT(*) AS customer_count,
    SUM(CASE WHEN status = 'Active' THEN 1 ELSE 0 END) AS active_customers,
    SUM(CASE WHEN status = 'Inactive' THEN 1 ELSE 0 END) AS inactive_customers
FROM analytics.dim_customer
WHERE is_current = TRUE
GROUP BY city
ORDER BY customer_count DESC;

-- ========================================
-- 2. HISTORICAL ANALYSIS
-- ========================================

-- Query 4: Complete change history for a specific customer
SELECT
    customer_key,
    customer_id,
    customer_name,
    email,
    city,
    status,
    valid_from,
    valid_to,
    is_current,
    DATEDIFF(day, valid_from, valid_to) AS days_in_this_state,
    inserted_at,
    updated_at
FROM analytics.dim_customer
WHERE customer_id = 1  -- John Smith
ORDER BY valid_from;

-- Query 5: Customers with multiple versions (who changed?)
SELECT
    customer_id,
    customer_name,
    COUNT(*) AS version_count,
    MIN(valid_from) AS first_seen,
    MAX(valid_from) AS last_changed,
    DATEDIFF(day, MIN(valid_from), MAX(valid_from)) AS days_tracked
FROM analytics.dim_customer
GROUP BY customer_id, customer_name
HAVING COUNT(*) > 1
ORDER BY version_count DESC, customer_id;

-- Query 6: All customer changes with change type detection
WITH customer_changes AS (
    SELECT
        customer_id,
        customer_name,
        email,
        city,
        status,
        valid_from,
        valid_to,
        LAG(email) OVER (PARTITION BY customer_id ORDER BY valid_from) AS previous_email,
        LAG(city) OVER (PARTITION BY customer_id ORDER BY valid_from) AS previous_city,
        LAG(status) OVER (PARTITION BY customer_id ORDER BY valid_from) AS previous_status,
        ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY valid_from) AS version_number
    FROM analytics.dim_customer
)
SELECT
    customer_id,
    customer_name,
    version_number,
    valid_from,
    valid_to,
    -- Detect what changed
    CASE
        WHEN previous_email IS NULL THEN 'Initial Record'
        WHEN email != previous_email AND city != previous_city AND status != previous_status THEN 'Multiple Changes'
        WHEN email != previous_email THEN 'Email Changed'
        WHEN city != previous_city THEN 'City Changed'
        WHEN status != previous_status THEN 'Status Changed'
        ELSE 'Other Change'
    END AS change_type,
    previous_email || ' → ' || email AS email_change,
    previous_city || ' → ' || city AS city_change,
    previous_status || ' → ' || status AS status_change
FROM customer_changes
ORDER BY customer_id, valid_from;

-- ========================================
-- 3. TREND ANALYSIS
-- ========================================

-- Query 7: Customer status changes over time
SELECT
    DATE_TRUNC('month', valid_from) AS month,
    status,
    COUNT(*) AS status_changes
FROM analytics.dim_customer
WHERE valid_from > '2024-01-01'
GROUP BY DATE_TRUNC('month', valid_from), status
ORDER BY month, status;

-- Query 8: City migration patterns
WITH city_changes AS (
    SELECT
        customer_id,
        customer_name,
        city,
        LAG(city) OVER (PARTITION BY customer_id ORDER BY valid_from) AS previous_city,
        valid_from
    FROM analytics.dim_customer
)
SELECT
    previous_city AS from_city,
    city AS to_city,
    COUNT(*) AS migration_count
FROM city_changes
WHERE previous_city IS NOT NULL
  AND previous_city != city
GROUP BY previous_city, city
ORDER BY migration_count DESC;

-- Query 9: Customer lifetime by status
SELECT
    customer_id,
    customer_name,
    status,
    valid_from,
    CASE
        WHEN is_current = TRUE THEN DATEDIFF(day, valid_from, CURRENT_TIMESTAMP())
        ELSE DATEDIFF(day, valid_from, valid_to)
    END AS days_in_status
FROM analytics.dim_customer
ORDER BY customer_id, valid_from;

-- Query 10: Average time customers spend in each status
SELECT
    status,
    COUNT(*) AS total_periods,
    AVG(
        CASE
            WHEN is_current = TRUE THEN DATEDIFF(day, valid_from, CURRENT_TIMESTAMP())
            ELSE DATEDIFF(day, valid_from, valid_to)
        END
    ) AS avg_days_in_status,
    MIN(
        CASE
            WHEN is_current = TRUE THEN DATEDIFF(day, valid_from, CURRENT_TIMESTAMP())
            ELSE DATEDIFF(day, valid_from, valid_to)
        END
    ) AS min_days,
    MAX(
        CASE
            WHEN is_current = TRUE THEN DATEDIFF(day, valid_from, CURRENT_TIMESTAMP())
            ELSE DATEDIFF(day, valid_from, valid_to)
        END
    ) AS max_days
FROM analytics.dim_customer
GROUP BY status
ORDER BY avg_days_in_status DESC;

-- ========================================
-- 4. POINT-IN-TIME QUERIES
-- ========================================

-- Query 11: What did the customer dimension look like on a specific date?
-- Example: View customer data as it was on February 1, 2024
DECLARE
    query_date TIMESTAMP_NTZ DEFAULT '2024-02-01 12:00:00'::TIMESTAMP_NTZ;
BEGIN
    RETURN TABLE(
        SELECT
            customer_id,
            customer_name,
            email,
            city,
            status,
            valid_from,
            valid_to
        FROM analytics.dim_customer
        WHERE :query_date >= valid_from
          AND :query_date < valid_to
        ORDER BY customer_id
    );
END;

-- Simplified version without stored procedure:
SELECT
    customer_id,
    customer_name,
    email,
    city,
    status,
    valid_from,
    valid_to
FROM analytics.dim_customer
WHERE '2024-02-01 12:00:00'::TIMESTAMP_NTZ >= valid_from
  AND '2024-02-01 12:00:00'::TIMESTAMP_NTZ < valid_to
ORDER BY customer_id;

-- ========================================
-- 5. DATA QUALITY CHECKS
-- ========================================

-- Query 12: Validate SCD2 integrity
-- Check 1: Multiple current records (should be 0)
SELECT
    'Multiple Current Records' AS check_type,
    customer_id,
    COUNT(*) AS current_count
FROM analytics.dim_customer
WHERE is_current = TRUE
GROUP BY customer_id
HAVING COUNT(*) > 1

UNION ALL

-- Check 2: Gaps in temporal coverage
SELECT
    'Temporal Gaps' AS check_type,
    d1.customer_id,
    1 AS current_count
FROM analytics.dim_customer d1
JOIN analytics.dim_customer d2
    ON d1.customer_id = d2.customer_id
    AND d1.valid_to < d2.valid_from
WHERE d1.valid_to != '9999-12-31'::TIMESTAMP_NTZ

UNION ALL

-- Check 3: Overlapping temporal ranges
SELECT
    'Temporal Overlaps' AS check_type,
    d1.customer_id,
    1 AS current_count
FROM analytics.dim_customer d1
JOIN analytics.dim_customer d2
    ON d1.customer_id = d2.customer_id
    AND d1.customer_key != d2.customer_key
    AND d1.valid_from < d2.valid_to
    AND d1.valid_to > d2.valid_from;

-- Query 13: Customers with missing current version
SELECT
    customer_id,
    MAX(valid_from) AS last_valid_from,
    MAX(is_current) AS has_current
FROM analytics.dim_customer
GROUP BY customer_id
HAVING MAX(CASE WHEN is_current = TRUE THEN 1 ELSE 0 END) = 0;

-- Query 14: Version count summary
SELECT
    '1 version' AS version_category,
    COUNT(DISTINCT customer_id) AS customer_count
FROM analytics.dim_customer
GROUP BY customer_id
HAVING COUNT(*) = 1

UNION ALL

SELECT
    '2-3 versions' AS version_category,
    COUNT(DISTINCT customer_id) AS customer_count
FROM analytics.dim_customer
GROUP BY customer_id
HAVING COUNT(*) BETWEEN 2 AND 3

UNION ALL

SELECT
    '4+ versions' AS version_category,
    COUNT(DISTINCT customer_id) AS customer_count
FROM analytics.dim_customer
GROUP BY customer_id
HAVING COUNT(*) >= 4;

-- ========================================
-- 6. PERFORMANCE MONITORING
-- ========================================

-- Query 15: Dimension table statistics
SELECT
    'Total Records' AS metric,
    COUNT(*) AS value
FROM analytics.dim_customer

UNION ALL

SELECT
    'Unique Customers' AS metric,
    COUNT(DISTINCT customer_id) AS value
FROM analytics.dim_customer

UNION ALL

SELECT
    'Current Records' AS metric,
    COUNT(*) AS value
FROM analytics.dim_customer
WHERE is_current = TRUE

UNION ALL

SELECT
    'Historical Records' AS metric,
    COUNT(*) AS value
FROM analytics.dim_customer
WHERE is_current = FALSE

UNION ALL

SELECT
    'Average Versions per Customer' AS metric,
    AVG(version_count)::INTEGER AS value
FROM (
    SELECT customer_id, COUNT(*) AS version_count
    FROM analytics.dim_customer
    GROUP BY customer_id
);

-- Query 16: Recent dimension changes (last 7 days)
SELECT
    DATE_TRUNC('day', inserted_at) AS change_date,
    COUNT(*) AS new_versions_created,
    COUNT(DISTINCT customer_id) AS customers_affected
FROM analytics.dim_customer
WHERE inserted_at >= DATEADD(day, -7, CURRENT_TIMESTAMP())
GROUP BY DATE_TRUNC('day', inserted_at)
ORDER BY change_date DESC;

-- ========================================
-- 7. BUSINESS INSIGHTS
-- ========================================

-- Query 17: Customer churn detection (status changes to Inactive)
SELECT
    customer_id,
    customer_name,
    valid_from AS became_inactive_date,
    LAG(valid_from) OVER (PARTITION BY customer_id ORDER BY valid_from) AS previous_change_date,
    DATEDIFF(day,
        LAG(valid_from) OVER (PARTITION BY customer_id ORDER BY valid_from),
        valid_from
    ) AS days_before_churn
FROM analytics.dim_customer
WHERE status = 'Inactive'
  AND LAG(status) OVER (PARTITION BY customer_id ORDER BY valid_from) = 'Active'
ORDER BY valid_from DESC;

-- Query 18: Customer reactivation (status changes from Inactive to Active)
SELECT
    customer_id,
    customer_name,
    valid_from AS reactivated_date,
    LAG(valid_from) OVER (PARTITION BY customer_id ORDER BY valid_from) AS became_inactive_date,
    DATEDIFF(day,
        LAG(valid_from) OVER (PARTITION BY customer_id ORDER BY valid_from),
        valid_from
    ) AS days_inactive
FROM analytics.dim_customer
WHERE status = 'Active'
  AND LAG(status) OVER (PARTITION BY customer_id ORDER BY valid_from) = 'Inactive'
ORDER BY valid_from DESC;

-- ========================================
-- USAGE NOTES
-- ========================================

/*
These queries demonstrate common analytical patterns for SCD Type 2 dimensions:

1. Current state queries - Use WHERE is_current = TRUE
2. Historical queries - Use temporal joins with valid_from/valid_to
3. Point-in-time queries - Join on specific date ranges
4. Change detection - Use LAG() window function to compare versions
5. Data quality - Check for temporal gaps, overlaps, and missing current flags

Best Practices:
- Always filter on is_current for current state queries
- Use temporal joins for point-in-time analysis
- Index customer_id, valid_from, valid_to for performance
- Monitor version counts to detect runaway versioning
- Validate SCD2 integrity regularly (no gaps, no overlaps)
*/
