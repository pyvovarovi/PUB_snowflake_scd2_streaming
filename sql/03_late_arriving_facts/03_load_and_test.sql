-- ========================================
-- LOAD AND TEST LATE-ARRIVING FACTS
-- ========================================

-- ========================================
-- 1. INITIAL DIMENSION LOAD
-- ========================================

-- Load initial product versions into dimension
CALL analytics.load_dim_product_scd2();

-- Verify initial dimension state
SELECT
    product_key,
    product_id,
    product_name,
    price,
    valid_from,
    valid_to,
    is_current,
    version_number
FROM analytics.dim_product
ORDER BY product_id, valid_from;

-- ========================================
-- 2. TEST SCENARIO 1: ON-TIME ORDERS
-- ========================================
-- Orders that arrive same day they occurred

INSERT INTO raw.order_source (
    order_id, product_id, customer_id, quantity,
    order_date, received_date, source_system, is_late_arriving
) VALUES
(1001, 101, 501, 1, '2024-01-05 10:00:00', '2024-01-05 11:00:00', 'web', FALSE),
(1002, 102, 502, 2, '2024-01-05 14:00:00', '2024-01-05 15:00:00', 'web', FALSE),
(1003, 103, 503, 1, '2024-01-05 16:00:00', '2024-01-05 17:00:00', 'web', FALSE);

-- Process on-time orders
CALL analytics.load_fact_orders_with_late_arrivals();

-- Verify results
SELECT
    order_id,
    product_id,
    order_date,
    received_date,
    days_late,
    is_late_arriving,
    dimension_version_match,
    unit_price,
    total_amount
FROM analytics.fact_orders
WHERE order_id IN (1001, 1002, 1003)
ORDER BY order_id;

-- ========================================
-- 3. SIMULATE DIMENSION CHANGES
-- ========================================

-- Day 10: Price increase on Gaming Laptop
UPDATE raw.product_source
SET price = 1399.99, updated_at = '2024-01-10 09:00:00'
WHERE product_id = 101;

-- Load new dimension version
CALL analytics.load_dim_product_scd2();

-- Day 15: Supplier change on Wireless Mouse
UPDATE raw.product_source
SET supplier = 'GlobalTech', updated_at = '2024-01-15 09:00:00'
WHERE product_id = 102;

-- Load new dimension version
CALL analytics.load_dim_product_scd2();

-- Day 20: Price decrease on USB-C Hub
UPDATE raw.product_source
SET price = 44.99, updated_at = '2024-01-20 09:00:00'
WHERE product_id = 103;

-- Load new dimension version
CALL analytics.load_dim_product_scd2();

-- Verify dimension history
SELECT
    product_id,
    product_name,
    price,
    supplier,
    valid_from,
    valid_to,
    is_current,
    version_number
FROM analytics.dim_product
ORDER BY product_id, valid_from;

-- ========================================
-- 4. TEST SCENARIO 2: LATE-ARRIVING ORDERS (2-7 DAYS)
-- ========================================
-- Partner API delivers orders with 5-day delay

INSERT INTO raw.order_source (
    order_id, product_id, customer_id, quantity,
    order_date, received_date, source_system, is_late_arriving
) VALUES
-- Order from Jan 8 (before price change) arriving on Jan 13
(1004, 101, 504, 1, '2024-01-08 10:00:00', '2024-01-13 09:00:00', 'partner_api', TRUE),

-- Order from Jan 12 (after price change) arriving on Jan 17
(1005, 101, 505, 2, '2024-01-12 14:00:00', '2024-01-17 09:00:00', 'partner_api', TRUE),

-- Order from Jan 13 (before supplier change) arriving on Jan 18
(1006, 102, 506, 3, '2024-01-13 11:00:00', '2024-01-18 09:00:00', 'partner_api', TRUE);

-- Process late arrivals with temporal join
CALL analytics.load_fact_orders_with_late_arrivals();

-- Verify late arrivals matched correct dimension versions
SELECT
    f.order_id,
    f.product_id,
    p.product_name,
    f.order_date,
    f.received_date,
    f.days_late,
    f.is_late_arriving,
    f.dimension_version_match,
    f.unit_price,
    p.price AS dimension_price,
    p.version_number AS matched_version,
    p.valid_from AS version_valid_from,
    p.valid_to AS version_valid_to,
    f.total_amount
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.order_id IN (1004, 1005, 1006)
ORDER BY f.order_id;

-- Expected results:
-- Order 1004: Should match version 1 (price $1299.99) - BEFORE price change
-- Order 1005: Should match version 2 (price $1399.99) - AFTER price change
-- Order 1006: Should match version 1 (supplier TechCorp) - BEFORE supplier change

-- ========================================
-- 5. TEST SCENARIO 3: VERY LATE ARRIVALS (30+ DAYS)
-- ========================================
-- Monthly batch file from external system

INSERT INTO raw.order_source (
    order_id, product_id, customer_id, quantity,
    order_date, received_date, source_system, is_late_arriving
) VALUES
-- Order from early January arriving in February
(1007, 101, 507, 1, '2024-01-03 10:00:00', '2024-02-05 09:00:00', 'batch_file', TRUE),

-- Order from mid-January arriving in February
(1008, 103, 508, 2, '2024-01-18 14:00:00', '2024-02-05 09:00:00', 'batch_file', TRUE);

-- Process with fallback strategy
CALL analytics.load_fact_orders_with_fallback();

-- Verify very late arrivals
SELECT
    f.order_id,
    f.product_id,
    p.product_name,
    f.order_date,
    f.received_date,
    f.days_late,
    f.is_late_arriving,
    f.dimension_version_match,
    f.unit_price,
    p.price AS dimension_price,
    p.version_number,
    f.total_amount
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.order_id IN (1007, 1008)
ORDER BY f.order_id;

-- ========================================
-- 6. TEST SCENARIO 4: PRE-HISTORY ORDERS
-- ========================================
-- Orders from before dimension tracking started

INSERT INTO raw.order_source (
    order_id, product_id, customer_id, quantity,
    order_date, received_date, source_system, is_late_arriving
) VALUES
-- Order from December 2023 (before any dimension versions exist)
(1009, 101, 509, 1, '2023-12-15 10:00:00', '2024-02-10 09:00:00', 'migration', TRUE);

-- Process with fallback (should use first_version_fallback)
CALL analytics.load_fact_orders_with_fallback();

-- Verify pre-history order
SELECT
    f.order_id,
    f.product_id,
    p.product_name,
    f.order_date,
    f.received_date,
    f.days_late,
    f.is_late_arriving,
    f.dimension_version_match,  -- Should be 'first_version_fallback'
    f.unit_price,
    p.version_number,
    p.valid_from AS dimension_valid_from
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.order_id = 1009;

-- ========================================
-- 7. TEST SCENARIO 5: MISSING DIMENSION
-- ========================================
-- Order for product not in dimension (error condition)

INSERT INTO raw.order_source (
    order_id, product_id, customer_id, quantity,
    order_date, received_date, source_system, is_late_arriving
) VALUES
(1010, 999, 510, 1, '2024-01-25 10:00:00', '2024-01-25 11:00:00', 'web', FALSE);

-- Process (will have missing dimension)
CALL analytics.load_fact_orders_with_fallback();

-- Verify missing dimension detection
SELECT
    order_id,
    product_id,
    product_key,
    order_date,
    dimension_version_match,  -- Should be 'missing'
    unit_price  -- Will be NULL
FROM analytics.fact_orders
WHERE order_id = 1010;

-- This should trigger an alert in production!

-- ========================================
-- 8. TEST SCENARIO 6: DIMENSION CORRECTION
-- ========================================
-- Correct an order that was matched to wrong dimension

-- First, intentionally create a bad match
INSERT INTO analytics.fact_orders (
    order_id, product_key, product_id, customer_id,
    quantity, unit_price, total_amount,
    order_date, received_date, processed_date,
    is_late_arriving, days_late, dimension_version_match
)
SELECT
    1011,
    p.product_key,  -- Current version (wrong for this date)
    101,
    511,
    1,
    p.price,
    1 * p.price,
    '2024-01-08 10:00:00',  -- Should use version 1, not current
    '2024-02-15 09:00:00',
    CURRENT_TIMESTAMP(),
    TRUE,
    38,
    'current_version_fallback'
FROM analytics.dim_product p
WHERE p.product_id = 101 AND p.is_current = TRUE;

-- Verify bad match
SELECT
    f.order_id,
    f.order_date,
    f.unit_price,
    p.price AS dimension_price,
    p.version_number,
    p.valid_from,
    p.valid_to,
    f.dimension_version_match
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.order_id = 1011;

-- Now correct it
CALL analytics.correct_late_arrival_dimension(1011);

-- Verify correction
SELECT
    f.order_id,
    f.order_date,
    f.unit_price,
    p.price AS dimension_price,
    p.version_number,
    p.valid_from,
    p.valid_to,
    f.dimension_version_match,  -- Should now be 'exact'
    f.original_product_key,
    f.reprocessed_count
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.order_id = 1011;

-- ========================================
-- 9. SUMMARY VALIDATION QUERIES
-- ========================================

-- Match quality summary
SELECT
    dimension_version_match,
    COUNT(*) AS order_count,
    AVG(days_late) AS avg_days_late,
    SUM(total_amount) AS total_revenue
FROM analytics.fact_orders
GROUP BY dimension_version_match
ORDER BY order_count DESC;

-- Late arrival summary
SELECT
    is_late_arriving,
    COUNT(*) AS order_count,
    AVG(days_late) AS avg_days_late,
    MIN(days_late) AS min_days_late,
    MAX(days_late) AS max_days_late
FROM analytics.fact_orders
GROUP BY is_late_arriving;

-- Orders by dimension version
SELECT
    p.product_name,
    p.version_number,
    p.price,
    p.valid_from,
    p.valid_to,
    COUNT(f.order_id) AS orders_at_this_version,
    SUM(f.total_amount) AS revenue_at_this_version
FROM analytics.dim_product p
LEFT JOIN analytics.fact_orders f ON p.product_key = f.product_key
GROUP BY
    p.product_name,
    p.version_number,
    p.price,
    p.valid_from,
    p.valid_to
ORDER BY p.product_name, p.version_number;

-- Data quality check: Any facts with wrong temporal match?
SELECT
    f.order_id,
    f.order_date,
    f.dimension_version_match,
    p.valid_from,
    p.valid_to,
    CASE
        WHEN f.order_date >= p.valid_from AND f.order_date < p.valid_to THEN 'OK'
        ELSE 'ERROR: Temporal mismatch'
    END AS validation
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.order_date < p.valid_from
   OR f.order_date >= p.valid_to
ORDER BY f.order_id;

-- Stream status check
SELECT
    'product_stream' AS stream_name,
    SYSTEM$STREAM_HAS_DATA('raw.product_stream') AS has_data
UNION ALL
SELECT
    'order_stream' AS stream_name,
    SYSTEM$STREAM_HAS_DATA('raw.order_stream') AS has_data;

-- ========================================
-- TEST RESULTS INTERPRETATION
-- ========================================
/*
Expected Outcomes:

1. ON-TIME ORDERS (1001-1003):
   - dimension_version_match = 'exact'
   - days_late = 0 or 1
   - is_late_arriving = FALSE

2. LATE ARRIVALS (1004-1006):
   - dimension_version_match = 'exact'
   - days_late = 5
   - is_late_arriving = TRUE
   - Each matched to correct historical dimension version

3. VERY LATE ARRIVALS (1007-1008):
   - dimension_version_match = 'exact'
   - days_late = 30+
   - Temporal join finds correct version despite delay

4. PRE-HISTORY ORDER (1009):
   - dimension_version_match = 'first_version_fallback'
   - Uses earliest dimension version
   - Acceptable for historical data migration

5. MISSING DIMENSION (1010):
   - dimension_version_match = 'missing'
   - product_key = NULL
   - Requires immediate action

6. CORRECTED ORDER (1011):
   - dimension_version_match = 'exact' (after correction)
   - original_product_key populated
   - reprocessed_count = 1

Key Validation:
- No temporal mismatches in validation query
- 90%+ exact matches for typical late arrivals
- <1% missing dimensions (only test data)
*/
