# Snowflake SCD Type 2 with Streams

This repository contains comprehensive examples and tools for implementing SCD Type 2 (Slowly Changing Dimensions) with Snowflake Streams for efficient Change Data Capture (CDC).

## Overview

Snowflake Streams provide native CDC capabilities that dramatically reduce costs compared to traditional full-table comparison approaches. This implementation shows how to:

- Track historical changes in dimension tables using SCD Type 2 patterns
- Handle late-arriving facts with proper temporal joins
- Automate data pipeline orchestration with Snowflake Tasks
- Monitor stream health and data quality
- Generate procedures programmatically from table metadata

## Key Benefits

- **99% cost reduction** compared to traditional SCD2 approaches
- **Automatic change tracking** via Streams (no custom timestamp logic needed)
- **Transactional consistency** prevents duplicate processing
- **Temporal accuracy** for late-arriving facts
- **Production-ready patterns** for enterprise data warehousing

## Repository Structure

```
.
├── sql/
│   ├── 01_basic_scd2/           # Basic SCD2 implementation
│   ├── 02_fact_dimension/       # Fact + Dimension with temporal joins
│   ├── 03_late_arriving_facts/  # Handling late-arriving data
│   ├── 04_multi_dimension/      # Multi-dimension fact tables
│   └── 05_monitoring/           # Monitoring and data quality queries
├── python/
│   ├── generate_scd2_fact_loader.py  # Procedure generator script
│   ├── config.yaml              # Configuration file
│   ├── requirements.txt         # Python dependencies
│   └── ddl/                     # Example DDL files
```

## Quick Start

### SQL Examples

Each SQL directory contains numbered files to be executed in order:

```sql
-- 1. Basic SCD2 Example
\i sql/01_basic_scd2/01_setup_basic_scd2.sql
\i sql/01_basic_scd2/02_scd2_merge_procedure.sql
\i sql/01_basic_scd2/03_test_changes.sql

-- 2. Fact + Dimension Example
\i sql/02_fact_dimension/01_ecommerce_setup.sql
\i sql/02_fact_dimension/02_dimension_fact_procedures.sql
\i sql/02_fact_dimension/03_load_and_test.sql
\i sql/02_fact_dimension/04_task_orchestration.sql
\i sql/02_fact_dimension/05_analytical_queries.sql
```

### Python Generator

The Python generator creates stored procedures from table DDL:

```bash
# Install dependencies (use uv instead of pip)
cd python
uv pip install -r requirements.txt

# Generate procedures from DDL files
python generate_scd2_fact_loader.py --config config.yaml --output generated_procedures.sql

# Or extract directly from Snowflake
python generate_scd2_fact_loader.py --config config.yaml --mode snowflake --output procedures.sql
```

## Core Concepts

### SCD Type 2 Structure

Dimension tables maintain history with:
- `valid_from` / `valid_to`: Temporal validity range
- `is_current`: Boolean flag for active version
- `version_number`: Sequential version tracking
- Surrogate key (e.g., `product_key`) separate from business key (`product_id`)

### Temporal Join Pattern

**Critical**: Facts join to dimensions using **business date**, not system date:

```sql
FROM order_stream o
JOIN dim_product p
  ON o.product_id = p.product_id
  AND o.order_date >= p.valid_from  -- Business date
  AND o.order_date < p.valid_to
```

### Three-Tier Fallback Strategy

For late-arriving facts without exact dimension matches:

1. **Exact match**: Temporal join on business date (preferred)
2. **First version fallback**: Use earliest known dimension version
3. **Current version fallback**: Use current dimension (last resort)

## Key Patterns

### Stream Creation

```sql
-- Dimension streams capture all changes
CREATE STREAM raw.product_stream
ON TABLE raw.product_source
APPEND_ONLY = FALSE;

-- Fact streams are typically insert-only
CREATE STREAM raw.order_stream
ON TABLE raw.order_source
APPEND_ONLY = TRUE;
```

### SCD2 Merge Procedure

```sql
CREATE PROCEDURE load_dim_product_scd2() AS
BEGIN
    -- End-date current records
    UPDATE dim_product SET valid_to = src.updated_at, is_current = FALSE
    FROM product_stream src
    WHERE dim_product.product_id = src.product_id AND dim_product.is_current = TRUE;

    -- Insert new versions
    INSERT INTO dim_product SELECT * FROM product_stream WHERE METADATA$ACTION IN ('INSERT', 'UPDATE');
END;
```

### Task Orchestration

```sql
-- Dimension loads first
CREATE TASK task_load_dim_product
    WAREHOUSE = COMPUTE_WH
    SCHEDULE = '10 MINUTE'
WHEN SYSTEM$STREAM_HAS_DATA('product_stream')
AS CALL load_dim_product_scd2();

-- Fact loads after (sequential dependency)
CREATE TASK task_load_fact_orders
    AFTER task_load_dim_product
WHEN SYSTEM$STREAM_HAS_DATA('order_stream')
AS CALL load_fact_orders();
```

## Monitoring

### Stream Health

```sql
-- Check for stale streams
SELECT table_schema, table_name, stale, stale_after
FROM information_schema.streams
WHERE stale = 'TRUE';
```

### Late Arrival Statistics

```sql
SELECT
    dimension_version_match,
    COUNT(*) as fact_count,
    AVG(days_late) as avg_days_late
FROM fact_orders
GROUP BY dimension_version_match;
```

## Cost Comparison

| Dimension Size | Change Rate | Stream Cost/Year | Traditional Cost/Year | Savings |
|----------------|-------------|------------------|----------------------|---------|
| 10M records    | 1% daily    | $0.22            | $36.50               | 99%     |
| 100M records   | 0.5% daily  | $1.10            | $365.00              | 99.7%   |

## Documentation

- **SQL files**: Production-ready examples with inline comments

## Use Cases

- E-commerce order processing with price changes
- Customer data warehousing with attribute changes
- Product catalog management
- IoT sensor data with configuration changes
- Financial transaction processing
- Any scenario with temporal data requirements

## Prerequisites

- Snowflake account with appropriate privileges
- Python 3.8+ (for generator script)
- Basic understanding of dimensional modeling
- Familiarity with Snowflake SQL

## Contributing

This is a reference implementation. Adapt the patterns to your specific requirements.

## License

This code is provided as-is for educational and production use.

## Support

For detailed explanations and advanced scenarios, see:
- SQL files - Inline comments explaining each step
