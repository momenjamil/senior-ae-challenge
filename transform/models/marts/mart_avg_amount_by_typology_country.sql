{{
  config(materialized = 'table')
}}

/*
  Business question 3: Average accepted transaction amount per store typology
  and country. store_count and total_transactions provide statistical context
  alongside the average.
*/

select
    store_typology,
    store_country,
    count(distinct store_id)   as store_count,
    count(transaction_id)      as total_transactions,
    avg(amount)                as avg_transaction_amount

from {{ ref('int_transactions_enriched') }}

where status = 'accepted'

group by
    store_typology,
    store_country

order by
    store_typology,
    store_country
