-- ===================================================================
-- New order flow: riders are alerted as soon as the vendor accepts
--
--   Order placed -> Payment confirmed -> Vendor accepted -> Rider assigned
--   -> Rider heading to vendor -> Rider at the vendor -> Out for delivery
--   -> Rider is around -> Delivered
--
-- 1. Customer delivery orders go out to riders when the vendor ACCEPTS them
--    (status 'accepted'), not when they're marked ready. The delivery record
--    is created then, and nearby riders are alerted while the food is made.
-- 2. "Ready for pickup" is no longer a step customers see. The vendor still
--    marks it (vendor_mark_ready), which now only stamps ready_for_pickup_at
--    and tells the rider (or re-alerts nearby riders if none has accepted).
--    The status doesn't change. Handing the order over also marks it ready.
-- 3. New status 'at_vendor' ("Rider at the vendor"): the rider taps "I'm at
--    the vendor". The vendor (or the Express sender) is told the rider is
--    there; the customer is told too.
-- 4. Collection orders (delivery_type 'pickup') keep the old way: accepted
--    -> ready_for_pickup. Cydex Express and rider requests still go live
--    at 'ready_for_pickup' when paid, and get the at-vendor step too.
-- See docs/ORDER_FLOW.md.
-- ===================================================================

-- ===================================================================
-- 1. The new status
-- ===================================================================

ALTER TABLE public.orders ADD COLUMN IF NOT EXISTS at_vendor_at TIMESTAMPTZ;

ALTER TABLE public.orders DROP CONSTRAINT IF EXISTS orders_status_check;
ALTER TABLE public.orders ADD CONSTRAINT orders_status_check CHECK (status IN (
  'pending', 'accepted', 'ready_for_pickup', 'rider_assigned', 'picking_up', 'at_vendor', 'out_for_delivery', 'arrived',
  'delivered', 'cancelled', 'rejected'));

-- Statuses where a rider has the order
CREATE OR REPLACE FUNCTION public.rider_active_statuses()
RETURNS TEXT[]
LANGUAGE sql
IMMUTABLE
AS $$ SELECT ARRAY['rider_assigned', 'picking_up', 'at_vendor', 'out_for_delivery', 'arrived'] $$;

-- Statuses where an order with no rider is open to riders
CREATE OR REPLACE FUNCTION public.rider_open_statuses()
RETURNS TEXT[]
LANGUAGE sql
IMMUTABLE
AS $$ SELECT ARRAY['accepted', 'ready_for_pickup'] $$;

-- ===================================================================
-- 2. The delivery record is made when the vendor accepts
-- ===================================================================

-- Makes the delivery record for an order (collected from the vendor's
-- store, or from the pickup point of a Cydex Express order)
CREATE OR REPLACE FUNCTION public.create_delivery_row(o public.orders, p_pickup_minutes INTEGER)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_pickup JSONB := public.order_pickup_point(o.vendor_id, o.pickup_address);
  v_rider_share NUMERIC;
BEGIN
  IF EXISTS (SELECT 1 FROM public.deliveries WHERE order_id = o.id) THEN
    RETURN;
  END IF;
  SELECT COALESCE(rider_share_rate, 0.85) INTO v_rider_share
  FROM public.pricing_config ORDER BY created_at DESC LIMIT 1;

  INSERT INTO public.deliveries (
    order_id, status, estimated_pickup_time, estimated_delivery_time, delivery_fee, rider_earning,
    pickup_location, pickup_address_id, delivery_location, delivery_address_id
  ) VALUES (
    o.id, 'available', now() + make_interval(mins => p_pickup_minutes), now() + make_interval(mins => p_pickup_minutes + 30),
    o.delivery_fee,
    round(COALESCE(o.delivery_fee, 0) * COALESCE(v_rider_share, 0.85), 2),
    COALESCE(v_pickup, jsonb_build_object('address', 'Vendor Location', 'vendor_id', o.vendor_id)),
    (v_pickup ->> 'address_id')::uuid,
    o.delivery_address,
    o.delivery_address_id
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_delivery_row(public.orders, INTEGER) FROM PUBLIC, anon, authenticated;

-- Customer orders: when the vendor accepts (pickup expected after the
-- vendor's prep time). Express and rider requests: when they go live.
CREATE OR REPLACE FUNCTION public.create_delivery_for_order()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.payment_status <> 'paid' OR NEW.delivery_type = 'pickup' OR NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;
  IF NEW.status = 'accepted' AND NEW.order_type = 'customer' THEN
    PERFORM public.create_delivery_row(NEW,
      COALESCE((SELECT prep_time_minutes FROM public.vendor_hours WHERE vendor_id = NEW.vendor_id), 15));
  ELSIF NEW.status = 'ready_for_pickup' THEN
    PERFORM public.create_delivery_row(NEW, 15);
  END IF;
  RETURN NEW;
END;
$$;

-- ===================================================================
-- 3. Who riders can see and accept
-- ===================================================================

DROP POLICY IF EXISTS "Riders can view available orders for pickup" ON public.orders;
CREATE POLICY "Riders can view available orders for pickup" ON public.orders
  FOR SELECT USING (
    public.current_user_role() = 'rider'
    AND public.is_verified_rider(auth.uid())
    AND payment_status = 'paid'
    AND status = ANY (public.rider_open_statuses())
    AND rider_id IS NULL
    AND delivery_type <> 'pickup'
    AND public.rider_mode_ok(preferred_vehicle_type, mode_widened_at, distance_km, batch_id)
    AND public.order_pickup_within_rider_radius(id)
  );

CREATE OR REPLACE FUNCTION public.shares_order_with(p_profile_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.orders o
    WHERE p_profile_id IN (o.customer_id, o.vendor_id, o.rider_id)
      AND (
        auth.uid() IN (o.customer_id, o.vendor_id, o.rider_id)
        OR (
          o.rider_id IS NULL
          AND o.payment_status = 'paid'
          AND o.status = ANY (public.rider_open_statuses())
          AND o.delivery_type <> 'pickup'
          AND public.current_user_role() = 'rider'
          AND public.order_pickup_within_rider_radius(o.id)
        )
      )
  );
$$;

-- Rider: accept an available order, while the vendor is still preparing it
-- or once it's ready. A batch is accepted whole: every stop still available
-- goes to this rider, with one pickup code for the lot.
CREATE OR REPLACE FUNCTION public.rider_accept_order(p_order_id uuid)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE;
  v_code TEXT;
BEGIN
  IF public.current_user_role() IS DISTINCT FROM 'rider' THEN
    RAISE EXCEPTION 'Only riders can accept deliveries';
  END IF;
  IF NOT public.is_verified_rider(auth.uid()) THEN
    RAISE EXCEPTION 'Your account must be verified before you can accept deliveries';
  END IF;
  -- Customers and vendors need a number to reach the rider
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND public.is_valid_phone(phone)) THEN
    RAISE EXCEPTION 'Add a phone number to your profile before accepting deliveries';
  END IF;

  SELECT * INTO o FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF o.id IS NULL OR NOT (o.status = ANY (public.rider_open_statuses())) OR o.rider_id IS NOT NULL
     OR o.payment_status <> 'paid' OR o.delivery_type = 'pickup' THEN
    RAISE EXCEPTION 'This order is no longer available';
  END IF;
  IF public.order_trip_km(o.distance_km, o.batch_id) > COALESCE((
       SELECT t.max_distance_km FROM public.vehicle_types t
       WHERE t.key = COALESCE((SELECT vehicle_type FROM public.rider_profiles WHERE id = auth.uid()), public.default_vehicle_type())), 5) THEN
    RAISE EXCEPTION 'This delivery is further than your vehicle type goes';
  END IF;
  IF NOT public.rider_mode_ok(o.preferred_vehicle_type, o.mode_widened_at, o.distance_km, o.batch_id) THEN
    RAISE EXCEPTION 'This order is being offered to another delivery mode first';
  END IF;
  IF NOT public.order_pickup_within_rider_radius(o.id) THEN
    RAISE EXCEPTION 'This order is outside your delivery range';
  END IF;
  IF EXISTS (SELECT 1 FROM public.orders WHERE rider_id = auth.uid()
             AND status = ANY (public.rider_active_statuses())) THEN
    RAISE EXCEPTION 'Finish your current delivery before accepting another';
  END IF;

  PERFORM set_config('cydex.order_flow', 'on', true);

  IF o.batch_id IS NULL THEN
    UPDATE public.orders SET rider_id = auth.uid(), status = 'rider_assigned', rider_assigned_at = now()
    WHERE id = o.id;
    UPDATE public.deliveries SET rider_id = auth.uid(), status = 'accepted', accepted_at = now()
    WHERE order_id = o.id;
    RETURN;
  END IF;

  UPDATE public.deliveries SET rider_id = auth.uid(), status = 'accepted', accepted_at = now()
  WHERE order_id IN (SELECT id FROM public.orders
                     WHERE batch_id = o.batch_id AND status = ANY (public.rider_open_statuses())
                       AND rider_id IS NULL AND payment_status = 'paid');
  UPDATE public.orders SET rider_id = auth.uid(), status = 'rider_assigned', rider_assigned_at = now()
  WHERE batch_id = o.batch_id AND status = ANY (public.rider_open_statuses()) AND rider_id IS NULL AND payment_status = 'paid';
  -- One pickup code for the whole batch
  SELECT code INTO v_code FROM public.order_handover_codes WHERE order_id = o.id AND kind = 'pickup';
  UPDATE public.order_handover_codes SET code = v_code, failed_attempts = 0, used_at = NULL
  WHERE kind = 'pickup'
    AND order_id IN (SELECT id FROM public.orders WHERE batch_id = o.batch_id AND rider_id = auth.uid() AND status = 'rider_assigned');
END;
$$;

REVOKE EXECUTE ON FUNCTION public.rider_accept_order(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rider_accept_order(UUID) TO authenticated;

-- ===================================================================
-- 4. Ready, at the vendor, handover
-- ===================================================================

-- Vendor: the order is ready. For delivery orders this only records the
-- time and tells the rider (customers no longer see this step); with no
-- rider yet, nearby riders are alerted again. Collection orders move to
-- ready_for_pickup as before.
CREATE OR REPLACE FUNCTION public.vendor_mark_ready(p_order_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE := public.order_for_action(p_order_id, 'vendor');
BEGIN
  IF o.delivery_type = 'pickup' THEN
    IF o.status <> 'accepted' THEN
      RAISE EXCEPTION 'Only accepted orders can be marked ready';
    END IF;
    UPDATE public.orders SET status = 'ready_for_pickup', ready_for_pickup_at = now() WHERE id = o.id;
    RETURN;
  END IF;

  IF o.order_type <> 'customer' OR o.status NOT IN ('accepted', 'rider_assigned', 'picking_up', 'at_vendor') THEN
    RAISE EXCEPTION 'Only accepted orders can be marked ready';
  END IF;
  IF o.ready_for_pickup_at IS NOT NULL THEN
    RAISE EXCEPTION 'This order is already marked ready';
  END IF;

  UPDATE public.orders SET ready_for_pickup_at = now() WHERE id = o.id RETURNING * INTO o;
  UPDATE public.deliveries SET estimated_pickup_time = now()
  WHERE order_id = o.id AND status IN ('available', 'accepted', 'picking_up');

  IF o.rider_id IS NOT NULL THEN
    PERFORM public.notify_user(o.rider_id, 'order_ready', 'Order is ready',
      'Order #' || o.order_number || ' is ready. Collect it from the vendor with your pickup code.', o);
  ELSE
    PERFORM public.notify_riders_of_order(o);
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.vendor_mark_ready(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.vendor_mark_ready(UUID) TO authenticated;

-- Rider: "I'm at the vendor" (or at the Express pickup point). Every stop of
-- a batch moves together.
CREATE OR REPLACE FUNCTION public.rider_at_vendor(p_order_id UUID)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE := public.order_for_action(p_order_id, 'rider');
BEGIN
  IF o.status NOT IN ('rider_assigned', 'picking_up') THEN
    RAISE EXCEPTION 'This order isn''t waiting for you to collect it';
  END IF;
  PERFORM set_config('cydex.order_flow', 'on', true);
  UPDATE public.deliveries SET status = 'picking_up', picking_up_at = COALESCE(picking_up_at, now())
  WHERE status = 'accepted'
    AND order_id IN (SELECT id FROM public.orders
                     WHERE (id = o.id OR (o.batch_id IS NOT NULL AND batch_id = o.batch_id))
                       AND rider_id = auth.uid() AND status IN ('rider_assigned', 'picking_up'));
  UPDATE public.orders
  SET status = 'at_vendor', at_vendor_at = now(), pickup_started_at = COALESCE(pickup_started_at, now())
  WHERE (id = o.id OR (o.batch_id IS NOT NULL AND batch_id = o.batch_id))
    AND rider_id = auth.uid() AND status IN ('rider_assigned', 'picking_up');
END;
$$;

REVOKE EXECUTE ON FUNCTION public.rider_at_vendor(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rider_at_vendor(UUID) TO authenticated;

-- Moves an order (and the rest of its batch with the same rider) to out for
-- delivery once the pickup code has been checked. Handing it over also
-- marks it ready if the vendor hadn't.
CREATE OR REPLACE FUNCTION public.mark_picked_up(o public.orders)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.order_handover_codes SET used_at = now()
  WHERE kind = 'pickup' AND used_at IS NULL
    AND order_id IN (SELECT id FROM public.orders
                     WHERE o.batch_id IS NOT NULL AND batch_id = o.batch_id AND rider_id = o.rider_id
                       AND status IN ('rider_assigned', 'picking_up', 'at_vendor'));
  UPDATE public.deliveries SET status = 'picked_up', picked_up_at = now()
  WHERE order_id IN (SELECT id FROM public.orders
                     WHERE (id = o.id OR (o.batch_id IS NOT NULL AND batch_id = o.batch_id))
                       AND rider_id = o.rider_id AND status IN ('rider_assigned', 'picking_up', 'at_vendor'));
  UPDATE public.orders
  SET status = 'out_for_delivery', picked_up_at = now(), ready_for_pickup_at = COALESCE(ready_for_pickup_at, now())
  WHERE (id = o.id OR (o.batch_id IS NOT NULL AND batch_id = o.batch_id))
    AND rider_id = o.rider_id AND status IN ('rider_assigned', 'picking_up', 'at_vendor');
END;
$$;

REVOKE EXECUTE ON FUNCTION public.mark_picked_up(public.orders) FROM PUBLIC, anon, authenticated;

-- Vendor: enter the rider's pickup code to hand the order (or batch) over
CREATE OR REPLACE FUNCTION public.vendor_confirm_pickup(p_order_id UUID, p_code TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE := public.order_for_action(p_order_id, 'vendor');
BEGIN
  IF o.status NOT IN ('rider_assigned', 'picking_up', 'at_vendor') THEN
    RAISE EXCEPTION 'This order isn''t waiting for a rider to collect it';
  END IF;
  IF NOT public.check_handover_code(o.id, 'pickup', p_code) THEN
    RETURN false;
  END IF;
  PERFORM public.mark_picked_up(o);
  RETURN true;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.vendor_confirm_pickup(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.vendor_confirm_pickup(UUID, TEXT) TO authenticated;

-- Cydex Express sender: enter the rider's pickup code to hand the item over
CREATE OR REPLACE FUNCTION public.sender_confirm_pickup(p_order_id UUID, p_code TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE := public.order_for_action(p_order_id, 'customer');
BEGIN
  IF o.order_type <> 'express' THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF o.status NOT IN ('rider_assigned', 'picking_up', 'at_vendor') THEN
    RAISE EXCEPTION 'This delivery isn''t waiting for a rider to collect it';
  END IF;
  IF NOT public.check_handover_code(o.id, 'pickup', p_code) THEN
    RETURN false;
  END IF;
  PERFORM public.mark_picked_up(o);
  RETURN true;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.sender_confirm_pickup(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sender_confirm_pickup(UUID, TEXT) TO authenticated;

-- ===================================================================
-- 5. Notifications
-- ===================================================================

-- Tells riders near the pickup about an order. p_other_modes: only riders
-- whose vehicle is NOT the preferred one (when the order opens to everyone).
-- A customer order the vendor is still preparing says so.
CREATE OR REPLACE FUNCTION public.notify_riders_of_order(o orders, p_other_modes boolean DEFAULT false)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_pickup JSONB := public.order_pickup_point(o.vendor_id, o.pickup_address);
  v_lat DOUBLE PRECISION := (v_pickup ->> 'latitude')::float8;
  v_lng DOUBLE PRECISION := (v_pickup ->> 'longitude')::float8;
  v_stops INTEGER;
  v_trip NUMERIC := public.order_trip_km(o.distance_km, o.batch_id);
  v_what TEXT;
  v_rider RECORD;
BEGIN
  -- One alert per batch, from its first stop
  IF o.batch_id IS NOT NULL AND COALESCE(o.batch_seq, 1) > 1 THEN
    RETURN;
  END IF;
  IF v_lat IS NULL OR v_lng IS NULL THEN
    RETURN;
  END IF;
  IF o.batch_id IS NOT NULL THEN
    SELECT count(*) INTO v_stops FROM public.orders
    WHERE batch_id = o.batch_id AND status = ANY (public.rider_open_statuses()) AND rider_id IS NULL;
    v_what := 'A batch of ' || v_stops || ' deliveries is ready for pickup ';
  ELSIF o.ready_for_pickup_at IS NULL THEN
    v_what := 'Order #' || o.order_number || ' is being prepared ';
  ELSE
    v_what := 'Order #' || o.order_number || ' is ready for pickup ';
  END IF;

  FOR v_rider IN
    WITH riders AS (
      SELECT rp.id, rp.rider_status = 'available' AS online,
             COALESCE(rp.vehicle_type, public.default_vehicle_type()) AS vehicle,
             -- Online: their live location. Offline: where they last were (past 7
             -- days), otherwise their saved address.
             CASE WHEN rp.current_location ? 'latitude' AND rp.current_location ? 'longitude'
                       AND (rp.rider_status = 'available'
                            OR (rp.current_location ->> 'updated_at')::timestamptz > now() - interval '7 days')
                  THEN (rp.current_location ->> 'latitude')::float8 END AS lat,
             CASE WHEN rp.current_location ? 'latitude' AND rp.current_location ? 'longitude'
                       AND (rp.rider_status = 'available'
                            OR (rp.current_location ->> 'updated_at')::timestamptz > now() - interval '7 days')
                  THEN (rp.current_location ->> 'longitude')::float8 END AS lng,
             home.latitude AS home_lat, home.longitude AS home_lng
      FROM public.rider_profiles rp
      LEFT JOIN LATERAL (
        SELECT a.latitude, a.longitude FROM public.addresses a
        WHERE a.profile_id = rp.id AND a.latitude IS NOT NULL AND a.longitude IS NOT NULL
        ORDER BY a.is_default DESC, a.created_at DESC LIMIT 1
      ) home ON true
      -- Online, or offline / on a break (not on a delivery)
      WHERE rp.rider_status IN ('available', 'offline', 'break')
        AND public.is_verified_rider(rp.id)
        AND NOT EXISTS (SELECT 1 FROM public.orders a
                        WHERE a.rider_id = rp.id AND a.status = ANY (public.rider_active_statuses()))
    ), placed AS (
      SELECT r.id, r.online, r.vehicle, r.lat IS NULL AS from_home,
             public.distance_m(COALESCE(r.lat, r.home_lat), COALESCE(r.lng, r.home_lng), v_lat, v_lng) AS meters
      FROM riders r
      WHERE COALESCE(r.lat, r.home_lat) IS NOT NULL AND COALESCE(r.lng, r.home_lng) IS NOT NULL
    )
    SELECT p.id, p.online, p.from_home, p.meters
    FROM placed p
    -- Each vehicle type's alert distance (Admin -> Riders & vehicles)
    WHERE p.meters <= COALESCE((SELECT t.alert_orders_km * 1000 FROM public.vehicle_types t WHERE t.key = p.vehicle),
                               public.rider_order_radius_m())
      -- Only riders whose vehicle covers the trip
      AND v_trip <= COALESCE((SELECT t.max_distance_km FROM public.vehicle_types t WHERE t.key = p.vehicle), 5)
      AND CASE
            WHEN o.preferred_vehicle_type IS NULL THEN NOT p_other_modes
            WHEN p_other_modes THEN p.vehicle <> o.preferred_vehicle_type
            ELSE o.mode_widened_at IS NOT NULL OR p.vehicle = o.preferred_vehicle_type
          END
      -- Offline riders get at most one alert every 10 minutes
      AND (p.online OR NOT EXISTS (
            SELECT 1 FROM public.notifications n
            WHERE n.user_id = p.id AND n.type = 'order_nearby' AND n.created_at > now() - interval '10 minutes'))
  LOOP
    PERFORM public.notify_user(v_rider.id, 'order_nearby',
      CASE WHEN v_rider.online THEN 'Order nearby' ELSE 'Orders waiting near you' END,
      v_what || round((v_rider.meters / 1000)::numeric, 1) || ' km from '
      || CASE WHEN v_rider.online THEN 'you.'
              WHEN v_rider.from_home THEN 'your address. Go online in Cydex to accept it.'
              ELSE 'where you last were. Go online in Cydex to accept it.' END, o);
  END LOOP;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.notify_riders_of_order(public.orders, BOOLEAN) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.notify_order_events()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ref TEXT := '#' || NEW.order_number;
  v_hold public.payment_holds%ROWTYPE;
  v_express BOOLEAN := NEW.order_type = 'express';
  v_request BOOLEAN := NEW.order_type = 'rider_request';
  v_recipient TEXT := COALESCE(NULLIF(NEW.delivery_address ->> 'name', ''), 'the recipient');
BEGIN
  -- Payment confirmed: the vendor can now accept it (a payment that lands
  -- after the customer cancelled is refunded instead; see confirm_order_payment)
  IF NEW.payment_status = 'paid' AND OLD.payment_status IS DISTINCT FROM 'paid' AND NEW.status = 'pending' THEN
    PERFORM public.notify_user(NEW.vendor_id, 'new_order', 'New order',
      'Order ' || v_ref || ' has been paid and is waiting for you to accept it.', NEW);
    PERFORM public.notify_user(NEW.customer_id, 'payment_confirmed', 'Payment confirmed',
      'We''ve received your payment for order ' || v_ref || '. The vendor will accept it shortly.', NEW);
    PERFORM public.queue_email(NEW.customer_id, 'payment_confirmed', 'Payment confirmed for order ' || v_ref,
      jsonb_build_object('order_number', NEW.order_number, 'total_amount', NEW.total_amount));
  END IF;

  IF NEW.status IS NOT DISTINCT FROM OLD.status THEN
    RETURN NEW;
  END IF;

  CASE NEW.status
    -- The vendor accepted: the customer is told, and nearby riders are
    -- alerted while it's prepared. (An admin taking a rider off the order
    -- also brings it back here: then only riders are alerted.)
    WHEN 'accepted' THEN
      IF OLD.status = 'pending' THEN
        PERFORM public.notify_user(NEW.customer_id, 'order_accepted', 'Order accepted',
          'The vendor accepted order ' || v_ref || ' and is preparing it. We''re finding a rider.', NEW);
      END IF;
      IF NEW.order_type = 'customer' AND NEW.delivery_type <> 'pickup' AND NEW.rider_id IS NULL AND NEW.payment_status = 'paid' THEN
        PERFORM public.notify_riders_of_order(NEW);
      END IF;

    WHEN 'ready_for_pickup' THEN
      -- Collection orders: the customer comes for it
      IF NEW.delivery_type = 'pickup' THEN
        PERFORM public.notify_user(NEW.customer_id, 'order_ready', 'Order ready',
          'Order ' || v_ref || ' is ready for you to collect.', NEW);
        RETURN NEW;
      END IF;
      -- Express and rider requests go live (a relieved rider brings them back
      -- here too: then only riders are alerted)
      IF OLD.status = 'pending' THEN
        IF v_request AND COALESCE(NEW.batch_seq, 1) = 1 THEN
          PERFORM public.notify_user(NEW.vendor_id, 'rider_request_live', 'Finding you a rider',
            CASE WHEN NEW.batch_id IS NOT NULL THEN 'Your batch is live. Nearby riders have been notified.'
                 ELSE 'Rider request ' || v_ref || ' is live. Nearby riders have been notified.' END, NEW);
        ELSIF v_express THEN
          PERFORM public.notify_user(NEW.customer_id, 'rider_request_live', 'Finding you a rider',
            'Cydex Express ' || v_ref || ' is paid. Nearby riders have been notified.', NEW);
        END IF;
      END IF;
      PERFORM public.notify_riders_of_order(NEW);

    WHEN 'rider_assigned' THEN
      IF v_request THEN
        IF COALESCE(NEW.batch_seq, 1) = 1 THEN
          PERFORM public.notify_user(NEW.vendor_id, 'rider_assigned', 'Rider on the way',
            CASE WHEN NEW.batch_id IS NOT NULL THEN 'A rider accepted your batch and will come to collect it.'
                 ELSE 'A rider accepted rider request ' || v_ref || ' and will come to collect it.' END, NEW);
        END IF;
      ELSE
        PERFORM public.notify_user(NEW.customer_id, 'rider_assigned', 'Rider assigned',
          'A rider has accepted ' || CASE WHEN v_express THEN 'Cydex Express ' ELSE 'order ' END || v_ref || '.', NEW);
        IF NOT v_express THEN
          PERFORM public.notify_user(NEW.vendor_id, 'rider_assigned', 'Rider assigned',
            'A rider accepted order ' || v_ref || ' and will come to collect it.'
            || CASE WHEN NEW.ready_for_pickup_at IS NULL THEN ' Mark it ready when it''s done.' ELSE '' END, NEW);
        END IF;
      END IF;

    WHEN 'picking_up' THEN
      IF v_express THEN
        PERFORM public.notify_user(NEW.customer_id, 'rider_heading_to_vendor', 'Rider on the way to you',
          'Your rider is heading to the pickup point for Cydex Express ' || v_ref || '. Ask them for their pickup code.', NEW);
      ELSIF NOT v_request THEN
        PERFORM public.notify_user(NEW.customer_id, 'rider_heading_to_vendor', 'Rider on the way to the vendor',
          'Your rider is heading to the vendor to collect order ' || v_ref || '.', NEW);
      END IF;

    WHEN 'at_vendor' THEN
      IF v_express THEN
        PERFORM public.notify_user(NEW.customer_id, 'rider_at_pickup', 'Your rider is here',
          'Your rider is at the pickup point for Cydex Express ' || v_ref || '. Ask them for their pickup code and hand the item over.', NEW);
      ELSIF v_request THEN
        IF COALESCE(NEW.batch_seq, 1) = 1 THEN
          PERFORM public.notify_user(NEW.vendor_id, 'rider_at_vendor', 'Your rider is here',
            CASE WHEN NEW.batch_id IS NOT NULL THEN 'Your rider is here to collect your batch.'
                 ELSE 'Your rider is here to collect rider request ' || v_ref || '.' END
            || ' Ask them for their pickup code.', NEW);
        END IF;
      ELSE
        PERFORM public.notify_user(NEW.vendor_id, 'rider_at_vendor', 'Rider is here',
          'The rider for order ' || v_ref || ' is at your store. Ask them for their pickup code and hand it over.', NEW);
        PERFORM public.notify_user(NEW.customer_id, 'rider_at_vendor_update', 'Rider at the vendor',
          'Your rider is at the vendor to collect order ' || v_ref || '.', NEW);
      END IF;

    WHEN 'out_for_delivery' THEN
      IF v_express THEN
        PERFORM public.notify_user(NEW.customer_id, 'out_for_delivery', 'Item on its way',
          'Your rider has collected Cydex Express ' || v_ref || ' and is heading to ' || v_recipient || '.', NEW);
      ELSIF v_request THEN
        IF COALESCE(NEW.batch_seq, 1) = 1 THEN
          PERFORM public.notify_user(NEW.vendor_id, 'picked_up', 'Order picked up',
            CASE WHEN NEW.batch_id IS NOT NULL THEN 'The rider has collected your batch.'
                 ELSE 'The rider has collected rider request ' || v_ref || '.' END, NEW);
        END IF;
      ELSE
        PERFORM public.notify_user(NEW.customer_id, 'out_for_delivery', 'Order on its way',
          'Your rider has picked up order ' || v_ref || '. Have your delivery code ready.', NEW);
        PERFORM public.notify_user(NEW.vendor_id, 'picked_up', 'Order picked up',
          'The rider has collected order ' || v_ref || '.', NEW);
      END IF;

    WHEN 'arrived' THEN
      IF v_express THEN
        PERFORM public.notify_user(NEW.customer_id, 'rider_arrived', 'Rider is around',
          'Your rider is at the drop-off for Cydex Express ' || v_ref || '. ' || v_recipient || ' should give them the delivery code.', NEW);
      ELSIF v_request THEN
        PERFORM public.notify_user(NEW.vendor_id, 'rider_arrived', 'Rider is around',
          'Your rider is at ' || v_recipient || '''s location for rider request ' || v_ref || '.', NEW);
      ELSE
        PERFORM public.notify_user(NEW.customer_id, 'rider_arrived', 'Your rider is around',
          'Your rider is around with order ' || v_ref || '. Meet them and give them your delivery code to collect it.', NEW);
      END IF;

    WHEN 'delivered' THEN
      SELECT * INTO v_hold FROM public.payment_holds WHERE order_id = NEW.id;
      IF v_express THEN
        PERFORM public.notify_user(NEW.customer_id, 'delivered', 'Item delivered',
          'Cydex Express ' || v_ref || ' was delivered to ' || v_recipient || '.', NEW);
      ELSIF v_request THEN
        PERFORM public.notify_user(NEW.vendor_id, 'delivered', 'Delivery complete',
          'Your rider request ' || v_ref || ' was delivered to ' || v_recipient || '.', NEW);
      ELSE
        PERFORM public.notify_user(NEW.customer_id, 'delivered', 'Order delivered',
          'Order ' || v_ref || ' has been delivered. Enjoy!', NEW);
        PERFORM public.notify_user(NEW.vendor_id, 'delivered', 'Order delivered',
          'Order ' || v_ref || ' was delivered. ₦' || to_char(COALESCE(v_hold.vendor_amount, 0), 'FM999,999,990.00')
          || ' has been added to your wallet.', NEW);
      END IF;
      PERFORM public.notify_user(NEW.rider_id, 'delivered', 'Delivery complete',
        'Order ' || v_ref || ' was delivered. ₦' || to_char(COALESCE(v_hold.rider_amount, 0), 'FM999,999,990.00')
        || ' has been added to your wallet.', NEW);

    WHEN 'cancelled' THEN
      IF NEW.cancelled_by = 'admin' THEN
        PERFORM public.notify_user(NEW.customer_id, 'cancelled', 'Order cancelled by Cydex',
          'Cydex cancelled order ' || v_ref || ': ' || COALESCE(NEW.cancel_reason, 'no reason given') || '.', NEW);
        PERFORM public.notify_user(NEW.vendor_id, 'cancelled', 'Order cancelled by Cydex',
          'Cydex cancelled order ' || v_ref || ': ' || COALESCE(NEW.cancel_reason, 'no reason given') || '.', NEW);
        PERFORM public.notify_user(NEW.rider_id, 'cancelled', 'Delivery cancelled',
          'Cydex cancelled order ' || v_ref || '. You no longer need to deliver it.', NEW);
        RETURN NEW;
      END IF;
      IF NEW.cancelled_by = 'system' THEN
        PERFORM public.notify_user(COALESCE(NEW.customer_id, NEW.vendor_id), 'cancelled', 'Order cancelled',
          'Order ' || v_ref || ' was cancelled because the payment wasn''t completed.', NEW);
        RETURN NEW;
      END IF;
      PERFORM public.notify_user(NEW.customer_id, 'cancelled', 'Order cancelled',
        'You cancelled ' || CASE WHEN v_express THEN 'Cydex Express ' ELSE 'order ' END || v_ref || '.', NEW);
      -- Vendors never saw unpaid orders, so only tell them about paid ones.
      -- (A cancelled rider request is the vendor's own action.)
      IF OLD.payment_status = 'paid' AND NEW.order_type = 'customer' THEN
        PERFORM public.notify_user(NEW.vendor_id, 'cancelled', 'Order cancelled',
          'The customer cancelled order ' || v_ref || '.', NEW);
      END IF;

    WHEN 'rejected' THEN
      PERFORM public.notify_user(NEW.customer_id, 'rejected', 'Order rejected',
        'The vendor couldn''t take order ' || v_ref || COALESCE(': ' || NULLIF(NEW.cancel_reason, ''), '') || '.', NEW);

    ELSE
      NULL;
  END CASE;

  RETURN NEW;
END;
$$;

-- Orders nobody with the preferred vehicle took in time open to every nearby
-- rider, and whoever placed them is told (runs every minute). The clock
-- starts when riders were first alerted: the vendor accepting a customer
-- order, or an Express / rider request going live.
CREATE OR REPLACE FUNCTION public.widen_preferred_orders()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE;
  v_minutes INTEGER;
  v_label TEXT;
  v_count INTEGER := 0;
BEGIN
  SELECT COALESCE(NULLIF(value, '')::integer, 10) INTO v_minutes FROM public.app_config WHERE key = 'preferred_mode_wait_minutes';
  v_minutes := COALESCE(v_minutes, 10);

  FOR o IN
    SELECT * FROM public.orders
    WHERE status = ANY (public.rider_open_statuses()) AND rider_id IS NULL AND payment_status = 'paid'
      AND delivery_type <> 'pickup'
      AND preferred_vehicle_type IS NOT NULL AND mode_widened_at IS NULL
      AND COALESCE(vendor_accepted_at, ready_for_pickup_at) < now() - make_interval(mins => v_minutes)
    ORDER BY batch_id, batch_seq
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM set_config('cydex.order_flow', 'on', true);
    UPDATE public.orders SET mode_widened_at = now() WHERE id = o.id;
    PERFORM public.notify_riders_of_order(o, true);
    IF COALESCE(o.batch_seq, 1) = 1 THEN
      SELECT COALESCE(customer_label, name) INTO v_label FROM public.vehicle_types WHERE key = o.preferred_vehicle_type;
      PERFORM public.notify_user(COALESCE(o.customer_id, o.vendor_id), 'mode_widened', 'Finding another rider',
        'No ' || COALESCE(v_label, 'preferred') || ' rider picked up '
        || CASE WHEN o.batch_id IS NOT NULL THEN 'your batch' ELSE '#' || o.order_number END
        || ' within ' || v_minutes || ' minutes, so we''ve offered it to our other delivery partners.', o);
    END IF;
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.widen_preferred_orders() FROM PUBLIC, anon, authenticated;

-- Riders on a delivery (now including "at the vendor") aren't sent offline
-- for being idle
CREATE OR REPLACE FUNCTION public.mark_stale_riders_offline()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count INTEGER;
  v_idle INTEGER;
  v_minutes INTEGER;
BEGIN
  UPDATE public.rider_profiles
  SET rider_status = 'offline'
  WHERE rider_status IS DISTINCT FROM 'offline'
    AND (
      current_location IS NULL
      OR NOT (current_location ? 'updated_at')
      OR (current_location ->> 'updated_at')::timestamptz < now() - interval '2 minutes'
    );
  GET DIAGNOSTICS v_count = ROW_COUNT;

  SELECT NULLIF(value, '')::integer INTO v_minutes FROM public.app_config WHERE key = 'rider_idle_minutes';
  IF COALESCE(v_minutes, 0) > 0 THEN
    UPDATE public.rider_profiles rp
    SET rider_status = 'offline', auto_offline_at = now()
    WHERE rp.rider_status = 'available'
      AND rp.online_since < now() - make_interval(mins => v_minutes)
      AND NOT EXISTS (
        SELECT 1 FROM public.orders o
        WHERE o.rider_id = rp.id
          AND (o.status = ANY (public.rider_active_statuses())
               OR o.rider_assigned_at > now() - make_interval(mins => v_minutes))
      );
    GET DIAGNOSTICS v_idle = ROW_COUNT;
    v_count := v_count + v_idle;
  END IF;
  RETURN v_count;
END;
$$;

-- ===================================================================
-- 6. Admin tools
-- ===================================================================

-- Take the rider off an order they haven't collected. A customer order goes
-- back to riders as "accepted" (the vendor may still be preparing it), an
-- Express or rider request as "ready_for_pickup".
CREATE OR REPLACE FUNCTION public.admin_relieve_rider(p_order_id UUID, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE;
  v_reason TEXT := NULLIF(trim(p_reason), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can relieve riders';
  END IF;
  IF v_reason IS NULL THEN
    RAISE EXCEPTION 'Give a reason';
  END IF;
  SELECT * INTO o FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF o.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF o.status NOT IN ('rider_assigned', 'picking_up', 'at_vendor') OR o.rider_id IS NULL THEN
    RAISE EXCEPTION 'A rider can only be relieved before they collect the order';
  END IF;

  PERFORM set_config('cydex.order_flow', 'on', true);
  UPDATE public.orders
  SET rider_id = NULL,
      status = CASE WHEN o.order_type = 'customer' THEN 'accepted' ELSE 'ready_for_pickup' END,
      rider_assigned_at = NULL, pickup_started_at = NULL, at_vendor_at = NULL,
      dispatch_priority = dispatch_priority + 1
  WHERE id = o.id;
  UPDATE public.deliveries
  SET rider_id = NULL, status = 'available', accepted_at = NULL, picking_up_at = NULL
  WHERE order_id = o.id;
  PERFORM public.replace_pickup_code(o.id);

  PERFORM public.notify_user(o.rider_id, 'relieved', 'Removed from an order',
    'An admin removed you from order #' || o.order_number || ': ' || v_reason, o);
  PERFORM public.log_admin_action('relieve_rider', 'order', o.id::text, jsonb_build_object('rider_id', o.rider_id, 'status', o.status), jsonb_build_object('reason', v_reason));
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_relieve_rider(UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_relieve_rider(UUID, TEXT) TO authenticated;

-- Give an order to a chosen rider: one waiting for a rider (from the moment
-- the vendor accepts) or one a rider hasn't collected yet
CREATE OR REPLACE FUNCTION public.admin_reassign_order(p_order_id uuid, p_rider_id uuid, p_reason text)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.orders%ROWTYPE;
  v_reason TEXT := NULLIF(trim(p_reason), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can reassign orders';
  END IF;
  IF v_reason IS NULL THEN
    RAISE EXCEPTION 'Give a reason';
  END IF;
  SELECT * INTO o FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF o.id IS NULL THEN
    RAISE EXCEPTION 'Order not found';
  END IF;
  IF o.status NOT IN ('accepted', 'ready_for_pickup', 'rider_assigned', 'picking_up', 'at_vendor')
     OR o.delivery_type = 'pickup' OR o.payment_status <> 'paid' THEN
    RAISE EXCEPTION 'Only orders waiting for or heading to pickup can be reassigned';
  END IF;
  IF p_rider_id IS NOT DISTINCT FROM o.rider_id THEN
    RAISE EXCEPTION 'That rider already has this order';
  END IF;
  IF NOT public.is_verified_rider(p_rider_id) THEN
    RAISE EXCEPTION 'Choose a verified rider';
  END IF;
  IF EXISTS (SELECT 1 FROM public.orders WHERE rider_id = p_rider_id
             AND status = ANY (public.rider_active_statuses())) THEN
    RAISE EXCEPTION 'That rider is already on a delivery';
  END IF;

  PERFORM set_config('cydex.order_flow', 'on', true);
  UPDATE public.orders
  SET rider_id = p_rider_id, status = 'rider_assigned', rider_assigned_at = now(), pickup_started_at = NULL,
      at_vendor_at = NULL, dispatch_priority = 0
  WHERE id = o.id;
  UPDATE public.deliveries
  SET rider_id = p_rider_id, status = 'accepted', accepted_at = now(), picking_up_at = NULL
  WHERE order_id = o.id;
  PERFORM public.replace_pickup_code(o.id);

  IF o.rider_id IS NOT NULL THEN
    PERFORM public.notify_user(o.rider_id, 'relieved', 'Removed from an order',
      'An admin moved order #' || o.order_number || ' to another rider: ' || v_reason, o);
    -- The status didn't change, so tell the customer about their new rider here
    IF o.status = 'rider_assigned' THEN
      PERFORM public.notify_user(COALESCE(o.customer_id, o.vendor_id), 'rider_assigned', 'New rider',
        'A different rider is now handling order #' || o.order_number || '.', o);
    END IF;
  END IF;
  PERFORM public.notify_user(p_rider_id, 'assigned_by_admin', 'New delivery assigned',
    'An admin assigned you order #' || o.order_number || '. Head to the vendor when you''re ready.', o);
  PERFORM public.log_admin_action('reassign_order', 'order', o.id::text, jsonb_build_object('rider_id', o.rider_id, 'status', o.status), jsonb_build_object('rider_id', p_rider_id, 'reason', v_reason));
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_reassign_order(UUID, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_reassign_order(UUID, UUID, TEXT) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_rider_candidates(p_order_id uuid)
RETURNS TABLE(rider_id uuid, name text, phone text, online boolean, distance_km numeric, busy boolean)
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can list riders';
  END IF;
  RETURN QUERY
  WITH pickup AS (
    SELECT (d.pickup_location ->> 'latitude')::float8 AS lat, (d.pickup_location ->> 'longitude')::float8 AS lng
    FROM public.deliveries d WHERE d.order_id = p_order_id LIMIT 1
  )
  SELECT p.id, p.name, p.phone,
         rp.rider_status::text = 'available',
         CASE WHEN rp.current_location ? 'latitude' AND (SELECT lat FROM pickup) IS NOT NULL THEN
           round((public.distance_m((rp.current_location ->> 'latitude')::float8, (rp.current_location ->> 'longitude')::float8,
                                    (SELECT lat FROM pickup), (SELECT lng FROM pickup)) / 1000)::numeric, 1)
         END,
         EXISTS (SELECT 1 FROM public.orders x WHERE x.rider_id = p.id
                 AND x.status = ANY (public.rider_active_statuses()))
  FROM public.verifications v
  JOIN public.profiles p ON p.id = v.profile_id
  LEFT JOIN public.rider_profiles rp ON rp.id = p.id
  WHERE v.role = 'rider' AND v.status = 'verified'
  ORDER BY 6, 4 DESC, 5 NULLS LAST;
END;
$$;

-- Orders list: p_status 'awaiting_rider' means every paid delivery order no
-- rider has taken yet (accepted by the vendor, or a live Express / request)
CREATE OR REPLACE FUNCTION public.admin_orders(
  p_search TEXT DEFAULT NULL, p_status TEXT DEFAULT NULL, p_order_type TEXT DEFAULT NULL,
  p_limit INTEGER DEFAULT 20, p_offset INTEGER DEFAULT 0
)
RETURNS TABLE (
  id UUID, order_number TEXT, order_type TEXT, status TEXT, payment_status TEXT, total_amount NUMERIC,
  created_at TIMESTAMPTZ, delivered_at TIMESTAMPTZ, customer_name TEXT, recipient_name TEXT,
  vendor_name TEXT, rider_id UUID, rider_name TEXT, item_count BIGINT, total_count BIGINT
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_q TEXT := NULLIF(trim(p_search), '');
BEGIN
  PERFORM public.require_admin();
  RETURN QUERY
  SELECT o.id, o.order_number, o.order_type, o.status, o.payment_status, o.total_amount, o.created_at, o.delivered_at,
         c.name, o.delivery_address ->> 'name', v.name, o.rider_id, r.name,
         (SELECT count(*) FROM public.order_items i WHERE i.order_id = o.id),
         count(*) OVER ()
  FROM public.orders o
  LEFT JOIN public.profiles c ON c.id = o.customer_id
  LEFT JOIN public.profiles v ON v.id = o.vendor_id
  LEFT JOIN public.profiles r ON r.id = o.rider_id
  WHERE (p_status IS NULL
         OR (p_status = 'awaiting_rider' AND o.status = ANY (public.rider_open_statuses()) AND o.rider_id IS NULL
             AND o.payment_status = 'paid' AND o.delivery_type <> 'pickup')
         OR o.status = p_status)
    AND (p_order_type IS NULL OR o.order_type = p_order_type)
    AND (v_q IS NULL OR o.order_number ILIKE '%' || v_q || '%' OR c.name ILIKE '%' || v_q || '%'
         OR c.email ILIKE '%' || v_q || '%' OR v.name ILIKE '%' || v_q || '%' OR r.name ILIKE '%' || v_q || '%'
         OR o.delivery_address ->> 'name' ILIKE '%' || v_q || '%' OR o.delivery_address ->> 'phone' ILIKE '%' || v_q || '%')
  ORDER BY o.created_at DESC
  LIMIT p_limit OFFSET p_offset;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_orders(TEXT, TEXT, TEXT, INTEGER, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_orders(TEXT, TEXT, TEXT, INTEGER, INTEGER) TO authenticated;

-- Orders needing attention (15 minutes for each step, 30 out for delivery)
CREATE OR REPLACE FUNCTION public.admin_orders_needing_attention()
RETURNS TABLE (
  order_id UUID,
  order_number TEXT,
  order_type TEXT,
  status TEXT,
  reason TEXT,
  since TIMESTAMPTZ,
  vendor_name TEXT,
  rider_name TEXT
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.require_admin();
  RETURN QUERY
  SELECT o.id, o.order_number, o.order_type, o.status, x.reason, x.since, v.name, r.name
  FROM public.orders o
  CROSS JOIN LATERAL (
    SELECT * FROM (VALUES
      (o.status = 'pending' AND o.payment_status = 'paid'
         AND COALESCE((SELECT h.created_at FROM public.payment_holds h WHERE h.order_id = o.id), o.created_at) < now() - interval '15 minutes',
       'Vendor hasn''t accepted', COALESCE((SELECT h.created_at FROM public.payment_holds h WHERE h.order_id = o.id), o.created_at)),
      -- Riders were alerted when the vendor accepted (or the request went live)
      (o.status = ANY (public.rider_open_statuses()) AND o.rider_id IS NULL AND o.payment_status = 'paid'
         AND o.delivery_type <> 'pickup'
         AND COALESCE(o.vendor_accepted_at, o.ready_for_pickup_at) < now() - interval '15 minutes',
       'No rider yet', COALESCE(o.vendor_accepted_at, o.ready_for_pickup_at)),
      (o.order_type = 'customer' AND o.ready_for_pickup_at IS NULL
         AND o.status IN ('accepted', 'rider_assigned', 'picking_up', 'at_vendor')
         AND o.vendor_accepted_at < now() - interval '15 minutes',
       'Not marked ready', o.vendor_accepted_at),
      (o.status = 'rider_assigned' AND o.rider_assigned_at < now() - interval '15 minutes',
       'Rider hasn''t set off', o.rider_assigned_at),
      (o.status = 'picking_up' AND o.pickup_started_at < now() - interval '15 minutes',
       'Rider hasn''t reached the vendor', o.pickup_started_at),
      (o.status = 'at_vendor' AND o.at_vendor_at < now() - interval '15 minutes',
       'Rider waiting at the vendor', o.at_vendor_at),
      (o.status = 'out_for_delivery' AND o.picked_up_at < now() - interval '30 minutes',
       'Delivery is taking long', o.picked_up_at),
      (o.status = 'arrived' AND o.arrived_at < now() - interval '15 minutes',
       'Rider is around, not delivered', o.arrived_at),
      (EXISTS (SELECT 1 FROM public.order_handover_codes c WHERE c.order_id = o.id AND c.failed_attempts >= 5 AND c.used_at IS NULL)
         AND o.status NOT IN ('delivered', 'cancelled', 'rejected'),
       'Handover code locked', o.updated_at)
    ) AS t(hit, reason, since)
    WHERE t.hit
  ) x
  LEFT JOIN public.profiles v ON v.id = o.vendor_id
  LEFT JOIN public.profiles r ON r.id = o.rider_id
  ORDER BY x.since;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_orders_needing_attention() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_orders_needing_attention() TO authenticated;

-- ===================================================================
-- 7. Orders already accepted when this goes live: give them a delivery
--    record so riders can see them, and alert nearby riders
-- ===================================================================

DO $$
DECLARE
  o public.orders%ROWTYPE;
BEGIN
  FOR o IN
    SELECT * FROM public.orders
    WHERE status = 'accepted' AND order_type = 'customer' AND payment_status = 'paid'
      AND delivery_type <> 'pickup' AND rider_id IS NULL
      AND NOT EXISTS (SELECT 1 FROM public.deliveries d WHERE d.order_id = orders.id)
  LOOP
    PERFORM public.create_delivery_row(o,
      COALESCE((SELECT prep_time_minutes FROM public.vendor_hours WHERE vendor_id = o.vendor_id), 15));
    PERFORM public.notify_riders_of_order(o);
  END LOOP;
END;
$$;

-- Overview: "active deliveries" includes riders at the vendor, and "waiting
-- for a rider" counts orders from the moment the vendor accepts them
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
    'active_deliveries', (SELECT count(*) FROM public.orders WHERE status = ANY (public.rider_active_statuses())),
    'awaiting_rider', (SELECT count(*) FROM public.orders WHERE status = ANY (public.rider_open_statuses()) AND rider_id IS NULL
                                  AND payment_status = 'paid' AND delivery_type <> 'pickup'),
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

