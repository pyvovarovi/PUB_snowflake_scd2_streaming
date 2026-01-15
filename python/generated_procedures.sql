-- ======================================================================
-- GENERATED SCD2 FACT LOAD PROCEDURES
-- Generated: generate_scd2_fact_loader.py
-- Fact: analytics.fact_orders
-- Dimension: analytics.dim_product
-- ======================================================================

-- ========================================
-- BASIC FACT LOAD PROCEDURE
-- Generated for: analytics.fact_orders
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
    SELECT COUNT(*) INTO :stream_count
    FROM analytics.orders_stream;

    IF (stream_count = 0) THEN
        RETURN 'No changes detected in stream';
    END IF;

    -- Insert new facts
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
        original_product_key,
        reprocessed_count,
        dimension_version_match,
        order_status
    )
    SELECT
        o.order_id,
        p.product_key AS product_key,
        o.product_id,
        o.customer_id,
        o.quantity,
        o.unit_price,
        o.total_amount,
        o.order_date,
        o.received_date,
        o.processed_date,
        o.is_late_arriving,
        o.days_late,
        o.original_product_key,
        o.reprocessed_count,
        o.dimension_version_match,
        o.order_status
    FROM analytics.orders_stream o
    INNER JOIN analytics.dim_product p
        ON o.product_id = p.product_id
        AND p.is_current = TRUE;  -- Use current dimension version only

    GET DIAGNOSTICS rows_processed = ROW_COUNT;

    RETURN 'Fact load completed. Rows processed: ' || rows_processed;
END;
$$;


-- ========================================
-- LATE-ARRIVING FACT LOAD PROCEDURE
-- Generated for: analytics.fact_orders
-- Dimension: analytics.dim_product
-- Fallback Strategy: three_tier
-- ========================================
CREATE OR REPLACE PROCEDURE analytics.load_fact_orders_with_late_arrivals()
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
    SELECT COUNT(*) INTO :stream_count
    FROM analytics.orders_stream;

    IF (stream_count = 0) THEN
        RETURN 'No changes detected in stream';
    END IF;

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
        original_product_key,
        reprocessed_count,
        dimension_version_match,
        order_status
    )
    SELECT
        o.order_id,
        COALESCE(
            p_exact.product_key,
            p_first.product_key,
            p_current.product_key
        ) AS product_key,
        o.product_id,
        o.customer_id,
        o.quantity,
        o.unit_price,
        o.total_amount,
        o.order_date,
        o.received_date,
        CURRENT_TIMESTAMP() AS processed_date,
        o.is_late_arriving,
        DATEDIFF(day, o.order_date, o.received_date) AS days_late,
        o.original_product_key,
        o.reprocessed_count,
        CASE
            WHEN p_exact.product_key IS NOT NULL THEN 'exact'
            WHEN p_first.product_key IS NOT NULL THEN 'first_version_fallback'
            WHEN p_current.product_key IS NOT NULL THEN 'current_version_fallback'
            ELSE 'missing'
        END AS dimension_version_match,
        o.order_status
    FROM analytics.orders_stream o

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
        AND p_exact.product_key IS NULL

    -- Strategy 3: Current version (last resort)
    LEFT JOIN analytics.dim_product p_current
        ON o.product_id = p_current.product_id
        AND p_current.is_current = TRUE
        AND p_exact.product_key IS NULL
        AND p_first.product_key IS NULL;

    GET DIAGNOSTICS rows_processed = ROW_COUNT;

    -- Count late arrivals
    SELECT COUNT(*) INTO late_arrivals
    FROM analytics.fact_orders
    WHERE is_late_arriving = TRUE
      AND processed_date >= DATEADD(minute, -5, CURRENT_TIMESTAMP());

    -- Count dimension misses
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
-- LATE-ARRIVAL CORRECTION PROCEDURE
-- Corrects facts that were loaded with wrong dimension version
-- ========================================
CREATE OR REPLACE PROCEDURE analytics.correct_late_arrival_dimension_fact_orders(
    p_fact_id INTEGER
)
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    current_dim_key INTEGER;
    correct_dim_key INTEGER;
    fact_pk_col VARCHAR := 'order_key';
BEGIN

    -- Get current dimension key
    EXECUTE IMMEDIATE
        'SELECT product_key FROM analytics.fact_orders WHERE ' || fact_pk_col || ' = ?'
        INTO current_dim_key
        USING (p_fact_id);

    -- Find correct dimension key based on business date
    SELECT p.product_key INTO correct_dim_key
    FROM analytics.fact_orders f
    JOIN analytics.dim_product p
        ON f.product_id = p.product_id
        AND f.order_date >= p.valid_from
        AND f.order_date < p.valid_to
    WHERE f.' || fact_pk_col || ' = p_fact_id;

    IF (correct_dim_key IS NULL) THEN
        RETURN 'No valid dimension version found for fact ' || p_fact_id;
    END IF;

    IF (current_dim_key = correct_dim_key) THEN
        RETURN 'Fact ' || p_fact_id || ' already has correct dimension';
    END IF;

    -- Update with correct dimension
    EXECUTE IMMEDIATE
        'UPDATE analytics.fact_orders
         SET original_product_key = ?,
             product_key = ?,
             dimension_version_match = ''exact'',
             reprocessed_count = reprocessed_count + 1,
             updated_at = CURRENT_TIMESTAMP()
         WHERE ' || fact_pk_col || ' = ?'
        USING (current_dim_key, correct_dim_key, p_fact_id);

    RETURN 'Corrected fact ' || p_fact_id ||
           ' from dimension_key ' || current_dim_key ||
           ' to ' || correct_dim_key;
END;
$$;


-- ========================================
-- MONITORING & DATA QUALITY QUERIES
-- For: analytics.fact_orders
-- ========================================

-- Late arrival statistics
SELECT
    DATE_TRUNC('day', received_date) AS received_day,
    COUNT(*) AS total_orders,
    SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
    AVG(days_late) AS avg_days_late,
    MAX(days_late) AS max_days_late,
    SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) AS exact_matches,
    SUM(CASE WHEN dimension_version_match LIKE '%fallback%' THEN 1 ELSE 0 END) AS fallback_matches,
    SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) AS missing_dimensions
FROM analytics.fact_orders
GROUP BY DATE_TRUNC('day', received_date)
ORDER BY received_day DESC;

-- Dimension version distribution
SELECT
    dimension_version_match,
    COUNT(*) AS fact_count,
    AVG(days_late) AS avg_days_late,
    MIN(order_date) AS earliest_order,
    MAX(order_date) AS latest_order
FROM analytics.fact_orders
WHERE is_late_arriving = TRUE
GROUP BY dimension_version_match
ORDER BY fact_count DESC;

-- Alert on anomalies
WITH metrics AS (
    SELECT
        COUNT(*) AS total_recent,
        SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
        SUM(CASE WHEN days_late > 30 THEN 1 ELSE 0 END) AS very_late,
        SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) AS missing_dims
    FROM analytics.fact_orders
    WHERE processed_date >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
)
SELECT
    CASE
        WHEN late_arrivals::FLOAT / NULLIF(total_recent, 0) > 0.10
            THEN 'ALERT: >10% late arrivals'
        WHEN very_late > 0
            THEN 'WARNING: Orders >30 days late'
        WHEN missing_dims > 0
            THEN 'ERROR: Missing dimension references'
        ELSE 'OK'
    END AS status,
    total_recent,
    late_arrivals,
    very_late,
    missing_dims,
    ROUND(late_arrivals::FLOAT / NULLIF(total_recent, 0) * 100, 2) AS late_pct
FROM metrics;
