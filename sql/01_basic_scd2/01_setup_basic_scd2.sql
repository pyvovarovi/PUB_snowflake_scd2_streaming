-- ========================================
-- BASIC SCD TYPE 2 WITH SNOWFLAKE STREAMS
-- Example: Single dimension table with customer data
-- ========================================

-- ========================================
-- 1. SOURCE TABLE (simulates your operational system)
-- ========================================
CREATE OR REPLACE TABLE raw.customer_source (
    customer_id INTEGER,
    customer_name VARCHAR(100),
    email VARCHAR(100),
    city VARCHAR(50),
    status VARCHAR(20),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Insert initial data
INSERT INTO raw.customer_source VALUES
(1, 'John Smith', 'john.smith@email.com', 'Montreal', 'Active', '2024-01-01 10:00:00'),
(2, 'Jane Doe', 'jane.doe@email.com', 'Toronto', 'Active', '2024-01-01 10:00:00'),
(3, 'Bob Wilson', 'bob.wilson@email.com', 'Vancouver', 'Active', '2024-01-01 10:00:00');

-- ========================================
-- 2. SCD TYPE 2 DIMENSION TABLE
-- ========================================
CREATE OR REPLACE TABLE analytics.dim_customer (
    customer_key INTEGER AUTOINCREMENT,  -- Surrogate key
    customer_id INTEGER,                 -- Natural key
    customer_name VARCHAR(100),
    email VARCHAR(100),
    city VARCHAR(50),
    status VARCHAR(20),

    -- SCD Type 2 metadata
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN,

    -- Audit columns
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- ========================================
-- 3. CREATE STREAM ON SOURCE TABLE
-- ========================================
CREATE OR REPLACE STREAM raw.customer_stream
ON TABLE raw.customer_source
APPEND_ONLY = FALSE;  -- Capture inserts, updates, deletes

-- ========================================
-- 4. INITIAL LOAD (first time population)
-- ========================================
INSERT INTO analytics.dim_customer (
    customer_id,
    customer_name,
    email,
    city,
    status,
    valid_from,
    valid_to,
    is_current
)
SELECT
    customer_id,
    customer_name,
    email,
    city,
    status,
    updated_at AS valid_from,
    '9999-12-31'::TIMESTAMP_NTZ AS valid_to,
    TRUE AS is_current
FROM raw.customer_source;

-- Check initial load
SELECT * FROM analytics.dim_customer ORDER BY customer_id, valid_from;
