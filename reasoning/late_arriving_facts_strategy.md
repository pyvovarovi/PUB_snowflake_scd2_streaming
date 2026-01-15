# Late-Arriving Facts: Handling Strategies for SCD Type 2

**Document Purpose**: Comprehensive guide to handling late-arriving facts in temporal data warehouses with SCD Type 2 dimensions.

**Date**: January 2026

---

## The Late-Arriving Facts Problem

### What Are Late-Arriving Facts?

Late-arriving facts occur when transactional data arrives in your data warehouse **after** the business date when the transaction actually occurred.

**Example Scenario:**
- **Business Date**: January 15, 2024 - Customer purchases laptop at $1,299.99
- **Received Date**: March 1, 2024 - System receives the transaction data
- **Problem**: By March 1, the laptop price changed to $1,399.99

**Challenge**: Which price should be recorded in the fact table?
- ❌ Current price ($1,399.99) - Incorrect, overstates revenue
- ✅ Historical price ($1,299.99) - Correct, matches actual transaction

### Common Causes of Late Arrivals

1. **Partner/Vendor APIs**
   - Third-party systems batch and send data weekly/monthly
   - Network issues causing delays
   - API rate limiting requiring retries

2. **Batch File Processing**
   - Monthly reconciliation files from banks
   - Quarterly partner settlements
   - Annual financial adjustments

3. **Mobile/Offline Systems**
   - Point-of-sale systems syncing periodically
   - Field service technicians uploading daily
   - IoT devices with intermittent connectivity

4. **Data Quality Issues**
   - Incorrect timestamps requiring correction
   - Records initially rejected, then fixed and resubmitted
   - Manual data entry with backdated transactions

5. **Multi-System Integration**
   - Data passing through multiple systems before reaching warehouse
   - Each hop introduces latency
   - Order management → fulfillment → billing → warehouse

## Three-Tier Fallback Strategy

### Overview

The three-tier fallback strategy handles late arrivals by attempting progressively less accurate dimension matches.

```
┌─────────────────────────────────────────┐
│  Tier 1: Exact Temporal Match          │
│  (PREFERRED - Most Accurate)            │
│  Join on: order_date >= valid_from      │
│           AND order_date < valid_to     │
└─────────────────────────────────────────┘
                    ↓ If no match
┌─────────────────────────────────────────┐
│  Tier 2: First Version Fallback        │
│  (ACCEPTABLE - For Pre-History Orders)  │
│  Use: MIN(valid_from) version           │
└─────────────────────────────────────────┘
                    ↓ If no match
┌─────────────────────────────────────────┐
│  Tier 3: Current Version Fallback      │
│  (LAST RESORT - Potentially Inaccurate)│
│  Use: is_current = TRUE version         │
└─────────────────────────────────────────┘
                    ↓ If no match
┌─────────────────────────────────────────┐
│  Result: 'missing' - Data Quality Issue │
│  (ERROR CONDITION - Requires Action)    │
└─────────────────────────────────────────┘
```

### Tier 1: Exact Temporal Match

**SQL Pattern:**
```sql
LEFT JOIN dim_product p_exact
    ON o.product_id = p_exact.product_id
    AND o.order_date >= p_exact.valid_from  -- Business date
    AND o.order_date < p_exact.valid_to
```

**When It Succeeds:**
- Order date falls within a known dimension version's validity period
- This is the **ideal outcome** - 100% accurate

**Example:**
- Order date: 2024-02-15
- Product version 2: valid_from = 2024-02-01, valid_to = 2024-03-01
- ✅ Perfect match! Use version 2

**Data Quality Flag:** `dimension_version_match = 'exact'`

### Tier 2: First Version Fallback

**SQL Pattern:**
```sql
LEFT JOIN (
    SELECT product_id, MIN(valid_from) AS first_valid_from
    FROM dim_product
    GROUP BY product_id
) first_dates ON o.product_id = first_dates.product_id

LEFT JOIN dim_product p_first
    ON o.product_id = p_first.product_id
    AND p_first.valid_from = first_dates.first_valid_from
    AND p_exact.product_key IS NULL  -- Only if tier 1 failed
```

**When It's Used:**
- Order date is **before** dimension tracking started
- Historical data migration scenarios
- Initial backfill of legacy transactions

**Example:**
- Order date: 2023-12-01
- First dimension version: valid_from = 2024-01-01
- ✅ Use first version (best available approximation)

**Data Quality Flag:** `dimension_version_match = 'first_version_fallback'`

**Impact Assessment:**
- Potentially inaccurate pricing
- Mark for revenue reconciliation
- Acceptable for reports with disclaimers

### Tier 3: Current Version Fallback

**SQL Pattern:**
```sql
LEFT JOIN dim_product p_current
    ON o.product_id = p_current.product_id
    AND p_current.is_current = TRUE
    AND p_exact.product_key IS NULL
    AND p_first.product_key IS NULL  -- Only if tiers 1 & 2 failed
```

**When It's Used:**
- No historical version exists
- Dimension was created **after** the order
- Data quality issue requiring investigation

**Example:**
- Order date: 2024-02-15
- Product added to dimension: 2024-03-01
- ⚠️ Use current version (may be significantly different)

**Data Quality Flag:** `dimension_version_match = 'current_version_fallback'`

**Impact Assessment:**
- **High risk of inaccuracy**
- Flag for immediate review
- May require manual correction
- Exclude from accuracy-critical reports

### Missing Dimension Handling

**When All Tiers Fail:**
```sql
CASE
    WHEN p_exact.product_key IS NOT NULL THEN 'exact'
    WHEN p_first.product_key IS NOT NULL THEN 'first_version_fallback'
    WHEN p_current.product_key IS NOT NULL THEN 'current_version_fallback'
    ELSE 'missing'
END AS dimension_version_match
```

**Data Quality Flag:** `dimension_version_match = 'missing'`

**Actions Required:**
1. Alert operations team immediately
2. Investigate why dimension doesn't exist
3. Add missing dimension (backfill)
4. Re-process affected facts
5. Update data quality metrics

## Real-World Scenarios

### Scenario 1: Partner API Delays (2-7 days late)

**Situation:**
- Orders from third-party marketplace arrive weekly
- Average delay: 5 days
- Solution: Temporal join ensures correct pricing

**Example:**
```
Order placed:     Feb 10 @ $1299 (price version 2)
Price changed:    Feb 15 @ $1399 (price version 3)
Data received:    Feb 17
Query result:     Uses version 2 ($1299) ✅
```

**Success Rate:** 95%+ exact matches
**Fallback Usage:** <5%
**Business Impact:** Accurate revenue recognition

### Scenario 2: Monthly Batch Files

**Situation:**
- Bank sends monthly ACH transaction file
- Contains entire month of transactions
- Solution: Each transaction matches its specific date's dimension version

**Example:**
```
Transaction 1:  Feb 1  → Matches Feb 1-14 version
Transaction 2:  Feb 15 → Matches Feb 15-28 version
Transaction 3:  Feb 29 → Matches Feb 29-Mar 14 version
```

**Success Rate:** 99%+ exact matches
**Fallback Usage:** <1% (rare data quality issues)

### Scenario 3: Historical Data Migration

**Situation:**
- Loading 5 years of historical orders
- Dimension tracking only started 1 year ago
- Solution: First version fallback for pre-history data

**Example:**
```
Order from 2019:    Use first version (2024-01-01)
                    Flag as 'first_version_fallback'
Order from 2024:    Use exact temporal match ✅
```

**Success Rate:**
- Historical data: 100% first version fallback
- Recent data: 98% exact matches

### Scenario 4: Data Correction Workflow

**Situation:**
- Order initially recorded with wrong product_id
- Corrected and resubmitted 30 days later
- Solution: Correction procedure updates with right dimension

**Process:**
```sql
CALL correct_late_arrival_dimension(order_id);
-- Finds correct dimension based on order_date
-- Updates fact table with proper product_key
-- Increments reprocessed_count
-- Sets dimension_version_match = 'exact'
```

## Implementation Best Practices

### 1. Always Use Business Date for Joins

**❌ Wrong:**
```sql
-- Don't join on system received date
JOIN dim_product p
    ON o.product_id = p.product_id
    AND o.received_date >= p.valid_from  -- WRONG!
```

**✅ Correct:**
```sql
-- Always join on business/transaction date
JOIN dim_product p
    ON o.product_id = p.product_id
    AND o.order_date >= p.valid_from  -- CORRECT!
    AND o.order_date < p.valid_to
```

### 2. Track Late Arrival Metadata

**Essential Columns:**
```sql
-- Business vs system timestamps
order_date TIMESTAMP_NTZ,      -- When it happened
received_date TIMESTAMP_NTZ,   -- When we got it
processed_date TIMESTAMP_NTZ,  -- When we loaded it

-- Late arrival tracking
is_late_arriving BOOLEAN,
days_late INTEGER,

-- Match quality
dimension_version_match VARCHAR(20),

-- Reprocessing tracking
original_product_key INTEGER,
reprocessed_count INTEGER
```

### 3. Implement Data Quality Monitoring

**Daily Metrics:**
```sql
SELECT
    DATE_TRUNC('day', received_date) AS day,
    COUNT(*) AS total,
    SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late,
    AVG(days_late) AS avg_late,

    -- Match quality breakdown
    SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) AS exact,
    SUM(CASE WHEN dimension_version_match LIKE '%fallback%' THEN 1 ELSE 0 END) AS fallback,
    SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) AS missing
FROM fact_orders
GROUP BY day;
```

**Alerting Thresholds:**
- ⚠️ Warning: >10% late arrivals
- 🚨 Critical: >5% fallback matches
- 🔴 Emergency: Any missing dimensions

### 4. Create Correction Procedures

**Automated Correction:**
```sql
CREATE PROCEDURE correct_late_arrival_dimension(p_order_id INTEGER)
AS
$$
DECLARE
    current_key INTEGER;
    correct_key INTEGER;
BEGIN
    -- Find correct dimension based on order_date
    SELECT p.product_key INTO correct_key
    FROM fact_orders f
    JOIN dim_product p
        ON f.product_id = p.product_id
        AND f.order_date >= p.valid_from
        AND f.order_date < p.valid_to
    WHERE f.order_id = p_order_id;

    -- Update if different
    UPDATE fact_orders
    SET
        original_product_key = product_key,
        product_key = correct_key,
        dimension_version_match = 'exact',
        reprocessed_count = reprocessed_count + 1
    WHERE order_id = p_order_id;

    RETURN 'Corrected order ' || p_order_id;
END;
$$;
```

### 5. Index Temporal Lookup Columns

**Critical Indexes:**
```sql
-- For fast temporal joins
CREATE INDEX idx_product_temporal
ON dim_product(product_id, valid_from, valid_to);

-- For fact table queries
CREATE INDEX idx_orders_dates
ON fact_orders(product_id, order_date, received_date);
```

**Performance Impact:**
- Without index: 30-60 second queries
- With index: 1-3 second queries
- 20-60x speedup on large dimensions

## Multi-Dimension Complexity

### Handling 3+ Dimensions

**Challenge:** Each dimension needs independent temporal matching.

**Example Fact Table:**
- Product dimension (price changes)
- Customer dimension (loyalty tier changes)
- Store dimension (manager changes)

**Solution:** Apply three-tier fallback to **each** dimension:

```sql
SELECT
    o.sale_id,

    -- Product (3 joins)
    COALESCE(p_exact.product_key, p_first.product_key, p_current.product_key),

    -- Customer (3 joins)
    COALESCE(c_exact.customer_key, c_first.customer_key, c_current.customer_key),

    -- Store (3 joins)
    COALESCE(s_exact.store_key, s_first.store_key, s_current.store_key)

FROM sales_stream o
-- 9 total LEFT JOINs (3 dimensions × 3 tiers)
```

**Match Quality Tracking:**
```sql
dimension_version_match_product VARCHAR(20),
dimension_version_match_customer VARCHAR(20),
dimension_version_match_store VARCHAR(20)
```

**Monitoring Query:**
```sql
-- How many sales have all exact matches?
SELECT
    CASE
        WHEN dimension_version_match_product = 'exact'
         AND dimension_version_match_customer = 'exact'
         AND dimension_version_match_store = 'exact'
            THEN 'Perfect (All Exact)'
        WHEN dimension_version_match_product = 'exact'
          OR dimension_version_match_customer = 'exact'
          OR dimension_version_match_store = 'exact'
            THEN 'Good (Some Exact)'
        ELSE 'Needs Review'
    END AS quality,
    COUNT(*) AS count
FROM fact_sales
GROUP BY quality;
```

## Performance Considerations

### Query Optimization

**Problem:** 9 LEFT JOINs per fact record is expensive.

**Solutions:**

1. **Materialized View for Hot Lookups:**
```sql
CREATE VIEW v_dim_product_temporal_lookup AS
SELECT
    product_id,
    product_key,
    price,
    valid_from,
    valid_to,
    DATE_TRUNC('day', valid_from) AS valid_from_date,
    DATE_TRUNC('day', valid_to) AS valid_to_date
FROM dim_product;
```

2. **Clustering:**
```sql
ALTER TABLE dim_product
CLUSTER BY (product_id, valid_from);
```

3. **Partition by Date Range (Enterprise):**
```sql
-- For very large dimensions
ALTER TABLE dim_product
CLUSTER BY (DATE_TRUNC('month', valid_from));
```

### Warehouse Sizing

**Recommendation:**
- Use **XSMALL warehouse** for stream-based fact loads
- Even with 9 joins, processing is fast (10-20 seconds)
- Cost: $0.50/credit-hour vs $2.00/credit-hour (Medium)
- **4x cost savings with acceptable performance**

## Summary: Late Arrival Decision Matrix

| Scenario | Recommended Strategy | Expected Match Rate |
|----------|---------------------|-------------------|
| Partner APIs (2-7 days late) | Three-tier fallback | 95%+ exact |
| Monthly batch files | Exact temporal match | 99%+ exact |
| Historical migration | First version fallback | 100% fallback (acceptable) |
| Real-time streaming | Exact temporal match | 99.9%+ exact |
| IoT periodic sync | Three-tier fallback | 90%+ exact |
| Manual corrections | Correction procedure | 100% exact (after fix) |

## Checklist: Implementing Late-Arrival Handling

- [ ] Add temporal columns (order_date, received_date, processed_date)
- [ ] Add late arrival tracking (is_late_arriving, days_late)
- [ ] Add match quality columns (dimension_version_match)
- [ ] Implement three-tier fallback joins
- [ ] Create indexes on temporal lookup columns
- [ ] Set up data quality monitoring dashboards
- [ ] Configure alerts (>10% late, >5% fallback, any missing)
- [ ] Create correction procedures
- [ ] Document fallback strategy for stakeholders
- [ ] Test with historical dates
- [ ] Train team on match quality flags
- [ ] Establish SLAs for dimension backfill

---

**Key Takeaway:** Late-arriving facts are inevitable in modern data warehouses. The three-tier fallback strategy provides a robust, automated solution that prioritizes accuracy while gracefully degrading to acceptable approximations when perfect matches aren't available. Combined with proper monitoring and correction procedures, this approach ensures temporal accuracy in your dimensional model.

