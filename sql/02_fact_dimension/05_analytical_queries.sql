-- ========================================
-- 11. ANALYTICAL QUERIES
-- ========================================

-- Query 1: All orders with product details (showing price at time of order)
SELECT
    f.order_id,
    f.order_date,
    p.product_name,
    p.category,
    f.quantity,
    f.unit_price,
    f.total_amount,
    p.price AS current_price,
    (p.price - f.unit_price) AS price_difference,
    f.order_status
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
ORDER BY f.order_date;

-- Query 2: Product price history
SELECT
    product_id,
    product_name,
    price,
    supplier,
    valid_from,
    valid_to,
    is_current,
    version_number,
    DATEDIFF(day, valid_from, valid_to) AS days_at_price
FROM analytics.dim_product
WHERE product_id = 101  -- Gaming Laptop
ORDER BY valid_from;

-- Query 3: Revenue by product (all-time)
SELECT
    p.product_name,
    p.category,
    COUNT(DISTINCT f.order_id) AS total_orders,
    SUM(f.quantity) AS total_units_sold,
    SUM(f.total_amount) AS total_revenue,
    AVG(f.unit_price) AS avg_selling_price,
    MIN(p.price) AS lowest_price_ever,
    MAX(p.price) AS highest_price_ever
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
GROUP BY p.product_name, p.category
ORDER BY total_revenue DESC;

-- Query 4: Orders by price version (which product versions sold best?)
SELECT
    p.product_name,
    p.version_number,
    p.price AS version_price,
    p.valid_from,
    p.valid_to,
    COUNT(f.order_id) AS orders_at_this_price,
    SUM(f.quantity) AS units_sold,
    SUM(f.total_amount) AS revenue
FROM analytics.dim_product p
LEFT JOIN analytics.fact_orders f ON p.product_key = f.product_key
GROUP BY
    p.product_name,
    p.version_number,
    p.price,
    p.valid_from,
    p.valid_to
ORDER BY p.product_name, p.version_number;

-- Query 5: Revenue impact of price changes
WITH price_changes AS (
    SELECT
        product_id,
        product_name,
        version_number,
        price,
        LAG(price) OVER (PARTITION BY product_id ORDER BY valid_from) AS previous_price,
        valid_from,
        valid_to
    FROM analytics.dim_product
)
SELECT
    pc.product_name,
    pc.version_number,
    pc.previous_price,
    pc.price AS new_price,
    pc.price - pc.previous_price AS price_change,
    ROUND(((pc.price - pc.previous_price) / pc.previous_price) * 100, 2) AS pct_change,
    COUNT(f.order_id) AS orders_after_change,
    SUM(f.total_amount) AS revenue_after_change
FROM price_changes pc
LEFT JOIN analytics.fact_orders f ON f.product_id = pc.product_id
    AND f.order_date >= pc.valid_from
    AND f.order_date < pc.valid_to
WHERE pc.previous_price IS NOT NULL
GROUP BY
    pc.product_name,
    pc.version_number,
    pc.previous_price,
    pc.price
ORDER BY pc.product_name, pc.version_number;

-- Query 6: Validate fact-dimension joins (should have no orphans)
SELECT
    'Orphaned Facts' AS check_type,
    COUNT(*) AS count
FROM analytics.fact_orders f
LEFT JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE p.product_key IS NULL

UNION ALL

SELECT
    'Facts with wrong version' AS check_type,
    COUNT(*) AS count
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.order_date < p.valid_from
   OR f.order_date >= p.valid_to;
