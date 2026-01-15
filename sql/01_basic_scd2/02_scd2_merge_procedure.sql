-- ========================================
-- 7. SCD TYPE 2 MERGE PROCEDURE
-- ========================================
CREATE OR REPLACE PROCEDURE analytics.load_dim_customer_scd2()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
    stream_count INTEGER DEFAULT 0;
BEGIN

    -- Check if stream has data
    SELECT COUNT(*) INTO :stream_count FROM raw.customer_stream;

    IF (stream_count = 0) THEN
        RETURN 'No changes detected in stream';
    END IF;

    -- Step 1: End-date existing current records that have changes
    UPDATE analytics.dim_customer dim
    SET
        valid_to = src.updated_at,
        is_current = FALSE,
        updated_at = CURRENT_TIMESTAMP()
    FROM (
        SELECT DISTINCT
            customer_id,
            updated_at
        FROM raw.customer_stream
        WHERE METADATA$ACTION IN ('INSERT', 'DELETE')
           OR METADATA$ISUPDATE = TRUE
    ) src
    WHERE dim.customer_id = src.customer_id
      AND dim.is_current = TRUE;

    -- Step 2: Insert new versions for updates and inserts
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
    FROM raw.customer_stream
    WHERE METADATA$ACTION = 'INSERT'
       OR METADATA$ISUPDATE = TRUE;

    -- Step 3: Handle deletes (end-date without inserting new version)
    -- Already handled in Step 1 for DELETE actions

    GET DIAGNOSTICS rows_processed = ROW_COUNT;

    RETURN 'SCD Type 2 load completed. Rows processed: ' || rows_processed;
END;
$$;
