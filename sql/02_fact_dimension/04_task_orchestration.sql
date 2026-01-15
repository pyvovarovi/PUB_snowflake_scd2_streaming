-- ========================================
-- 12. ORCHESTRATION EXAMPLE (Task/DAG pattern)
-- ========================================

-- Create tasks for automated pipeline
CREATE OR REPLACE TASK analytics.task_load_dim_product
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.product_stream')
AS
    CALL analytics.load_dim_product_scd2();

CREATE OR REPLACE TASK analytics.task_load_fact_orders
    WAREHOUSE = COMPUTE_WH
    AFTER analytics.task_load_dim_product  -- Run after dimension load
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.order_stream')
AS
    CALL analytics.load_fact_orders();

-- Enable tasks (requires EXECUTE TASK privilege)
-- ALTER TASK analytics.task_load_fact_orders RESUME;
-- ALTER TASK analytics.task_load_dim_product RESUME;
