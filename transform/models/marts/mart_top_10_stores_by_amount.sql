{{
  config(materialized = 'table')
}}

/*
  Business question 1: Top 10 stores by total accepted transaction amount.

  QUALIFY filters to the top 10 after ranking, avoiding a subquery or CTE
  just to apply the rank filter.
*/

select
    store_id,
    store_name,
    store_city,
    store_country,
    store_typology,
    count(transaction_id)      as total_transactions,
    sum(amount)                as total_transacted_amount,
    rank() over (
        order by sum(amount) desc
    )                          as amount_rank

from {{ ref('int_transactions_enriched') }}

where status = 'accepted'

group by
    store_id,
    store_name,
    store_city,
    store_country,
    store_typology

qualify amount_rank <= 10

order by amount_rank
