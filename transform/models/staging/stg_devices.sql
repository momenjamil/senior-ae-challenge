{{
  config(materialized = 'view')
}}

{#
  Production note: promote to incremental keyed on a device updated_at field
  once the source system provides one.
  Snowflake: add CLUSTER BY (device_id) — assuming this dimension grows to
  billions of rows where full scans become costly and join pruning on device_id
  provides meaningful savings.
#}

/*
  Staging model for devices.

  Casts numeric fields from the raw floating-point representation (Excel
  stores all numbers as doubles) to proper integer types. No other
  transformation is needed — devices is a simple lookup table.

  Source: raw.devices (full-refresh snapshot of current device state)
  History: use the snp_devices snapshot when you need past store assignments.
*/

with source as (

    select * from {{ source('raw', 'devices') }}

),

renamed as (

    select
        cast(id       as integer) as device_id,
        cast(type     as integer) as device_type,
        cast(store_id as integer) as store_id

    from source

)

select * from renamed
