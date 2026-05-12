/*
  Singular test: every mart must contain at least one row. An empty mart
  means either the pipeline failed silently or the source data was empty,
  both of which should be treated as a failure.

  This test returns one row per empty mart, which dbt treats as a failure.
  A clean run returns zero rows.
*/

select 'mart_top_10_stores_by_amount' as mart_name
where (select count(*) from {{ ref('mart_top_10_stores_by_amount') }}) = 0

union all

select 'mart_top_10_products_sold'
where (select count(*) from {{ ref('mart_top_10_products_sold') }}) = 0

union all

select 'mart_avg_amount_by_typology_country'
where (select count(*) from {{ ref('mart_avg_amount_by_typology_country') }}) = 0

union all

select 'mart_transaction_pct_by_device_type'
where (select count(*) from {{ ref('mart_transaction_pct_by_device_type') }}) = 0

union all

select 'mart_avg_time_to_first_5_transactions'
where (select count(*) from {{ ref('mart_avg_time_to_first_5_transactions') }}) = 0
