-- ========================================
-- TASK ORCHESTRATION FOR LATE-ARRIVING FACTS PIPELINE
-- ========================================

-- ========================================
-- DIMENSION LOAD TASK (Run first)
-- ========================================

-- Product dimension task
CREATE OR REPLACE TASK analytics.task_load_dim_product
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.product_stream')
AS
    CALL analytics.load_dim_product_scd2();

-- ========================================
-- FACT LOAD TASK (Run after dimension)
-- ========================================

-- Basic fact load (simple temporal join)
CREATE OR REPLACE TASK analytics.task_load_fact_orders_basic
    WAREHOUSE = COMPUTE_WH
    AFTER analytics.task_load_dim_product  -- Wait for dimension to complete
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.order_stream')
AS
    CALL analytics.load_fact_orders_with_late_arrivals();

-- Alternative: Advanced fact load with fallback strategy
CREATE OR REPLACE TASK analytics.task_load_fact_orders_fallback
    WAREHOUSE = COMPUTE_WH
    AFTER analytics.task_load_dim_product
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.order_stream')
AS
    CALL analytics.load_fact_orders_with_fallback();

-- ========================================
-- ENABLE TASKS
-- ========================================

-- Enable in reverse dependency order (fact first, then dimension)
-- Choose ONE fact load task (basic or fallback)

-- Option 1: Use basic temporal join (recommended for most cases)
-- ALTER TASK analytics.task_load_fact_orders_basic RESUME;
-- ALTER TASK analytics.task_load_dim_product RESUME;

-- Option 2: Use fallback strategy (recommended for complex scenarios)
-- ALTER TASK analytics.task_load_fact_orders_fallback RESUME;
-- ALTER TASK analytics.task_load_dim_product RESUME;

-- ========================================
-- TASK MONITORING
-- ========================================

-- View all tasks in schema
SHOW TASKS IN SCHEMA analytics;

-- View task history (last 7 days)
SELECT
    name,
    state,
    scheduled_time,
    query_start_time,
    completed_time,
    DATEDIFF(second, query_start_time, completed_time) AS duration_seconds,
    error_code,
    error_message
FROM TABLE(INFORMATION_SCHEMA.TASK_HISTORY(
    SCHEDULED_TIME_RANGE_START => DATEADD(day, -7, CURRENT_TIMESTAMP()),
    RESULT_LIMIT => 100
))
WHERE database_name = CURRENT_DATABASE()
  AND schema_name = 'ANALYTICS'
  AND name LIKE 'TASK_LOAD_%'
ORDER BY scheduled_time DESC;

-- Task dependency graph
SELECT
    name AS task_name,
    state,
    schedule,
    warehouse,
    predecessors,
    condition AS when_condition
FROM TABLE(INFORMATION_SCHEMA.TASK_DEPENDENTS(
    TASK_NAME => 'ANALYTICS.TASK_LOAD_DIM_PRODUCT',
    RECURSIVE => TRUE
));

-- ========================================
-- TASK EXECUTION STATISTICS
-- ========================================

-- Average execution time by task
SELECT
    name AS task_name,
    COUNT(*) AS total_runs,
    AVG(DATEDIFF(second, query_start_time, completed_time)) AS avg_duration_seconds,
    MIN(DATEDIFF(second, query_start_time, completed_time)) AS min_duration_seconds,
    MAX(DATEDIFF(second, query_start_time, completed_time)) AS max_duration_seconds,
    SUM(CASE WHEN state = 'SUCCEEDED' THEN 1 ELSE 0 END) AS successful_runs,
    SUM(CASE WHEN state = 'FAILED' THEN 1 ELSE 0 END) AS failed_runs
FROM TABLE(INFORMATION_SCHEMA.TASK_HISTORY(
    SCHEDULED_TIME_RANGE_START => DATEADD(day, -30, CURRENT_TIMESTAMP())
))
WHERE database_name = CURRENT_DATABASE()
  AND schema_name = 'ANALYTICS'
  AND name LIKE 'TASK_LOAD_%'
GROUP BY name
ORDER BY name;

-- Recent task failures
SELECT
    name,
    scheduled_time,
    error_code,
    error_message,
    query_text
FROM TABLE(INFORMATION_SCHEMA.TASK_HISTORY(
    SCHEDULED_TIME_RANGE_START => DATEADD(day, -7, CURRENT_TIMESTAMP())
))
WHERE database_name = CURRENT_DATABASE()
  AND schema_name = 'ANALYTICS'
  AND state = 'FAILED'
ORDER BY scheduled_time DESC;

-- ========================================
-- STREAM MONITORING
-- ========================================

-- Check if streams have data (before task execution)
SELECT
    'product_stream' AS stream_name,
    SYSTEM$STREAM_HAS_DATA('raw.product_stream') AS has_data,
    (SELECT COUNT(*) FROM raw.product_stream) AS pending_changes
UNION ALL
SELECT
    'order_stream' AS stream_name,
    SYSTEM$STREAM_HAS_DATA('raw.order_stream') AS has_data,
    (SELECT COUNT(*) FROM raw.order_stream) AS pending_changes;

-- View stream metadata (including staleness)
SELECT
    table_schema,
    table_name AS stream_name,
    type,
    stale,
    mode,
    stale_after
FROM information_schema.streams
WHERE table_schema = 'RAW'
ORDER BY table_name;

-- Stream staleness alert (should be monitored in production)
SELECT
    table_name AS stream_name,
    stale,
    stale_after,
    CASE
        WHEN stale = 'true' THEN 'CRITICAL: Stream is stale and must be recreated'
        WHEN DATEDIFF(hour, stale_after, CURRENT_TIMESTAMP()) < 24 THEN 'WARNING: Stream will become stale soon'
        ELSE 'OK'
    END AS alert_status
FROM information_schema.streams
WHERE table_schema = 'RAW'
  AND (stale = 'true' OR DATEDIFF(hour, stale_after, CURRENT_TIMESTAMP()) < 24);

-- ========================================
-- TASK MANAGEMENT COMMANDS
-- ========================================

-- Suspend all tasks
-- ALTER TASK analytics.task_load_fact_orders_basic SUSPEND;
-- ALTER TASK analytics.task_load_fact_orders_fallback SUSPEND;
-- ALTER TASK analytics.task_load_dim_product SUSPEND;

-- Resume all tasks (enable dimension first, then fact)
-- ALTER TASK analytics.task_load_dim_product RESUME;
-- ALTER TASK analytics.task_load_fact_orders_basic RESUME;

-- Modify task schedule
-- ALTER TASK analytics.task_load_dim_product SET SCHEDULE = '5 MINUTE';

-- Modify task warehouse (downsize to XSMALL for cost savings)
-- ALTER TASK analytics.task_load_dim_product SET WAREHOUSE = XSMALL_WH;
-- ALTER TASK analytics.task_load_fact_orders_basic SET WAREHOUSE = XSMALL_WH;

-- Execute task manually (for testing)
-- EXECUTE TASK analytics.task_load_dim_product;
-- EXECUTE TASK analytics.task_load_fact_orders_basic;

-- ========================================
-- ERROR HANDLING AND ALERTING
-- ========================================

-- Create error log table
CREATE TABLE IF NOT EXISTS analytics.task_error_log (
    log_id INTEGER AUTOINCREMENT,
    task_name VARCHAR(200),
    error_timestamp TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    error_code INTEGER,
    error_message VARCHAR(16777216),
    query_text VARCHAR(16777216),
    resolved BOOLEAN DEFAULT FALSE,
    resolved_at TIMESTAMP_NTZ,
    resolution_notes VARCHAR(16777216)
);

-- Procedure to log task errors
CREATE OR REPLACE PROCEDURE analytics.log_task_error(
    p_task_name VARCHAR,
    p_error_code INTEGER,
    p_error_message VARCHAR,
    p_query_text VARCHAR
)
RETURNS VARCHAR
LANGUAGE SQL
AS
$$
BEGIN
    INSERT INTO analytics.task_error_log (
        task_name,
        error_code,
        error_message,
        query_text
    ) VALUES (
        :p_task_name,
        :p_error_code,
        :p_error_message,
        :p_query_text
    );

    -- In production, add notification logic here:
    -- - Send email to operations team
    -- - Post to Slack webhook
    -- - Create incident ticket

    RETURN 'Error logged for task: ' || :p_task_name;
END;
$$;

-- Query recent errors
SELECT
    task_name,
    error_timestamp,
    error_code,
    error_message,
    resolved,
    resolution_notes
FROM analytics.task_error_log
WHERE error_timestamp >= DATEADD(day, -7, CURRENT_TIMESTAMP())
  AND resolved = FALSE
ORDER BY error_timestamp DESC;

-- Mark error as resolved
/*
UPDATE analytics.task_error_log
SET
    resolved = TRUE,
    resolved_at = CURRENT_TIMESTAMP(),
    resolution_notes = 'Recreated stream and reprocessed data'
WHERE log_id = <error_id>;
*/

-- ========================================
-- DATA QUALITY MONITORING TASK
-- ========================================

-- Create monitoring task to check for dimension misses
CREATE OR REPLACE TASK analytics.task_monitor_dimension_misses
    WAREHOUSE = XSMALL_WH
    SCHEDULE = '1 HOUR'
AS
DECLARE
    missing_count INTEGER;
    fallback_count INTEGER;
    alert_threshold INTEGER DEFAULT 10;
BEGIN
    -- Count missing dimensions in last hour
    SELECT COUNT(*) INTO missing_count
    FROM analytics.fact_orders
    WHERE dimension_version_match = 'missing'
      AND processed_date >= DATEADD(hour, -1, CURRENT_TIMESTAMP());

    -- Count fallback matches in last hour
    SELECT COUNT(*) INTO fallback_count
    FROM analytics.fact_orders
    WHERE dimension_version_match LIKE '%fallback%'
      AND processed_date >= DATEADD(hour, -1, CURRENT_TIMESTAMP());

    -- Alert if thresholds exceeded
    IF (missing_count > alert_threshold) THEN
        CALL analytics.log_task_error(
            'task_monitor_dimension_misses',
            0,
            'High number of missing dimensions: ' || missing_count,
            'Dimension match quality degraded'
        );
    END IF;

    IF (fallback_count > (alert_threshold * 5)) THEN
        CALL analytics.log_task_error(
            'task_monitor_dimension_misses',
            0,
            'High number of fallback matches: ' || fallback_count,
            'Consider reviewing dimension load frequency'
        );
    END IF;
END;

-- Enable monitoring task
-- ALTER TASK analytics.task_monitor_dimension_misses RESUME;

-- ========================================
-- ALTERNATIVE: SINGLE ROOT TASK APPROACH
-- ========================================

-- For simpler orchestration, use a single task that calls procedures sequentially
CREATE OR REPLACE TASK analytics.task_orchestrate_late_arrival_pipeline
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '15 MINUTE'
AS
BEGIN
    DECLARE
        has_product_data BOOLEAN;
        has_order_data BOOLEAN;
    BEGIN
        -- Check stream status
        has_product_data := SYSTEM$STREAM_HAS_DATA('raw.product_stream');
        has_order_data := SYSTEM$STREAM_HAS_DATA('raw.order_stream');

        -- Load dimension if needed
        IF (has_product_data) THEN
            CALL analytics.load_dim_product_scd2();
        END IF;

        -- Load facts if needed (dimension loads first due to IF ordering)
        IF (has_order_data) THEN
            CALL analytics.load_fact_orders_with_fallback();
        END IF;
    END;
END;

-- Enable the orchestrator
-- ALTER TASK analytics.task_orchestrate_late_arrival_pipeline RESUME;

-- ========================================
-- BEST PRACTICES FOR LATE-ARRIVAL PIPELINES
-- ========================================

/*
1. TASK ORDERING:
   - Always load dimensions before facts
   - Use AFTER clause for explicit dependencies
   - Test with EXECUTE TASK before enabling schedule

2. WAREHOUSE SIZING:
   - Use XSMALL for dimension loads (typically fast)
   - Use XSMALL or SMALL for fact loads with streams
   - Monitor execution times and adjust accordingly

3. SCHEDULE FREQUENCY:
   - Match schedule to data arrival patterns
   - 5-15 minutes for near-real-time
   - 1-6 hours for batch processing
   - Use WHEN clause to avoid empty stream processing

4. MONITORING:
   - Track dimension match quality (exact vs fallback vs missing)
   - Alert on stream staleness (critical!)
   - Monitor late arrival metrics (days_late distribution)
   - Track task execution times for performance tuning

5. ERROR HANDLING:
   - Log all task failures with context
   - Set up notifications for critical errors
   - Create runbooks for common issues (stale streams, dimension misses)
   - Test recovery procedures regularly

6. COST OPTIMIZATION:
   - Use WHEN clause to skip empty stream processing
   - Right-size warehouses (XSMALL often sufficient)
   - Batch processing (longer intervals) for low-volume data
   - Monitor credit consumption trends

7. DATA QUALITY:
   - Target 95%+ exact dimension matches
   - Alert on >5% fallback matches
   - Immediate action on any missing dimensions
   - Regular validation of temporal join accuracy
*/
