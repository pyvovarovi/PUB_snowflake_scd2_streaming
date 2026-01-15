-- ========================================
-- TASK ORCHESTRATION FOR CUSTOMER DIMENSION
-- ========================================

-- ========================================
-- AUTOMATED TASK SETUP
-- ========================================

-- Create task to automatically load customer dimension changes
CREATE OR REPLACE TASK analytics.task_load_dim_customer
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'  -- Run every 10 minutes
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.customer_stream')  -- Only run if there are changes
AS
    CALL analytics.load_dim_customer_scd2();

-- ========================================
-- ENABLE TASK
-- ========================================

-- Uncomment to enable the task (requires EXECUTE TASK privilege):
-- ALTER TASK analytics.task_load_dim_customer RESUME;

-- ========================================
-- TASK MONITORING
-- ========================================

-- View task status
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
  AND name = 'TASK_LOAD_DIM_CUSTOMER'
ORDER BY scheduled_time DESC;

-- Check if stream has data (manual check)
SELECT SYSTEM$STREAM_HAS_DATA('raw.customer_stream') AS has_data;

-- View stream contents without consuming
SELECT * FROM raw.customer_stream LIMIT 10;

-- ========================================
-- TASK MANAGEMENT COMMANDS
-- ========================================

-- Pause task (stops automatic execution)
-- ALTER TASK analytics.task_load_dim_customer SUSPEND;

-- Resume task (starts automatic execution)
-- ALTER TASK analytics.task_load_dim_customer RESUME;

-- Modify task schedule
-- ALTER TASK analytics.task_load_dim_customer SET SCHEDULE = '5 MINUTE';

-- Modify task warehouse
-- ALTER TASK analytics.task_load_dim_customer SET WAREHOUSE = XSMALL_WH;

-- Execute task manually (for testing)
-- EXECUTE TASK analytics.task_load_dim_customer;

-- Drop task
-- DROP TASK IF EXISTS analytics.task_load_dim_customer;

-- ========================================
-- ALTERNATIVE: CRON-BASED SCHEDULE
-- ========================================

-- Example: Run every day at 2 AM
/*
CREATE OR REPLACE TASK analytics.task_load_dim_customer_daily
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = 'USING CRON 0 2 * * * America/Toronto'  -- 2 AM Eastern Time
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.customer_stream')
AS
    CALL analytics.load_dim_customer_scd2();
*/

-- ========================================
-- ERROR HANDLING
-- ========================================

-- Create error log table for task failures
CREATE TABLE IF NOT EXISTS analytics.task_error_log (
    log_id INTEGER AUTOINCREMENT,
    task_name VARCHAR(200),
    error_message VARCHAR(16777216),
    error_timestamp TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    resolved BOOLEAN DEFAULT FALSE,
    resolved_at TIMESTAMP_NTZ,
    notes VARCHAR(16777216)
);

-- Query recent errors
SELECT
    task_name,
    error_message,
    error_timestamp,
    resolved
FROM analytics.task_error_log
WHERE error_timestamp >= DATEADD(day, -7, CURRENT_TIMESTAMP())
ORDER BY error_timestamp DESC;

-- ========================================
-- BEST PRACTICES
-- ========================================

-- 1. Always use WHEN clause to avoid empty stream processing
-- 2. Right-size your warehouse (XSMALL often sufficient for dimension loads)
-- 3. Monitor task execution duration to optimize warehouse size
-- 4. Set up alerts for task failures in production
-- 5. Test with EXECUTE TASK before enabling scheduled runs
-- 6. Document schedule and warehouse choices in comments
