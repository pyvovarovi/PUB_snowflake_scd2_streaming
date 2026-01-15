# Fact-Dimension with SCD Type 2 and Temporal Joins

**Learning Level**: Intermediate
**Complexity**: ⭐⭐ Moderate (Dimension + Fact with temporal joins)
**Estimated Setup Time**: 20-30 minutes
**Cost Impact**: Low (uses XSMALL warehouse)

---

## Overview

This directory demonstrates a **complete dimensional model** combining **SCD Type 2 dimensions** with **fact tables** using **temporal joins**. The example implements an e-commerce order analytics system that accurately captures product prices at the time of each order.

### What You'll Learn

- Building fact tables that reference SCD Type 2 dimensions
- **Temporal joins**: Matching facts to correct dimension versions based on transaction date
- Task orchestration with dependencies (dimension loads before facts)
- Analyzing price changes and their revenue impact
- Validating fact-dimension referential integrity
- Point-in-time accuracy for historical reporting

### Critical Concept: Temporal Join

The **key pattern** in this example:

```sql
-- CORRECT: Temporal join based on order date
FROM raw.order_stream o
INNER JOIN analytics.dim_product p
    ON o.product_id = p.product_id
    AND o.order_date >= p.valid_from
    AND o.order_date < p.valid_to
```

This ensures each order is matched to the product version (and price) that was current when the order occurred, not when the order was processed.

### Use Case

**Scenario**: E-commerce Order Analytics with Price History

Track product prices as they change over time and accurately record the price paid for each order:
- "What price did customer X pay on February 15?"
- "How many orders used the $1299 price vs the $1399 price?"
- "What was the revenue impact of the February price increase?"
- "Show all orders at historical prices, not current prices"

---

## File Structure

```
02_fact_dimension/
├── 01_ecommerce_setup.sql           (4.0 KB) - Tables, streams, initial data
├── 02_dimension_fact_procedures.sql (3.4 KB) - SCD2 + fact load procedures
├── 03_load_and_test.sql             (3.5 KB) - Testing with price changes
├── 04_task_orchestration.sql        (793 B)  - Automated pipeline with DAG
├── 05_analytical_queries.sql        (3.3 KB) - Price history & revenue analysis
└── README.md                        (this file)
```

**Total**: 5 files, ~15 KB of SQL code

---

## File Descriptions

### 01_ecommerce_setup.sql

**Purpose**: Complete e-commerce analytics setup
**Execution Time**: ~10 seconds
**Key Components**:

#### 1. Source Tables (Operational System)

**Product Source** (`raw.product_source`)
- Contains: product_id, product_name, category, price, supplier
- 5 products: Gaming Laptop, Wireless Mouse, Office Chair, Standing Desk, USB-C Cable
- Prices range from $15.99 to $1299.99

**Order Source** (`raw.order_source`)
- Contains: order_id, product_id, customer_id, quantity, order_date, order_status
- 5 initial orders spanning January 2024
- APPEND_ONLY stream (orders are insert-only)

#### 2. Dimension Table (SCD Type 2)

**Product Dimension** (`analytics.dim_product`)
```sql
CREATE TABLE analytics.dim_product (
    product_key INTEGER AUTOINCREMENT,    -- Surrogate key
    product_id INTEGER,                   -- Natural key
    product_name VARCHAR(100),
    category VARCHAR(50),
    price DECIMAL(10,2),                  -- Changes tracked over time
    supplier VARCHAR(100),

    -- SCD Type 2 metadata
    valid_from TIMESTAMP_NTZ,
    valid_to TIMESTAMP_NTZ,
    is_current BOOLEAN,
    version_number INTEGER,               -- Track version count

    -- Audit
    inserted_at TIMESTAMP_NTZ,
    updated_at TIMESTAMP_NTZ
);
```

**Why Track Price History?**
- Product prices change frequently (sales, promotions, inflation)
- Historical orders must show the price paid, not current price
- Revenue analysis requires accurate historical pricing

#### 3. Fact Table

**Order Facts** (`analytics.fact_orders`)
```sql
CREATE TABLE analytics.fact_orders (
    order_key INTEGER AUTOINCREMENT,
    order_id INTEGER,
    product_key INTEGER,                  -- FK to specific product version
    product_id INTEGER,                   -- Business key for validation
    customer_id INTEGER,

    -- Measures
    quantity INTEGER,
    unit_price DECIMAL(10,2),            -- Price at time of order
    total_amount DECIMAL(10,2),

    -- Degenerate dimensions
    order_status VARCHAR(20),

    -- Date/Time
    order_date TIMESTAMP_NTZ,
    order_date_key INTEGER,              -- Could join to dim_date

    CONSTRAINT fk_product_key FOREIGN KEY (product_key)
        REFERENCES analytics.dim_product(product_key)
);
```

**Fact Table Design Notes**:
- `product_key`: References specific dimension version (surrogate key)
- `product_id`: Natural key preserved for validation and debugging
- `unit_price`: Denormalized from dimension at time of order (snapshot)
- `total_amount`: Pre-calculated measure for performance

#### 4. Streams

**Product Stream** (`raw.product_stream`)
- APPEND_ONLY = FALSE (captures updates for price changes)
- Triggers dimension SCD2 logic

**Order Stream** (`raw.order_stream`)
- APPEND_ONLY = TRUE (orders are insert-only events)
- Triggers fact table inserts

---

### 02_dimension_fact_procedures.sql

**Purpose**: Core data loading procedures
**Execution Time**: 5-15 seconds (depends on volume)

#### Procedure 1: `load_dim_product_scd2()`

**SCD Type 2 Logic** (same pattern as basic example):

```sql
Step 1: End-date existing current records
  UPDATE dim_product
  SET valid_to = updated_at, is_current = FALSE
  WHERE product_id IN (changed products)
    AND is_current = TRUE

Step 2: Insert new versions
  INSERT INTO dim_product
  SELECT *, version_number = MAX(version) + 1
  FROM product_stream
  WHERE METADATA$ACTION = 'INSERT' OR METADATA$ISUPDATE = TRUE
```

**Version Number Tracking**:
- Calculates next version: `COALESCE(MAX(version_number), 0) + 1`
- Useful for change frequency analysis
- Helps detect runaway versioning issues

#### Procedure 2: `load_fact_orders()`

**Critical Pattern: Temporal Join**

```sql
INSERT INTO analytics.fact_orders (...)
SELECT
    o.order_id,
    p.product_key,              -- Surrogate key from dimension
    o.product_id,
    o.customer_id,
    o.quantity,
    p.price AS unit_price,      -- Price from matched dimension version
    o.quantity * p.price AS total_amount,
    o.order_status,
    o.order_date,
    TO_NUMBER(TO_CHAR(o.order_date, 'YYYYMMDD')) AS order_date_key
FROM raw.order_stream o
INNER JOIN analytics.dim_product p
    ON o.product_id = p.product_id
    -- CRITICAL: Temporal join
    AND o.order_date >= p.valid_from
    AND o.order_date < p.valid_to
```

**Why Temporal Join is Critical**:
- Matches order to dimension version **valid at time of order**
- NOT the current version
- NOT the version when data was processed
- Ensures historical accuracy

**What Gets Captured**:
- `product_key`: Which specific version was current
- `unit_price`: Price from that version (snapshot in fact table)
- `total_amount`: Calculated using historical price

---

### 03_load_and_test.sql

**Purpose**: End-to-end testing with realistic scenarios
**Execution Time**: ~30 seconds

#### Test Scenario Timeline

**Phase 1: Initial Load (January 1)**
- Load 5 products into dimension (version 1)
- Load 5 orders into fact table
- All orders use version 1 prices

**Phase 2: Product Changes (February - March)**

1. **February 1: Price Increase**
   ```sql
   Gaming Laptop: $1299.99 → $1399.99 (version 2)
   ```

2. **February 15: Sale Price**
   ```sql
   Wireless Mouse: $29.99 → $19.99 (version 2)
   ```

3. **March 1: Supplier Change + Price Adjustment**
   ```sql
   Office Chair: FurnitureCo/$249.99 → OfficePro/$279.99 (version 2)
   ```

4. **March 15: New Product**
   ```sql
   Mechanical Keyboard: $89.99 (version 1)
   ```

**Phase 3: New Orders (Post-Change)**
- Order 1006 (Feb 10): Gaming Laptop at NEW price ($1399.99)
- Order 1007 (Feb 20): Wireless Mouse at SALE price ($19.99)
- Order 1008 (Mar 5): Office Chair at NEW price ($279.99)
- Order 1009 (Mar 20): Mechanical Keyboard at initial price
- Order 1010 (Mar 25): Gaming Laptop at NEW price

#### Validation Queries

**Dimension History Check**:
```sql
SELECT product_id, product_name, price, version_number,
       valid_from, valid_to, is_current
FROM analytics.dim_product
ORDER BY product_id, valid_from;
```

**Expected Results**:
- Gaming Laptop: 2 versions ($1299.99, $1399.99)
- Wireless Mouse: 2 versions ($29.99, $19.99)
- Office Chair: 2 versions (different suppliers and prices)
- Other products: 1 version each

**Fact Table Validation**:
```sql
SELECT f.order_id, f.order_date, p.product_name,
       f.unit_price, p.version_number
FROM fact_orders f
JOIN dim_product p ON f.product_key = p.product_key
ORDER BY f.order_date;
```

**Expected Results**:
- Orders 1001-1005: All use version 1 prices
- Order 1006: Uses version 2 of Gaming Laptop ($1399.99)
- Order 1007: Uses version 2 of Mouse ($19.99)

---

### 04_task_orchestration.sql

**Purpose**: Automated pipeline with task dependencies
**Execution Time**: Runs every 10 minutes (configurable)

#### Task Dependency Graph (DAG)

```
┌─────────────────────────────┐
│ task_load_dim_product       │
│ Schedule: Every 10 minutes  │
│ WHEN: product_stream has    │
│       data                  │
└─────────────┬───────────────┘
              │
              │ AFTER (dependency)
              ↓
┌─────────────────────────────┐
│ task_load_fact_orders       │
│ Schedule: After dimension   │
│ WHEN: order_stream has data │
└─────────────────────────────┘
```

**Critical Pattern: AFTER Clause**

```sql
CREATE OR REPLACE TASK analytics.task_load_fact_orders
    WAREHOUSE = COMPUTE_WH
    AFTER analytics.task_load_dim_product  -- Dependency
WHEN
    SYSTEM$STREAM_HAS_DATA('raw.order_stream')
AS
    CALL analytics.load_fact_orders();
```

**Why Dimension Must Load First**:
1. Facts reference dimension via foreign key
2. Temporal join requires dimension version to exist
3. If order arrives for new product, product must be in dimension first
4. Referential integrity constraint enforces this at database level

**Task Execution Flow**:
1. Every 10 minutes, check if product_stream has data
2. If yes, run `load_dim_product_scd2()`
3. After dimension task completes, check if order_stream has data
4. If yes, run `load_fact_orders()`
5. Both tasks skip execution if streams are empty (cost optimization)

**Enabling Tasks** (must enable in reverse dependency order):
```sql
ALTER TASK analytics.task_load_fact_orders RESUME;  -- Child first
ALTER TASK analytics.task_load_dim_product RESUME;  -- Parent second
```

---

### 05_analytical_queries.sql

**Purpose**: Business intelligence queries leveraging SCD Type 2
**Query Count**: 6 queries
**File Size**: 3.3 KB

#### Query 1: Orders with Historical Prices

```sql
SELECT
    f.order_id,
    f.order_date,
    p.product_name,
    f.unit_price,                    -- Price paid at time of order
    p.price AS current_price,        -- Current price (from dimension)
    (p.price - f.unit_price) AS price_difference
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
ORDER BY f.order_date;
```

**Business Value**: See price changes between order date and report date

#### Query 2: Product Price History

```sql
SELECT
    product_id,
    product_name,
    price,
    valid_from,
    valid_to,
    version_number,
    DATEDIFF(day, valid_from, valid_to) AS days_at_price
FROM analytics.dim_product
WHERE product_id = 101
ORDER BY valid_from;
```

**Business Value**: Track price changes over time, calculate time at each price point

#### Query 3: Revenue by Product (All-Time)

```sql
SELECT
    p.product_name,
    COUNT(DISTINCT f.order_id) AS total_orders,
    SUM(f.quantity) AS total_units_sold,
    SUM(f.total_amount) AS total_revenue,
    AVG(f.unit_price) AS avg_selling_price,
    MIN(p.price) AS lowest_price_ever,
    MAX(p.price) AS highest_price_ever
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
GROUP BY p.product_name
ORDER BY total_revenue DESC;
```

**Business Value**:
- Total revenue per product
- Price range analysis (min/max)
- Average selling price vs current price

#### Query 4: Orders by Price Version

```sql
SELECT
    p.product_name,
    p.version_number,
    p.price AS version_price,
    p.valid_from,
    p.valid_to,
    COUNT(f.order_id) AS orders_at_this_price,
    SUM(f.quantity) AS units_sold,
    SUM(f.total_amount) AS revenue
FROM analytics.dim_product p
LEFT JOIN analytics.fact_orders f ON p.product_key = f.product_key
GROUP BY p.product_name, p.version_number, p.price, p.valid_from, p.valid_to
ORDER BY p.product_name, p.version_number;
```

**Business Value**:
- Which price points drove most sales?
- Did price increase hurt volume?
- Revenue contribution by version

#### Query 5: Revenue Impact of Price Changes

```sql
WITH price_changes AS (
    SELECT
        product_id,
        product_name,
        version_number,
        price,
        LAG(price) OVER (PARTITION BY product_id ORDER BY valid_from) AS previous_price,
        valid_from,
        valid_to
    FROM analytics.dim_product
)
SELECT
    pc.product_name,
    pc.version_number,
    pc.previous_price,
    pc.price AS new_price,
    pc.price - pc.previous_price AS price_change,
    ROUND(((pc.price - pc.previous_price) / pc.previous_price) * 100, 2) AS pct_change,
    COUNT(f.order_id) AS orders_after_change,
    SUM(f.total_amount) AS revenue_after_change
FROM price_changes pc
LEFT JOIN analytics.fact_orders f
    ON f.product_id = pc.product_id
    AND f.order_date >= pc.valid_from
    AND f.order_date < pc.valid_to
WHERE pc.previous_price IS NOT NULL
GROUP BY pc.product_name, pc.version_number, pc.previous_price, pc.price
ORDER BY pc.product_name, pc.version_number;
```

**Business Value**:
- Calculate price change ($ and %)
- Measure order volume after each change
- Measure revenue impact of price changes
- Support pricing strategy decisions

#### Query 6: Data Quality Validation

```sql
-- Check 1: Orphaned facts (should be 0)
SELECT 'Orphaned Facts' AS check_type, COUNT(*) AS count
FROM analytics.fact_orders f
LEFT JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE p.product_key IS NULL

UNION ALL

-- Check 2: Facts with wrong version (should be 0)
SELECT 'Facts with wrong version' AS check_type, COUNT(*) AS count
FROM analytics.fact_orders f
JOIN analytics.dim_product p ON f.product_key = p.product_key
WHERE f.order_date < p.valid_from
   OR f.order_date >= p.valid_to;
```

**Critical Validation**:
- No orphaned facts (missing dimension reference)
- No temporal mismatches (fact outside dimension validity range)
- Both should return 0 rows in healthy system

---

## Execution Order

### Step 1: Initial Setup (10 minutes)
```sql
-- Execute: 01_ecommerce_setup.sql
-- Creates: Source tables, dimension, fact, streams
-- Inserts: 5 products, 5 orders
```

### Step 2: Configure Procedures (5 minutes)
```sql
-- Execute: 02_dimension_fact_procedures.sql
-- Creates: load_dim_product_scd2(), load_fact_orders()
```

### Step 3: Test Complete Workflow (15 minutes)
```sql
-- Execute: 03_load_and_test.sql
-- Performs: Initial loads, simulates price changes, adds new orders
-- Validates: Temporal join accuracy
```

### Step 4: Set Up Automation (Optional)
```sql
-- Execute: 04_task_orchestration.sql
-- Creates: Task DAG with dependencies
-- Enable: Uncomment ALTER TASK ... RESUME commands
```

### Step 5: Analyze Results (Ongoing)
```sql
-- Execute: 05_analytical_queries.sql
-- Run: Any query for business analysis
```

---

## Key Concepts Explained

### Temporal Join Pattern

**The Problem**:
```sql
-- WRONG: Joins to current version
FROM orders o
JOIN dim_product p ON o.product_id = p.product_id
    AND p.is_current = TRUE
```
Result: All orders show current price, not historical price paid

**The Solution**:
```sql
-- CORRECT: Temporal join to version valid at order time
FROM orders o
JOIN dim_product p ON o.product_id = p.product_id
    AND o.order_date >= p.valid_from
    AND o.order_date < p.valid_to
```
Result: Each order shows the price that was current when order occurred

### Fact Grain and Snapshot Facts

**Fact Grain**: One row per order (order_id is unique)

**Snapshot Measures**:
- `unit_price`: Price at time of order (snapshot from dimension)
- `total_amount`: Calculated at time of order
- These are "frozen" in the fact table
- Historical accuracy even if dimension changes

**Why Snapshot Price in Fact?**
- Performance: No temporal join needed for simple queries
- Accuracy: Immune to dimension reload/correction
- Validation: Can compare fact.unit_price to dimension.price

### Task Dependencies (DAG Pattern)

**Dependency Requirement**:
```
Dimension → Fact (one-way dependency)
```

**Why This Order?**
1. Facts have foreign key to dimension (surrogate key)
2. Temporal join requires dimension version exists
3. Database constraint enforces referential integrity

**Snowflake Implementation**:
```sql
CREATE TASK task_load_fact_orders
    AFTER task_load_dim_product  -- Explicit dependency
```

**Task Execution**:
- Parent task runs first
- Child task runs only after parent succeeds
- Both can have independent WHEN clauses

---

## Common Patterns

### Query Current State with Historical Context
```sql
SELECT
    f.order_id,
    f.order_date,
    f.unit_price AS price_paid,
    p_current.price AS current_price,
    p_current.price - f.unit_price AS price_increase_since_order
FROM fact_orders f
JOIN dim_product p_historical ON f.product_key = p_historical.product_key
JOIN dim_product p_current ON f.product_id = p_current.product_id
    AND p_current.is_current = TRUE;
```

### Calculate Revenue by Time Period and Price Version
```sql
SELECT
    DATE_TRUNC('month', f.order_date) AS order_month,
    p.product_name,
    p.version_number,
    p.price AS version_price,
    SUM(f.total_amount) AS monthly_revenue
FROM fact_orders f
JOIN dim_product p ON f.product_key = p.product_key
GROUP BY order_month, p.product_name, p.version_number, p.price
ORDER BY order_month, p.product_name;
```

### Find Orders Affected by Specific Price Change
```sql
-- Find all orders at $1299.99 price point
SELECT f.*
FROM fact_orders f
JOIN dim_product p ON f.product_key = p.product_key
WHERE p.product_id = 101
  AND p.price = 1299.99;
```

---

## Data Quality Validation

### Critical Checks to Run Daily

```sql
-- Check 1: Orphaned facts (should be 0)
SELECT COUNT(*)
FROM fact_orders f
LEFT JOIN dim_product p ON f.product_key = p.product_key
WHERE p.product_key IS NULL;

-- Check 2: Temporal mismatches (should be 0)
SELECT COUNT(*)
FROM fact_orders f
JOIN dim_product p ON f.product_key = p.product_key
WHERE f.order_date < p.valid_from
   OR f.order_date >= p.valid_to;

-- Check 3: Price validation (fact vs dimension)
SELECT COUNT(*)
FROM fact_orders f
JOIN dim_product p ON f.product_key = p.product_key
WHERE ABS(f.unit_price - p.price) > 0.01;  -- Allow rounding

-- Check 4: Multiple current versions (should be 0)
SELECT product_id, COUNT(*)
FROM dim_product
WHERE is_current = TRUE
GROUP BY product_id
HAVING COUNT(*) > 1;
```

---

## Troubleshooting

### Orders Have Wrong Prices

**Problem**: Orders showing current price instead of historical price
**Cause**: Fact load used `is_current = TRUE` instead of temporal join
**Solution**: Verify procedure uses temporal join pattern (see 02_dimension_fact_procedures.sql:120-124)

### Fact Load Fails with FK Constraint Error

**Problem**: `Cannot insert into fact_orders: foreign key constraint violated`
**Cause**: Trying to insert fact before dimension exists
**Diagnosis**:
```sql
-- Check if product exists in dimension
SELECT p.product_id, p.product_key
FROM raw.order_stream o
LEFT JOIN dim_product p
    ON o.product_id = p.product_id
    AND o.order_date >= p.valid_from
    AND o.order_date < p.valid_to
WHERE p.product_key IS NULL;
```
**Solution**:
1. Load dimension first: `CALL load_dim_product_scd2()`
2. Then load facts: `CALL load_fact_orders()`
3. Ensure task dependency is configured correctly

### Revenue Doesn't Match Historical Reports

**Problem**: Total revenue different from previous calculations
**Possible Causes**:
1. Dimension was reloaded with different historical prices
2. Facts were reprocessed with different temporal join logic
3. Price rounding differences

**Investigation**:
```sql
-- Compare fact price to dimension price
SELECT
    f.order_id,
    f.order_date,
    f.unit_price AS fact_price,
    p.price AS dimension_price,
    ABS(f.unit_price - p.price) AS difference
FROM fact_orders f
JOIN dim_product p ON f.product_key = p.product_key
WHERE ABS(f.unit_price - p.price) > 0.01
ORDER BY difference DESC;
```

---

## Performance Optimization

### Recommended Indexes

```sql
-- For temporal joins (critical!)
CREATE INDEX idx_product_temporal
ON analytics.dim_product(product_id, valid_from, valid_to);

-- For current state queries
CREATE INDEX idx_product_current
ON analytics.dim_product(product_id, is_current);

-- For fact table queries
CREATE INDEX idx_orders_date
ON analytics.fact_orders(order_date);

CREATE INDEX idx_orders_product
ON analytics.fact_orders(product_id, order_date);
```

### Clustering (For Large Fact Tables)

```sql
-- Cluster fact table by date (most common query filter)
ALTER TABLE analytics.fact_orders
CLUSTER BY (order_date);

-- Or cluster by product for product-centric analysis
ALTER TABLE analytics.fact_orders
CLUSTER BY (product_id, order_date);
```

**When to Cluster**:
- Fact table has >10M rows
- Consistent query patterns (filter by date or product)
- Query performance degrading

### Query Performance Tips

**Avoid**:
```sql
-- Don't join all dimension attributes for simple queries
SELECT f.*, p.*  -- Scans entire dimension
FROM fact_orders f
JOIN dim_product p ON f.product_key = p.product_key;
```

**Prefer**:
```sql
-- Select only needed columns
SELECT f.order_id, f.total_amount, p.product_name, p.category
FROM fact_orders f
JOIN dim_product p ON f.product_key = p.product_key;
```

---

## Cost Analysis

### Monthly Cost Estimate (1% Daily Change Rate, 10K Orders/Month)

| Component | Calculation | Monthly Cost |
|-----------|-------------|--------------|
| Storage (1M orders, 500K dim versions) | 200 MB × $23/TB | $0.005 |
| Dimension Loads (daily, XSMALL) | 30 × 10 sec × $0.50/hr | $0.04 |
| Fact Loads (daily, XSMALL) | 30 × 15 sec × $0.50/hr | $0.06 |
| Analytical Queries | Ad-hoc, XSMALL | $0.05 |
| **Total** | | **$0.16/month** |

**Cost Drivers**:
- Order volume (10K orders/month = low cost)
- Warehouse size (XSMALL recommended)
- Query complexity and frequency

**Cost Comparison**:
- Stream-based with temporal joins: $0.16/month
- Full table scans daily: $5-10/month
- **95-98% cost reduction**

---

## Advanced Topics

### Late-Arriving Facts

What if an order arrives late (after price has changed)?

**Scenario**:
- Order date: February 5 (price was $1299.99)
- Order received: March 10 (price now $1399.99)
- Current dimension version: $1399.99

**Solution**: Temporal join automatically finds correct version
```sql
-- This will match February 5 to the version valid on February 5
AND o.order_date >= p.valid_from  -- Feb 5 >= Jan 1 (TRUE)
AND o.order_date < p.valid_to     -- Feb 5 < Feb 1 (FALSE)
                                   -- Feb 5 < Mar 1 (TRUE for v2)
```

See `../03_late_arriving_facts/` for comprehensive late-arrival handling.

### Multiple Dimensions

What if fact table has multiple dimension foreign keys?

**Example**: `fact_orders` with product, customer, and store dimensions

```sql
SELECT ... FROM order_stream o
JOIN dim_product p
    ON o.product_id = p.product_id
    AND o.order_date >= p.valid_from
    AND o.order_date < p.valid_to
JOIN dim_customer c
    ON o.customer_id = c.customer_id
    AND o.order_date >= c.valid_from
    AND o.order_date < c.valid_to
JOIN dim_store s
    ON o.store_id = s.store_id
    AND o.order_date >= s.valid_from
    AND o.order_date < s.valid_to
```

See `../04_multi_dimension/` for complete implementation.

---

## Next Steps

After mastering fact-dimension patterns:

1. **Handle Complex Late Arrivals**
   - See: `../03_late_arriving_facts/`
   - Learn: Three-tier fallback strategy
   - Implement: Missing dimension handling

2. **Add Multiple Dimensions**
   - See: `../04_multi_dimension/`
   - Learn: Multi-dimension temporal joins
   - Implement: Complex dimensional models

3. **Production Deployment**
   - Review: `../../reasoning/implementation_patterns.md`
   - Implement: Production checklist
   - Monitor: Data quality metrics

4. **Optimize Performance**
   - Review: `../../reasoning/scd2_streams_pros_and_cons.md`
   - Implement: Clustering strategies
   - Tune: Warehouse sizing

---

## Additional Resources

### Internal Documentation
- **Project Overview**: `../../README.md`
- **Design Patterns**: `../../reasoning/implementation_patterns.md`
- **Late Arrivals**: `../../reasoning/late_arriving_facts_strategy.md`
- **Cost Analysis**: `../../reasoning/scd2_streams_pros_and_cons.md`

### Snowflake Documentation
- [Streams on Tables](https://docs.snowflake.com/en/user-guide/streams-intro)
- [Tasks and Dependencies](https://docs.snowflake.com/en/user-guide/tasks-intro)
- [Task Graphs (DAG)](https://docs.snowflake.com/en/user-guide/tasks-graphs)

### External Resources
- [Kimball Group: Fact Tables](https://www.kimballgroup.com/data-warehouse-business-intelligence-resources/kimball-techniques/dimensional-modeling-techniques/fact-table/)
- [Snowflake Best Practices: Dimensional Modeling](https://docs.snowflake.com/en/user-guide/data-modeling-best-practices)

---

## Summary

This fact-dimension example provides:

- ✅ **Complete dimensional model** with SCD Type 2
- ✅ **Temporal join pattern** for historical accuracy
- ✅ **Task orchestration with dependencies** (DAG)
- ✅ **Price history tracking** and analysis
- ✅ **Revenue impact analysis** of price changes
- ✅ **Data quality validation** patterns
- ✅ **Production-ready** with error handling
- ✅ **Cost-efficient** using Snowflake Streams

**Key Differentiator**: Temporal joins ensure facts reference the correct dimension version based on transaction date, not processing date.

**Estimated Learning Time**: 2-3 hours to understand and execute all examples

**Ready for Production**: Yes, with proper indexing, monitoring, and validation

---

**Last Updated**: January 14, 2026
**Snowflake Version**: Compatible with all current versions
**Tested On**: Snowflake Enterprise Edition
