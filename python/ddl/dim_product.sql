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
