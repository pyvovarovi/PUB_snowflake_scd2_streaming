-- ========================================
-- SCENARIO: E-commerce Order Analytics
-- ========================================
-- Dimension: Products (SCD Type 2 - prices change over time)
-- Fact: Orders (references current product version at time of order)
-- ========================================

-- ========================================
-- 1. SOURCE TABLES (operational system)
-- ========================================

-- Product source table
CREATE OR REPLACE TABLE raw.product_source (
    product_id INTEGER,
    product_name VARCHAR(100),
    category VARCHAR(50),
    price DECIMAL(10,2),
    supplier VARCHAR(100),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Order source table (fact events)
CREATE OR REPLACE TABLE raw.order_source (
    order_id INTEGER,
    product_id INTEGER,
    customer_id INTEGER,
    quantity INTEGER,
    order_date TIMESTAMP_NTZ,
    order_status VARCHAR(20),
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- Initial product data
INSERT INTO raw.product_source VALUES
(101, 'Gaming Laptop', 'Electronics', 1299.99, 'TechCorp', '2024-01-01 09:00:00'),
(102, 'Wireless Mouse', 'Electronics', 29.99, 'TechCorp', '2024-01-01 09:00:00'),
(103, 'Office Chair', 'Furniture', 249.99, 'FurnitureCo', '2024-01-01 09:00:00'),
(104, 'Standing Desk', 'Furniture', 599.99, 'FurnitureCo', '2024-01-01 09:00:00'),
(105, 'USB-C Cable', 'Electronics', 15.99, 'TechCorp', '2024-01-01 09:00:00');

-- Initial orders
INSERT INTO raw.order_source VALUES
(1001, 101, 5001, 1, '2024-01-15 10:30:00', 'Completed'),
(1002, 102, 5002, 2, '2024-01-16 14:20:00', 'Completed'),
(1003, 103, 5003, 1, '2024-01-17 11:45:00', 'Completed'),
(1004, 104, 5001, 1, '2024-01-18 09:15:00', 'Completed'),
(1005, 105, 5004, 3, '2024-01-19 16:00:00', 'Completed');

-- ========================================
-- 2. SCD TYPE 2 DIMENSION TABLE
-- ========================================
CREATE OR REPLACE TABLE analytics.dim_product (
    product_key INTEGER AUTOINCREMENT,    -- Surrogate key
    product_id INTEGER,                   -- Natural key (business key)
    product_name VARCHAR(100),
    category VARCHAR(50),
    price DECIMAL(10,2),
    supplier VARCHAR(100),

    -- SCD Type 2 metadata
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN,
    version_number INTEGER,

    -- Audit columns
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),

    -- Indexes for performance
    CONSTRAINT pk_product_key PRIMARY KEY (product_key)
);

-- ========================================
-- 3. FACT TABLE
-- ========================================
CREATE OR REPLACE TABLE analytics.fact_orders (
    order_key INTEGER AUTOINCREMENT,
    order_id INTEGER,                     -- Natural key from source
    product_key INTEGER,                  -- FK to dim_product (surrogate key)
    product_id INTEGER,                   -- Business key for validation
    customer_id INTEGER,                  -- Could join to dim_customer

    -- Measures
    quantity INTEGER,
    unit_price DECIMAL(10,2),            -- Price at time of order
    total_amount DECIMAL(10,2),

    -- Degenerate dimensions
    order_status VARCHAR(20),

    -- Date/Time
    order_date TIMESTAMP_NTZ,
    order_date_key INTEGER,              -- Could join to dim_date

    -- Audit
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),

    CONSTRAINT pk_order_key PRIMARY KEY (order_key),
    CONSTRAINT fk_product_key FOREIGN KEY (product_key) REFERENCES analytics.dim_product(product_key)
);

-- ========================================
-- 4. CREATE STREAMS
-- ========================================

-- Stream on products to capture price changes
CREATE OR REPLACE STREAM raw.product_stream
ON TABLE raw.product_source
APPEND_ONLY = FALSE;

-- Stream on orders to capture new transactions
CREATE OR REPLACE STREAM raw.order_stream
ON TABLE raw.order_source
APPEND_ONLY = TRUE;  -- Orders are insert-only
