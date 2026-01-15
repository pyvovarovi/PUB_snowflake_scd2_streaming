-- ========================================
-- TASK ORCHESTRATION FOR MULTI-DIMENSION PIPELINE
-- ========================================

-- ========================================
-- DIMENSION LOAD TASKS (Run in parallel)
-- ========================================

-- Product dimension task
CREATE OR REPLACE TASK analytics.task_load_dim_product
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.product_stream')
AS
    CALL analytics.load_dim_product_scd2();

-- Customer dimension task
CREATE OR REPLACE TASK analytics.task_load_dim_customer
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.customer_stream')
AS
    CALL analytics.load_dim_customer_scd2();

-- Store dimension task
CREATE OR REPLACE TASK analytics.task_load_dim_store
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.store_stream')
AS
    CALL analytics.load_dim_store_scd2();

-- ========================================
-- FACT LOAD TASK (Run after all dimensions)
-- ========================================

-- Fact sales task - waits for dimensions to complete
CREATE OR REPLACE TASK analytics.task_load_fact_sales
    WAREHOUSE = COMPUTE_WH
    AFTER analytics.task_load_dim_product,
          analytics.task_load_dim_customer,
          analytics.task_load_dim_store
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.sales_stream')
AS
    CALL analytics.load_fact_sales_with_late_arrivals();

-- ========================================
-- ENABLE TASKS
-- ========================================

-- Enable in reverse dependency order (fact first, then dimensions)
-- Uncomment to enable:

-- ALTER TASK analytics.task_load_fact_sales RESUME;
-- ALTER TASK analytics.task_load_dim_product RESUME;
-- ALTER TASK analytics.task_load_dim_customer RESUME;
-- ALTER TASK analytics.task_load_dim_store RESUME;

-- ========================================
-- TASK MONITORING
-- ========================================

-- View task status
SHOW TASKS IN SCHEMA analytics;

-- View task history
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
ORDER BY scheduled_time DESC;

-- Task dependency graph
SELECT
    name AS task_name,
    state,
    schedule,
    warehouse,
    predecessors,
    SYSTEM$TASK_DEPENDENTS_ENABLE(name) AS enable_dependents_command
FROM TABLE(INFORMATION_SCHEMA.TASK_DEPENDENTS(
    TASK_NAME => 'ANALYTICS.TASK_LOAD_DIM_PRODUCT',
    RECURSIVE => TRUE
));

-- ========================================
-- ALTERNATIVE: SINGLE ROOT TASK APPROACH
-- ========================================

-- Create a root orchestrator task that calls all procedures
CREATE OR REPLACE TASK analytics.task_orchestrate_multi_dim_pipeline
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '15 MINUTE'
AS
BEGIN
    -- Check if any stream has data
    LET has_data BOOLEAN := (
        SELECT
            SYSTEM$STREAM_HAS_DATA('raw.product_stream') OR
            SYSTEM$STREAM_HAS_DATA('raw.customer_stream') OR
            SYSTEM$STREAM_HAS_DATA('raw.store_stream') OR
            SYSTEM$STREAM_HAS_DATA('raw.sales_stream')
    );

    IF (has_data) THEN
        -- Load dimensions in parallel (Snowflake will parallelize)
        CALL analytics.load_dim_product_scd2();
        CALL analytics.load_dim_customer_scd2();
        CALL analytics.load_dim_store_scd2();

        -- Load fact after dimensions
        CALL analytics.load_fact_sales_with_late_arrivals();
    END IF;
END;

-- Enable the orchestrator
-- ALTER TASK analytics.task_orchestrate_multi_dim_pipeline RESUME;

-- ========================================
-- TASK ERROR HANDLING
-- ========================================

-- Create error notification procedure
CREATE OR REPLACE PROCEDURE analytics.notify_task_failure(
    task_name VARCHAR,
    error_message VARCHAR
)
RETURNS VARCHAR
LANGUAGE SQL
AS
$$
BEGIN
    -- Log error to table
    INSERT INTO analytics.task_error_log (
        task_name,
        error_message,
        error_timestamp
    )
    VALUES (
        :task_name,
        :error_message,
        CURRENT_TIMESTAMP()
    );

    -- In production, you could also:
    -- - Send email notification
    -- - Post to Slack webhook
    -- - Trigger incident management system

    RETURN 'Error logged for task: ' || :task_name;
END;
$$;

-- Create error log table
CREATE TABLE IF NOT EXISTS analytics.task_error_log (
    log_id INTEGER AUTOINCREMENT,
    task_name VARCHAR(200),
    error_message VARCHAR(16777216),
    error_timestamp TIMESTAMP_NTZ,
    resolved BOOLEAN DEFAULT FALSE,
    resolved_at TIMESTAMP_NTZ,
    notes VARCHAR(16777216)
);
