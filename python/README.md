# SCD2 Procedure Generator

Python tool to generate Snowflake stored procedures for SCD Type 2 fact loading with late-arrival handling.

## Installation

This project uses [uv](https://github.com/astral-sh/uv) for fast, reliable Python package management.

### Install dependencies

```bash
# Install dependencies from pyproject.toml
uv sync

# Or install from requirements.txt (legacy)
uv pip install -r requirements.txt
```

### Add new dependencies

```bash
# Add a new dependency
uv add package-name

# Add a development dependency
uv add --dev package-name
```

## Usage

### Basic Usage

```bash
# Generate procedures from DDL files
uv run python generate_scd2_fact_loader.py --config config.yaml --output generated_procedures.sql

# Or using the installed script (after uv sync)
uv run generate-scd2 --config config.yaml --output generated_procedures.sql
```

### Extract from Snowflake

```bash
# Generate from Snowflake metadata
uv run python generate_scd2_fact_loader.py --config config.yaml --mode snowflake --output procedures.sql
```

## Configuration

Edit `config.yaml` to specify:

- **Mode**: `ddl` (parse from DDL files) or `snowflake` (extract from database)
- **Snowflake connection**: Account, credentials, warehouse, etc.
- **Table configuration**: Schema, table names, DDL file paths
- **Relationship mapping**: Foreign keys, business keys, temporal columns
- **Generation options**: Fallback strategy, monitoring inclusion

Example configuration:

```yaml
mode: ddl

fact_table:
  schema: "analytics"
  name: "fact_orders"
  ddl_file: "ddl/fact_orders.sql"

dimension_table:
  schema: "analytics"
  name: "dim_product"
  ddl_file: "ddl/dim_product.sql"

relationship:
  fact_fk_column: "product_key"
  fact_business_key: "product_id"
  fact_date_column: "order_date"
  dimension_sk: "product_key"
  dimension_business_key: "product_id"
  dimension_valid_from: "valid_from"
  dimension_valid_to: "valid_to"

fallback_strategy: "three_tier"
include_monitoring: true
```

## Generated Output

The script generates:

1. **Basic load procedure** - Standard fact load with current dimension version
2. **Late-arrival load procedure** - With three-tier fallback strategy
3. **Correction procedure** - Fix facts with wrong dimension versions
4. **Monitoring queries** - Data quality and alerting queries

## DDL Requirements

Your DDL files should include:

- Primary key constraints
- Foreign key constraints
- Column definitions with data types
- SCD2 metadata columns (`valid_from`, `valid_to`, `is_current`)
- Late-arrival tracking columns (`is_late_arriving`, `days_late`, `dimension_version_match`)

See `ddl/` directory for examples.

## Development

### Project Structure

```
python/
├── pyproject.toml              # Project configuration (uv-managed)
├── requirements.txt            # Legacy requirements (kept for compatibility)
├── config.yaml                 # Generator configuration
├── generate_scd2_fact_loader.py # Main script
└── ddl/                        # Example DDL files
    ├── fact_orders.sql
    └── dim_product.sql
```

### Python Version

This project requires Python 3.8+. The uv-managed version is specified in `.python-version`.

## Features

- **DDL Parsing**: Extract table metadata from CREATE TABLE statements
- **Snowflake Integration**: Query information_schema for live metadata
- **Three-tier Fallback**: Exact match → First version → Current version
- **Monitoring**: Built-in data quality checks and alerting
- **Temporal Joins**: Proper late-arrival handling with business date lookups
- **Production-ready**: Generated procedures follow Snowflake best practices

## License

This code is provided as-is for educational and production use.
