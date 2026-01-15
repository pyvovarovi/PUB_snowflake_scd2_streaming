-- ========================================
-- MULTI-DIMENSION FACT TABLE EXAMPLE
-- ========================================
-- Scenario: Retail Sales with Product, Customer, and Store dimensions
-- All three dimensions use SCD Type 2 to track historical changes
-- ========================================

-- ========================================
-- 1. SOURCE TABLES
-- ========================================

-- Product source
CREATE OR REPLACE TABLE raw.product_source (
    product_id INTEGER,
    product_name VARCHAR(100),
    category VARCHAR(50),
    price DECIMAL(10,2),
    supplier VARCHAR(100),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Customer source
CREATE OR REPLACE TABLE raw.customer_source (
    customer_id INTEGER,
    customer_name VARCHAR(100),
    email VARCHAR(100),
    city VARCHAR(50),
    loyalty_tier VARCHAR(20),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Store source
CREATE OR REPLACE TABLE raw.store_source (
    store_id INTEGER,
    store_name VARCHAR(100),
    city VARCHAR(50),
    region VARCHAR(50),
    manager_name VARCHAR(100),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Sales source (fact events)
CREATE OR REPLACE TABLE raw.sales_source (
    sale_id INTEGER,
    product_id INTEGER,
    customer_id INTEGER,
    store_id INTEGER,
    quantity INTEGER,
    sale_date TIMESTAMP_NTZ,
    received_date TIMESTAMP_NTZ,
    source_system VARCHAR(50),
    is_late_arriving BOOLEAN,
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- ========================================
-- 2. DIMENSION TABLES (SCD Type 2)
-- ========================================

-- Product dimension
CREATE OR REPLACE TABLE analytics.dim_product (
    product_key INTEGER AUTOINCREMENT,
    product_id INTEGER,
    product_name VARCHAR(100),
    category VARCHAR(50),
    price DECIMAL(10,2),
    supplier VARCHAR(100),
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN,
    version_number INTEGER,
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    CONSTRAINT pk_product_key PRIMARY KEY (product_key)
);

-- Customer dimension
CREATE OR REPLACE TABLE analytics.dim_customer (
    customer_key INTEGER AUTOINCREMENT,
    customer_id INTEGER,
    customer_name VARCHAR(100),
    email VARCHAR(100),
    city VARCHAR(50),
    loyalty_tier VARCHAR(20),
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN,
    version_number INTEGER,
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    CONSTRAINT pk_customer_key PRIMARY KEY (customer_key)
);

-- Store dimension
CREATE OR REPLACE TABLE analytics.dim_store (
    store_key INTEGER AUTOINCREMENT,
    store_id INTEGER,
    store_name VARCHAR(100),
    city VARCHAR(50),
    region VARCHAR(50),
    manager_name VARCHAR(100),
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN,
    version_number INTEGER,
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    CONSTRAINT pk_store_key PRIMARY KEY (store_key)
);

-- ========================================
-- 3. FACT TABLE WITH MULTI-DIMENSION TRACKING
-- ========================================
CREATE OR REPLACE TABLE analytics.fact_sales (
    sale_key INTEGER AUTOINCREMENT,
    sale_id INTEGER,

    -- Foreign keys to dimensions (surrogate keys)
    product_key INTEGER,
    customer_key INTEGER,
    store_key INTEGER,

    -- Business keys (for validation)
    product_id INTEGER,
    customer_id INTEGER,
    store_id INTEGER,

    -- Measures
    quantity INTEGER,
    unit_price DECIMAL(10,2),
    total_amount DECIMAL(10,2),

    -- Temporal tracking
    sale_date TIMESTAMP_NTZ,
    received_date TIMESTAMP_NTZ,
    processed_date TIMESTAMP_NTZ,

    -- Late arrival metadata
    is_late_arriving BOOLEAN,
    days_late INTEGER,

    -- Dimension match quality (one per dimension)
    dimension_version_match_product VARCHAR(20),
    dimension_version_match_customer VARCHAR(20),
    dimension_version_match_store VARCHAR(20),

    -- Audit
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),

    CONSTRAINT pk_sale_key PRIMARY KEY (sale_key),
    CONSTRAINT fk_product_key FOREIGN KEY (product_key) REFERENCES analytics.dim_product(product_key),
    CONSTRAINT fk_customer_key FOREIGN KEY (customer_key) REFERENCES analytics.dim_customer(customer_key),
    CONSTRAINT fk_store_key FOREIGN KEY (store_key) REFERENCES analytics.dim_store(store_key)
);

-- ========================================
-- 4. CREATE STREAMS
-- ========================================

-- Product stream
CREATE OR REPLACE STREAM raw.product_stream
ON TABLE raw.product_source
APPEND_ONLY = FALSE;

-- Customer stream
CREATE OR REPLACE STREAM raw.customer_stream
ON TABLE raw.customer_source
APPEND_ONLY = FALSE;

-- Store stream
CREATE OR REPLACE STREAM raw.store_stream
ON TABLE raw.store_source
APPEND_ONLY = FALSE;

-- Sales stream (fact events)
CREATE OR REPLACE STREAM raw.sales_stream
ON TABLE raw.sales_source
APPEND_ONLY = TRUE;

-- ========================================
-- 5. INITIAL DATA LOAD
-- ========================================

-- Load products
INSERT INTO raw.product_source VALUES
(101, 'Gaming Laptop', 'Electronics', 1299.99, 'TechCorp', '2024-01-01 09:00:00'),
(102, 'Wireless Mouse', 'Electronics', 29.99, 'TechCorp', '2024-01-01 09:00:00'),
(103, 'Office Chair', 'Furniture', 249.99, 'FurnitureCo', '2024-01-01 09:00:00'),
(104, 'Standing Desk', 'Furniture', 599.99, 'FurnitureCo', '2024-01-01 09:00:00');

-- Load customers
INSERT INTO raw.customer_source VALUES
(5001, 'John Smith', 'john@email.com', 'Montreal', 'Gold', '2024-01-01 09:00:00'),
(5002, 'Jane Doe', 'jane@email.com', 'Toronto', 'Silver', '2024-01-01 09:00:00'),
(5003, 'Bob Wilson', 'bob@email.com', 'Vancouver', 'Bronze', '2024-01-01 09:00:00'),
(5004, 'Alice Brown', 'alice@email.com', 'Calgary', 'Silver', '2024-01-01 09:00:00');

-- Load stores
INSERT INTO raw.store_source VALUES
(201, 'Downtown Montreal', 'Montreal', 'Quebec', 'Marie Dubois', '2024-01-01 09:00:00'),
(202, 'Toronto Center', 'Toronto', 'Ontario', 'David Chen', '2024-01-01 09:00:00'),
(203, 'Vancouver West', 'Vancouver', 'BC', 'Sarah Johnson', '2024-01-01 09:00:00');

-- Load initial sales
INSERT INTO raw.sales_source VALUES
(1001, 101, 5001, 201, 1, '2024-01-15 10:30:00', '2024-01-15 10:31:00', 'POS', FALSE),
(1002, 102, 5002, 202, 2, '2024-01-16 14:20:00', '2024-01-16 14:21:00', 'POS', FALSE),
(1003, 103, 5003, 203, 1, '2024-01-17 11:45:00', '2024-01-17 11:46:00', 'POS', FALSE),
(1004, 104, 5001, 201, 1, '2024-01-18 09:15:00', '2024-01-18 09:16:00', 'POS', FALSE);

-- Initial dimension loads
INSERT INTO analytics.dim_product (product_id, product_name, category, price, supplier, valid_from, valid_to, is_current, version_number)
SELECT product_id, product_name, category, price, supplier, updated_at, '9999-12-31'::TIMESTAMP_NTZ, TRUE, 1
FROM raw.product_source;

INSERT INTO analytics.dim_customer (customer_id, customer_name, email, city, loyalty_tier, valid_from, valid_to, is_current, version_number)
SELECT customer_id, customer_name, email, city, loyalty_tier, updated_at, '9999-12-31'::TIMESTAMP_NTZ, TRUE, 1
FROM raw.customer_source;

INSERT INTO analytics.dim_store (store_id, store_name, city, region, manager_name, valid_from, valid_to, is_current, version_number)
SELECT store_id, store_name, city, region, manager_name, updated_at, '9999-12-31'::TIMESTAMP_NTZ, TRUE, 1
FROM raw.store_source;

-- Verify dimension loads
SELECT 'Products' AS dimension, COUNT(*) AS count FROM analytics.dim_product
UNION ALL
SELECT 'Customers', COUNT(*) FROM analytics.dim_customer
UNION ALL
SELECT 'Stores', COUNT(*) FROM analytics.dim_store;
