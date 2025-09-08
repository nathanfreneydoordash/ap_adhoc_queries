WITH smart_campaigns AS (
    SELECT campaign_id,
        MIN(campaign_start_time)::DATE AS campaign_start_date,
        MAX(LEAST(campaign_end_time::DATE, CURRENT_DATE)) AS campaign_end_date
    FROM proddb.public.fact_campaign_membership_promotion
    WHERE template_id = 'smart'
    GROUP BY 1
),
campaign_dates AS (
  SELECT
      sc.campaign_id,
      sc.campaign_start_date,
      COALESCE(sc.campaign_end_date, CURRENT_DATE) AS campaign_end_date,
      DATEADD('day', x.value::int, sc.campaign_start_date) AS campaign_date
  FROM smart_campaigns sc,
       LATERAL FLATTEN(
         input => ARRAY_GENERATE_RANGE(
           0,
           DATEDIFF('day', sc.campaign_start_date, COALESCE(sc.campaign_end_date, CURRENT_DATE)) + 1
         )
       ) x
),
smart_campaign_stores AS (
    SELECT DISTINCT campaign_id, entity_id AS store_id
    FROM proddb.public.fact_campaign_membership_promotion
    WHERE template_id = 'smart'
        AND membership_type = 'MEMBERSHIP_ENTITY_TYPE_STORE'
        AND campaign_start_time < CURRENT_DATE - 1
),
relevant_businesses AS (
    SELECT DISTINCT business_id
    FROM edw.invoice.fact_promotion_deliveries fpd
        INNER JOIN smart_campaign_stores scs ON fpd.store_id = scs.store_id
),
base_deliveries AS (
    SELECT delivery_id, created_at, active_date, active_date_utc,
        store_id, fpd.business_id AS business_id, business_name,
        subtotal, gov, variable_profit, promotion_id, campaign_id,
        CONVERT_TIMEZONE('UTC','US/Pacific', fpd.created_at) AS created_at_pst_ts,
        CONVERT_TIMEZONE('UTC','US/Pacific', fpd.created_at)::DATE AS created_at_pst_dt
    FROM edw.invoice.fact_promotion_deliveries fpd
        INNER JOIN relevant_businesses rb ON fpd.business_id = rb.business_id
),
source AS (
    SELECT business_id, business_name, active_date, created_at_pst_dt,
        bd.campaign_id AS campaign_id, campaign_start_date, campaign_end_date,
        SUM(subtotal)/100.0 AS sales
    FROM base_deliveries bd
        LEFT JOIN smart_campaigns sc ON bd.campaign_id = sc.campaign_id
    WHERE created_at_pst_dt >= '2025-07-01'
    GROUP BY 1, 2, 3, 4, 5, 6, 7
),
smart_campaign_orders_by_day AS (
    SELECT cd.campaign_id AS campaign_id,
        cd.campaign_start_date AS campaign_start_date,
        cd.campaign_end_date AS campaign_end_date,
        campaign_date, active_date, business_id, business_name, created_at_pst_dt,
        COALESCE(sales, 0) AS sales
    FROM campaign_dates cd
        LEFT JOIN source s ON cd.campaign_id = s.campaign_id
                            AND cd.campaign_date = s.active_date
),
other_orders_by_day AS (
    SELECT business_id,
        active_date, SUM(COALESCE(sales, 0)) AS sales
    FROM campaign_dates cd
        RIGHT JOIN source s ON cd.campaign_id = s.campaign_id
                            AND cd.campaign_date = s.active_date
    WHERE s.campaign_id IS NULL
    GROUP BY 1, 2
),
combo AS (
    SELECT sc.business_id AS business_id, business_name,
        sc.campaign_id AS campaign_id,
        sc.campaign_start_date AS campaign_start_date,
        sc.campaign_end_date AS campaign_end_date,
        campaign_date, sc.active_date AS active_date,
        created_at_pst_dt,
        sc.sales AS smart_campaign_sales,
        COALESCE(o.sales, 0) AS other_sales,
        sc.sales + COALESCE(o.sales, 0) AS total_sales
    FROM smart_campaign_orders_by_day sc
        LEFT JOIN other_orders_by_day o ON sc.business_id = o.business_id
                                        AND sc.campaign_date = o.active_date
)

SELECT *
FROM combo
