-- ============================================================================
-- Proyecto: Predicción de Retrasos en Entregas de E-Commerce (Olist)
-- Objetivo: Construir tabla analítica maestra (1 fila = 1 pedido entregado)
-- Motor: DuckDB SQL
-- ============================================================================

WITH geo_agg AS (
    -- 1. Un solo punto promedio (lat, lng) por código postal para evitar duplicados
    SELECT
        geolocation_zip_code_prefix AS zip_code,
        AVG(geolocation_lat) AS lat,
        AVG(geolocation_lng) AS lng
    FROM read_csv_auto('data/raw/olist_geolocation_dataset.csv')
    GROUP BY geolocation_zip_code_prefix
),

items_agg AS (
    -- 2. Agregación de ítems y productos a nivel de pedido
    SELECT
        oi.order_id,
        COUNT(*) AS total_items,
        COUNT(DISTINCT oi.seller_id) AS n_sellers,
        SUM(oi.price) AS total_price,
        SUM(oi.freight_value) AS total_freight,
        SUM(oi.freight_value) / NULLIF(SUM(oi.price), 0) AS freight_ratio,
        SUM(p.product_weight_g) AS total_weight_g,
        SUM(p.product_length_cm * p.product_height_cm * p.product_width_cm) AS total_volume_cm3,
        -- Tomamos vendedor y categoría del ítem más caro del pedido
        arg_max(oi.seller_id, oi.price) AS main_seller_id,
        arg_max(
            COALESCE(t.product_category_name_english, p.product_category_name, 'unknown'),
            oi.price
        ) AS main_category
    FROM read_csv_auto('data/raw/olist_order_items_dataset.csv') oi
    LEFT JOIN read_csv_auto('data/raw/olist_products_dataset.csv') p
        ON oi.product_id = p.product_id
    LEFT JOIN read_csv_auto('data/raw/product_category_name_translation.csv') t
        ON p.product_category_name = t.product_category_name
    GROUP BY oi.order_id
),

payments_agg AS (
    -- 3. Agregación de pagos por pedido
    SELECT
        order_id,
        SUM(payment_value) AS total_payment_value,
        MAX(payment_installments) AS max_installments,
        COUNT(*) AS n_payments,
        arg_max(payment_type, payment_value) AS main_payment_type
    FROM read_csv_auto('data/raw/olist_order_payments_dataset.csv')
    GROUP BY order_id
),

reviews_agg AS (
    -- 4. Calificación del cliente (SOLO para análisis EDA de negocio, NO usar como feature)
    SELECT
        order_id,
        AVG(review_score) AS review_score
    FROM read_csv_auto('data/raw/olist_order_reviews_dataset.csv')
    GROUP BY order_id
),

base_orders AS (
    -- 5. Cruce maestro de tablas y cálculo de variables base y target
    SELECT
        o.order_id,
        o.customer_id,
        c.customer_unique_id,
        i.main_seller_id,

        -- Fechas clave
        CAST(o.order_purchase_timestamp AS TIMESTAMP) AS purchase_ts,
        CAST(o.order_approved_at AS TIMESTAMP) AS approved_ts,
        CAST(o.order_delivered_customer_date AS TIMESTAMP) AS delivered_ts,
        CAST(o.order_estimated_delivery_date AS TIMESTAMP) AS estimated_ts,

        -- Variable objetivo (Target): 1 si llegó después de la fecha estimada
        CASE
            WHEN o.order_delivered_customer_date > o.order_estimated_delivery_date THEN 1
            ELSE 0
        END AS is_late,

        -- Días reales de retraso (solo para EDA, NO usar como feature)
        EXTRACT(EPOCH FROM (o.order_delivered_customer_date - o.order_estimated_delivery_date)) / 86400.0 AS delay_days,

        -- Variables disponibles AL MOMENTO DE LA APROBACIÓN (Sin Data Leakage)
        EXTRACT(EPOCH FROM (o.order_estimated_delivery_date - o.order_approved_at)) / 86400.0 AS estimated_delivery_days,
        EXTRACT(EPOCH FROM (o.order_approved_at - o.order_purchase_timestamp)) / 3600.0 AS approval_hours,

        -- Variables de ítems y producto
        i.total_items,
        i.n_sellers,
        i.total_price,
        i.total_freight,
        i.freight_ratio,
        i.total_weight_g,
        i.total_volume_cm3,
        i.main_category,

        -- Variables de pago
        pay.total_payment_value,
        pay.max_installments,
        pay.n_payments,
        pay.main_payment_type,

        -- Variables geográficas
        c.customer_state,
        s.seller_state,
        CASE WHEN c.customer_state = s.seller_state THEN 1 ELSE 0 END AS is_same_state,

        -- Distancia Haversine en kilómetros entre vendedor y cliente
        2 * 6371 * asin(
            sqrt(
                LEAST(1.0,
                    power(sin(radians(c_geo.lat - s_geo.lat) / 2), 2) +
                    cos(radians(s_geo.lat)) * cos(radians(c_geo.lat)) *
                    power(sin(radians(c_geo.lng - s_geo.lng) / 2), 2)
                )
            )
        ) AS distance_km,

        -- Reseña (solo para impacto de negocio en EDA)
        rev.review_score

    FROM read_csv_auto('data/raw/olist_orders_dataset.csv') o
    INNER JOIN items_agg i
        ON o.order_id = i.order_id
    LEFT JOIN read_csv_auto('data/raw/olist_customers_dataset.csv') c
        ON o.customer_id = c.customer_id
    LEFT JOIN read_csv_auto('data/raw/olist_sellers_dataset.csv') s
        ON i.main_seller_id = s.seller_id
    LEFT JOIN geo_agg c_geo
        ON c.customer_zip_code_prefix = c_geo.zip_code
    LEFT JOIN geo_agg s_geo
        ON s.seller_zip_code_prefix = s_geo.zip_code
    LEFT JOIN payments_agg pay
        ON o.order_id = pay.order_id
    LEFT JOIN reviews_agg rev
        ON o.order_id = rev.order_id
    WHERE o.order_status = 'delivered'
      AND o.order_delivered_customer_date IS NOT NULL
      AND o.order_approved_at IS NOT NULL
      AND o.order_estimated_delivery_date IS NOT NULL
)

-- 6. Resultado final con historial acumulado del vendedor (Window Functions)
SELECT
    *,
    COUNT(*) OVER (
        PARTITION BY main_seller_id
        ORDER BY purchase_ts, order_id
        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
    ) AS seller_prev_orders,

    AVG(is_late) OVER (
        PARTITION BY main_seller_id
        ORDER BY purchase_ts, order_id
        ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
    ) AS seller_prev_late_rate
FROM base_orders
ORDER BY purchase_ts;