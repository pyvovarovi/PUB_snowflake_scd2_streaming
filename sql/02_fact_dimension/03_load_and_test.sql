-- ========================================
-- 5. INITIAL DIMENSION LOAD
-- ========================================
INSERT INTO analytics.dim_product (
    product_id,
    product_name,
    category,
    price,
    supplier,
    valid_from,
    valid_to,
    is_current,
    version_number
)
SELECT
    product_id,
    product_name,
    category,
    price,
    supplier,
    updated_at AS valid_from,
    '9999-12-31'::TIMESTAMP_NTZ AS valid_to,
    TRUE AS is_current,
    1 AS version_number
FROM raw.product_source;

-- Verify dimension load
SELECT * FROM analytics.dim_product ORDER BY product_id;

-- ========================================
-- 6. INITIAL FACT LOAD
-- ========================================
INSERT INTO analytics.fact_orders (
    order_id,
    product_key,
    product_id,
    customer_id,
    quantity,
    unit_price,
    total_amount,
    order_status,
    order_date,
    order_date_key
)
SELECT
    o.order_id,
    p.product_key,
    o.product_id,
    o.customer_id,
    o.quantity,
    p.price AS unit_price,
    o.quantity * p.price AS total_amount,
    o.order_status,
    o.order_date,
    TO_NUMBER(TO_CHAR(o.order_date, 'YYYYMMDD')) AS order_date_key
FROM raw.order_source o
INNER JOIN analytics.dim_product p
    ON o.product_id = p.product_id
    AND p.is_current = TRUE;  -- Use current product version

-- Verify fact load
SELECT
    f.order_id,
    p.product_name,
    f.quantity,
    f.unit_price,
    f.total_amount,
    f.order_date
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
ORDER BY f.order_date;

-- ========================================
-- 7. SIMULATE PRODUCT CHANGES (Price updates)
-- ========================================

-- Price increase for Gaming Laptop
UPDATE raw.product_source
SET price = 1399.99,
    updated_at = '2024-02-01 08:00:00'
WHERE product_id = 101;

-- Price decrease for Wireless Mouse (sale)
UPDATE raw.product_source
SET price = 19.99,
    updated_at = '2024-02-15 10:00:00'
WHERE product_id = 102;

-- Supplier change and price update for Office Chair
UPDATE raw.product_source
SET supplier = 'OfficePro',
    price = 279.99,
    updated_at = '2024-03-01 09:00:00'
WHERE product_id = 103;

-- New product
INSERT INTO raw.product_source VALUES
(106, 'Mechanical Keyboard', 'Electronics', 89.99, 'TechCorp', '2024-03-15 11:00:00');

-- Check stream
SELECT
    product_id,
    product_name,
    price,
    supplier,
    updated_at,
    METADATA$ACTION,
    METADATA$ISUPDATE
FROM raw.product_stream
ORDER BY product_id;

-- Execute dimension load
CALL analytics.load_dim_product_scd2();

-- Verify dimension changes
SELECT
    product_key,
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
-- 9. ADD MORE ORDERS (after price changes)
-- ========================================
INSERT INTO raw.order_source VALUES
(1006, 101, 5005, 1, '2024-02-10 13:30:00', 'Completed'),  -- New price: $1399.99
(1007, 102, 5006, 3, '2024-02-20 10:15:00', 'Completed'),  -- Sale price: $19.99
(1008, 103, 5007, 2, '2024-03-05 15:45:00', 'Completed'),  -- New supplier & price
(1009, 106, 5008, 1, '2024-03-20 11:20:00', 'Completed'),  -- New product
(1010, 101, 5009, 2, '2024-03-25 14:00:00', 'Processing'); -- Latest price

-- Check order stream
SELECT * FROM raw.order_stream;

-- Execute fact load
CALL analytics.load_fact_orders();
