/*
  SCD Type 4 snapshot for devices.

  What this does:
    Tracks every change to a device's store assignment over time. If a device
    is moved from Store A to Store B, dbt closes the old row (sets dbt_valid_to)
    and inserts a new row with the new store_id.

  Usage:
    To attribute a transaction to the store the device belonged to AT THE TIME
    of the transaction, join this snapshot on device_id and filter where
    transacted_at between dbt_valid_from and coalesce(dbt_valid_to, now()).

  Key columns added by dbt:
    dbt_scd_id          — surrogate key for each historical version
    dbt_valid_from      — when this version became active
    dbt_valid_to        — when this version was superseded (null = still current)
    dbt_is_current_flag — true if this is the latest assignment
*/

{#
  Production note (Snowflake): add CLUSTER BY (id) so point lookups by device_id
  prune micro-partitions efficiently. If historical range queries are frequent
  (e.g. attributing transactions to the store a device belonged to at the time),
  also consider partitioning by DATE(dbt_valid_from) to prune by version date.
  This table grows continuously as device reassignments are tracked — clustering
  becomes meaningful at scale.
#}

{% snapshot snp_devices %}

{{
  config(
    target_schema = 'snapshots',
    unique_key    = 'id',
    strategy      = 'check',
    check_cols    = ['store_id', 'type']
  )
}}

select
    cast(id       as integer) as id,
    cast(type     as integer) as device_type,
    cast(store_id as integer) as store_id,
    cast(current_timestamp as timestamp) as _ingested_at

from {{ source('raw', 'devices') }}

{% endsnapshot %}
