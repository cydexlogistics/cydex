-- ===================================================================
-- Admin -> Metrics -> Overview tab: platform figures for a period
--   public.admin_platform_metrics(p_start, p_end, p_prev_start, p_prev_end)
--   returns { current, previous } (previous is null when there's no earlier
--   period, e.g. all time). Each window has:
--
--   orders     orders placed in the window (orders.created_at; a manual log
--              on the date the order happened):
--                placed, paid (paid, or paid and refunded later), pending
--                (not paid yet), delivered, cancelled (cancelled or rejected
--                by the vendor), refunded
--   by_type    the same placed / paid / delivered for each kind of order:
--                customer (direct, in the app), manual (WhatsApp logs),
--                express (Cydex Express), rider_request
--   users      people who signed up in the window, per role (customers,
--              vendors, riders; admins left out), and how many of them are
--              verified now: vendors and riders by Admin -> Verifications
--              (also pending review), customers by confirming their email
--   vehicles   orders delivered in the window per vehicle type
--              (orders.rider_vehicle_type, the rider's vehicle at the time),
--              with how many riders made them
--
--   Windows: start inclusive (null = from the beginning), end exclusive.
-- ===================================================================

CREATE OR REPLACE FUNCTION public.platform_metrics_window(p_start TIMESTAMPTZ, p_end TIMESTAMPTZ)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH o AS (
    SELECT order_type, status, payment_status
    FROM public.orders
    WHERE (p_start IS NULL OR created_at >= p_start) AND created_at < p_end
  ),
  types AS (
    SELECT t FROM unnest(ARRAY['customer', 'manual', 'express', 'rider_request']) t
  ),
  roles AS (
    SELECT r FROM unnest(ARRAY['customer', 'vendor', 'rider']) r
  ),
  u AS (
    SELECT lower(p.role) AS role, v.status AS verification, au.email_confirmed_at
    FROM public.profiles p
    LEFT JOIN public.verifications v ON v.profile_id = p.id
    LEFT JOIN auth.users au ON au.id = p.id
    WHERE lower(p.role) IN ('customer', 'vendor', 'rider')
      AND (p_start IS NULL OR p.created_at >= p_start) AND p.created_at < p_end
  ),
  d AS (
    SELECT COALESCE(o.rider_vehicle_type, rp.vehicle_type::text, 'unknown') AS vehicle, o.rider_id
    FROM public.orders o
    LEFT JOIN public.rider_profiles rp ON rp.id = o.rider_id
    WHERE o.status = 'delivered' AND o.delivered_at IS NOT NULL
      AND (p_start IS NULL OR o.delivered_at >= p_start) AND o.delivered_at < p_end
  )
  SELECT jsonb_build_object(
    'orders', (SELECT jsonb_build_object(
      'placed', count(*),
      'paid', count(*) FILTER (WHERE payment_status IN ('paid', 'refunded')),
      'pending', count(*) FILTER (WHERE payment_status = 'pending'),
      'delivered', count(*) FILTER (WHERE status = 'delivered'),
      'cancelled', count(*) FILTER (WHERE status IN ('cancelled', 'rejected')),
      'refunded', count(*) FILTER (WHERE payment_status = 'refunded')) FROM o),
    'by_type', (SELECT jsonb_object_agg(types.t, (
      SELECT jsonb_build_object(
        'placed', count(*),
        'paid', count(*) FILTER (WHERE payment_status IN ('paid', 'refunded')),
        'delivered', count(*) FILTER (WHERE status = 'delivered'))
      FROM o WHERE o.order_type = types.t)) FROM types),
    'users', (SELECT jsonb_object_agg(roles.r, (
      SELECT jsonb_build_object(
        'signed_up', count(*),
        'verified', count(*) FILTER (WHERE CASE WHEN roles.r = 'customer' THEN email_confirmed_at IS NOT NULL
                                                 ELSE verification = 'verified' END),
        'pending', count(*) FILTER (WHERE roles.r <> 'customer' AND verification = 'pending'))
      FROM u WHERE u.role = roles.r)) FROM roles),
    'vehicles', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('key', x.vehicle, 'name', COALESCE(vt.name, initcap(replace(x.vehicle, '_', ' '))),
                                          'deliveries', x.deliveries, 'riders', x.riders)
                       ORDER BY x.deliveries DESC, x.vehicle)
      FROM (SELECT vehicle, count(*) AS deliveries, count(DISTINCT rider_id) AS riders FROM d GROUP BY vehicle) x
      LEFT JOIN public.vehicle_types vt ON vt.key = x.vehicle), '[]'::jsonb)
  );
$$;

REVOKE EXECUTE ON FUNCTION public.platform_metrics_window(TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_platform_metrics(
  p_end TIMESTAMPTZ,
  p_start TIMESTAMPTZ DEFAULT NULL,
  p_prev_start TIMESTAMPTZ DEFAULT NULL,
  p_prev_end TIMESTAMPTZ DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.require_admin();
  IF p_end IS NULL THEN
    RAISE EXCEPTION 'Choose the end of the period';
  END IF;
  RETURN jsonb_build_object(
    'current', public.platform_metrics_window(p_start, p_end),
    'previous', CASE WHEN p_prev_end IS NOT NULL THEN public.platform_metrics_window(p_prev_start, p_prev_end) END
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_platform_metrics(TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_platform_metrics(TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ) TO authenticated;
