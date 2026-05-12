{{
  config(materialized = 'table')
}}

/*
  Business question 2: Top 10 products by count of accepted transactions.

  Groups by product_sku (canonical key). MAX(product_name) surfaces a display
  label since names can change over time while the SKU stays stable.
*/

select
    product_sku,
    -- MAX() picks one display name per SKU; names can change, SKU is the stable key.
    max(product_name)          as product_name,
    max(category_name)         as category_name,
    count(transaction_id)      as total_transactions,
    sum(amount)                as total_revenue,
    rank() over (
        order by count(transaction_id) desc
    )                          as sales_rank

from {{ ref('int_transactions_enriched') }}

where status = 'accepted'

group by
    product_sku

qualify sales_rank <= 10

order by sales_rank
