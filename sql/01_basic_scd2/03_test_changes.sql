-- ========================================
-- 5. SIMULATE CHANGES IN SOURCE
-- ========================================

-- Update: Customer moves cities
UPDATE raw.customer_source
SET city = 'Ottawa',
    updated_at = '2024-06-15 14:30:00'
WHERE customer_id = 1;

-- Update: Customer changes email
UPDATE raw.customer_source
SET email = 'jane.newemail@email.com',
    updated_at = '2024-07-20 09:15:00'
WHERE customer_id = 2;

-- Insert: New customer
INSERT INTO raw.customer_source VALUES
(4, 'Alice Brown', 'alice.brown@email.com', 'Calgary', 'Active', '2024-08-01 11:00:00');

-- Update: Customer becomes inactive
UPDATE raw.customer_source
SET status = 'Inactive',
    updated_at = '2024-09-10 16:45:00'
WHERE customer_id = 3;

-- ========================================
-- 6. VIEW STREAM CONTENTS
-- ========================================
SELECT
    customer_id,
    customer_name,
    city,
    email,
    status,
    METADATA$ACTION,
    METADATA$ISUPDATE,
    METADATA$ROW_ID
FROM raw.customer_stream
ORDER BY customer_id, METADATA$ACTION;

-- ========================================
-- 8. EXECUTE THE MERGE
-- ========================================
CALL analytics.load_dim_customer_scd2();

-- ========================================
-- 9. VERIFY RESULTS
-- ========================================

-- View all history
SELECT
    customer_key,
    customer_id,
    customer_name,
    email,
    city,
    status,
    valid_from,
    valid_to,
    is_current
FROM analytics.dim_customer
ORDER BY customer_id, valid_from;

-- View current records only
SELECT
    customer_key,
    customer_id,
    customer_name,
    email,
    city,
    status,
    valid_from
FROM analytics.dim_customer
WHERE is_current = TRUE
ORDER BY customer_id;

-- View history for specific customer
SELECT
    customer_key,
    customer_name,
    city,
    email,
    status,
    valid_from,
    valid_to,
    is_current,
    DATEDIFF(day, valid_from, valid_to) AS days_valid
FROM analytics.dim_customer
WHERE customer_id = 1
ORDER BY valid_from;

-- ========================================
-- 10. CHECK STREAM STATUS
-- ========================================
SELECT
    *
FROM raw.customer_stream;  -- Should be empty after successful merge

SHOW STREAMS LIKE 'customer_stream' IN SCHEMA raw;
