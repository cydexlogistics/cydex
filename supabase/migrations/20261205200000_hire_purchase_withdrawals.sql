-- ===================================================================
-- Hire purchase: withdrawals, and progress after a payoff
--   * Riders can't withdraw while a hire purchase repayment is overdue, and
--     the next repayment of each active plan stays in their wallet (they can
--     withdraw the rest). Checked in request_payout, so the app and Squad
--     withdrawals both follow it.
--   * admin_hire_purchases also returns interest_waived, so a plan paid off
--     early (interest waived) shows as 100% settled.
-- See docs/ADMIN.md -> Hire-purchase.
-- ===================================================================

-- What a rider's hire purchase plans keep out of a withdrawal:
--   overdue_amount  instalments past due and unpaid (blocks withdrawals)
--   reserved        the next unpaid instalment of each active plan
--   next_due_date   the earliest of those
CREATE OR REPLACE FUNCTION public.hp_withdrawal_hold(p_rider UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH nxt AS (
    SELECT DISTINCT ON (i.plan_id) i.amount, i.due_date
    FROM public.hire_purchase_instalments i
    JOIN public.hire_purchases h ON h.id = i.plan_id
    WHERE h.rider_id = p_rider AND h.status = 'active' AND i.status IN ('pending', 'overdue')
    ORDER BY i.plan_id, i.instalment_no
  )
  SELECT jsonb_build_object(
    'overdue_amount', COALESCE((
      SELECT sum(i.amount) FROM public.hire_purchase_instalments i
      JOIN public.hire_purchases h ON h.id = i.plan_id
      WHERE h.rider_id = p_rider AND h.status = 'active' AND i.status = 'overdue'), 0),
    'reserved', COALESCE((SELECT sum(amount) FROM nxt), 0),
    'next_due_date', (SELECT min(due_date) FROM nxt));
$$;
REVOKE EXECUTE ON FUNCTION public.hp_withdrawal_hold(UUID) FROM PUBLIC, anon, authenticated;

-- Withdrawals (unchanged apart from the hire purchase check for riders)
CREATE OR REPLACE FUNCTION public.request_payout(p_amount numeric, p_bank_account_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_role TEXT := public.current_user_role();
  v_uid UUID := auth.uid();
  v_amount NUMERIC := round(p_amount, 2);
  v_fee NUMERIC := round(round(p_amount, 2) * public.payout_fee_rate(), 2);
  v_balance NUMERIC;
  v_bank_code TEXT;
  v_id UUID;
  v_hold JSONB;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not signed in';
  END IF;
  IF v_amount IS NULL OR v_amount <= 0 THEN
    RAISE EXCEPTION 'Enter an amount greater than zero';
  END IF;
  IF v_role IN ('vendor', 'rider') AND v_amount < public.min_payout_amount() THEN
    RAISE EXCEPTION 'The smallest amount you can withdraw is ₦%', to_char(public.min_payout_amount(), 'FM999,999,990');
  END IF;

  IF v_role = 'vendor' THEN
    SELECT bank_code INTO v_bank_code FROM public.vendor_bank_accounts WHERE id = p_bank_account_id AND vendor_id = v_uid;
    SELECT available_balance INTO v_balance FROM public.vendor_wallet WHERE vendor_id = v_uid FOR UPDATE;
  ELSIF v_role = 'rider' THEN
    SELECT bank_code INTO v_bank_code FROM public.rider_bank_details WHERE id = p_bank_account_id AND rider_id = v_uid;
    SELECT available_balance INTO v_balance FROM public.rider_wallet WHERE rider_id = v_uid FOR UPDATE;
  ELSIF v_role = 'customer' THEN
    SELECT bank_code INTO v_bank_code FROM public.customer_bank_accounts WHERE id = p_bank_account_id AND customer_id = v_uid;
    SELECT available_balance INTO v_balance FROM public.customer_wallet WHERE customer_id = v_uid FOR UPDATE;
  ELSE
    RAISE EXCEPTION 'Withdrawals aren''t available for this account';
  END IF;

  IF v_balance IS NULL THEN
    RAISE EXCEPTION 'Wallet not found';
  END IF;
  IF v_bank_code IS NULL OR v_bank_code = '' THEN
    RAISE EXCEPTION 'Bank account not found or missing its bank code. Please update your bank details.';
  END IF;
  IF COALESCE(v_balance, 0) < v_amount THEN
    RAISE EXCEPTION 'Insufficient balance';
  END IF;

  -- Riders on a hire purchase plan: nothing while a repayment is overdue, and
  -- the next repayment stays in the wallet
  IF v_role = 'rider' THEN
    v_hold := public.hp_withdrawal_hold(v_uid);
    IF (v_hold->>'overdue_amount')::numeric > 0 THEN
      RAISE EXCEPTION 'You have an overdue hire purchase repayment of %. Pay it from Repayments before you withdraw.',
        public.hp_naira((v_hold->>'overdue_amount')::numeric);
    END IF;
    IF v_amount > v_balance - (v_hold->>'reserved')::numeric THEN
      RAISE EXCEPTION 'You can withdraw up to %. % stays in your wallet for your next hire purchase repayment on %.',
        public.hp_naira(GREATEST(v_balance - (v_hold->>'reserved')::numeric, 0)),
        public.hp_naira((v_hold->>'reserved')::numeric),
        to_char((v_hold->>'next_due_date')::date, 'FMDD Mon YYYY');
    END IF;
  END IF;

  IF v_role = 'vendor' THEN
    UPDATE public.vendor_wallet
    SET available_balance = available_balance - v_amount, total_withdrawn = total_withdrawn + v_amount, updated_at = now()
    WHERE vendor_id = v_uid;
    INSERT INTO public.vendor_payout_requests (vendor_id, bank_account_id, amount, fee, net_amount, status)
    VALUES (v_uid, p_bank_account_id, v_amount, v_fee, v_amount - v_fee, 'pending') RETURNING id INTO v_id;
  ELSIF v_role = 'rider' THEN
    UPDATE public.rider_wallet
    SET available_balance = available_balance - v_amount, total_withdrawn = total_withdrawn + v_amount, updated_at = now()
    WHERE rider_id = v_uid;
    INSERT INTO public.rider_payout_requests (rider_id, bank_account_id, amount, fee, net_amount, status)
    VALUES (v_uid, p_bank_account_id, v_amount, v_fee, v_amount - v_fee, 'pending') RETURNING id INTO v_id;
  ELSE
    UPDATE public.customer_wallet
    SET available_balance = available_balance - v_amount, updated_at = now()
    WHERE customer_id = v_uid;
    INSERT INTO public.customer_withdrawal_requests (customer_id, bank_account_id, amount, fee, net_amount, status)
    VALUES (v_uid, p_bank_account_id, v_amount, v_fee, v_amount - v_fee, 'pending') RETURNING id INTO v_id;
  END IF;

  RETURN v_id;
END;
$function$;


-- Riders: their plans, wallet balance and what's held back from withdrawals
CREATE OR REPLACE FUNCTION public.my_hire_purchases()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not signed in';
  END IF;
  RETURN jsonb_build_object(
    'wallet_balance', COALESCE((SELECT available_balance FROM public.rider_wallet WHERE rider_id = v_uid), 0),
    'withdrawal_hold', public.hp_withdrawal_hold(v_uid),
    'plans', COALESCE((
      SELECT jsonb_agg(public.hp_plan_json(h.id) ORDER BY (h.status = 'active') DESC, h.created_at DESC)
      FROM public.hire_purchases h WHERE h.rider_id = v_uid), '[]'::jsonb));
END;
$$;

-- Admin list: also interest waived (a plan paid off early is fully settled)
DROP FUNCTION IF EXISTS public.admin_hire_purchases();
CREATE FUNCTION public.admin_hire_purchases()
RETURNS TABLE (
  id UUID, rider_id UUID, rider_name TEXT, rider_email TEXT, rider_phone TEXT, purpose TEXT, principal NUMERIC,
  interest_type TEXT, interest_rate NUMERIC, frequency TEXT, instalment_count INTEGER, total_amount NUMERIC,
  status TEXT, created_at TIMESTAMPTZ, paid_count BIGINT, paid_amount NUMERIC, interest_waived NUMERIC, outstanding NUMERIC,
  next_due_date DATE, next_due_amount NUMERIC, overdue_count BIGINT, overdue_amount NUMERIC
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.require_admin();
  RETURN QUERY
  SELECT h.id, h.rider_id, r.name::text, r.email::text, r.phone::text, h.purpose, h.principal, h.interest_type, h.interest_rate,
         h.frequency, h.instalment_count, h.total_amount, h.status, h.created_at,
         count(*) FILTER (WHERE i.status = 'paid'),
         COALESCE(sum(i.paid_amount) FILTER (WHERE i.status = 'paid'), 0),
         COALESCE(sum(i.interest_waived), 0),
         COALESCE(sum(i.amount) FILTER (WHERE i.status IN ('pending', 'overdue')), 0),
         min(i.due_date) FILTER (WHERE i.status IN ('pending', 'overdue')),
         (SELECT n.amount FROM public.hire_purchase_instalments n
          WHERE n.plan_id = h.id AND n.status IN ('pending', 'overdue') ORDER BY n.instalment_no LIMIT 1),
         count(*) FILTER (WHERE i.status = 'overdue'),
         COALESCE(sum(i.amount) FILTER (WHERE i.status = 'overdue'), 0)
  FROM public.hire_purchases h
  JOIN public.profiles r ON r.id = h.rider_id
  LEFT JOIN public.hire_purchase_instalments i ON i.plan_id = h.id
  GROUP BY h.id, r.name, r.email, r.phone
  ORDER BY (h.status = 'active') DESC, h.created_at DESC;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_hire_purchases() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_hire_purchases() TO authenticated;
