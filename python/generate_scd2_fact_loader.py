#!/usr/bin/env python3
"""
SCD2 Fact Load Procedure Generator
Generates Snowflake stored procedures for loading facts with late-arrival handling
based on table DDL analysis.

Author: Igor's Data Engineering Toolkit
Usage: python generate_scd2_fact_loader.py --config config.yaml
"""

import re
import yaml
import argparse
from typing import Dict, List, Optional, Tuple
from dataclasses import dataclass, field
from pathlib import Path
import snowflake.connector
from snowflake.connector import DictCursor


@dataclass
class ColumnInfo:
    """Represents a table column with metadata"""
    name: str
    data_type: str
    is_nullable: bool
    is_primary_key: bool = False
    is_foreign_key: bool = False
    references_table: Optional[str] = None
    references_column: Optional[str] = None


@dataclass
class TableMetadata:
    """Represents complete table metadata"""
    schema_name: str
    table_name: str
    columns: List[ColumnInfo] = field(default_factory=list)
    primary_keys: List[str] = field(default_factory=list)
    foreign_keys: List[Dict] = field(default_factory=list)

    @property
    def full_name(self) -> str:
        return f"{self.schema_name}.{self.table_name}"


@dataclass
class FactDimensionRelationship:
    """Represents fact-dimension relationship"""
    fact_table: str
    dimension_table: str
    fact_fk_column: str  # Surrogate key in fact
    fact_business_key: str  # Business key in fact
    dimension_sk: str  # Surrogate key in dimension
    dimension_business_key: str  # Business key in dimension
    dimension_valid_from: str
    dimension_valid_to: str
    fact_date_column: str  # Column in fact for temporal join


class DDLParser:
    """Parses Snowflake DDL to extract table metadata"""

    @staticmethod
    def parse_create_table(ddl: str) -> TableMetadata:
        """Parse CREATE TABLE statement"""

        # Extract schema and table name
        match = re.search(r'CREATE\s+(?:OR\s+REPLACE\s+)?TABLE\s+(\w+)\.(\w+)', ddl, re.IGNORECASE)
        if not match:
            raise ValueError("Could not parse table name from DDL")

        schema_name = match.group(1)
        table_name = match.group(2)

        metadata = TableMetadata(schema_name=schema_name, table_name=table_name)

        # Extract column definitions
        columns_section = re.search(r'\((.*)\)', ddl, re.DOTALL)
        if not columns_section:
            raise ValueError("Could not parse columns from DDL")

        lines = columns_section.group(1).split(',')

        for line in lines:
            line = line.strip()

            # Skip constraint definitions
            if line.upper().startswith('CONSTRAINT') or line.upper().startswith('PRIMARY KEY') or line.upper().startswith('FOREIGN KEY'):
                # Extract constraint info
                if 'PRIMARY KEY' in line.upper():
                    pk_match = re.search(r'PRIMARY KEY\s*\(([^)]+)\)', line, re.IGNORECASE)
                    if pk_match:
                        pk_cols = [col.strip() for col in pk_match.group(1).split(',')]
                        metadata.primary_keys.extend(pk_cols)

                if 'FOREIGN KEY' in line.upper():
                    fk_match = re.search(r'FOREIGN KEY\s*\((\w+)\)\s+REFERENCES\s+(\w+\.\w+)\s*\((\w+)\)', line, re.IGNORECASE)
                    if fk_match:
                        metadata.foreign_keys.append({
                            'column': fk_match.group(1),
                            'references_table': fk_match.group(2),
                            'references_column': fk_match.group(3)
                        })
                continue

            # Parse column definition
            col_match = re.match(r'(\w+)\s+([A-Z0-9()]+(?:\([^)]+\))?)', line, re.IGNORECASE)
            if col_match:
                col_name = col_match.group(1)
                data_type = col_match.group(2)
                is_nullable = 'NOT NULL' not in line.upper()

                column = ColumnInfo(
                    name=col_name,
                    data_type=data_type,
                    is_nullable=is_nullable
                )

                metadata.columns.append(column)

        # Mark primary key columns
        for col in metadata.columns:
            if col.name in metadata.primary_keys:
                col.is_primary_key = True

        # Mark foreign key columns
        for fk in metadata.foreign_keys:
            for col in metadata.columns:
                if col.name == fk['column']:
                    col.is_foreign_key = True
                    col.references_table = fk['references_table']
                    col.references_column = fk['references_column']

        return metadata


class SnowflakeMetadataExtractor:
    """Extract metadata directly from Snowflake"""

    def __init__(self, connection_params: Dict):
        self.connection_params = connection_params
        self.conn = None

    def connect(self):
        """Establish Snowflake connection"""
        self.conn = snowflake.connector.connect(**self.connection_params)

    def close(self):
        """Close connection"""
        if self.conn:
            self.conn.close()

    def get_table_metadata(self, schema: str, table: str) -> TableMetadata:
        """Extract table metadata from information_schema"""

        metadata = TableMetadata(schema_name=schema, table_name=table)

        cursor = self.conn.cursor(DictCursor)

        # Get columns
        cursor.execute("""
            SELECT
                column_name,
                data_type,
                is_nullable,
                column_default,
                character_maximum_length,
                numeric_precision,
                numeric_scale
            FROM information_schema.columns
            WHERE table_schema = %s
              AND table_name = %s
            ORDER BY ordinal_position
        """, (schema.upper(), table.upper()))

        for row in cursor.fetchall():
            col = ColumnInfo(
                name=row['COLUMN_NAME'],
                data_type=row['DATA_TYPE'],
                is_nullable=row['IS_NULLABLE'] == 'YES'
            )
            metadata.columns.append(col)

        # Get primary keys
        cursor.execute("""
            SELECT column_name
            FROM information_schema.table_constraints tc
            JOIN information_schema.key_column_usage kcu
                ON tc.constraint_name = kcu.constraint_name
                AND tc.table_schema = kcu.table_schema
                AND tc.table_name = kcu.table_name
            WHERE tc.table_schema = %s
              AND tc.table_name = %s
              AND tc.constraint_type = 'PRIMARY KEY'
        """, (schema.upper(), table.upper()))

        for row in cursor.fetchall():
            metadata.primary_keys.append(row['COLUMN_NAME'])
            for col in metadata.columns:
                if col.name == row['COLUMN_NAME']:
                    col.is_primary_key = True

        # Get foreign keys
        cursor.execute("""
            SELECT
                kcu.column_name,
                ccu.table_schema || '.' || ccu.table_name AS referenced_table,
                ccu.column_name AS referenced_column
            FROM information_schema.table_constraints tc
            JOIN information_schema.key_column_usage kcu
                ON tc.constraint_name = kcu.constraint_name
            JOIN information_schema.constraint_column_usage ccu
                ON tc.constraint_name = ccu.constraint_name
            WHERE tc.table_schema = %s
              AND tc.table_name = %s
              AND tc.constraint_type = 'FOREIGN KEY'
        """, (schema.upper(), table.upper()))

        for row in cursor.fetchall():
            metadata.foreign_keys.append({
                'column': row['COLUMN_NAME'],
                'references_table': row['REFERENCED_TABLE'],
                'references_column': row['REFERENCED_COLUMN']
            })

            for col in metadata.columns:
                if col.name == row['COLUMN_NAME']:
                    col.is_foreign_key = True
                    col.references_table = row['REFERENCED_TABLE']
                    col.references_column = row['REFERENCED_COLUMN']

        cursor.close()
        return metadata


class SCD2ProcedureGenerator:
    """Generate SCD2 fact load procedures"""

    def __init__(self, fact_metadata: TableMetadata, dimension_metadata: TableMetadata,
                 relationship: FactDimensionRelationship):
        self.fact = fact_metadata
        self.dimension = dimension_metadata
        self.relationship = relationship

    def identify_measure_columns(self) -> List[str]:
        """Identify measure columns (numeric, non-key columns)"""
        measures = []

        numeric_types = ['NUMBER', 'DECIMAL', 'NUMERIC', 'INT', 'INTEGER', 'BIGINT',
                        'SMALLINT', 'TINYINT', 'FLOAT', 'DOUBLE']

        for col in self.fact.columns:
            if col.is_primary_key or col.is_foreign_key:
                continue
            if col.name.upper().endswith('_DATE') or col.name.upper().endswith('_AT'):
                continue
            if col.name.upper().startswith('IS_') or col.data_type.upper() == 'BOOLEAN':
                continue

            if any(dtype in col.data_type.upper() for dtype in numeric_types):
                measures.append(col.name)

        return measures

    def identify_date_columns(self) -> List[str]:
        """Identify date/timestamp columns"""
        date_cols = []

        date_types = ['DATE', 'TIMESTAMP', 'DATETIME']

        for col in self.fact.columns:
            if any(dtype in col.data_type.upper() for dtype in date_types):
                date_cols.append(col.name)

        return date_cols

    def identify_degenerate_dimensions(self) -> List[str]:
        """Identify degenerate dimensions (non-measure, non-key, non-date columns)"""
        degenerate = []

        measures = self.identify_measure_columns()
        dates = self.identify_date_columns()

        for col in self.fact.columns:
            if col.is_primary_key or col.is_foreign_key:
                continue
            if col.name in measures or col.name in dates:
                continue
            if col.name.upper().endswith('_AT') or col.name.upper() == 'INSERTED_AT' or col.name.upper() == 'UPDATED_AT':
                continue

            degenerate.append(col.name)

        return degenerate

    def generate_basic_procedure(self) -> str:
        """Generate basic fact load procedure without late arrival handling"""

        fact_cols = [col for col in self.fact.columns
                    if not col.is_primary_key and col.name.lower() not in ['inserted_at', 'updated_at']]

        select_list = []
        for col in fact_cols:
            if col.name == self.relationship.fact_fk_column:
                select_list.append(f"        p.{self.relationship.dimension_sk} AS {col.name}")
            else:
                select_list.append(f"        o.{col.name}")

        proc = f"""-- ========================================
-- BASIC FACT LOAD PROCEDURE
-- Generated for: {self.fact.full_name}
-- ========================================
CREATE OR REPLACE PROCEDURE {self.fact.schema_name}.load_{self.fact.table_name}()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    rows_processed INTEGER DEFAULT 0;
    stream_count INTEGER DEFAULT 0;
BEGIN

    -- Check if stream has data
    SELECT COUNT(*) INTO :stream_count
    FROM {self.fact.schema_name}.{self.fact.table_name.replace('fact_', '')}_stream;

    IF (stream_count = 0) THEN
        RETURN 'No changes detected in stream';
    END IF;

    -- Insert new facts
    INSERT INTO {self.fact.full_name} (
{',\n'.join(['        ' + col.name for col in fact_cols])}
    )
    SELECT
{',\n'.join(select_list)}
    FROM {self.fact.schema_name}.{self.fact.table_name.replace('fact_', '')}_stream o
    INNER JOIN {self.dimension.full_name} p
        ON o.{self.relationship.fact_business_key} = p.{self.relationship.dimension_business_key}
        AND p.is_current = TRUE;  -- Use current dimension version only

    GET DIAGNOSTICS rows_processed = ROW_COUNT;

    RETURN 'Fact load completed. Rows processed: ' || rows_processed;
END;
$$;
"""
        return proc

    def generate_late_arrival_procedure(self,
                                       fallback_strategy: str = 'three_tier',
                                       include_monitoring: bool = True) -> str:
        """Generate procedure with late arrival handling"""

        fact_cols = [col for col in self.fact.columns
                    if not col.is_primary_key and col.name.lower() not in ['inserted_at', 'updated_at']]

        # Build select list with late arrival tracking
        select_list = []
        for col in fact_cols:
            if col.name == self.relationship.fact_fk_column:
                if fallback_strategy == 'three_tier':
                    select_list.append(f"""        COALESCE(
            p_exact.{self.relationship.dimension_sk},
            p_first.{self.relationship.dimension_sk},
            p_current.{self.relationship.dimension_sk}
        ) AS {col.name}""")
                else:
                    select_list.append(f"        p_exact.{self.relationship.dimension_sk} AS {col.name}")

            elif col.name == 'is_late_arriving':
                select_list.append(f"        o.is_late_arriving")

            elif col.name == 'days_late':
                select_list.append(f"        DATEDIFF(day, o.{self.relationship.fact_date_column}, o.received_date) AS days_late")

            elif col.name == 'dimension_version_match':
                if fallback_strategy == 'three_tier':
                    select_list.append(f"""        CASE
            WHEN p_exact.{self.relationship.dimension_sk} IS NOT NULL THEN 'exact'
            WHEN p_first.{self.relationship.dimension_sk} IS NOT NULL THEN 'first_version_fallback'
            WHEN p_current.{self.relationship.dimension_sk} IS NOT NULL THEN 'current_version_fallback'
            ELSE 'missing'
        END AS dimension_version_match""")
                else:
                    select_list.append(f"""        CASE
            WHEN p_exact.{self.relationship.dimension_sk} IS NULL THEN 'missing'
            WHEN o.{self.relationship.fact_date_column} >= p_exact.{self.relationship.dimension_valid_from}
                 AND o.{self.relationship.fact_date_column} < p_exact.{self.relationship.dimension_valid_to} THEN 'exact'
            ELSE 'interpolated'
        END AS dimension_version_match""")

            elif col.name == 'processed_date':
                select_list.append(f"        CURRENT_TIMESTAMP() AS processed_date")

            else:
                select_list.append(f"        o.{col.name}")

        # Build join clauses
        if fallback_strategy == 'three_tier':
            join_clauses = f"""    FROM {self.fact.schema_name}.{self.fact.table_name.replace('fact_', '')}_stream o

    -- Strategy 1: Exact temporal match
    LEFT JOIN {self.dimension.full_name} p_exact
        ON o.{self.relationship.fact_business_key} = p_exact.{self.relationship.dimension_business_key}
        AND o.{self.relationship.fact_date_column} >= p_exact.{self.relationship.dimension_valid_from}
        AND o.{self.relationship.fact_date_column} < p_exact.{self.relationship.dimension_valid_to}

    -- Strategy 2: First known version (for orders before dimension tracking)
    LEFT JOIN (
        SELECT {self.relationship.dimension_business_key}, MIN({self.relationship.dimension_valid_from}) AS first_valid_from
        FROM {self.dimension.full_name}
        GROUP BY {self.relationship.dimension_business_key}
    ) first_dates ON o.{self.relationship.fact_business_key} = first_dates.{self.relationship.dimension_business_key}
    LEFT JOIN {self.dimension.full_name} p_first
        ON o.{self.relationship.fact_business_key} = p_first.{self.relationship.dimension_business_key}
        AND p_first.{self.relationship.dimension_valid_from} = first_dates.first_valid_from
        AND p_exact.{self.relationship.dimension_sk} IS NULL

    -- Strategy 3: Current version (last resort)
    LEFT JOIN {self.dimension.full_name} p_current
        ON o.{self.relationship.fact_business_key} = p_current.{self.relationship.dimension_business_key}
        AND p_current.is_current = TRUE
        AND p_exact.{self.relationship.dimension_sk} IS NULL
        AND p_first.{self.relationship.dimension_sk} IS NULL"""
        else:
            join_clauses = f"""    FROM {self.fact.schema_name}.{self.fact.table_name.replace('fact_', '')}_stream o
    LEFT JOIN {self.dimension.full_name} p_exact
        ON o.{self.relationship.fact_business_key} = p_exact.{self.relationship.dimension_business_key}
        AND o.{self.relationship.fact_date_column} >= p_exact.{self.relationship.dimension_valid_from}
        AND o.{self.relationship.fact_date_column} < p_exact.{self.relationship.dimension_valid_to}"""

        # Build monitoring section
        monitoring = ""
        if include_monitoring:
            monitoring = """
    -- Count late arrivals
    SELECT COUNT(*) INTO late_arrivals
    FROM {fact_table}
    WHERE is_late_arriving = TRUE
      AND processed_date >= DATEADD(minute, -5, CURRENT_TIMESTAMP());

    -- Count dimension misses
    SELECT COUNT(*) INTO dimension_misses
    FROM {fact_table}
    WHERE dimension_version_match = 'missing'
      AND processed_date >= DATEADD(minute, -5, CURRENT_TIMESTAMP());

    RETURN 'Processed: ' || rows_processed ||
           ' | Late arrivals: ' || late_arrivals ||
           ' | Dimension misses: ' || dimension_misses;""".format(fact_table=self.fact.full_name)
        else:
            monitoring = """
    RETURN 'Fact load completed. Rows processed: ' || rows_processed;"""

        declare_section = "    rows_processed INTEGER DEFAULT 0;\n    stream_count INTEGER DEFAULT 0;"
        if include_monitoring:
            declare_section += "\n    late_arrivals INTEGER DEFAULT 0;\n    dimension_misses INTEGER DEFAULT 0;"

        proc = f"""-- ========================================
-- LATE-ARRIVING FACT LOAD PROCEDURE
-- Generated for: {self.fact.full_name}
-- Dimension: {self.dimension.full_name}
-- Fallback Strategy: {fallback_strategy}
-- ========================================
CREATE OR REPLACE PROCEDURE {self.fact.schema_name}.load_{self.fact.table_name}_with_late_arrivals()
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
{declare_section}
BEGIN

    -- Check if stream has data
    SELECT COUNT(*) INTO :stream_count
    FROM {self.fact.schema_name}.{self.fact.table_name.replace('fact_', '')}_stream;

    IF (stream_count = 0) THEN
        RETURN 'No changes detected in stream';
    END IF;

    -- Main insert with temporal dimension lookup
    INSERT INTO {self.fact.full_name} (
{',\n'.join(['        ' + col.name for col in fact_cols])}
    )
    SELECT
{',\n'.join(select_list)}
{join_clauses};

    GET DIAGNOSTICS rows_processed = ROW_COUNT;
{monitoring}
END;
$$;
"""
        return proc

    def generate_correction_procedure(self) -> str:
        """Generate procedure to correct mismatched dimensions"""

        fact_table = self.fact.full_name
        dim_table = self.dimension.full_name
        fk_col = self.relationship.fact_fk_column
        fact_bk = self.relationship.fact_business_key
        dim_sk = self.relationship.dimension_sk
        dim_bk = self.relationship.dimension_business_key
        fact_date = self.relationship.fact_date_column
        dim_vf = self.relationship.dimension_valid_from
        dim_vt = self.relationship.dimension_valid_to

        proc = f"""-- ========================================
-- LATE-ARRIVAL CORRECTION PROCEDURE
-- Corrects facts that were loaded with wrong dimension version
-- ========================================
CREATE OR REPLACE PROCEDURE {self.fact.schema_name}.correct_late_arrival_dimension_{self.fact.table_name}(
    p_fact_id INTEGER
)
RETURNS STRING
LANGUAGE SQL
AS
$$
DECLARE
    current_dim_key INTEGER;
    correct_dim_key INTEGER;
    fact_pk_col VARCHAR := '{self.fact.primary_keys[0] if self.fact.primary_keys else 'order_key'}';
BEGIN

    -- Get current dimension key
    EXECUTE IMMEDIATE
        'SELECT {fk_col} FROM {fact_table} WHERE ' || fact_pk_col || ' = ?'
        INTO current_dim_key
        USING (p_fact_id);

    -- Find correct dimension key based on business date
    SELECT p.{dim_sk} INTO correct_dim_key
    FROM {fact_table} f
    JOIN {dim_table} p
        ON f.{fact_bk} = p.{dim_bk}
        AND f.{fact_date} >= p.{dim_vf}
        AND f.{fact_date} < p.{dim_vt}
    WHERE f.' || fact_pk_col || ' = p_fact_id;

    IF (correct_dim_key IS NULL) THEN
        RETURN 'No valid dimension version found for fact ' || p_fact_id;
    END IF;

    IF (current_dim_key = correct_dim_key) THEN
        RETURN 'Fact ' || p_fact_id || ' already has correct dimension';
    END IF;

    -- Update with correct dimension
    EXECUTE IMMEDIATE
        'UPDATE {fact_table}
         SET original_product_key = ?,
             {fk_col} = ?,
             dimension_version_match = ''exact'',
             reprocessed_count = reprocessed_count + 1,
             updated_at = CURRENT_TIMESTAMP()
         WHERE ' || fact_pk_col || ' = ?'
        USING (current_dim_key, correct_dim_key, p_fact_id);

    RETURN 'Corrected fact ' || p_fact_id ||
           ' from dimension_key ' || current_dim_key ||
           ' to ' || correct_dim_key;
END;
$$;
"""
        return proc

    def generate_monitoring_queries(self) -> str:
        """Generate data quality and monitoring queries"""

        queries = f"""-- ========================================
-- MONITORING & DATA QUALITY QUERIES
-- For: {self.fact.full_name}
-- ========================================

-- Late arrival statistics
SELECT
    DATE_TRUNC('day', received_date) AS received_day,
    COUNT(*) AS total_orders,
    SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
    AVG(days_late) AS avg_days_late,
    MAX(days_late) AS max_days_late,
    SUM(CASE WHEN dimension_version_match = 'exact' THEN 1 ELSE 0 END) AS exact_matches,
    SUM(CASE WHEN dimension_version_match LIKE '%fallback%' THEN 1 ELSE 0 END) AS fallback_matches,
    SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) AS missing_dimensions
FROM {self.fact.full_name}
GROUP BY DATE_TRUNC('day', received_date)
ORDER BY received_day DESC;

-- Dimension version distribution
SELECT
    dimension_version_match,
    COUNT(*) AS fact_count,
    AVG(days_late) AS avg_days_late,
    MIN(order_date) AS earliest_order,
    MAX(order_date) AS latest_order
FROM {self.fact.full_name}
WHERE is_late_arriving = TRUE
GROUP BY dimension_version_match
ORDER BY fact_count DESC;

-- Alert on anomalies
WITH metrics AS (
    SELECT
        COUNT(*) AS total_recent,
        SUM(CASE WHEN is_late_arriving THEN 1 ELSE 0 END) AS late_arrivals,
        SUM(CASE WHEN days_late > 30 THEN 1 ELSE 0 END) AS very_late,
        SUM(CASE WHEN dimension_version_match = 'missing' THEN 1 ELSE 0 END) AS missing_dims
    FROM {self.fact.full_name}
    WHERE processed_date >= DATEADD(hour, -24, CURRENT_TIMESTAMP())
)
SELECT
    CASE
        WHEN late_arrivals::FLOAT / NULLIF(total_recent, 0) > 0.10
            THEN 'ALERT: >10% late arrivals'
        WHEN very_late > 0
            THEN 'WARNING: Orders >30 days late'
        WHEN missing_dims > 0
            THEN 'ERROR: Missing dimension references'
        ELSE 'OK'
    END AS status,
    total_recent,
    late_arrivals,
    very_late,
    missing_dims,
    ROUND(late_arrivals::FLOAT / NULLIF(total_recent, 0) * 100, 2) AS late_pct
FROM metrics;
"""
        return queries


def main():
    """Main execution function"""

    parser = argparse.ArgumentParser(description='Generate SCD2 Fact Load Procedures')
    parser.add_argument('--config', required=True, help='Configuration YAML file')
    parser.add_argument('--output', default='generated_procedures.sql', help='Output SQL file')
    parser.add_argument('--mode', choices=['ddl', 'snowflake'], default='ddl',
                       help='Extract metadata from DDL files or Snowflake directly')

    args = parser.parse_args()

    # Load configuration
    with open(args.config, 'r') as f:
        config = yaml.safe_load(f)

    output_sql = []

    if args.mode == 'ddl':
        # Parse from DDL files
        fact_ddl_path = Path(config['fact_table']['ddl_file'])
        dim_ddl_path = Path(config['dimension_table']['ddl_file'])

        with open(fact_ddl_path, 'r') as f:
            fact_ddl = f.read()

        with open(dim_ddl_path, 'r') as f:
            dim_ddl = f.read()

        parser = DDLParser()
        fact_metadata = parser.parse_create_table(fact_ddl)
        dim_metadata = parser.parse_create_table(dim_ddl)

    else:
        # Extract from Snowflake
        extractor = SnowflakeMetadataExtractor(config['snowflake'])
        extractor.connect()

        fact_metadata = extractor.get_table_metadata(
            config['fact_table']['schema'],
            config['fact_table']['name']
        )

        dim_metadata = extractor.get_table_metadata(
            config['dimension_table']['schema'],
            config['dimension_table']['name']
        )

        extractor.close()

    # Create relationship
    relationship = FactDimensionRelationship(
        fact_table=fact_metadata.full_name,
        dimension_table=dim_metadata.full_name,
        fact_fk_column=config['relationship']['fact_fk_column'],
        fact_business_key=config['relationship']['fact_business_key'],
        dimension_sk=config['relationship']['dimension_sk'],
        dimension_business_key=config['relationship']['dimension_business_key'],
        dimension_valid_from=config['relationship']['dimension_valid_from'],
        dimension_valid_to=config['relationship']['dimension_valid_to'],
        fact_date_column=config['relationship']['fact_date_column']
    )

    # Generate procedures
    generator = SCD2ProcedureGenerator(fact_metadata, dim_metadata, relationship)

    output_sql.append("-- " + "="*70)
    output_sql.append("-- GENERATED SCD2 FACT LOAD PROCEDURES")
    output_sql.append(f"-- Generated: {Path(__file__).name}")
    output_sql.append(f"-- Fact: {fact_metadata.full_name}")
    output_sql.append(f"-- Dimension: {dim_metadata.full_name}")
    output_sql.append("-- " + "="*70)
    output_sql.append("")

    # Basic procedure
    output_sql.append(generator.generate_basic_procedure())
    output_sql.append("")

    # Late arrival procedure
    output_sql.append(generator.generate_late_arrival_procedure(
        fallback_strategy=config.get('fallback_strategy', 'three_tier'),
        include_monitoring=config.get('include_monitoring', True)
    ))
    output_sql.append("")

    # Correction procedure
    output_sql.append(generator.generate_correction_procedure())
    output_sql.append("")

    # Monitoring queries
    output_sql.append(generator.generate_monitoring_queries())

    # Write output
    output_path = Path(args.output)
    with open(output_path, 'w') as f:
        f.write('\n'.join(output_sql))

    print(f"[OK] Generated procedures written to: {output_path}")
    print(f"  - Basic load procedure")
    print(f"  - Late-arrival load procedure")
    print(f"  - Correction procedure")
    print(f"  - Monitoring queries")


if __name__ == '__main__':
    main()
