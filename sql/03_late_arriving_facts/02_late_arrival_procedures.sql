-- ========================================
-- 8. ADVANCED FACT LOAD PROCEDURE (HANDLES LATE ARRIVALS)
-- ========================================
CREATE OR REPLACE PROCEDURE analytics.load_fact_orders_with_late_arrivals()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
    late_arrivals INTEGER DEFAULT 0;
    dimension_misses INTEGER DEFAULT 0;
BEGIN

    -- Main insert with temporal dimension lookup
    INSERT INTO analytics.fact_orders (
        order_id,
        product_key,
        product_id,
        customer_id,
        quantity,
        unit_price,
        total_amount,
        order_date,
        received_date,
        processed_date,
        is_late_arriving,
        days_late,
        dimension_version_match
    )
    SELECT
        o.order_id,
        p.product_key,
        o.product_id,
        o.customer_id,
        o.quantity,
        p.price AS unit_price,
        o.quantity * p.price AS total_amount,
        o.order_date,
        o.received_date,
        CURRENT_TIMESTAMP() AS processed_date,
        o.is_late_arriving,
        DATEDIFF(day, o.order_date, o.received_date) AS days_late,
        CASE
            WHEN p.product_key IS NULL THEN 'missing'
            WHEN o.order_date >= p.valid_from AND o.order_date < p.valid_to THEN 'exact'
            ELSE 'interpolated'
        END AS dimension_version_match
    FROM raw.order_stream o
    LEFT JOIN analytics.dim_product p
        ON o.product_id = p.product_id
        -- CRITICAL: Temporal join based on order_date (not received_date)
        AND o.order_date >= p.valid_from
        AND o.order_date < p.valid_to;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;

    -- Count late arrivals
    SELECT COUNT(*) INTO late_arrivals
    FROM analytics.fact_orders
    WHERE is_late_arriving = TRUE
      AND processed_date >= DATEADD(minute, -5, CURRENT_TIMESTAMP());

    -- Count dimension misses (needs attention)
    SELECT COUNT(*) INTO dimension_misses
    FROM analytics.fact_orders
    WHERE dimension_version_match = 'missing'
      AND processed_date >= DATEADD(minute, -5, CURRENT_TIMESTAMP());

    RETURN 'Processed: ' || rows_processed ||
           ' | Late arrivals: ' || late_arrivals ||
           ' | Dimension misses: ' || dimension_misses;
END;
$$;

-- ========================================
-- 11. MISSING DIMENSION FALLBACK STRATEGY
-- ========================================

CREATE OR REPLACE PROCEDURE analytics.load_fact_orders_with_fallback()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
BEGIN

    INSERT INTO analytics.fact_orders (
        order_id, product_key, product_id, customer_id,
        quantity, unit_price, total_amount,
        order_date, received_date, processed_date,
        is_late_arriving, days_late, dimension_version_match
    )
    SELECT
        o.order_id,
        COALESCE(
            p_exact.product_key,      -- Strategy 1: Exact temporal match
            p_first.product_key,      -- Strategy 2: First known version
            p_current.product_key     -- Strategy 3: Current version (last resort)
        ) AS product_key,
        o.product_id,
        o.customer_id,
        o.quantity,
        COALESCE(
            p_exact.price,
            p_first.price,
            p_current.price
        ) AS unit_price,
        o.quantity * COALESCE(p_exact.price, p_first.price, p_current.price) AS total_amount,
        o.order_date,
        o.received_date,
        CURRENT_TIMESTAMP(),
        o.is_late_arriving,
        DATEDIFF(day, o.order_date, o.received_date),
        CASE
            WHEN p_exact.product_key IS NOT NULL THEN 'exact'
            WHEN p_first.product_key IS NOT NULL THEN 'first_version_fallback'
            WHEN p_current.product_key IS NOT NULL THEN 'current_version_fallback'
            ELSE 'missing'
        END AS dimension_version_match
    FROM raw.order_stream o

    -- Strategy 1: Exact temporal match
    LEFT JOIN analytics.dim_product p_exact
        ON o.product_id = p_exact.product_id
        AND o.order_date >= p_exact.valid_from
        AND o.order_date < p_exact.valid_to

    -- Strategy 2: First known version (for orders before dimension tracking)
    LEFT JOIN (
        SELECT product_id, MIN(valid_from) AS first_valid_from
        FROM analytics.dim_product
        GROUP BY product_id
    ) first_dates ON o.product_id = first_dates.product_id
    LEFT JOIN analytics.dim_product p_first
        ON o.product_id = p_first.product_id
        AND p_first.valid_from = first_dates.first_valid_from
        AND p_exact.product_key IS NULL  -- Only if exact match failed

    -- Strategy 3: Current version (last resort)
    LEFT JOIN analytics.dim_product p_current
        ON o.product_id = p_current.product_id
        AND p_current.is_current = TRUE
        AND p_exact.product_key IS NULL
        AND p_first.product_key IS NULL;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;
    RETURN 'Processed with fallback: ' || rows_processed || ' rows';
END;
$$;

-- ========================================
-- 12. LATE-ARRIVAL CORRECTION PROCEDURE
-- ========================================

-- What if we need to reprocess a fact with corrected dimension?
CREATE OR REPLACE PROCEDURE analytics.correct_late_arrival_dimension(
    p_order_id INTEGER
)
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    current_product_key INTEGER;
    correct_product_key INTEGER;
    result_msg VARCHAR;
BEGIN

    -- Get current product_key
    SELECT product_key INTO current_product_key
    FROM analytics.fact_orders
    WHERE order_id = p_order_id;

    -- Find correct product_key based on order_date
    SELECT p.product_key INTO correct_product_key
    FROM analytics.fact_orders f
    JOIN analytics.dim_product p
        ON f.product_id = p.product_id
        AND f.order_date >= p.valid_from
        AND f.order_date < p.valid_to
    WHERE f.order_id = p_order_id;

    IF (correct_product_key IS NULL) THEN
        RETURN 'No valid dimension version found for order ' || p_order_id;
    END IF;

    IF (current_product_key = correct_product_key) THEN
        RETURN 'Order ' || p_order_id || ' already has correct dimension';
    END IF;

    -- Update with correct dimension
    UPDATE analytics.fact_orders
    SET
        original_product_key = current_product_key,
        product_key = correct_product_key,
        unit_price = (SELECT price FROM analytics.dim_product WHERE product_key = correct_product_key),
        total_amount = quantity * (SELECT price FROM analytics.dim_product WHERE product_key = correct_product_key),
        dimension_version_match = 'exact',
        reprocessed_count = reprocessed_count + 1,
        updated_at = CURRENT_TIMESTAMP()
    WHERE order_id = p_order_id;

    RETURN 'Corrected order ' || p_order_id ||
           ' from product_key ' || current_product_key ||
           ' to ' || correct_product_key;
END;
$$;
