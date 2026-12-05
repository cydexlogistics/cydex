-- ===================================================================
-- Manual orders (orders taken on WhatsApp)
--   Most customers still order on WhatsApp. Those orders are delivered by a
--   registered rider from a registered vendor, but never pass through the
--   app, so they were missing from Cydex's order count and revenue.
--
--   Admin -> Orders -> Add order manually logs one after it's done. It's an
--   order with order_type = 'manual', already 'delivered' and 'paid', dated
--   when it happened. No customer account: the customer's phone (and name, if
--   given) and the drop-off are kept in delivery_address, like a rider request.
--
--   Money (all ₦ amounts typed by the admin; only the delivery fee is required):
--     delivery fee          what the customer paid for delivery
--     rider commission      Cydex's cut of the delivery fee (0 = rider keeps all)
--     service charge        what Cydex charged the customer (usually 0)
--     items value           what the customer paid for the items (0 if they
--                           paid the vendor directly)
--     vendor commission     Cydex's cut of the items (usually 0)
--   A payment_holds row (already 'released') records the split, so the order
--   counts in Overview -> Total transactions and revenue, Money -> Earnings
--   and the order page exactly like an in-app order:
--     paid = items + delivery fee + service charge
--     vendor got = items - vendor commission
--     rider got = delivery fee - rider commission
--     Cydex = service charge + vendor commission + rider commission
--
--   Wallets: by default nothing is credited (the vendor and rider were paid
--   outside the app) and the vendor and rider don't see the order at all.
--   The admin can tick either or both:
--     vendor: "vendor got" is added to their wallet as a sale, and the order
--             shows in their Orders and sales figures
--     rider:  "rider got" is added to their wallet as a delivery earning, and
--             the order shows in their deliveries and trip count
--   Each credited person is notified.
--
--   Manual orders never count towards rewards, challenges or referrals.
--   A manual order can be removed (with a reason); any wallet credit is taken
--   back, but only while the wallet still holds it.
-- See docs/ADMIN.md -> Manual orders and docs/ORDER_FLOW.md -> Manual orders.
-- ===================================================================

-- ===================================================================
-- 1. Columns and constraints
-- ===================================================================

ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS manual_credit_vendor BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS manual_credit_rider BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS manual_logged_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL;

ALTER TABLE public.orders DROP CONSTRAINT IF EXISTS orders_order_type_check;
ALTER TABLE public.orders ADD CONSTRAINT orders_order_type_check
  CHECK (order_type IN ('customer', 'rider_request', 'express', 'manual'));

ALTER TABLE public.orders DROP CONSTRAINT IF EXISTS orders_customer_required;
ALTER TABLE public.orders ADD CONSTRAINT orders_customer_required
  CHECK (order_type IN ('rider_request', 'manual') OR customer_id IS NOT NULL);

-- Only manual orders can be credited this way
ALTER TABLE public.orders DROP CONSTRAINT IF EXISTS orders_manual_credit_only_manual;
ALTER TABLE public.orders ADD CONSTRAINT orders_manual_credit_only_manual
  CHECK (order_type = 'manual' OR (NOT manual_credit_vendor AND NOT manual_credit_rider));

CREATE INDEX IF NOT EXISTS idx_orders_manual ON public.orders (created_at DESC) WHERE order_type = 'manual';

-- Manual orders are priced by the admin (admin_log_manual_order), not by the
-- checkout pricing trigger
DROP TRIGGER IF EXISTS price_new_order ON public.orders;
CREATE TRIGGER price_new_order
  BEFORE INSERT ON public.orders
  FOR EACH ROW
  WHEN (NEW.order_type IS DISTINCT FROM 'manual')
  EXECUTE FUNCTION public.price_new_order();

-- ===================================================================
-- 2. Who sees a manual order
--   Admins always. The vendor only if it was credited to their wallet, the
--   rider only if it was credited to theirs. Customers never (no account).
--   RESTRICTIVE: applies on top of every other read policy on orders.
-- ===================================================================

DROP POLICY IF EXISTS "Manual orders only for those credited" ON public.orders;
CREATE POLICY "Manual orders only for those credited" ON public.orders
  AS RESTRICTIVE
  FOR SELECT
  USING (
    order_type IS DISTINCT FROM 'manual'
    OR public.is_admin()
    OR (manual_credit_vendor AND vendor_id = auth.uid())
    OR (manual_credit_rider AND rider_id = auth.uid())
  );

-- ===================================================================
-- 3. Log a manual order
-- ===================================================================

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
  p_note TEXT DEFAULT NULL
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
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_vendor_id AND lower(role) = 'vendor') THEN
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

  -- Distance from the vendor's store, when both have a location (for the record)
  SELECT * INTO v_store FROM public.addresses
  WHERE profile_id = p_vendor_id ORDER BY is_default DESC, created_at DESC LIMIT 1;
  IF v_store.id IS NOT NULL AND v_store.latitude IS NOT NULL AND v_store.longitude IS NOT NULL THEN
    v_km := round((public.distance_m(v_store.latitude, v_store.longitude,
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
    delivery_type, delivery_address, subtotal, delivery_fee, service_charge, total_amount,
    distance_km, special_instructions, rider_vehicle_type, created_at, delivered_at,
    manual_credit_vendor, manual_credit_rider, manual_logged_by
  ) VALUES (
    v_number, 'manual', NULL, p_vendor_id, p_rider_id, 'delivered', 'paid', 'manual', v_ref,
    'standard', public.delivery_point(p_location, NULLIF(trim(COALESCE(p_customer_name, '')), ''), v_phone),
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
      order_id, rider_id, status, delivery_fee, rider_earning, delivered_at, delivery_location, actual_distance
    ) VALUES (
      v_order.id, p_rider_id, 'delivered', v_fee, v_rider_amount, p_order_date, v_order.delivery_address, v_km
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
    'vendor_id', p_vendor_id, 'rider_id', p_rider_id,
    'items', v_items, 'delivery_fee', v_fee, 'service_charge', v_charge,
    'vendor_commission', v_vendor_cut, 'rider_commission', v_rider_cut, 'total', v_total,
    'credited_vendor', v_credit_vendor, 'credited_rider', v_credit_rider));

  RETURN v_order.id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_log_manual_order(TIMESTAMPTZ, UUID, UUID, JSONB, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, NUMERIC, BOOLEAN, BOOLEAN, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_log_manual_order(TIMESTAMPTZ, UUID, UUID, JSONB, TEXT, NUMERIC, NUMERIC, NUMERIC, NUMERIC, NUMERIC, BOOLEAN, BOOLEAN, TEXT, TEXT) TO authenticated;

-- ===================================================================
-- 4. Remove a manual order logged by mistake
--   Any wallet credit is taken back first, only while the wallet still
--   holds it (otherwise sort it out with them, then try again). The original
--   credit stays in their transactions with the reversal next to it.
-- ===================================================================

CREATE OR REPLACE FUNCTION public.admin_delete_manual_order(p_order_id UUID, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE;
  h public.payment_holds%ROWTYPE;
  v_reason TEXT := NULLIF(trim(COALESCE(p_reason, '')), '');
  v_balance NUMERIC;
BEGIN
  PERFORM public.require_admin();
  IF v_reason IS NULL OR length(v_reason) < 3 THEN
    RAISE EXCEPTION 'Give a reason';
  END IF;

  SELECT * INTO o FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF o.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF o.order_type <> 'manual' THEN
    RAISE EXCEPTION 'Only manual orders can be removed';
  END IF;
  SELECT * INTO h FROM public.payment_holds WHERE order_id = o.id;

  IF o.manual_credit_vendor AND COALESCE(h.vendor_amount, 0) > 0 THEN
    SELECT available_balance INTO v_balance FROM public.vendor_wallet WHERE vendor_id = o.vendor_id FOR UPDATE;
    IF COALESCE(v_balance, 0) < h.vendor_amount THEN
      RAISE EXCEPTION 'Can''t remove it yet: ₦% was added to the vendor''s wallet, but it only holds ₦% now',
        to_char(h.vendor_amount, 'FM999,999,990.00'), to_char(COALESCE(v_balance, 0), 'FM999,999,990.00');
    END IF;
    UPDATE public.vendor_wallet
    SET available_balance = available_balance - h.vendor_amount,
        total_earned = GREATEST(total_earned - h.vendor_amount, 0),
        updated_at = now()
    WHERE vendor_id = o.vendor_id;
    INSERT INTO public.vendor_transactions (
      vendor_id, transaction_id, type, amount, fee, net_amount, status, description, reference_type, processed_at, metadata
    ) VALUES (
      o.vendor_id, 'VTX-' || o.order_number || '-MR', 'adjustment', h.vendor_amount, 0, -h.vendor_amount, 'completed',
      'Removed: WhatsApp order ' || o.order_number || ' (' || v_reason || ')', 'order', now(),
      jsonb_build_object('order_number', o.order_number, 'manual', true, 'reason', v_reason)
    );
    PERFORM public.notify_user(o.vendor_id, 'manual_order_removed', 'Order removed',
      'WhatsApp order #' || o.order_number || ' was removed and ₦' || to_char(h.vendor_amount, 'FM999,999,990.00')
      || ' taken back from your wallet: ' || v_reason || '.');
  END IF;

  IF o.manual_credit_rider AND COALESCE(h.rider_amount, 0) > 0 THEN
    SELECT available_balance INTO v_balance FROM public.rider_wallet WHERE rider_id = o.rider_id FOR UPDATE;
    IF COALESCE(v_balance, 0) < h.rider_amount THEN
      RAISE EXCEPTION 'Can''t remove it yet: ₦% was added to the rider''s wallet, but it only holds ₦% now',
        to_char(h.rider_amount, 'FM999,999,990.00'), to_char(COALESCE(v_balance, 0), 'FM999,999,990.00');
    END IF;
    UPDATE public.rider_wallet
    SET available_balance = available_balance - h.rider_amount,
        total_earned = GREATEST(total_earned - h.rider_amount, 0),
        updated_at = now()
    WHERE rider_id = o.rider_id;
    INSERT INTO public.rider_transactions (
      rider_id, transaction_id, type, amount, fee, net_amount, status, description, reference_type, processed_at, metadata
    ) VALUES (
      o.rider_id, 'RTX-' || o.order_number || '-MR', 'adjustment', h.rider_amount, 0, -h.rider_amount, 'completed',
      'Removed: WhatsApp order ' || o.order_number || ' (' || v_reason || ')', 'order', now(),
      jsonb_build_object('order_number', o.order_number, 'manual', true, 'reason', v_reason)
    );
    PERFORM public.notify_user(o.rider_id, 'manual_order_removed', 'Order removed',
      'WhatsApp order #' || o.order_number || ' was removed and ₦' || to_char(h.rider_amount, 'FM999,999,990.00')
      || ' taken back from your wallet: ' || v_reason || '.');
  END IF;

  DELETE FROM public.rider_earnings WHERE order_id = o.id;
  DELETE FROM public.orders WHERE id = o.id;  -- the split, settlements and delivery go with it

  IF o.rider_id IS NOT NULL THEN
    PERFORM public.refresh_rider_total_deliveries(o.rider_id);
  END IF;

  PERFORM public.log_admin_action('delete_manual_order', 'order', o.id::text,
    jsonb_build_object('order_number', o.order_number, 'order_date', o.created_at, 'vendor_id', o.vendor_id,
      'rider_id', o.rider_id, 'total', o.total_amount, 'credited_vendor', o.manual_credit_vendor,
      'credited_rider', o.manual_credit_rider),
    jsonb_build_object('order_number', o.order_number, 'reason', v_reason));
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_delete_manual_order(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_delete_manual_order(UUID, TEXT) TO authenticated;

-- ===================================================================
-- 5. Counts that must leave out manual orders, or only count credited ones
-- ===================================================================

-- Rider trip count: only manual orders credited to them (the ones they can see)
CREATE OR REPLACE FUNCTION public.refresh_rider_total_deliveries(p_rider_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM set_config('cydex.rider_stats', 'on', true);
  UPDATE public.rider_profiles
  SET total_deliveries = (SELECT count(*) FROM public.orders
                          WHERE rider_id = p_rider_id AND status = 'delivered'
                            AND (order_type <> 'manual' OR manual_credit_rider)),
      updated_at = now()
  WHERE id = p_rider_id;
  PERFORM set_config('cydex.rider_stats', 'off', true);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.refresh_rider_total_deliveries(UUID) FROM PUBLIC, anon, authenticated;

-- Rewards and challenges: riders' deliveries leave out manual orders
-- (customers and vendors were already limited to in-app order types)
CREATE OR REPLACE FUNCTION public.reward_metric(p_audience TEXT, p_user UUID, p_metric TEXT, p_from TIMESTAMPTZ, p_to TIMESTAMPTZ)
RETURNS NUMERIC
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v NUMERIC;
BEGIN
  IF p_metric IN ('orders_completed', 'amount_spent', 'amount_sold') THEN
    SELECT CASE p_metric
             WHEN 'amount_spent' THEN COALESCE(sum(o.total_amount), 0)   -- what they paid (card and wallet), after discounts
             WHEN 'amount_sold' THEN COALESCE(sum(o.subtotal), 0)        -- items sold
             ELSE count(*) END
    INTO v
    FROM public.orders o
    WHERE o.status = 'delivered'
      AND (p_from IS NULL OR o.delivered_at >= p_from) AND (p_to IS NULL OR o.delivered_at < p_to)
      AND CASE WHEN p_audience = 'customer' THEN o.customer_id = p_user AND o.order_type IN ('customer', 'express')
               ELSE o.vendor_id = p_user AND o.order_type = 'customer' END;
  ELSIF p_metric IN ('deliveries_completed', 'distance_km') THEN
    SELECT CASE p_metric WHEN 'distance_km' THEN COALESCE(sum(o.distance_km), 0) ELSE count(*) END
    INTO v
    FROM public.orders o
    WHERE o.rider_id = p_user AND o.status = 'delivered' AND o.order_type <> 'manual'
      AND (p_from IS NULL OR o.delivered_at >= p_from) AND (p_to IS NULL OR o.delivered_at < p_to);
  ELSIF p_metric = 'online_minutes' THEN
    SELECT COALESCE(sum(GREATEST(0, extract(epoch FROM
             LEAST(COALESCE(s.ended_at, now()), COALESCE(p_to, 'infinity'::timestamptz))
           - GREATEST(s.started_at, COALESCE(p_from, '-infinity'::timestamptz))) / 60)), 0)
    INTO v
    FROM public.rider_online_sessions s
    WHERE s.rider_id = p_user
      AND (p_to IS NULL OR s.started_at < p_to)
      AND (p_from IS NULL OR COALESCE(s.ended_at, now()) > p_from);
  ELSE
    v := 0;
  END IF;
  RETURN round(COALESCE(v, 0), 2);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.reward_metric(TEXT, UUID, TEXT, TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;

-- Referral goals: riders' deliveries leave out manual orders
CREATE OR REPLACE FUNCTION public.referral_progress(p_user UUID, p_role TEXT, OUT orders INTEGER, OUT rider_requests INTEGER)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT
    (SELECT count(*)::int FROM public.orders o WHERE o.status = 'delivered' AND CASE p_role
       WHEN 'customer' THEN o.customer_id = p_user AND o.order_type IN ('customer', 'express')
       WHEN 'vendor' THEN o.vendor_id = p_user AND o.order_type = 'customer'
       ELSE o.rider_id = p_user AND o.order_type <> 'manual' END),
    (SELECT count(*)::int FROM public.orders o
     WHERE p_role = 'vendor' AND o.status = 'delivered' AND o.vendor_id = p_user AND o.order_type = 'rider_request');
$$;
REVOKE EXECUTE ON FUNCTION public.referral_progress(UUID, TEXT) FROM PUBLIC, anon, authenticated;

-- Vendor dashboard: manual orders credited to them count as sales
CREATE OR REPLACE FUNCTION public.vendor_dashboard_stats()
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    -- Paid customer orders (rider requests are the vendor's own deliveries, not sales),
    -- plus WhatsApp orders Cydex credited to their wallet
    'total_orders', (
      SELECT count(*) FROM public.orders
      WHERE vendor_id = auth.uid() AND (order_type = 'customer' OR (order_type = 'manual' AND manual_credit_vendor))
        AND payment_status IN ('paid', 'refunded') AND status NOT IN ('cancelled', 'rejected')
    ),
    'delivered_orders', (
      SELECT count(*) FROM public.orders
      WHERE vendor_id = auth.uid() AND (order_type = 'customer' OR (order_type = 'manual' AND manual_credit_vendor))
        AND status = 'delivered'
    ),
    -- What the vendor has been paid: items total minus Cydex's commission, on delivered orders
    'total_revenue', (
      SELECT COALESCE(sum(h.vendor_amount), 0)
      FROM public.orders o JOIN public.payment_holds h ON h.order_id = o.id
      WHERE o.vendor_id = auth.uid() AND (o.order_type = 'customer' OR (o.order_type = 'manual' AND o.manual_credit_vendor))
        AND o.status = 'delivered'
    ),
    'total_carbon_saved', (
      SELECT COALESCE(sum(d.carbon_saved), 0)
      FROM public.orders o JOIN public.deliveries d ON d.order_id = o.id
      WHERE o.vendor_id = auth.uid() AND o.status = 'delivered'
    ),
    -- Same numbers customers see (hidden reviews don't count)
    'rating', (SELECT COALESCE(round(avg(rating)::numeric, 1), 0) FROM public.vendor_ratings
               WHERE vendor_id = auth.uid() AND hidden_at IS NULL),
    'rating_count', (SELECT count(*) FROM public.vendor_ratings WHERE vendor_id = auth.uid() AND hidden_at IS NULL)
  );
$$;
REVOKE EXECUTE ON FUNCTION public.vendor_dashboard_stats() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.vendor_dashboard_stats() TO authenticated;

-- ===================================================================
-- 6. Admin money views
-- ===================================================================

-- Money -> Earnings: a manual order's payer is the customer by name or phone
CREATE OR REPLACE FUNCTION public.admin_earnings(
  p_from TIMESTAMPTZ DEFAULT NULL, p_to TIMESTAMPTZ DEFAULT NULL, p_order_type TEXT DEFAULT NULL,
  p_limit INTEGER DEFAULT 20, p_offset INTEGER DEFAULT 0
)
RETURNS TABLE (
  order_id UUID, order_number TEXT, order_type TEXT, delivered_at TIMESTAMPTZ, paid_by TEXT, payer_name TEXT,
  vendor_name TEXT, rider_name TEXT,
  amount_paid NUMERIC, vendor_got NUMERIC, rider_got NUMERIC,
  cydex_from_customer NUMERIC, cydex_from_vendor NUMERIC, cydex_from_rider NUMERIC, promo_cost NUMERIC, cydex_total NUMERIC,
  total_count BIGINT,
  sum_amount_paid NUMERIC, sum_vendor_got NUMERIC, sum_rider_got NUMERIC,
  sum_cydex_from_customer NUMERIC, sum_cydex_from_vendor NUMERIC, sum_cydex_from_rider NUMERIC,
  sum_promo_cost NUMERIC, sum_cydex_total NUMERIC
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.require_admin();
  RETURN QUERY
  SELECT m.order_id, m.order_number, m.order_type, m.delivered_at, m.paid_by,
         CASE WHEN m.paid_by = 'vendor' THEN v.name
              ELSE COALESCE(c.name, o.delivery_address ->> 'name', o.delivery_address ->> 'phone') END,
         v.name, r.name,
         m.amount_paid, m.vendor_got, m.rider_got, m.cydex_from_customer, m.cydex_from_vendor, m.cydex_from_rider,
         m.promo_cost, m.cydex_total,
         count(*) OVER (),
         sum(m.amount_paid) OVER (), sum(m.vendor_got) OVER (), sum(m.rider_got) OVER (),
         sum(m.cydex_from_customer) OVER (), sum(m.cydex_from_vendor) OVER (), sum(m.cydex_from_rider) OVER (),
         sum(m.promo_cost) OVER (), sum(m.cydex_total) OVER ()
  FROM public.order_money_split m
  JOIN public.orders o ON o.id = m.order_id
  LEFT JOIN public.profiles c ON c.id = m.customer_id
  LEFT JOIN public.profiles v ON v.id = m.vendor_id
  LEFT JOIN public.profiles r ON r.id = m.rider_id
  WHERE (p_from IS NULL OR m.delivered_at >= p_from)
    AND (p_to IS NULL OR m.delivered_at < p_to)
    AND (p_order_type IS NULL OR m.order_type = p_order_type)
  ORDER BY m.delivered_at DESC
  LIMIT p_limit OFFSET p_offset;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_earnings(TIMESTAMPTZ, TIMESTAMPTZ, TEXT, INTEGER, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_earnings(TIMESTAMPTZ, TIMESTAMPTZ, TEXT, INTEGER, INTEGER) TO authenticated;

-- Overview: same as before, plus how many of the period's transactions were
-- manual orders (shown under the revenue, like rider requests)
CREATE OR REPLACE FUNCTION public.admin_dashboard_stats(p_from timestamp with time zone DEFAULT NULL::timestamp with time zone, p_to timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_from TIMESTAMPTZ;
  v_to TIMESTAMPTZ := COALESCE(p_to, now());
  v_bucket TEXT;
  v JSONB;
BEGIN
  PERFORM public.require_admin();
  v_from := COALESCE(p_from, (SELECT min(created_at) FROM public.orders), now());
  v_bucket := CASE WHEN v_to - v_from > interval '93 days' THEN 'month' ELSE 'day' END;

  WITH paid AS (
    -- every order that was paid for in the period (including ones refunded later)
    SELECT o.id, o.order_type, o.total_amount, o.payment_status,
           COALESCE(h.created_at, o.created_at) AS paid_at
    FROM public.orders o
    LEFT JOIN public.payment_holds h ON h.order_id = o.id
    WHERE o.payment_status IN ('paid', 'refunded')
      AND COALESCE(h.created_at, o.created_at) >= v_from AND COALESCE(h.created_at, o.created_at) < v_to
  ),
  delivered AS (
    SELECT * FROM public.order_money_split WHERE delivered_at >= v_from AND delivered_at < v_to
  ),
  -- Withdrawal fees Cydex kept: only on withdrawals actually paid out
  -- (failed or rejected ones are refunded in full, fee included)
  payout_fees AS (
    SELECT fee, processed_at FROM (
      SELECT fee, processed_at, status FROM public.vendor_payout_requests
      UNION ALL SELECT fee, processed_at, status FROM public.rider_payout_requests
      UNION ALL SELECT fee, processed_at, status FROM public.customer_withdrawal_requests
    ) x
    WHERE status = 'completed' AND processed_at >= v_from AND processed_at < v_to
  ),
  buckets AS (
    SELECT generate_series(date_trunc(v_bucket, v_from), date_trunc(v_bucket, v_to),
                           CASE WHEN v_bucket = 'month' THEN interval '1 month' ELSE interval '1 day' END) AS b
  )
  SELECT jsonb_build_object(
    'from', v_from,
    'to', v_to,
    'bucket', v_bucket,
    'transactions', jsonb_build_object(
      'count', (SELECT count(*) FROM paid),
      'amount', (SELECT COALESCE(sum(total_amount), 0) FROM paid),
      'refunded_count', (SELECT count(*) FROM paid WHERE payment_status = 'refunded'),
      'refunded_amount', (SELECT COALESCE(sum(total_amount), 0) FROM paid WHERE payment_status = 'refunded'),
      'rider_requests', (SELECT count(*) FROM paid WHERE order_type = 'rider_request'),
      'manual_orders', (SELECT count(*) FROM paid WHERE order_type = 'manual')
    ),
    'delivered_orders', (SELECT count(*) FROM delivered),
    'revenue', jsonb_build_object(
      'from_customers', (SELECT COALESCE(sum(cydex_from_customer), 0) FROM delivered),
      'from_vendors', (SELECT COALESCE(sum(cydex_from_vendor), 0) FROM delivered),
      'from_riders', (SELECT COALESCE(sum(cydex_from_rider), 0) FROM delivered),
      'promo_cost', (SELECT COALESCE(sum(promo_cost), 0) FROM delivered),
      'from_withdrawals', (SELECT COALESCE(sum(fee), 0) FROM payout_fees),
      'withdrawals_paid', (SELECT count(*) FROM payout_fees),
      'total', (SELECT COALESCE(sum(cydex_total), 0) FROM delivered) + (SELECT COALESCE(sum(fee), 0) FROM payout_fees),
      'paid_to_vendors', (SELECT COALESCE(sum(vendor_got), 0) FROM delivered),
      'paid_to_riders', (SELECT COALESCE(sum(rider_got), 0) FROM delivered)
    ),
    -- right now (not tied to the period)
    'orders_today', (SELECT count(*) FROM public.orders o LEFT JOIN public.payment_holds h ON h.order_id = o.id
                     WHERE o.payment_status IN ('paid', 'refunded') AND COALESCE(h.created_at, o.created_at) >= date_trunc('day', now())),
    'active_deliveries', (SELECT count(*) FROM public.orders WHERE status IN ('rider_assigned', 'picking_up', 'out_for_delivery', 'arrived')),
    'awaiting_rider', (SELECT count(*) FROM public.orders WHERE status = 'ready_for_pickup' AND rider_id IS NULL),
    'online_riders', (SELECT count(*) FROM public.rider_profiles rp WHERE rp.rider_status = 'available' AND public.is_verified_rider(rp.id)),
    'pending_verifications', (SELECT count(*) FROM public.verifications WHERE status = 'pending'),
    'pending_payouts', (
      SELECT jsonb_build_object('count', count(*), 'amount', COALESCE(sum(amount), 0)) FROM (
        SELECT amount FROM public.vendor_payout_requests WHERE status = 'pending'
        UNION ALL SELECT amount FROM public.rider_payout_requests WHERE status = 'pending'
        UNION ALL SELECT amount FROM public.customer_withdrawal_requests WHERE status = 'pending'
      ) x
    ),
    'held_funds', (SELECT COALESCE(sum(total_amount), 0) FROM public.payment_holds WHERE status = 'held'),
    'failed_emails', (SELECT count(*) FROM public.email_outbox WHERE status = 'failed'),
    'series', (
      SELECT jsonb_agg(jsonb_build_object(
        'period', bk.b,
        'transactions', (SELECT COALESCE(sum(total_amount), 0) FROM paid p WHERE date_trunc(v_bucket, p.paid_at) = bk.b),
        'orders', (SELECT count(*) FROM paid p WHERE date_trunc(v_bucket, p.paid_at) = bk.b),
        'revenue', (SELECT COALESCE(sum(cydex_total), 0) FROM delivered d WHERE date_trunc(v_bucket, d.delivered_at) = bk.b)
                 + (SELECT COALESCE(sum(fee), 0) FROM payout_fees pf WHERE date_trunc(v_bucket, pf.processed_at) = bk.b)
      ) ORDER BY bk.b)
      FROM buckets bk
    )
  ) INTO v;
  RETURN v;
END;
$function$;
