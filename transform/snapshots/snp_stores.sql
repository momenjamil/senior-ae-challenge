/*
  SCD Type 4 snapshot for stores.

  What this does:
    Every time dbt snapshot runs, it compares the current raw.stores table
    against what was stored here previously. If any column changed for a store
    (e.g. typology went from Restaurant to Hotel), dbt closes the old row by
    setting dbt_valid_to to now, and inserts a new row with the updated values.
    Rows that have not changed are left untouched.

  This gives us two things:
    1. A full audit trail of every attribute change for every store.
    2. The ability to answer historical questions like "what was this store's
       typology when this transaction happened in January 2023?" by joining
       on a date range instead of just the store_id.

  Key columns added by dbt:
    dbt_scd_id       — surrogate key for each historical version
    dbt_valid_from   — when this version became active
    dbt_valid_to     — when this version was superseded (null = still current)
    dbt_is_current_flag — true if this is the latest version
*/

{#
  Production note (Snowflake): add CLUSTER BY (id) so point lookups by store_id
  prune micro-partitions efficiently. If historical range queries are frequent,
  also consider partitioning by DATE(dbt_valid_from) to prune by version date.
  This table grows continuously as store attributes change — clustering becomes
  meaningful at scale.
#}

{% snapshot snp_stores %}

{{
  config(
    target_schema = 'snapshots',
    unique_key    = 'id',
    strategy      = 'check',
    check_cols    = ['name', 'address', 'city', 'country', 'typology', 'customer_id']
  )
}}

select
    cast(id          as integer)   as id,
    cast(customer_id as integer)   as customer_id,
    name,
    address,
    city,
    country,
    typology,
    cast(created_at  as timestamp) as store_created_at,
    cast(current_timestamp as timestamp) as _ingested_at

from {{ source('raw', 'stores') }}

{% endsnapshot %}
