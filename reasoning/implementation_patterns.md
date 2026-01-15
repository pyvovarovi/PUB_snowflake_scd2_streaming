# SCD Type 2 Implementation Patterns with Snowflake Streams

**Document Purpose**: Practical design patterns, anti-patterns, and architectural guidance for implementing SCD Type 2 with Snowflake Streams.

**Date**: January 2026

---

## Table of Contents

1. [Core Design Patterns](#core-design-patterns)
2. [Anti-Patterns to Avoid](#anti-patterns-to-avoid)
3. [Architectural Decisions](#architectural-decisions)
4. [Error Handling Strategies](#error-handling-strategies)
5. [Testing Approaches](#testing-approaches)
6. [Production Checklist](#production-checklist)

---

## Core Design Patterns

### Pattern 1: Surrogate Key Separation

**Problem:** Natural keys change, making joins unstable.

**Solution:** Always separate surrogate keys from business keys.

```sql
CREATE TABLE dim_product (
    product_key INTEGER AUTOINCREMENT,  -- Surrogate key (never changes)
    product_id INTEGER,                 -- Business key (can change)
    product_name VARCHAR(100),
    -- ... attributes ...
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN
);
```

**Why It Matters:**
- Fact tables reference `product_key` (stable)
- Even if `product_id` changes, historical facts remain valid
- Allows tracking of business key changes over time

**Fact Table Design:**
```sql
CREATE TABLE fact_orders (
    order_key INTEGER AUTOINCREMENT,
    product_key INTEGER,        -- FK to surrogate key
    product_id INTEGER,         -- Business key for validation
    -- Store both for data quality checks
);
```

### Pattern 2: Version Number Tracking

**Problem:** Hard to identify "which version" of a dimension.

**Solution:** Add explicit version number column.

```sql
CREATE TABLE dim_customer (
    customer_key INTEGER AUTOINCREMENT,
    customer_id INTEGER,
    customer_name VARCHAR(100),
    email VARCHAR(100),
    version_number INTEGER,  -- 1, 2, 3, ...
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN
);
```

**Benefits:**
- Easy to identify dimension evolution
- Simple queries: "Show me version 3 of all customers"
- Clear audit trail
- Helpful for debugging temporal issues

**Implementation:**
```sql
-- In SCD2 merge procedure
INSERT INTO dim_customer (...)
SELECT
    ...,
    COALESCE(d.max_version, 0) + 1 AS version_number
FROM customer_stream s
LEFT JOIN (
    SELECT customer_id, MAX(version_number) AS max_version
    FROM dim_customer
    GROUP BY customer_id
) d ON s.customer_id = d.customer_id;
```

### Pattern 3: Audit Timestamp Tracking

**Problem:** Need to know when records were inserted/updated.

**Solution:** Add audit columns separate from business timestamps.

```sql
CREATE TABLE dim_product (
    -- Business columns
    product_id INTEGER,
    price DECIMAL(10,2),

    -- SCD2 temporal columns (business time)
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN,

    -- Audit columns (system time)
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    updated_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);
```

**Use Cases:**
- Track when dimension was loaded (not when it became valid)
- Debug pipeline issues
- Measure data freshness
- Audit compliance (who/when loaded data)

### Pattern 4: Task Orchestration Hierarchy

**Problem:** Facts depend on dimensions being up-to-date.

**Solution:** Use Snowflake task dependencies.

```sql
-- Root tasks: Dimensions (run in parallel)
CREATE TASK task_load_dim_product
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'
WHEN SYSTEM$STREAM_HAS_DATA('product_stream')
AS CALL load_dim_product_scd2();

CREATE TASK task_load_dim_customer
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'
WHEN SYSTEM$STREAM_HAS_DATA('customer_stream')
AS CALL load_dim_customer_scd2();

-- Dependent task: Fact (runs after ALL dimensions)
CREATE TASK task_load_fact_orders
    WAREHOUSE = COMPUTE_WH
    AFTER task_load_dim_product, task_load_dim_customer
WHEN SYSTEM$STREAM_HAS_DATA('order_stream')
AS CALL load_fact_orders();
```

**Key Points:**
- Dimensions run in parallel (independent)
- Fact waits for ALL dimensions (AFTER clause)
- Conditional execution (WHEN clause) prevents empty runs
- Transactional consistency per task

### Pattern 5: Idempotent Merge Procedures

**Problem:** If procedure fails mid-execution, retry causes duplicates.

**Solution:** Design procedures to be idempotent.

**Idempotent Pattern:**
```sql
CREATE PROCEDURE load_dim_product_scd2()
AS
$$
BEGIN
    -- Step 1: End-date existing records (idempotent)
    UPDATE dim_product dim
    SET valid_to = src.updated_at, is_current = FALSE
    FROM (
        SELECT DISTINCT product_id, updated_at
        FROM product_stream
        WHERE METADATA$ACTION IN ('INSERT', 'DELETE') OR METADATA$ISUPDATE = TRUE
    ) src
    WHERE dim.product_id = src.product_id AND dim.is_current = TRUE;

    -- Step 2: Insert new versions (idempotent if stream unchanged)
    INSERT INTO dim_product (...)
    SELECT ... FROM product_stream
    WHERE METADATA$ACTION = 'INSERT' OR METADATA$ISUPDATE = TRUE;

    -- Stream offset only advances if COMMIT succeeds
END;
$$;
```

**Why It's Idempotent:**
1. Stream offset doesn't advance on failure
2. Retry processes same records
3. UPDATE is idempotent (sets to same value)
4. INSERT might duplicate, but stream prevents this

**Stream Guarantee:**
- If procedure fails, stream offset stays at previous position
- Retry processes same data
- On success, stream offset advances transactionally

### Pattern 6: Explicit NULL Handling

**Problem:** Nulls in temporal joins cause incorrect matches.

**Solution:** Handle nulls explicitly in business logic.

```sql
-- Bad: Allows unexpected nulls
valid_to TIMESTAMP_NTZ

-- Good: Explicit future date for current records
valid_to TIMESTAMP_NTZ DEFAULT '9999-12-31'::TIMESTAMP_NTZ
```

**Temporal Join:**
```sql
-- Explicit date range check (handles '9999-12-31' correctly)
AND o.order_date >= p.valid_from
AND o.order_date < p.valid_to  -- Works with '9999-12-31'
```

**Benefits:**
- No special NULL handling logic
- Works with standard SQL date functions
- Clear semantic meaning
- Better query optimization

---

## Anti-Patterns to Avoid

### ❌ Anti-Pattern 1: Using Business Key as Primary Key

**Wrong:**
```sql
CREATE TABLE dim_product (
    product_id INTEGER PRIMARY KEY,  -- WRONG!
    price DECIMAL(10,2),
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ
);
```

**Problem:**
- Can't have multiple versions of same product_id
- PK constraint violation on SCD2 insert
- Fundamentally breaks SCD Type 2

**Correct:**
```sql
CREATE TABLE dim_product (
    product_key INTEGER AUTOINCREMENT PRIMARY KEY,  -- Surrogate key
    product_id INTEGER,                             -- Business key
    -- ... rest of columns ...
);
```

### ❌ Anti-Pattern 2: Joining on Current Flag

**Wrong:**
```sql
-- Don't join to current version for late arrivals
FROM order_stream o
JOIN dim_product p
    ON o.product_id = p.product_id
    AND p.is_current = TRUE  -- WRONG for late arrivals!
```

**Problem:**
- Late arrivals get current price, not historical
- Revenue overstated/understated
- Temporal accuracy lost

**Correct:**
```sql
-- Join on business date (temporal join)
FROM order_stream o
LEFT JOIN dim_product p
    ON o.product_id = p.product_id
    AND o.order_date >= p.valid_from
    AND o.order_date < p.valid_to
```

### ❌ Anti-Pattern 3: Deleting Old Versions

**Wrong:**
```sql
-- Don't delete historical versions
DELETE FROM dim_product
WHERE valid_to < DATEADD(year, -2, CURRENT_DATE);
```

**Problem:**
- Breaks SCD Type 2 purpose (tracking history)
- Orphans historical facts
- Violates foreign key constraints
- Audit trail lost

**Acceptable Alternative:**
```sql
-- Archive to cold storage instead
CREATE TABLE dim_product_archive AS
SELECT * FROM dim_product
WHERE valid_to < DATEADD(year, -2, CURRENT_DATE);

-- Keep reference in main table (marked as archived)
UPDATE dim_product
SET is_archived = TRUE
WHERE valid_to < DATEADD(year, -2, CURRENT_DATE);
```

### ❌ Anti-Pattern 4: Ignoring Stream Staleness

**Wrong:**
```bash
# Set up streams and forget about them
CREATE STREAM product_stream ON TABLE product_source;
# No monitoring for staleness
```

**Problem:**
- Streams become stale after retention period (1-7 days)
- Stale streams can't be consumed
- Data loss if not detected
- Manual recreation required

**Correct:**
```sql
-- Automated staleness monitoring
CREATE ALERT stale_stream_alert
    WAREHOUSE = XSMALL_WH
    SCHEDULE = '1 HOUR'
IF (
    SELECT COUNT(*)
    FROM information_schema.streams
    WHERE stale = 'TRUE'
      AND table_schema = 'RAW'
) > 0
THEN CALL notify_operations('Stale streams detected!');
```

### ❌ Anti-Pattern 5: Not Tracking Match Quality

**Wrong:**
```sql
-- Just reference dimension, no quality tracking
INSERT INTO fact_orders (product_key, ...)
SELECT p.product_key, ...
FROM order_stream o
JOIN dim_product p
    ON o.product_id = p.product_id;
```

**Problem:**
- Can't identify late arrivals with fallback matches
- Data quality issues hidden
- No way to measure accuracy
- Can't prioritize corrections

**Correct:**
```sql
-- Track match quality for every fact
INSERT INTO fact_orders (
    product_key,
    dimension_version_match,  -- 'exact', 'fallback', 'missing'
    is_late_arriving,
    days_late,
    ...
)
SELECT
    COALESCE(p_exact.product_key, p_fallback.product_key),
    CASE
        WHEN p_exact.product_key IS NOT NULL THEN 'exact'
        WHEN p_fallback.product_key IS NOT NULL THEN 'fallback'
        ELSE 'missing'
    END,
    DATEDIFF(day, o.order_date, o.received_date) > 1,
    DATEDIFF(day, o.order_date, o.received_date),
    ...
```

### ❌ Anti-Pattern 6: Overusing Streams

**Wrong:**
```sql
-- Stream on view (limited functionality)
CREATE STREAM customer_view_stream
ON VIEW v_customer_enriched;

-- Stream on infrequently updated table
CREATE STREAM rare_update_stream
ON TABLE configuration_table;  -- Updated yearly
```

**Problem:**
- Streams on views have limitations
- Infrequent updates risk staleness
- Added complexity without benefit

**Correct:**
```sql
-- Stream on base tables only
CREATE STREAM customer_stream
ON TABLE customer_source;

-- For infrequent updates, use direct merge
MERGE INTO dim_configuration target
USING configuration_source source
ON target.config_id = source.config_id;
```

---

## Architectural Decisions

### Decision 1: APPEND_ONLY vs Full CDC

**Question:** Should streams be APPEND_ONLY or capture all changes?

**Dimension Streams:**
```sql
-- For dimensions: Capture ALL changes
CREATE STREAM product_stream
ON TABLE product_source
APPEND_ONLY = FALSE;  -- Capture INSERT, UPDATE, DELETE
```

**Fact Streams:**
```sql
-- For facts: Usually append-only
CREATE STREAM order_stream
ON TABLE order_source
APPEND_ONLY = TRUE;  -- Only capture INSERTs
```

**Rationale:**
- Dimensions change (updates matter)
- Facts are typically immutable (inserts only)
- Some facts need updates (corrections) → APPEND_ONLY = FALSE

### Decision 2: Warehouse Sizing

**Question:** What warehouse size for stream processing?

**Recommendation:**

| Dimension Size | Change Volume | Warehouse Size | Cost/Hour |
|----------------|---------------|----------------|-----------|
| < 1M records | < 10K changes/day | XSMALL | $0.50 |
| 1M-10M records | 10K-100K changes/day | XSMALL-SMALL | $0.50-$1.00 |
| 10M-100M records | 100K-1M changes/day | SMALL-MEDIUM | $1.00-$2.00 |
| > 100M records | > 1M changes/day | MEDIUM-LARGE | $2.00-$4.00 |

**Cost Optimization:**
- Start with XSMALL for stream loads
- Scale up only if performance degrades
- Most stream loads complete in 5-30 seconds on XSMALL

### Decision 3: Batch Frequency

**Question:** How often should tasks run?

**Factors:**
- Data freshness requirements
- Change volume
- Staleness risk
- Cost constraints

**Recommendations:**

| Use Case | Frequency | Rationale |
|----------|-----------|-----------|
| Real-time reporting | 5-15 minutes | Balance freshness vs cost |
| Near-real-time | 30-60 minutes | Reduce task overhead |
| Daily batch | Once per day | Legacy systems, low volume |
| High volume streaming | 5 minutes | Prevent stream staleness |
| Low volume updates | 4-6 hours | Minimize unnecessary runs |

**Smart Scheduling:**
```sql
-- Only run when stream has data
CREATE TASK task_load_dim_product
    SCHEDULE = '15 MINUTE'
WHEN SYSTEM$STREAM_HAS_DATA('product_stream')
AS CALL load_dim_product_scd2();
```

### Decision 4: Historical Data Migration

**Question:** How to handle pre-existing historical data?

**Approach 1: Full Historical Load**
```sql
-- Load all history with versions
INSERT INTO dim_product (product_id, price, valid_from, valid_to, version_number)
VALUES
    (101, 1299.99, '2020-01-01', '2021-06-01', 1),
    (101, 1399.99, '2021-06-01', '2022-03-01', 2),
    (101, 1199.99, '2022-03-01', '9999-12-31', 3);
```

**Approach 2: Current Snapshot Only**
```sql
-- Load only current state
INSERT INTO dim_product (product_id, price, valid_from, valid_to, is_current, version_number)
SELECT product_id, price, CURRENT_DATE, '9999-12-31', TRUE, 1
FROM legacy_system.products;
```

**Recommendation:**
- **Approach 1** if historical accuracy critical (financial data)
- **Approach 2** if only current state matters (operational reporting)
- Use first_version_fallback for pre-history facts

---

## Error Handling Strategies

### Strategy 1: Transactional Rollback

**Pattern:**
```sql
CREATE PROCEDURE load_dim_product_scd2()
AS
$$
BEGIN
    BEGIN TRANSACTION;

    -- Step 1: End-date records
    UPDATE dim_product ...;

    -- Step 2: Insert new versions
    INSERT INTO dim_product ...;

    -- Step 3: Validate
    IF (SELECT COUNT(*) FROM dim_product WHERE is_current = TRUE GROUP BY product_id HAVING COUNT(*) > 1) > 0 THEN
        ROLLBACK;
        RETURN 'ERROR: Multiple current versions detected';
    END IF;

    COMMIT;
    RETURN 'Success';
END;
$$;
```

### Strategy 2: Error Logging

**Pattern:**
```sql
CREATE TABLE etl_error_log (
    error_id INTEGER AUTOINCREMENT,
    procedure_name VARCHAR(200),
    error_message VARCHAR(16777216),
    error_timestamp TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP(),
    resolved BOOLEAN DEFAULT FALSE
);

CREATE PROCEDURE load_dim_product_scd2()
AS
$$
BEGIN
    BEGIN
        -- Main logic
        ...
    EXCEPTION WHEN OTHER THEN
        INSERT INTO etl_error_log (procedure_name, error_message)
        VALUES ('load_dim_product_scd2', SQLERRM);
        RETURN 'FAILED: ' || SQLERRM;
    END;
END;
$$;
```

### Strategy 3: Dead Letter Queue

**Pattern:**
```sql
-- For records that fail processing
CREATE TABLE fact_orders_dlq (
    dlq_id INTEGER AUTOINCREMENT,
    order_data VARIANT,  -- Original record
    error_reason VARCHAR(1000),
    inserted_at TIMESTAMP_NTZ DEFAULT CURRENT_TIMESTAMP()
);

-- In fact load procedure
INSERT INTO fact_orders_dlq (order_data, error_reason)
SELECT
    OBJECT_CONSTRUCT(
        'order_id', o.order_id,
        'product_id', o.product_id,
        'order_date', o.order_date
    ),
    'Missing dimension: product_id ' || o.product_id
FROM order_stream o
LEFT JOIN dim_product p
    ON o.product_id = p.product_id
    AND o.order_date >= p.valid_from
    AND o.order_date < p.valid_to
WHERE p.product_key IS NULL;
```

---

## Testing Approaches

### Test 1: Temporal Accuracy Test

**Verify late arrivals match correct version:**

```sql
-- Setup: Create 3 versions
INSERT INTO dim_product VALUES
    (1, 101, 'Laptop', 1299.99, '2024-01-01', '2024-02-01', FALSE, 1),
    (2, 101, 'Laptop', 1399.99, '2024-02-01', '2024-03-01', FALSE, 2),
    (3, 101, 'Laptop', 1199.99, '2024-03-01', '9999-12-31', TRUE, 3);

-- Test: Late arrival from January
INSERT INTO order_source VALUES
    (1, 101, 1, '2024-01-15', CURRENT_DATE, TRUE);

-- Execute
CALL load_fact_orders_with_late_arrivals();

-- Verify: Should match version 1 (price = 1299.99)
SELECT
    o.order_id,
    o.order_date,
    p.version_number,
    p.price,
    o.unit_price
FROM fact_orders o
JOIN dim_product p ON o.product_key = p.product_key
WHERE o.order_id = 1;

-- Expected: version_number = 1, unit_price = 1299.99
```

### Test 2: Idempotency Test

**Verify procedure can be run multiple times safely:**

```sql
-- Initial load
CALL load_dim_product_scd2();
SELECT COUNT(*) FROM dim_product;  -- Record count

-- Retry (without stream advancing)
CALL load_dim_product_scd2();
SELECT COUNT(*) FROM dim_product;  -- Should be SAME count

-- Verify no duplicates
SELECT product_id, COUNT(*)
FROM dim_product
WHERE is_current = TRUE
GROUP BY product_id
HAVING COUNT(*) > 1;  -- Should return 0 rows
```

### Test 3: Fallback Strategy Test

**Verify three-tier fallback works:**

```sql
-- Setup: Product version only from Feb onwards
INSERT INTO dim_product VALUES
    (1, 101, 'Laptop', 1299.99, '2024-02-01', '9999-12-31', TRUE, 1);

-- Test: Order from January (before dimension exists)
INSERT INTO order_source VALUES
    (1, 101, 1, '2024-01-15', CURRENT_DATE, TRUE);

CALL load_fact_orders_with_late_arrivals();

-- Verify: Should use first_version_fallback
SELECT dimension_version_match
FROM fact_orders
WHERE order_id = 1;

-- Expected: 'first_version_fallback'
```

---

## Production Checklist

### Pre-Deployment

- [ ] Dimension tables have surrogate keys
- [ ] SCD2 columns present (valid_from, valid_to, is_current, version_number)
- [ ] Fact tables track late arrivals (is_late_arriving, days_late)
- [ ] Fact tables track match quality (dimension_version_match)
- [ ] Streams created on all source tables
- [ ] Indexes on temporal lookup columns
- [ ] Merge procedures tested with historical dates
- [ ] Three-tier fallback implemented and tested
- [ ] Task dependencies configured correctly
- [ ] Error handling implemented
- [ ] Dead letter queue table created

### Monitoring Setup

- [ ] Stream staleness alerts configured
- [ ] Late arrival metrics dashboard
- [ ] Dimension match quality dashboard
- [ ] Task execution monitoring
- [ ] Cost tracking by task
- [ ] Data quality alerts (>5% fallback)
- [ ] Missing dimension alerts (real-time)
- [ ] Daily summary reports

### Documentation

- [ ] Data flow diagram created
- [ ] SCD2 logic documented
- [ ] Fallback strategy documented
- [ ] Stream recreation procedures documented
- [ ] Troubleshooting runbook created
- [ ] Team training completed
- [ ] Disaster recovery plan documented

### Ongoing Maintenance

- [ ] Weekly stream health check
- [ ] Monthly cost review
- [ ] Quarterly performance tuning
- [ ] Semi-annual historical archive
- [ ] Annual disaster recovery test

---

**Key Takeaway:** Successful SCD Type 2 implementation with Streams requires following proven patterns, avoiding common pitfalls, and maintaining operational discipline. The patterns in this document represent production-tested approaches used in enterprise data warehouses processing billions of records daily.

