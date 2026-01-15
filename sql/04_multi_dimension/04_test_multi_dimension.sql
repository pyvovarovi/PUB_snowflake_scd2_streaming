-- ========================================
-- TEST MULTI-DIMENSION SCENARIO
-- ========================================

-- ========================================
-- 1. SIMULATE DIMENSION CHANGES
-- ========================================

-- Product price changes
UPDATE raw.product_source
SET price = 1399.99, updated_at = '2024-02-01 08:00:00'
WHERE product_id = 101;

UPDATE raw.product_source
SET price = 19.99, updated_at = '2024-02-15 10:00:00'
WHERE product_id = 102;

-- Customer loyalty tier changes
UPDATE raw.customer_source
SET loyalty_tier = 'Platinum', updated_at = '2024-02-10 09:00:00'
WHERE customer_id = 5001;

UPDATE raw.customer_source
SET city = 'Ottawa', loyalty_tier = 'Gold', updated_at = '2024-02-20 11:00:00'
WHERE customer_id = 5002;

-- Store manager changes
UPDATE raw.store_source
SET manager_name = 'Pierre Tremblay', updated_at = '2024-02-05 14:00:00'
WHERE store_id = 201;

-- Execute dimension loads
CALL analytics.load_dim_product_scd2();
CALL analytics.load_dim_customer_scd2();
CALL analytics.load_dim_store_scd2();

-- Verify dimension versions
SELECT 'Product Versions' AS dimension_type, product_id, product_name, price, valid_from, valid_to, is_current, version_number
FROM analytics.dim_product
ORDER BY product_id, version_number

UNION ALL

SELECT 'Customer Versions', customer_id, customer_name, loyalty_tier, valid_from, valid_to, is_current, version_number
FROM analytics.dim_customer
ORDER BY customer_id, version_number

UNION ALL

SELECT 'Store Versions', store_id, store_name, manager_name, valid_from, valid_to, is_current, version_number
FROM analytics.dim_store
ORDER BY store_id, version_number;

-- ========================================
-- 2. ADD SALES WITH LATE ARRIVALS
-- ========================================

-- On-time sales (after dimension changes)
INSERT INTO raw.sales_source VALUES
(1005, 101, 5001, 201, 1, '2024-02-12 10:00:00', '2024-02-12 10:01:00', 'POS', FALSE),
(1006, 102, 5002, 202, 3, '2024-02-22 14:00:00', '2024-02-22 14:01:00', 'POS', FALSE);

-- LATE-ARRIVING sales (received today but occurred in the past)
-- This sale from January should match version 1 of all dimensions
INSERT INTO raw.sales_source VALUES
(1007, 101, 5001, 201, 2, '2024-01-20 13:00:00', CURRENT_TIMESTAMP(), 'Partner API', TRUE);

-- This sale from February should match:
-- - Product v2 (new price)
-- - Customer v2 (upgraded to Platinum)
-- - Store v2 (new manager)
INSERT INTO raw.sales_source VALUES
(1008, 101, 5001, 201, 1, '2024-02-18 15:00:00', CURRENT_TIMESTAMP(), 'Partner API', TRUE);

-- Execute fact load
CALL analytics.load_fact_sales_with_late_arrivals();

-- ========================================
-- 3. VERIFY RESULTS
-- ========================================

-- View all sales with dimension match quality
SELECT
    f.sale_id,
    f.sale_date,
    f.received_date,
    f.days_late,
    f.is_late_arriving,

    -- Product info
    p.product_name,
    p.price AS product_price,
    p.version_number AS product_version,
    f.dimension_version_match_product,

    -- Customer info
    c.customer_name,
    c.loyalty_tier,
    c.version_number AS customer_version,
    f.dimension_version_match_customer,

    -- Store info
    s.store_name,
    s.manager_name,
    s.version_number AS store_version,
    f.dimension_version_match_store,

    -- Measures
    f.quantity,
    f.unit_price,
    f.total_amount
FROM analytics.fact_sales f
JOIN analytics.dim_product p ON f.product_key = p.product_key
JOIN analytics.dim_customer c ON f.customer_key = c.customer_key
JOIN analytics.dim_store s ON f.store_key = s.store_key
ORDER BY f.sale_date;

-- Late arrival analysis
SELECT
    f.sale_id,
    f.sale_date,
    f.received_date,
    f.days_late,

    -- Show which dimensions matched perfectly
    CASE WHEN f.dimension_version_match_product = 'exact' THEN '✓' ELSE '✗' END AS product_exact,
    CASE WHEN f.dimension_version_match_customer = 'exact' THEN '✓' ELSE '✗' END AS customer_exact,
    CASE WHEN f.dimension_version_match_store = 'exact' THEN '✓' ELSE '✗' END AS store_exact,

    -- Historical prices vs current
    f.unit_price AS price_at_sale_time,
    p_current.price AS current_price,
    (p_current.price - f.unit_price) AS price_difference
FROM analytics.fact_sales f
JOIN analytics.dim_product p_hist ON f.product_key = p_hist.product_key
JOIN analytics.dim_product p_current ON f.product_id = p_current.product_id AND p_current.is_current = TRUE
WHERE f.is_late_arriving = TRUE
ORDER BY f.days_late DESC;

-- ========================================
-- 4. DATA QUALITY CHECKS
-- ========================================

-- Check for any missing dimension references
SELECT
    'Missing Product' AS issue,
    COUNT(*) AS count
FROM analytics.fact_sales
WHERE dimension_version_match_product = 'missing'

UNION ALL

SELECT
    'Missing Customer',
    COUNT(*)
FROM analytics.fact_sales
WHERE dimension_version_match_customer = 'missing'

UNION ALL

SELECT
    'Missing Store',
    COUNT(*)
FROM analytics.fact_sales
WHERE dimension_version_match_store = 'missing';

-- Dimension match quality summary
SELECT
    dimension_version_match_product AS product_match,
    dimension_version_match_customer AS customer_match,
    dimension_version_match_store AS store_match,
    COUNT(*) AS sales_count,
    SUM(total_amount) AS total_revenue
FROM analytics.fact_sales
GROUP BY
    dimension_version_match_product,
    dimension_version_match_customer,
    dimension_version_match_store
ORDER BY sales_count DESC;
