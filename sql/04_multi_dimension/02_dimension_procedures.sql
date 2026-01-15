-- ========================================
-- SCD2 DIMENSION LOAD PROCEDURES
-- ========================================

-- Product dimension procedure
CREATE OR REPLACE PROCEDURE analytics.load_dim_product_scd2()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
BEGIN
    -- End-date current records
    UPDATE analytics.dim_product dim
    SET valid_to = src.updated_at, is_current = FALSE, updated_at = CURRENT_TIMESTAMP()
    FROM (
        SELECT DISTINCT product_id, updated_at
        FROM raw.product_stream
        WHERE METADATA$ACTION IN ('INSERT', 'DELETE') OR METADATA$ISUPDATE = TRUE
    ) src
    WHERE dim.product_id = src.product_id AND dim.is_current = TRUE;

    -- Insert new versions
    INSERT INTO analytics.dim_product (product_id, product_name, category, price, supplier, valid_from, valid_to, is_current, version_number)
    SELECT
        s.product_id, s.product_name, s.category, s.price, s.supplier,
        s.updated_at, '9999-12-31'::TIMESTAMP_NTZ, TRUE,
        COALESCE(d.max_version, 0) + 1
    FROM raw.product_stream s
    LEFT JOIN (SELECT product_id, MAX(version_number) AS max_version FROM analytics.dim_product GROUP BY product_id) d
        ON s.product_id = d.product_id
    WHERE METADATA$ACTION = 'INSERT' OR METADATA$ISUPDATE = TRUE;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;
    RETURN 'Product dimension loaded: ' || rows_processed || ' rows';
END;
$$;

-- Customer dimension procedure
CREATE OR REPLACE PROCEDURE analytics.load_dim_customer_scd2()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
BEGIN
    -- End-date current records
    UPDATE analytics.dim_customer dim
    SET valid_to = src.updated_at, is_current = FALSE, updated_at = CURRENT_TIMESTAMP()
    FROM (
        SELECT DISTINCT customer_id, updated_at
        FROM raw.customer_stream
        WHERE METADATA$ACTION IN ('INSERT', 'DELETE') OR METADATA$ISUPDATE = TRUE
    ) src
    WHERE dim.customer_id = src.customer_id AND dim.is_current = TRUE;

    -- Insert new versions
    INSERT INTO analytics.dim_customer (customer_id, customer_name, email, city, loyalty_tier, valid_from, valid_to, is_current, version_number)
    SELECT
        s.customer_id, s.customer_name, s.email, s.city, s.loyalty_tier,
        s.updated_at, '9999-12-31'::TIMESTAMP_NTZ, TRUE,
        COALESCE(d.max_version, 0) + 1
    FROM raw.customer_stream s
    LEFT JOIN (SELECT customer_id, MAX(version_number) AS max_version FROM analytics.dim_customer GROUP BY customer_id) d
        ON s.customer_id = d.customer_id
    WHERE METADATA$ACTION = 'INSERT' OR METADATA$ISUPDATE = TRUE;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;
    RETURN 'Customer dimension loaded: ' || rows_processed || ' rows';
END;
$$;

-- Store dimension procedure
CREATE OR REPLACE PROCEDURE analytics.load_dim_store_scd2()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
BEGIN
    -- End-date current records
    UPDATE analytics.dim_store dim
    SET valid_to = src.updated_at, is_current = FALSE, updated_at = CURRENT_TIMESTAMP()
    FROM (
        SELECT DISTINCT store_id, updated_at
        FROM raw.store_stream
        WHERE METADATA$ACTION IN ('INSERT', 'DELETE') OR METADATA$ISUPDATE = TRUE
    ) src
    WHERE dim.store_id = src.store_id AND dim.is_current = TRUE;

    -- Insert new versions
    INSERT INTO analytics.dim_store (store_id, store_name, city, region, manager_name, valid_from, valid_to, is_current, version_number)
    SELECT
        s.store_id, s.store_name, s.city, s.region, s.manager_name,
        s.updated_at, '9999-12-31'::TIMESTAMP_NTZ, TRUE,
        COALESCE(d.max_version, 0) + 1
    FROM raw.store_stream s
    LEFT JOIN (SELECT store_id, MAX(version_number) AS max_version FROM analytics.dim_store GROUP BY store_id) d
        ON s.store_id = d.store_id
    WHERE METADATA$ACTION = 'INSERT' OR METADATA$ISUPDATE = TRUE;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;
    RETURN 'Store dimension loaded: ' || rows_processed || ' rows';
END;
$$;
