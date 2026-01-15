-- ========================================
-- 8. SCD TYPE 2 DIMENSION MERGE PROCEDURE
-- ========================================
CREATE OR REPLACE PROCEDURE analytics.load_dim_product_scd2()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
    stream_count INTEGER DEFAULT 0;
BEGIN

    -- Check if stream has data
    SELECT COUNT(*) INTO :stream_count FROM raw.product_stream;

    IF (stream_count = 0) THEN
        RETURN 'No changes detected in product stream';
    END IF;

    -- Step 1: End-date existing current records that have changes
    UPDATE analytics.dim_product dim
    SET
        valid_to = src.updated_at,
        is_current = FALSE,
        updated_at = CURRENT_TIMESTAMP()
    FROM (
        SELECT DISTINCT
            product_id,
            updated_at
        FROM raw.product_stream
        WHERE METADATA$ACTION IN ('INSERT', 'DELETE')
           OR METADATA$ISUPDATE = TRUE
    ) src
    WHERE dim.product_id = src.product_id
      AND dim.is_current = TRUE;

    -- Step 2: Insert new versions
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
        s.product_id,
        s.product_name,
        s.category,
        s.price,
        s.supplier,
        s.updated_at AS valid_from,
        '9999-12-31'::TIMESTAMP_NTZ AS valid_to,
        TRUE AS is_current,
        COALESCE(d.max_version, 0) + 1 AS version_number
    FROM raw.product_stream s
    LEFT JOIN (
        SELECT product_id, MAX(version_number) AS max_version
        FROM analytics.dim_product
        GROUP BY product_id
    ) d ON s.product_id = d.product_id
    WHERE METADATA$ACTION = 'INSERT'
       OR METADATA$ISUPDATE = TRUE;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;

    RETURN 'SCD Type 2 product load completed. Rows processed: ' || rows_processed;
END;
$$;

-- ========================================
-- 10. FACT TABLE LOAD PROCEDURE
-- ========================================
CREATE OR REPLACE PROCEDURE analytics.load_fact_orders()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
    stream_count INTEGER DEFAULT 0;
BEGIN

    -- Check if stream has data
    SELECT COUNT(*) INTO :stream_count FROM raw.order_stream;

    IF (stream_count = 0) THEN
        RETURN 'No new orders detected in stream';
    END IF;

    -- Insert new orders with proper dimension lookup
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
    FROM raw.order_stream o
    INNER JOIN analytics.dim_product p
        ON o.product_id = p.product_id
        -- Critical: Join to version valid at time of order
        AND o.order_date >= p.valid_from
        AND o.order_date < p.valid_to;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;

    RETURN 'Fact orders load completed. Rows processed: ' || rows_processed;
END;
$$;
