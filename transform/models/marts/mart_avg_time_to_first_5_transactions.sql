{{
  config(materialized = 'table')
}}

/*
  Business question 5: Average time from store registration to its 5th
  accepted transaction, across all qualifying stores.

  Methodology:
    1. Rank each store's accepted transactions by transacted_at ascending.
    2. Pick rank = 5 to get the timestamp of the 5th accepted transaction.
    3. Compute elapsed time from store_created_at to that timestamp.
    4. Average across qualifying stores (>= 5 accepted transactions).

  Per-store detail and overall averages are returned in the same result set
  via window columns.
*/

with ranked_transactions as (

    select
        store_id,
        store_name,
        store_created_at,
        transacted_at,
        row_number() over (
            partition by store_id
            order by transacted_at asc
        ) as txn_rank

    from {{ ref('int_transactions_enriched') }}

    where status = 'accepted'

),

fifth_transaction as (

    -- One row per store: the timestamp of that store's 5th accepted transaction.
    -- Stores with fewer than 5 accepted transactions are naturally excluded
    -- because txn_rank = 5 never appears for them.
    select
        store_id,
        store_name,
        store_created_at,
        transacted_at as fifth_transacted_at

    from ranked_transactions

    where txn_rank = 5

),

time_to_fifth as (

    select
        store_id,
        store_name,
        store_created_at,
        fifth_transacted_at,

        -- Hours as the base unit — precise enough for stores that ramp up
        -- quickly and easy to convert to days for slower ones.
        round(
            extract(epoch from (fifth_transacted_at - store_created_at)) / 3600.0,
            1
        ) as hours_to_fifth_transaction,

        round(
            extract(epoch from (fifth_transacted_at - store_created_at)) / 86400.0,
            1
        ) as days_to_fifth_transaction

    from fifth_transaction

)

select
    store_id,
    store_name,
    store_created_at,
    fifth_transacted_at,
    hours_to_fifth_transaction,
    days_to_fifth_transaction,

    -- Overall summary columns included as window aggregates so a single
    -- query returns both per-store detail and the summary KPI in every row.
    round(avg(hours_to_fifth_transaction) over (), 1) as avg_hours_across_all_stores,
    round(avg(days_to_fifth_transaction)  over (), 1) as avg_days_across_all_stores,
    count(*)                              over ()     as qualifying_store_count

from time_to_fifth

order by hours_to_fifth_transaction asc
