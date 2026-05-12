/*
  Singular test: all five device types (1–5) must appear in the mart with at
  least one accepted transaction each.

  Why this matters:
    A missing device type is a silent failure — it won't raise an error during
    the dbt run, but it means the mart is reporting an incomplete picture of
    device usage. Root causes could be:
      - A join failure in int_transactions_enriched silently dropping rows
      - A device type that exists in the devices table but has no accepted
        transactions (possible data quality issue upstream worth investigating)

  This test returns one row per missing device type. dbt treats any returned
  rows as a failure, making the gap immediately visible.
*/

with expected_device_types as (

    select device_type
    from (values (1), (2), (3), (4), (5)) as t(device_type)

),

actual_device_types as (

    select device_type
    from {{ ref('mart_transaction_pct_by_device_type') }}
    where transaction_count > 0

)

select e.device_type as missing_device_type
from expected_device_types e
left join actual_device_types a on e.device_type = a.device_type
where a.device_type is null
