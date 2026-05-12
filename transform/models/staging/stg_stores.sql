{{
  config(materialized = 'view')
}}

{#
  Production note: promote to incremental keyed on store_created_at once the
  source system emits a reliable updated_at field.
  Snowflake: add CLUSTER BY (store_id) — assuming this dimension grows to
  billions of rows where full scans become costly and join pruning on store_id
  provides meaningful savings.
#}

/*
  Staging model for stores.

  Responsibility: rename columns to consistent conventions, cast every field
  to its correct SQL type, and surface clean data for all downstream models.
  No business logic lives here — this model is a direct, typed representation
  of the raw source.

  Source: raw.stores (full-refresh snapshot of current store state)
  History: use the snp_stores snapshot when you need past attribute values.
*/

with source as (

    select * from {{ source('raw', 'stores') }}

),

renamed as (

    select
        -- keys
        cast(id          as integer)  as store_id,
        cast(customer_id as integer)  as customer_id,

        -- attributes
        name                          as store_name,
        address                       as store_address,
        city                          as store_city,
        country                       as store_country,
        typology                      as store_typology,

        -- timestamps
        cast(created_at as timestamp) as store_created_at

    from source

)

select * from renamed
