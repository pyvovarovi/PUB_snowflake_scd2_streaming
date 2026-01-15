-- ========================================
-- LATE-ARRIVING FACT LOAD PROCEDURE (MULTI-DIMENSION)
-- ========================================
-- Handles temporal joins for Product, Customer, and Store dimensions
-- Uses three-tier fallback strategy for each dimension
-- ========================================

CREATE OR REPLACE PROCEDURE analytics.load_fact_sales_with_late_arrivals()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
    stream_count INTEGER DEFAULT 0;
    late_arrivals INTEGER DEFAULT 0;
    dimension_misses INTEGER DEFAULT 0;
BEGIN

    -- Check if stream has data
    SELECT COUNT(*) INTO :stream_count FROM raw.sales_stream;

    IF (stream_count = 0) THEN
        RETURN 'No changes detected in stream';
    END IF;

    -- Main insert with multi-dimension temporal lookups
    INSERT INTO analytics.fact_sales (
        sale_id,
        product_key,
        customer_key,
        store_key,
        product_id,
        customer_id,
        store_id,
        quantity,
        unit_price,
        total_amount,
        sale_date,
        received_date,
        processed_date,
        is_late_arriving,
        days_late,
        dimension_version_match_product,
        dimension_version_match_customer,
        dimension_version_match_store
    )
    SELECT
        o.sale_id,

        -- Product dimension (three-tier fallback)
        COALESCE(
            p_exact.product_key,
            p_first.product_key,
            p_current.product_key
        ) AS product_key,

        -- Customer dimension (three-tier fallback)
        COALESCE(
            c_exact.customer_key,
            c_first.customer_key,
            c_current.customer_key
        ) AS customer_key,

        -- Store dimension (three-tier fallback)
        COALESCE(
            s_exact.store_key,
            s_first.store_key,
            s_current.store_key
        ) AS store_key,

        o.product_id,
        o.customer_id,
        o.store_id,
        o.quantity,

        -- Calculate measures using exact dimension prices
        COALESCE(p_exact.price, p_first.price, p_current.price) AS unit_price,
        o.quantity * COALESCE(p_exact.price, p_first.price, p_current.price) AS total_amount,

        o.sale_date,
        o.received_date,
        CURRENT_TIMESTAMP() AS processed_date,
        o.is_late_arriving,
        DATEDIFF(day, o.sale_date, o.received_date) AS days_late,

        -- Version match flags for each dimension
        CASE
            WHEN p_exact.product_key IS NOT NULL THEN 'exact'
            WHEN p_first.product_key IS NOT NULL THEN 'first_version_fallback'
            WHEN p_current.product_key IS NOT NULL THEN 'current_version_fallback'
            ELSE 'missing'
        END AS dimension_version_match_product,

        CASE
            WHEN c_exact.customer_key IS NOT NULL THEN 'exact'
            WHEN c_first.customer_key IS NOT NULL THEN 'first_version_fallback'
            WHEN c_current.customer_key IS NOT NULL THEN 'current_version_fallback'
            ELSE 'missing'
        END AS dimension_version_match_customer,

        CASE
            WHEN s_exact.store_key IS NOT NULL THEN 'exact'
            WHEN s_first.store_key IS NOT NULL THEN 'first_version_fallback'
            WHEN s_current.store_key IS NOT NULL THEN 'current_version_fallback'
            ELSE 'missing'
        END AS dimension_version_match_store

    FROM raw.sales_stream o

    -- ========================================
    -- PRODUCT DIMENSION JOINS (3-tier fallback)
    -- ========================================
    LEFT JOIN analytics.dim_product p_exact
        ON o.product_id = p_exact.product_id
        AND o.sale_date >= p_exact.valid_from
        AND o.sale_date < p_exact.valid_to
    LEFT JOIN (
        SELECT product_id, MIN(valid_from) AS first_valid_from
        FROM analytics.dim_product
        GROUP BY product_id
    ) p_first_dates ON o.product_id = p_first_dates.product_id
    LEFT JOIN analytics.dim_product p_first
        ON o.product_id = p_first.product_id
        AND p_first.valid_from = p_first_dates.first_valid_from
        AND p_exact.product_key IS NULL
    LEFT JOIN analytics.dim_product p_current
        ON o.product_id = p_current.product_id
        AND p_current.is_current = TRUE
        AND p_exact.product_key IS NULL
        AND p_first.product_key IS NULL

    -- ========================================
    -- CUSTOMER DIMENSION JOINS (3-tier fallback)
    -- ========================================
    LEFT JOIN analytics.dim_customer c_exact
        ON o.customer_id = c_exact.customer_id
        AND o.sale_date >= c_exact.valid_from
        AND o.sale_date < c_exact.valid_to
    LEFT JOIN (
        SELECT customer_id, MIN(valid_from) AS first_valid_from
        FROM analytics.dim_customer
        GROUP BY customer_id
    ) c_first_dates ON o.customer_id = c_first_dates.customer_id
    LEFT JOIN analytics.dim_customer c_first
        ON o.customer_id = c_first.customer_id
        AND c_first.valid_from = c_first_dates.first_valid_from
        AND c_exact.customer_key IS NULL
    LEFT JOIN analytics.dim_customer c_current
        ON o.customer_id = c_current.customer_id
        AND c_current.is_current = TRUE
        AND c_exact.customer_key IS NULL
        AND c_first.customer_key IS NULL

    -- ========================================
    -- STORE DIMENSION JOINS (3-tier fallback)
    -- ========================================
    LEFT JOIN analytics.dim_store s_exact
        ON o.store_id = s_exact.store_id
        AND o.sale_date >= s_exact.valid_from
        AND o.sale_date < s_exact.valid_to
    LEFT JOIN (
        SELECT store_id, MIN(valid_from) AS first_valid_from
        FROM analytics.dim_store
        GROUP BY store_id
    ) s_first_dates ON o.store_id = s_first_dates.store_id
    LEFT JOIN analytics.dim_store s_first
        ON o.store_id = s_first.store_id
        AND s_first.valid_from = s_first_dates.first_valid_from
        AND s_exact.store_key IS NULL
    LEFT JOIN analytics.dim_store s_current
        ON o.store_id = s_current.store_id
        AND s_current.is_current = TRUE
        AND s_exact.store_key IS NULL
        AND s_first.store_key IS NULL;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;

    -- Enhanced monitoring for multi-dimension
    SELECT COUNT(*) INTO late_arrivals
    FROM analytics.fact_sales
    WHERE is_late_arriving = TRUE
      AND processed_date >= DATEADD(minute, -5, CURRENT_TIMESTAMP());

    SELECT COUNT(*) INTO dimension_misses
    FROM analytics.fact_sales
    WHERE (dimension_version_match_product = 'missing'
           OR dimension_version_match_customer = 'missing'
           OR dimension_version_match_store = 'missing')
      AND processed_date >= DATEADD(minute, -5, CURRENT_TIMESTAMP());

    RETURN 'Processed: ' || rows_processed ||
           ' | Late arrivals: ' || late_arrivals ||
           ' | Dimension misses: ' || dimension_misses;
END;
$$;
