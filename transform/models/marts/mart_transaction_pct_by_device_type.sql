{{
  config(materialized = 'table')
}}

/*
  Business question 4: Percentage of accepted transactions per device type.

  A window function computes the grand total in one pass, avoiding a
  self-join or separate CTE for the denominator.
*/

select
    device_type,
    count(transaction_id)                              as transaction_count,
    round(
        count(transaction_id) * 100.0
        / sum(count(transaction_id)) over (),
        2
    )                                                  as transaction_pct

from {{ ref('int_transactions_enriched') }}

where status = 'accepted'

group by device_type

order by device_type
