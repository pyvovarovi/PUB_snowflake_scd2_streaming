-- ========================================
-- LATE-ARRIVING FACTS WITH SCD2 STREAMS
-- ========================================
-- Scenario: E-commerce orders that arrive days/weeks after they occurred
-- Challenge: Match facts to the correct dimension version based on transaction time
-- ========================================

-- ========================================
-- 1. SOURCE TABLES
-- ========================================

-- Product source (dimension changes over time)
CREATE OR REPLACE TABLE raw.product_source (
    product_id INTEGER,
    product_name VARCHAR(100),
    category VARCHAR(50),
    price DECIMAL(10,2),
    supplier VARCHAR(100),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Order source with late-arriving capability
CREATE OR REPLACE TABLE raw.order_source (
    order_id INTEGER,
    product_id INTEGER,
    customer_id INTEGER,
    quantity INTEGER,
    order_date TIMESTAMP_NTZ,          -- When order actually occurred
    received_date TIMESTAMP_NTZ,       -- When system received the order
    source_system VARCHAR(50),
    is_late_arriving BOOLEAN,
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- ========================================
-- 2. DIMENSION TABLE (SCD Type 2)
-- ========================================
CREATE OR REPLACE TABLE analytics.dim_product (
    product_key INTEGER AUTOINCREMENT,
    product_id INTEGER,
    product_name VARCHAR(100),
    category VARCHAR(50),
    price DECIMAL(10,2),
    supplier VARCHAR(100),

    -- SCD Type 2 metadata
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN,
    version_number INTEGER,

    -- Audit
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),

    CONSTRAINT pk_product_key PRIMARY KEY (product_key)
);

-- Create index for temporal lookups (critical for late-arriving facts)
CREATE INDEX idx_product_temporal
ON analytics.dim_product(product_id, valid_from, valid_to);

-- ========================================
-- 3. FACT TABLE WITH LATE-ARRIVAL TRACKING
-- ========================================
CREATE OR REPLACE TABLE analytics.fact_orders (
    order_key INTEGER AUTOINCREMENT,
    order_id INTEGER,
    product_key INTEGER,
    product_id INTEGER,
    customer_id INTEGER,

    -- Measures
    quantity INTEGER,
    unit_price DECIMAL(10,2),
    total_amount DECIMAL(10,2),

    -- Temporal tracking
    order_date TIMESTAMP_NTZ,          -- Business date (when order occurred)
    received_date TIMESTAMP_NTZ,       -- System date (when we got the data)
    processed_date TIMESTAMP_NTZ,      -- When we processed it

    -- Late arrival metadata
    is_late_arriving BOOLEAN,
    days_late INTEGER,
    original_product_key INTEGER,      -- If reprocessed, track original key
    reprocessed_count INTEGER DEFAULT 0,

    -- Data quality flags
    dimension_version_match VARCHAR(20), -- 'exact', 'interpolated', 'missing'

    -- Audit
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),

    CONSTRAINT pk_order_key PRIMARY KEY (order_key),
    CONSTRAINT fk_product_key FOREIGN KEY (product_key)
        REFERENCES analytics.dim_product(product_key)
);

-- ========================================
-- 4. INITIAL DATA SETUP
-- ========================================

-- Product history over several months
INSERT INTO raw.product_source VALUES
(101, 'Gaming Laptop', 'Electronics', 1299.99, 'TechCorp', '2024-01-01 09:00:00'),
(102, 'Wireless Mouse', 'Electronics', 29.99, 'TechCorp', '2024-01-01 09:00:00'),
(103, 'USB-C Hub', 'Electronics', 49.99, 'TechCorp', '2024-01-01 09:00:00');

-- ========================================
-- 5. CREATE STREAMS
-- ========================================

CREATE OR REPLACE STREAM raw.product_stream
ON TABLE raw.product_source
APPEND_ONLY = FALSE;

CREATE OR REPLACE STREAM raw.order_stream
ON TABLE raw.order_source
APPEND_ONLY = TRUE;
