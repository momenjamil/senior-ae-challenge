{{
  config(materialized = 'view')
}}

{#
  Production note: promote to incremental keyed on transacted_at with a
  3-day lookback window to handle late-arriving records:
    where transacted_at >= (select max(transacted_at) from {{ this }})
                           - interval '3 days'
  Partition key for cloud warehouses: date_trunc('day', transacted_at)
  Cluster key: device_id (most mart joins start from device)
#}

/*
  Staging model for transactions.

  Source: raw.transactions
  Renames happened_at → transacted_at, casts all fields to correct types,
  and excludes PII (card_number, cvv). All transaction statuses are retained.
*/

with source as (

    select * from {{ source('raw', 'transactions') }}

),

renamed as (

    select
        -- keys
        cast(id        as integer)       as transaction_id,
        cast(device_id as integer)       as device_id,

        -- product
        product_name,
        -- product_sku is stored as VARCHAR — the source data contains a mix of
        -- numeric-looking values (e.g. '3770009015048') and prefixed strings
        -- (e.g. 'v3770009015028'). Casting to a string type preserves all values.
        cast(product_sku as varchar)     as product_sku,
        category_name,

        -- financials
        cast(amount as decimal(10, 2))   as amount,
        status,

        -- timestamps
        -- transacted_at = when the payment happened (primary business timestamp)
        -- record_created_at = when the row was written to the system (audit use only)
        cast(happened_at  as timestamp)  as transacted_at,
        cast(created_at   as timestamp)  as record_created_at

        -- card_number and cvv intentionally excluded — PII, no analytical value

    from source

)

select * from renamed
