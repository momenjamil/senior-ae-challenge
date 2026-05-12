{#
  Clustering/partitioning is target-aware — activates on the right warehouse
  and resolves to none (ignored) on DuckDB.

  Snowflake: cluster_by re-sorts micro-partitions so queries filtering on
  transacted_at or aggregating by store_id prune the maximum number of
  micro-partitions. to_date() coerces the timestamp to a date key so
  Snowflake clusters on day boundaries, not milliseconds.

  BigQuery: partition_by splits the table into daily physical segments.
  Daily granularity is chosen over monthly because payment queries almost
  always filter to a specific day or short range — daily partitions ensure
  exactly one partition is scanned. cluster_by within each partition on
  store_id further reduces bytes read for store-level aggregations.

  DuckDB: no DDL needed — columnar zone maps (min/max per ~120K-row chunk)
  provide equivalent pruning automatically on every column.
#}
{{
  config(
    materialized     = 'incremental',
    unique_key       = 'transaction_id',
    on_schema_change = 'fail',

    cluster_by   = ['to_date(transacted_at)', 'store_id']
      if target.type == 'snowflake' else none,

    partition_by = {
      'field'       : 'transacted_at',
      'data_type'   : 'timestamp',
      'granularity' : 'day'
    } if target.type == 'bigquery' else none
  )
}}

/*
  Intermediate model — joins transactions → devices → stores once so no mart
  needs to repeat that logic. All transaction statuses are retained.

  Incremental strategy:
    Builds in full on the first run. Subsequent runs re-process the last N days
    (default 3, override with --vars '{"incremental_lookback_days": 7}') to
    catch late-arriving records.

    unique_key = transaction_id triggers DELETE + INSERT: existing rows for the
    same transaction_id are replaced, allowing source corrections to propagate
    without creating duplicates.
*/

with transactions as (

    select * from {{ ref('stg_transactions') }}

    {% if is_incremental() %}
    where transacted_at >= (
        select max(transacted_at) - interval '{{ var("incremental_lookback_days", 3) }} days'
        from {{ this }}
    )
    {% endif %}

),

devices as (

    select * from {{ ref('stg_devices') }}

),

stores as (

    select * from {{ ref('stg_stores') }}

),

enriched as (

    select
        -- transaction identifiers
        t.transaction_id,
        t.device_id,

        -- product
        t.product_name,
        t.product_sku,
        t.category_name,

        -- financials
        t.amount,
        t.status,

        -- timestamps
        t.transacted_at,
        t.record_created_at,

        -- device context
        d.device_type,

        -- store context
        s.store_id,
        s.store_name,
        s.store_city,
        s.store_country,
        s.store_typology,
        s.customer_id,
        s.store_created_at

    from transactions t
    inner join devices d on t.device_id = d.device_id
    inner join stores  s on d.store_id  = s.store_id

)

select * from enriched
