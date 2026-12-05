-- ===================================================================
-- Orders needing attention: flag stuck orders sooner
--   Every step is now flagged after 15 minutes, except out for delivery
--   after 30 (it was 15 to 60 minutes depending on the step), and an order
--   waiting at "Rider is around"
--   (arrived) is now flagged too. Locked handover codes are still flagged
--   right away. The clock starts when the order reached its current step.
-- See docs/ADMIN.md -> Overview.
-- ===================================================================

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
      (o.status = 'accepted' AND o.vendor_accepted_at < now() - interval '15 minutes',
       'Not marked ready', o.vendor_accepted_at),
      (o.status = 'ready_for_pickup' AND o.rider_id IS NULL AND o.ready_for_pickup_at < now() - interval '15 minutes',
       'No rider yet', o.ready_for_pickup_at),
      (o.status = 'rider_assigned' AND o.rider_assigned_at < now() - interval '15 minutes',
       'Rider hasn''t set off', o.rider_assigned_at),
      (o.status = 'picking_up' AND o.pickup_started_at < now() - interval '15 minutes',
       'Rider hasn''t collected it', o.pickup_started_at),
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
