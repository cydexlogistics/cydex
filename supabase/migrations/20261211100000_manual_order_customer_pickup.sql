-- ===================================================================
-- Manual orders: picked up from a vendor or from a customer
--   Some WhatsApp orders don't come from a vendor: a customer asks Cydex to
--   collect something from them (or from wherever they say) and deliver it.
--   admin_log_manual_order now takes the vendor as optional:
--     vendor pickup    (as before) p_vendor_id set; distance from their store
--     customer pickup  p_vendor_id NULL; p_pickup_location is required, with
--                      an optional name and phone for whoever hands it over.
--                      Kept in orders.pickup_address (like Cydex Express), so
--                      the order page and rider see where it was collected.
--                      There's no items value, vendor commission or vendor
--                      wallet credit; the split is delivery fee and service
--                      charge only.
--   The old signature is dropped so the call can't match two functions.
-- See docs/ADMIN.md -> Manual orders.
-- ===================================================================

DROP FUNCTION IF EXISTS public.admin_log_manual_order(TIMESTAMPTZ, UUID, UUID, JSONB, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, NUMERIC, BOOLEAN, BOOLEAN, TEXT, TEXT);

CREATE OR REPLACE FUNCTION public.admin_log_manual_order(
  p_order_date TIMESTAMPTZ,
  p_vendor_id UUID,
  p_rider_id UUID,
  p_location JSONB,
  p_customer_phone TEXT,
  p_delivery_fee NUMERIC,
  p_rider_commission NUMERIC DEFAULT 0,
  p_service_charge NUMERIC DEFAULT 0,
  p_items_amount NUMERIC DEFAULT 0,
  p_vendor_commission NUMERIC DEFAULT 0,
  p_credit_vendor BOOLEAN DEFAULT false,
  p_credit_rider BOOLEAN DEFAULT false,
  p_customer_name TEXT DEFAULT NULL,
  p_note TEXT DEFAULT NULL,
  -- Customer pickup: no vendor; where the rider collected it, and from whom
  p_pickup_location JSONB DEFAULT NULL,
  p_pickup_name TEXT DEFAULT NULL,
  p_pickup_phone TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_fee NUMERIC := round(COALESCE(p_delivery_fee, 0), 2);
  v_rider_cut NUMERIC := round(COALESCE(p_rider_commission, 0), 2);
  v_charge NUMERIC := round(COALESCE(p_service_charge, 0), 2);
  v_items NUMERIC := round(COALESCE(p_items_amount, 0), 2);
  v_vendor_cut NUMERIC := round(COALESCE(p_vendor_commission, 0), 2);
  v_credit_vendor BOOLEAN := COALESCE(p_credit_vendor, false);
  v_credit_rider BOOLEAN := COALESCE(p_credit_rider, false);
  v_phone TEXT := NULLIF(regexp_replace(COALESCE(p_customer_phone, ''), '[^0-9+]', '', 'g'), '');
  v_from_customer BOOLEAN := p_vendor_id IS NULL;
  v_pickup_phone TEXT := NULLIF(regexp_replace(COALESCE(p_pickup_phone, ''), '[^0-9+]', '', 'g'), '');
  v_pickup JSONB;
  v_from_lat FLOAT8;
  v_from_lng FLOAT8;
  v_rider_amount NUMERIC;
  v_vendor_amount NUMERIC;
  v_total NUMERIC;
  v_store public.addresses%ROWTYPE;
  v_km NUMERIC;
  v_vehicle TEXT;
  v_order public.orders%ROWTYPE;
  v_number TEXT;
  v_ref TEXT;
  v_date_text TEXT := to_char(p_order_date AT TIME ZONE 'Africa/Lagos', 'FMDD Mon YYYY');
  v_delivery_id UUID;
BEGIN
  PERFORM public.require_admin();

  IF p_order_date IS NULL THEN
    RAISE EXCEPTION 'Choose the date of the order';
  END IF;
  IF p_order_date > now() + interval '5 minutes' THEN
    RAISE EXCEPTION 'The order date can''t be in the future';
  END IF;
  IF v_from_customer THEN
    IF p_pickup_location IS NULL OR NOT (p_pickup_location ? 'latitude' AND p_pickup_location ? 'longitude')
       OR COALESCE(trim(p_pickup_location ->> 'formatted_address'), '') = '' THEN
      RAISE EXCEPTION 'Choose where the rider picked it up';
    END IF;
    IF v_pickup_phone IS NOT NULL AND length(regexp_replace(v_pickup_phone, '[^0-9]', '', 'g')) NOT BETWEEN 7 AND 15 THEN
      RAISE EXCEPTION 'Enter a valid phone number for the pickup, or leave it empty';
    END IF;
    -- Nothing was bought from a vendor, so there's no items value or vendor share
    IF COALESCE(p_items_amount, 0) <> 0 OR COALESCE(p_vendor_commission, 0) <> 0 OR COALESCE(p_credit_vendor, false) THEN
      RAISE EXCEPTION 'A customer pickup has no vendor: leave the items value and vendor commission empty';
    END IF;
  ELSIF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_vendor_id AND lower(role) = 'vendor') THEN
    RAISE EXCEPTION 'Choose a registered vendor';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_rider_id AND lower(role) = 'rider') THEN
    RAISE EXCEPTION 'Choose a registered rider';
  END IF;
  IF p_location IS NULL OR NOT (p_location ? 'latitude' AND p_location ? 'longitude')
     OR COALESCE(trim(p_location ->> 'formatted_address'), '') = '' THEN
    RAISE EXCEPTION 'Choose the delivery location';
  END IF;
  IF v_phone IS NULL OR length(regexp_replace(v_phone, '[^0-9]', '', 'g')) NOT BETWEEN 7 AND 15 THEN
    RAISE EXCEPTION 'Enter the customer''s phone number';
  END IF;

  IF v_fee < 0 OR v_rider_cut < 0 OR v_charge < 0 OR v_items < 0 OR v_vendor_cut < 0 THEN
    RAISE EXCEPTION 'Amounts can''t be negative';
  END IF;
  IF v_fee > 100000000 OR v_charge > 100000000 OR v_items > 100000000 THEN
    RAISE EXCEPTION 'Amounts must be ₦100,000,000 or less';
  END IF;
  IF v_rider_cut > v_fee THEN
    RAISE EXCEPTION 'Cydex''s commission from the rider can''t be more than the delivery fee';
  END IF;
  IF v_vendor_cut > v_items THEN
    RAISE EXCEPTION 'Cydex''s commission from the vendor can''t be more than the items value';
  END IF;

  v_rider_amount := v_fee - v_rider_cut;
  v_vendor_amount := v_items - v_vendor_cut;
  v_total := v_items + v_fee + v_charge;

  IF v_total <= 0 THEN
    RAISE EXCEPTION 'Enter what the customer paid';
  END IF;
  IF v_credit_vendor AND v_vendor_amount <= 0 THEN
    RAISE EXCEPTION 'There''s nothing to credit the vendor: enter the items value, or untick the vendor''s wallet';
  END IF;
  IF v_credit_rider AND v_rider_amount <= 0 THEN
    RAISE EXCEPTION 'There''s nothing to credit the rider: their share of the delivery fee is ₦0';
  END IF;

  -- Distance from the pickup (the customer's point, or the vendor's store), when
  -- both ends have a location (for the record)
  IF v_from_customer THEN
    v_pickup := public.delivery_point(p_pickup_location, NULLIF(trim(COALESCE(p_pickup_name, '')), ''), v_pickup_phone);
    v_from_lat := (p_pickup_location ->> 'latitude')::float8;
    v_from_lng := (p_pickup_location ->> 'longitude')::float8;
  ELSE
    SELECT * INTO v_store FROM public.addresses
    WHERE profile_id = p_vendor_id ORDER BY is_default DESC, created_at DESC LIMIT 1;
    v_from_lat := v_store.latitude;
    v_from_lng := v_store.longitude;
  END IF;
  IF v_from_lat IS NOT NULL AND v_from_lng IS NOT NULL THEN
    v_km := round((public.distance_m(v_from_lat, v_from_lng,
                                     (p_location ->> 'latitude')::float8, (p_location ->> 'longitude')::float8) / 1000)::numeric, 2);
  END IF;

  SELECT rp.vehicle_type::text INTO v_vehicle FROM public.rider_profiles rp WHERE rp.id = p_rider_id;
  -- Same format as other orders (ORD-YYYYMMDD-XXXXXX), dated when the order happened
  v_number := 'ORD-' || to_char(p_order_date AT TIME ZONE 'Africa/Lagos', 'YYYYMMDD') || '-' || upper(substr(md5(random()::text), 1, 6));
  v_ref := 'MANUAL-' || v_number;

  -- Inserted already delivered and paid: none of the order-flow triggers
  -- (notifications, settlement, rewards, referrals) run, as they fire on updates
  INSERT INTO public.orders (
    order_number, order_type, customer_id, vendor_id, rider_id, status, payment_status, payment_gateway, payment_reference,
    delivery_type, pickup_address, delivery_address, subtotal, delivery_fee, service_charge, total_amount,
    distance_km, special_instructions, rider_vehicle_type, created_at, delivered_at,
    manual_credit_vendor, manual_credit_rider, manual_logged_by
  ) VALUES (
    v_number, 'manual', NULL, p_vendor_id, p_rider_id, 'delivered', 'paid', 'manual', v_ref,
    'standard', v_pickup, public.delivery_point(p_location, NULLIF(trim(COALESCE(p_customer_name, '')), ''), v_phone),
    v_items, v_fee, v_charge, v_total,
    v_km, NULLIF(trim(COALESCE(p_note, '')), ''), v_vehicle, p_order_date, p_order_date,
    v_credit_vendor, v_credit_rider, auth.uid()
  )
  RETURNING * INTO v_order;

  -- The split, dated when the order happened (so it counts in that period)
  INSERT INTO public.payment_holds (
    order_id, payment_reference, total_amount, vendor_amount, rider_amount, platform_fee, status,
    vendor_released_at, rider_released_at, metadata, created_at
  ) VALUES (
    v_order.id, v_ref, v_total, v_vendor_amount, v_rider_amount, v_vendor_cut, 'released',
    CASE WHEN v_credit_vendor THEN now() END, CASE WHEN v_credit_rider THEN now() END,
    jsonb_build_object('manual', true, 'credited_vendor', v_credit_vendor, 'credited_rider', v_credit_rider),
    p_order_date
  );

  -- Vendor's wallet: a sale, like a delivered customer order
  IF v_credit_vendor THEN
    INSERT INTO public.settlements (
      order_id, recipient_id, recipient_type, amount, fee, net_amount, status, payment_reference, settled_at, metadata
    ) VALUES (
      v_order.id, p_vendor_id, 'vendor', v_items, v_vendor_cut, v_vendor_amount, 'completed', v_ref, now(),
      jsonb_build_object('order_number', v_order.order_number, 'manual', true)
    );
    INSERT INTO public.vendor_transactions (
      vendor_id, transaction_id, type, amount, fee, net_amount, status,
      description, reference_id, reference_type, processed_at, metadata
    ) VALUES (
      p_vendor_id, 'VTX-' || v_order.order_number || '-M', 'sale', v_items, v_vendor_cut, v_vendor_amount, 'completed',
      'Order ' || v_order.order_number || ' sale (WhatsApp order, ' || v_date_text || ')',
      v_order.id, 'order', now(),
      jsonb_build_object('order_number', v_order.order_number, 'manual', true)
    );
    INSERT INTO public.vendor_wallet (vendor_id, available_balance, total_earned)
    VALUES (p_vendor_id, v_vendor_amount, v_vendor_amount)
    ON CONFLICT (vendor_id) DO UPDATE
    SET available_balance = vendor_wallet.available_balance + v_vendor_amount,
        total_earned = vendor_wallet.total_earned + v_vendor_amount,
        updated_at = now();

    PERFORM public.notify_user(p_vendor_id, 'manual_order', 'Order added to your wallet',
      '₦' || to_char(v_vendor_amount, 'FM999,999,990.00') || ' for WhatsApp order #' || v_order.order_number
      || ' (' || v_date_text || ') has been added to your wallet.', v_order);
  END IF;

  -- Rider's wallet: a delivery earning, like a delivered in-app order
  IF v_credit_rider THEN
    INSERT INTO public.deliveries (
      order_id, rider_id, status, delivery_fee, rider_earning, delivered_at, pickup_location, delivery_location, actual_distance
    ) VALUES (
      v_order.id, p_rider_id, 'delivered', v_fee, v_rider_amount, p_order_date, v_pickup, v_order.delivery_address, v_km
    )
    RETURNING id INTO v_delivery_id;

    INSERT INTO public.settlements (
      order_id, recipient_id, recipient_type, amount, fee, net_amount, status, payment_reference, settled_at, metadata
    ) VALUES (
      v_order.id, p_rider_id, 'rider', v_fee, v_rider_cut, v_rider_amount, 'completed', v_ref, now(),
      jsonb_build_object('order_number', v_order.order_number, 'manual', true)
    );
    INSERT INTO public.rider_earnings (
      rider_id, delivery_id, order_id, delivery_fee, eco_bonus, tip_amount, total_earnings, status, earnings_date, released_at
    ) VALUES (
      p_rider_id, v_delivery_id, v_order.id, v_rider_amount, 0, 0, v_rider_amount, 'released',
      (p_order_date AT TIME ZONE 'Africa/Lagos')::date, now()
    );
    INSERT INTO public.rider_transactions (
      rider_id, transaction_id, type, amount, fee, net_amount, status,
      description, reference_id, reference_type, processed_at, metadata
    ) VALUES (
      p_rider_id, 'RTX-' || v_order.order_number || '-M', 'earning', v_fee, v_rider_cut, v_rider_amount, 'completed',
      'Delivery for WhatsApp order ' || v_order.order_number || ' (' || v_date_text || ')',
      v_order.id, 'order', now(),
      jsonb_build_object('order_number', v_order.order_number, 'delivery_fee', v_fee, 'manual', true)
    );
    INSERT INTO public.rider_wallet (rider_id, available_balance, total_earned)
    VALUES (p_rider_id, v_rider_amount, v_rider_amount)
    ON CONFLICT (rider_id) DO UPDATE
    SET available_balance = rider_wallet.available_balance + v_rider_amount,
        total_earned = rider_wallet.total_earned + v_rider_amount,
        updated_at = now();

    PERFORM public.refresh_rider_total_deliveries(p_rider_id);

    PERFORM public.notify_user(p_rider_id, 'manual_order', 'Earning added to your wallet',
      '₦' || to_char(v_rider_amount, 'FM999,999,990.00') || ' for WhatsApp order #' || v_order.order_number
      || ' (' || v_date_text || ') has been added to your wallet.', v_order);
  END IF;

  PERFORM public.log_admin_action('log_manual_order', 'order', v_order.id::text, NULL, jsonb_build_object(
    'order_number', v_order.order_number, 'order_date', p_order_date,
    'pickup', CASE WHEN v_from_customer THEN 'customer' ELSE 'vendor' END,
    'vendor_id', p_vendor_id, 'rider_id', p_rider_id,
    'items', v_items, 'delivery_fee', v_fee, 'service_charge', v_charge,
    'vendor_commission', v_vendor_cut, 'rider_commission', v_rider_cut, 'total', v_total,
    'credited_vendor', v_credit_vendor, 'credited_rider', v_credit_rider));

  RETURN v_order.id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_log_manual_order(TIMESTAMPTZ, UUID, UUID, JSONB, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, NUMERIC, BOOLEAN, BOOLEAN, TEXT, TEXT, JSONB, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_log_manual_order(TIMESTAMPTZ, UUID, UUID, JSONB, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, NUMERIC, BOOLEAN, BOOLEAN, TEXT, TEXT, JSONB, TEXT, TEXT) TO authenticated;
