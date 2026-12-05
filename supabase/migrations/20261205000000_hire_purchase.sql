-- ===================================================================
-- Hire purchase for riders
--   Admin -> Hire purchase: give a rider a plan (amount, interest, how often,
--   how many instalments, first due date). The repayment schedule is worked
--   out here, shown before saving, and stored one row per instalment.
--
--   Interest:
--     flat      the rate is charged once on the amount, and the total is split
--               into equal instalments (each part principal, part interest)
--     reducing  the rate is charged every period (month, week or day) on the
--               principal still owed: equal instalments, more interest early on
--
--   Repayments are taken from the rider's wallet automatically when due
--   (collect_due_instalments, every 15 minutes), but only when the wallet holds
--   the whole instalment. Otherwise it's marked overdue and retried.
--   Each deduction is a 'repayment' in rider_transactions, so riders see it with
--   their wallet transactions.
--
--   Riders can pay the next instalment early, or pay the plan off: instalments
--   already due are paid in full, later ones principal only (no more interest).
--   Admins can record payments made outside the app, record a payoff, or cancel.
-- See docs/ADMIN.md -> Hire purchase.
-- ===================================================================

-- Rider wallet deductions for repayments
ALTER TABLE public.rider_transactions DROP CONSTRAINT IF EXISTS rider_transactions_type_check;
ALTER TABLE public.rider_transactions ADD CONSTRAINT rider_transactions_type_check
  CHECK (type IN ('earning', 'withdrawal', 'bonus', 'adjustment', 'refund', 'repayment'));

CREATE TABLE IF NOT EXISTS public.hire_purchases (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  -- RESTRICT: a rider who still has a plan can't be deleted with it
  rider_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  -- Purpose, typed by the admin and shown to the rider, e.g. "Electric bike"
  purpose TEXT NOT NULL,
  principal NUMERIC(14,2) NOT NULL CHECK (principal > 0),
  interest_type TEXT NOT NULL CHECK (interest_type IN ('flat', 'reducing')),
  -- Percent. Flat: once on the amount. Reducing: every period.
  interest_rate NUMERIC(7,3) NOT NULL CHECK (interest_rate >= 0 AND interest_rate <= 100),
  frequency TEXT NOT NULL CHECK (frequency IN ('daily', 'weekly', 'monthly')),
  instalment_count INTEGER NOT NULL CHECK (instalment_count BETWEEN 1 AND 1000),
  first_due_date DATE NOT NULL,
  total_interest NUMERIC(14,2) NOT NULL,
  total_amount NUMERIC(14,2) NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'completed', 'cancelled')),
  note TEXT,
  created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  completed_at TIMESTAMPTZ,
  cancelled_at TIMESTAMPTZ,
  cancel_reason TEXT
);
CREATE INDEX IF NOT EXISTS hire_purchases_rider_idx ON public.hire_purchases (rider_id);
CREATE INDEX IF NOT EXISTS hire_purchases_status_idx ON public.hire_purchases (status);

CREATE TABLE IF NOT EXISTS public.hire_purchase_instalments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  plan_id UUID NOT NULL REFERENCES public.hire_purchases(id) ON DELETE CASCADE,
  instalment_no INTEGER NOT NULL,
  due_date DATE NOT NULL,
  principal NUMERIC(14,2) NOT NULL,
  interest NUMERIC(14,2) NOT NULL,
  amount NUMERIC(14,2) NOT NULL,
  -- pending: not due yet (or due and not collected yet); overdue: due, the wallet didn't have enough
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'overdue', 'paid', 'cancelled')),
  -- What was actually paid: the amount, or only the principal when paid off early
  paid_amount NUMERIC(14,2),
  interest_waived NUMERIC(14,2) NOT NULL DEFAULT 0,
  -- wallet: taken when due; wallet_early: rider paid ahead; payoff: rider paid the plan off;
  -- offline / offline_payoff: an admin recorded a payment made outside the app
  paid_via TEXT CHECK (paid_via IN ('wallet', 'wallet_early', 'payoff', 'offline', 'offline_payoff')),
  paid_at TIMESTAMPTZ,
  transaction_id UUID REFERENCES public.rider_transactions(id) ON DELETE SET NULL,
  reference TEXT,
  note TEXT,
  recorded_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  overdue_since DATE,
  UNIQUE (plan_id, instalment_no)
);
CREATE INDEX IF NOT EXISTS hire_purchase_instalments_due_idx
  ON public.hire_purchase_instalments (due_date) WHERE status IN ('pending', 'overdue');

ALTER TABLE public.hire_purchases ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.hire_purchase_instalments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Riders see their hire purchases" ON public.hire_purchases;
CREATE POLICY "Riders see their hire purchases" ON public.hire_purchases
  FOR SELECT USING (rider_id = auth.uid() OR public.is_admin());
DROP POLICY IF EXISTS "Riders see their instalments" ON public.hire_purchase_instalments;
CREATE POLICY "Riders see their instalments" ON public.hire_purchase_instalments
  FOR SELECT USING (public.is_admin() OR EXISTS (
    SELECT 1 FROM public.hire_purchases h WHERE h.id = plan_id AND h.rider_id = auth.uid()));
-- Every change goes through the functions below

-- ===================================================================
-- 1. The schedule
-- ===================================================================

-- "₦12,500" or "₦12,500.50"
CREATE OR REPLACE FUNCTION public.hp_naira(p_amount NUMERIC)
RETURNS TEXT
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT '₦' || CASE WHEN p_amount = trunc(p_amount) THEN to_char(p_amount, 'FM999,999,999,990')
                     ELSE to_char(p_amount, 'FM999,999,999,990.00') END;
$$;

-- One row per instalment. The last one takes the rounding, so the principal
-- column always adds up to the amount.
CREATE OR REPLACE FUNCTION public.hire_purchase_schedule(
  p_principal NUMERIC, p_rate NUMERIC, p_interest_type TEXT, p_frequency TEXT, p_count INTEGER, p_first_due DATE
)
RETURNS TABLE (instalment_no INTEGER, due_date DATE, principal NUMERIC, interest NUMERIC, amount NUMERIC)
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  v_p NUMERIC := round(p_principal, 2);
  v_r NUMERIC := p_rate / 100;
  v_step INTERVAL := CASE p_frequency WHEN 'daily' THEN interval '1 day' WHEN 'weekly' THEN interval '1 week' ELSE interval '1 month' END;
  v_interest NUMERIC;
  v_each_p NUMERIC;
  v_each_i NUMERIC;
  v_payment NUMERIC;
  v_balance NUMERIC;
  i INTEGER;
BEGIN
  IF p_principal IS NULL OR p_principal <= 0 THEN
    RAISE EXCEPTION 'Enter an amount greater than zero';
  END IF;
  IF p_principal > 100000000 THEN
    RAISE EXCEPTION 'The amount can''t be more than ₦100,000,000';
  END IF;
  IF p_rate IS NULL OR p_rate < 0 OR p_rate > 100 THEN
    RAISE EXCEPTION 'The interest rate must be between 0 and 100%%';
  END IF;
  IF p_interest_type IS NULL OR p_interest_type NOT IN ('flat', 'reducing') THEN
    RAISE EXCEPTION 'Choose flat or reducing interest';
  END IF;
  IF p_frequency IS NULL OR p_frequency NOT IN ('daily', 'weekly', 'monthly') THEN
    RAISE EXCEPTION 'Choose daily, weekly or monthly repayments';
  END IF;
  IF p_count IS NULL OR p_count < 1 OR p_count > 1000 THEN
    RAISE EXCEPTION 'The number of instalments must be between 1 and 1,000';
  END IF;
  IF p_first_due IS NULL THEN
    RAISE EXCEPTION 'Choose the date of the first repayment';
  END IF;

  IF p_interest_type = 'flat' OR v_r = 0 THEN
    -- Interest once on the amount, everything split equally
    v_interest := round(v_p * v_r, 2);
    v_each_p := trunc(v_p / p_count, 2);
    v_each_i := trunc(v_interest / p_count, 2);
    FOR i IN 1..p_count LOOP
      instalment_no := i;
      -- Counted from the first date, so 31 Jan, 28 Feb, 31 Mar (not 28 Mar)
      due_date := (p_first_due + (i - 1) * v_step)::date;
      principal := CASE WHEN i = p_count THEN v_p - v_each_p * (p_count - 1) ELSE v_each_p END;
      interest := CASE WHEN i = p_count THEN v_interest - v_each_i * (p_count - 1) ELSE v_each_i END;
      amount := principal + interest;
      RETURN NEXT;
    END LOOP;
  ELSE
    -- Reducing balance: the same payment every period; interest on what's still owed
    v_payment := round(v_p * v_r / (1 - power(1 + v_r, -p_count)), 2);
    v_balance := v_p;
    FOR i IN 1..p_count LOOP
      instalment_no := i;
      due_date := (p_first_due + (i - 1) * v_step)::date;
      interest := round(v_balance * v_r, 2);
      principal := CASE WHEN i = p_count THEN v_balance ELSE LEAST(GREATEST(v_payment - interest, 0), v_balance) END;
      amount := principal + interest;
      v_balance := v_balance - principal;
      RETURN NEXT;
    END LOOP;
  END IF;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.hire_purchase_schedule(NUMERIC, NUMERIC, TEXT, TEXT, INTEGER, DATE) FROM PUBLIC, anon, authenticated;

-- What paying a plan off costs today: instalments already due in full, later
-- ones principal only
CREATE OR REPLACE FUNCTION public.hp_payoff_amount(p_plan_id UUID)
RETURNS NUMERIC
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(sum(CASE WHEN due_date <= CURRENT_DATE THEN amount ELSE principal END), 0)
  FROM public.hire_purchase_instalments
  WHERE plan_id = p_plan_id AND status IN ('pending', 'overdue');
$$;
REVOKE EXECUTE ON FUNCTION public.hp_payoff_amount(UUID) FROM PUBLIC, anon, authenticated;

-- A plan with its instalments and totals, for the admin and the rider
CREATE OR REPLACE FUNCTION public.hp_plan_json(p_plan_id UUID)
RETURNS JSONB
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT to_jsonb(h) || jsonb_build_object(
    'rider_name', r.name, 'rider_email', r.email, 'rider_phone', r.phone,
    'created_by_name', c.name,
    'paid_amount', COALESCE((SELECT sum(paid_amount) FROM public.hire_purchase_instalments WHERE plan_id = h.id AND status = 'paid'), 0),
    'paid_count', (SELECT count(*) FROM public.hire_purchase_instalments WHERE plan_id = h.id AND status = 'paid'),
    'interest_waived', COALESCE((SELECT sum(interest_waived) FROM public.hire_purchase_instalments WHERE plan_id = h.id), 0),
    'outstanding', COALESCE((SELECT sum(amount) FROM public.hire_purchase_instalments WHERE plan_id = h.id AND status IN ('pending', 'overdue')), 0),
    'overdue_count', (SELECT count(*) FROM public.hire_purchase_instalments WHERE plan_id = h.id AND status = 'overdue'),
    'overdue_amount', COALESCE((SELECT sum(amount) FROM public.hire_purchase_instalments WHERE plan_id = h.id AND status = 'overdue'), 0),
    'payoff_amount', CASE WHEN h.status = 'active' THEN public.hp_payoff_amount(h.id) ELSE 0 END,
    'instalments', COALESCE((
      SELECT jsonb_agg(to_jsonb(i) || jsonb_build_object('recorded_by_name', a.name) ORDER BY i.instalment_no)
      FROM public.hire_purchase_instalments i
      LEFT JOIN public.profiles a ON a.id = i.recorded_by
      WHERE i.plan_id = h.id), '[]'::jsonb)
  )
  FROM public.hire_purchases h
  JOIN public.profiles r ON r.id = h.rider_id
  LEFT JOIN public.profiles c ON c.id = h.created_by
  WHERE h.id = p_plan_id;
$$;
REVOKE EXECUTE ON FUNCTION public.hp_plan_json(UUID) FROM PUBLIC, anon, authenticated;

-- ===================================================================
-- 2. Taking money from the wallet
-- ===================================================================

-- Takes p_amount from the rider's wallet and records it as a repayment.
-- Returns the transaction, or NULL if the wallet doesn't hold enough.
CREATE OR REPLACE FUNCTION public.hp_take_from_wallet(p_rider UUID, p_amount NUMERIC, p_plan UUID, p_description TEXT, p_meta JSONB)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_balance NUMERIC;
  v_tx UUID;
BEGIN
  IF p_amount IS NULL OR p_amount <= 0 THEN
    RAISE EXCEPTION 'Nothing to pay';
  END IF;
  SELECT available_balance INTO v_balance FROM public.rider_wallet WHERE rider_id = p_rider FOR UPDATE;
  IF COALESCE(v_balance, 0) < p_amount THEN
    RETURN NULL;
  END IF;
  UPDATE public.rider_wallet SET available_balance = available_balance - p_amount, updated_at = now() WHERE rider_id = p_rider;
  INSERT INTO public.rider_transactions (rider_id, transaction_id, type, amount, fee, net_amount, status, description,
                                         reference_id, reference_type, processed_at, metadata)
  VALUES (p_rider, 'HP-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12)), 'repayment', p_amount, 0, p_amount,
          'completed', p_description, p_plan, 'hire_purchase', now(), COALESCE(p_meta, '{}'::jsonb))
  RETURNING id INTO v_tx;
  RETURN v_tx;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.hp_take_from_wallet(UUID, NUMERIC, UUID, TEXT, JSONB) FROM PUBLIC, anon, authenticated;

-- Pays one instalment from the wallet (the caller has locked the plan).
-- false if the wallet doesn't hold the whole instalment.
CREATE OR REPLACE FUNCTION public.hp_collect(p_inst public.hire_purchase_instalments, p_plan public.hire_purchases, p_via TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tx UUID;
BEGIN
  v_tx := public.hp_take_from_wallet(
    p_plan.rider_id, p_inst.amount, p_plan.id,
    format('Hire purchase: %s (instalment %s of %s)', p_plan.purpose, p_inst.instalment_no, p_plan.instalment_count),
    jsonb_build_object('instalment_id', p_inst.id, 'instalment_no', p_inst.instalment_no));
  IF v_tx IS NULL THEN
    RETURN false;
  END IF;
  UPDATE public.hire_purchase_instalments
  SET status = 'paid', paid_amount = amount, paid_via = p_via, paid_at = now(), transaction_id = v_tx
  WHERE id = p_inst.id;
  RETURN true;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.hp_collect(public.hire_purchase_instalments, public.hire_purchases, TEXT) FROM PUBLIC, anon, authenticated;

-- Closes the plan once nothing is left to pay. true if it just closed.
CREATE OR REPLACE FUNCTION public.hp_finish_if_done(p_plan_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  h public.hire_purchases%ROWTYPE;
BEGIN
  IF EXISTS (SELECT 1 FROM public.hire_purchase_instalments WHERE plan_id = p_plan_id AND status IN ('pending', 'overdue')) THEN
    RETURN false;
  END IF;
  UPDATE public.hire_purchases SET status = 'completed', completed_at = now(), updated_at = now()
  WHERE id = p_plan_id AND status = 'active'
  RETURNING * INTO h;
  IF h.id IS NULL THEN
    RETURN false;
  END IF;
  PERFORM public.notify_user(h.rider_id, 'hire_purchase', 'Hire purchase paid off',
    format('Congratulations! Your “%s” plan is fully paid.', h.purpose));
  RETURN true;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.hp_finish_if_done(UUID) FROM PUBLIC, anon, authenticated;

-- Scheduled: takes every due instalment the rider's wallet can cover, oldest
-- first. One the wallet can't cover is marked overdue (the rider is told once)
-- and the plan's later instalments wait behind it.
CREATE OR REPLACE FUNCTION public.collect_due_instalments()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_plan_id UUID;
  h public.hire_purchases%ROWTYPE;
  i public.hire_purchase_instalments%ROWTYPE;
  v_count INTEGER := 0;
BEGIN
  FOR v_plan_id IN
    SELECT DISTINCT i2.plan_id
    FROM public.hire_purchase_instalments i2
    JOIN public.hire_purchases h2 ON h2.id = i2.plan_id
    WHERE h2.status = 'active' AND i2.status IN ('pending', 'overdue') AND i2.due_date <= CURRENT_DATE
  LOOP
    BEGIN
      SELECT * INTO h FROM public.hire_purchases WHERE id = v_plan_id FOR UPDATE;
      CONTINUE WHEN h.status <> 'active';
      FOR i IN
        SELECT * FROM public.hire_purchase_instalments
        WHERE plan_id = h.id AND status IN ('pending', 'overdue') AND due_date <= CURRENT_DATE
        ORDER BY instalment_no
      LOOP
        IF public.hp_collect(i, h, 'wallet') THEN
          v_count := v_count + 1;
          PERFORM public.notify_user(h.rider_id, 'hire_purchase', 'Repayment taken',
            format('%s was taken from your wallet for instalment %s of %s of your “%s” plan.',
                   public.hp_naira(i.amount), i.instalment_no, h.instalment_count, h.purpose));
        ELSE
          IF i.status = 'pending' THEN
            UPDATE public.hire_purchase_instalments SET status = 'overdue', overdue_since = CURRENT_DATE WHERE id = i.id;
            PERFORM public.notify_user(h.rider_id, 'hire_purchase', 'Repayment overdue',
              format('Instalment %s of your “%s” plan (%s) was due on %s, but your wallet doesn''t have enough. It''ll be taken as soon as it does.',
                     i.instalment_no, h.purpose, public.hp_naira(i.amount), to_char(i.due_date, 'FMDD Mon YYYY')));
          END IF;
          EXIT;
        END IF;
      END LOOP;
      PERFORM public.hp_finish_if_done(h.id);
    EXCEPTION WHEN OTHERS THEN
      -- One plan's problem doesn't stop the others
      RAISE WARNING 'collect_due_instalments: plan %: %', v_plan_id, SQLERRM;
    END;
  END LOOP;
  RETURN v_count;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.collect_due_instalments() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_available_extensions WHERE name = 'pg_cron') THEN
    CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
    PERFORM cron.schedule('collect-due-instalments', '*/15 * * * *', 'SELECT public.collect_due_instalments()');
  END IF;
END;
$$;

-- ===================================================================
-- 3. Admin
-- ===================================================================

-- The schedule a plan would have, before saving it
CREATE OR REPLACE FUNCTION public.admin_hire_purchase_preview(
  p_principal NUMERIC, p_rate NUMERIC, p_interest_type TEXT, p_frequency TEXT, p_count INTEGER, p_first_due DATE
)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v JSONB;
BEGIN
  PERFORM public.require_admin();
  SELECT jsonb_build_object(
    'principal', sum(s.principal), 'interest', sum(s.interest), 'total', sum(s.amount),
    'instalments', jsonb_agg(to_jsonb(s) ORDER BY s.instalment_no))
  INTO v
  FROM public.hire_purchase_schedule(p_principal, p_rate, p_interest_type, p_frequency, p_count, p_first_due) s;
  RETURN v;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_create_hire_purchase(
  p_rider_id UUID, p_purpose TEXT, p_principal NUMERIC, p_rate NUMERIC, p_interest_type TEXT, p_frequency TEXT,
  p_count INTEGER, p_first_due DATE, p_note TEXT DEFAULT NULL
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id UUID;
  v_interest NUMERIC;
  v_total NUMERIC;
  v_first NUMERIC;
BEGIN
  PERFORM public.require_admin();
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = p_rider_id AND lower(role) = 'rider') THEN
    RAISE EXCEPTION 'Choose a rider';
  END IF;
  IF length(trim(COALESCE(p_purpose, ''))) < 2 THEN
    RAISE EXCEPTION 'Say what the plan is for';
  END IF;
  IF p_first_due < CURRENT_DATE THEN
    RAISE EXCEPTION 'The first repayment can''t be in the past';
  END IF;

  SELECT sum(s.interest), sum(s.amount) INTO v_interest, v_total
  FROM public.hire_purchase_schedule(p_principal, p_rate, p_interest_type, p_frequency, p_count, p_first_due) s;

  INSERT INTO public.hire_purchases (rider_id, purpose, principal, interest_type, interest_rate, frequency, instalment_count,
                                     first_due_date, total_interest, total_amount, note, created_by)
  VALUES (p_rider_id, trim(p_purpose), round(p_principal, 2), p_interest_type, p_rate, p_frequency, p_count,
          p_first_due, v_interest, v_total, NULLIF(trim(COALESCE(p_note, '')), ''), auth.uid())
  RETURNING id INTO v_id;

  INSERT INTO public.hire_purchase_instalments (plan_id, instalment_no, due_date, principal, interest, amount)
  SELECT v_id, s.instalment_no, s.due_date, s.principal, s.interest, s.amount
  FROM public.hire_purchase_schedule(p_principal, p_rate, p_interest_type, p_frequency, p_count, p_first_due) s;

  SELECT amount INTO v_first FROM public.hire_purchase_instalments WHERE plan_id = v_id AND instalment_no = 1;

  PERFORM public.log_admin_action('hire_purchase_created', 'hire_purchase', v_id::text, NULL,
    jsonb_build_object('rider_id', p_rider_id, 'purpose', trim(p_purpose), 'principal', p_principal, 'interest_type', p_interest_type,
                       'interest_rate', p_rate, 'frequency', p_frequency, 'instalments', p_count, 'first_due_date', p_first_due,
                       'total', v_total));
  PERFORM public.notify_user(p_rider_id, 'hire_purchase', 'Hire purchase plan added',
    format('%s: %s in %s %s instalments, the first (%s) on %s. Repayments are taken from your wallet when due. See Repayments for the details.',
           trim(p_purpose), public.hp_naira(v_total), p_count, p_frequency, public.hp_naira(v_first), to_char(p_first_due, 'FMDD Mon YYYY')));
  RETURN v_id;
END;
$$;

-- Every plan, with what's been paid and what's overdue
CREATE OR REPLACE FUNCTION public.admin_hire_purchases()
RETURNS TABLE (
  id UUID, rider_id UUID, rider_name TEXT, rider_email TEXT, rider_phone TEXT, purpose TEXT, principal NUMERIC,
  interest_type TEXT, interest_rate NUMERIC, frequency TEXT, instalment_count INTEGER, total_amount NUMERIC,
  status TEXT, created_at TIMESTAMPTZ, paid_count BIGINT, paid_amount NUMERIC, outstanding NUMERIC,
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

-- For the page's figures and the Overview's To do
CREATE OR REPLACE FUNCTION public.admin_hire_purchase_summary()
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.require_admin();
  RETURN (
    SELECT jsonb_build_object(
      'active', (SELECT count(*) FROM public.hire_purchases WHERE status = 'active'),
      'overdue_plans', count(DISTINCT i.plan_id) FILTER (WHERE i.status = 'overdue'),
      'overdue_instalments', count(*) FILTER (WHERE i.status = 'overdue'),
      'overdue_amount', COALESCE(sum(i.amount) FILTER (WHERE i.status = 'overdue'), 0),
      'outstanding', COALESCE(sum(i.amount) FILTER (WHERE i.status IN ('pending', 'overdue')), 0),
      'collected', COALESCE(sum(i.paid_amount) FILTER (WHERE i.status = 'paid'), 0))
    FROM public.hire_purchase_instalments i
    JOIN public.hire_purchases h ON h.id = i.plan_id
    WHERE h.status <> 'cancelled' OR i.status = 'paid'
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_hire_purchase_detail(p_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v JSONB;
BEGIN
  PERFORM public.require_admin();
  v := public.hp_plan_json(p_id);
  IF v IS NULL THEN
    RAISE EXCEPTION 'Plan not found';
  END IF;
  RETURN v || jsonb_build_object('wallet_balance',
    COALESCE((SELECT available_balance FROM public.rider_wallet WHERE rider_id = (v->>'rider_id')::uuid), 0));
END;
$$;

-- An instalment paid outside the app (cash, bank transfer)
CREATE OR REPLACE FUNCTION public.admin_mark_instalment_paid(p_instalment_id UUID, p_reference TEXT DEFAULT NULL, p_note TEXT DEFAULT NULL)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  h public.hire_purchases%ROWTYPE;
  i public.hire_purchase_instalments%ROWTYPE;
BEGIN
  PERFORM public.require_admin();
  SELECT * INTO h FROM public.hire_purchases
  WHERE id = (SELECT plan_id FROM public.hire_purchase_instalments WHERE id = p_instalment_id) FOR UPDATE;
  IF h.id IS NULL THEN
    RAISE EXCEPTION 'Instalment not found';
  END IF;
  IF h.status <> 'active' THEN
    RAISE EXCEPTION 'This plan is no longer active';
  END IF;
  SELECT * INTO i FROM public.hire_purchase_instalments WHERE id = p_instalment_id;
  IF i.status NOT IN ('pending', 'overdue') THEN
    RAISE EXCEPTION 'This instalment is already paid';
  END IF;

  UPDATE public.hire_purchase_instalments
  SET status = 'paid', paid_amount = amount, paid_via = 'offline', paid_at = now(), recorded_by = auth.uid(),
      reference = NULLIF(trim(COALESCE(p_reference, '')), ''), note = NULLIF(trim(COALESCE(p_note, '')), '')
  WHERE id = i.id;

  PERFORM public.log_admin_action('hire_purchase_instalment_paid', 'hire_purchase', h.id::text,
    jsonb_build_object('instalment_no', i.instalment_no, 'status', i.status),
    jsonb_build_object('instalment_no', i.instalment_no, 'status', 'paid', 'amount', i.amount, 'reference', p_reference, 'note', p_note));
  PERFORM public.notify_user(h.rider_id, 'hire_purchase', 'Repayment recorded',
    format('We''ve recorded your payment of %s for instalment %s of %s of your “%s” plan.',
           public.hp_naira(i.amount), i.instalment_no, h.instalment_count, h.purpose));
  PERFORM public.hp_finish_if_done(h.id);
END;
$$;

-- The rider paid the plan off outside the app: what's due in full, the rest principal only
CREATE OR REPLACE FUNCTION public.admin_record_hire_purchase_payoff(p_plan_id UUID, p_reference TEXT DEFAULT NULL, p_note TEXT DEFAULT NULL)
RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  h public.hire_purchases%ROWTYPE;
  v_amount NUMERIC;
BEGIN
  PERFORM public.require_admin();
  SELECT * INTO h FROM public.hire_purchases WHERE id = p_plan_id FOR UPDATE;
  IF h.id IS NULL THEN
    RAISE EXCEPTION 'Plan not found';
  END IF;
  IF h.status <> 'active' THEN
    RAISE EXCEPTION 'This plan is no longer active';
  END IF;
  v_amount := public.hp_payoff_amount(h.id);

  UPDATE public.hire_purchase_instalments
  SET status = 'paid',
      paid_amount = CASE WHEN due_date <= CURRENT_DATE THEN amount ELSE principal END,
      interest_waived = CASE WHEN due_date <= CURRENT_DATE THEN 0 ELSE interest END,
      paid_via = 'offline_payoff', paid_at = now(), recorded_by = auth.uid(),
      reference = NULLIF(trim(COALESCE(p_reference, '')), ''), note = NULLIF(trim(COALESCE(p_note, '')), '')
  WHERE plan_id = h.id AND status IN ('pending', 'overdue');

  PERFORM public.log_admin_action('hire_purchase_paid_off', 'hire_purchase', h.id::text, NULL,
    jsonb_build_object('amount', v_amount, 'reference', p_reference, 'note', p_note, 'outside_app', true));
  PERFORM public.notify_user(h.rider_id, 'hire_purchase', 'Payoff recorded',
    format('We''ve recorded your payment of %s to pay off your “%s” plan.', public.hp_naira(v_amount), h.purpose));
  PERFORM public.hp_finish_if_done(h.id);
  RETURN v_amount;
END;
$$;

-- Stops the plan: nothing more is taken. Paid instalments stay paid.
CREATE OR REPLACE FUNCTION public.admin_cancel_hire_purchase(p_plan_id UUID, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  h public.hire_purchases%ROWTYPE;
BEGIN
  PERFORM public.require_admin();
  IF length(trim(COALESCE(p_reason, ''))) < 3 THEN
    RAISE EXCEPTION 'Give a reason';
  END IF;
  SELECT * INTO h FROM public.hire_purchases WHERE id = p_plan_id FOR UPDATE;
  IF h.id IS NULL THEN
    RAISE EXCEPTION 'Plan not found';
  END IF;
  IF h.status <> 'active' THEN
    RAISE EXCEPTION 'This plan is no longer active';
  END IF;

  UPDATE public.hire_purchase_instalments SET status = 'cancelled' WHERE plan_id = h.id AND status IN ('pending', 'overdue');
  UPDATE public.hire_purchases
  SET status = 'cancelled', cancelled_at = now(), cancel_reason = trim(p_reason), updated_at = now()
  WHERE id = h.id;

  PERFORM public.log_admin_action('hire_purchase_cancelled', 'hire_purchase', h.id::text,
    jsonb_build_object('status', 'active'), jsonb_build_object('status', 'cancelled', 'reason', trim(p_reason)));
  PERFORM public.notify_user(h.rider_id, 'hire_purchase', 'Hire purchase plan cancelled',
    format('Your “%s” plan has been cancelled: %s. Nothing more will be taken from your wallet for it.', h.purpose, trim(p_reason)));
END;
$$;

-- ===================================================================
-- 4. Riders
-- ===================================================================

-- Their plans, newest active first, and their wallet balance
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
    'plans', COALESCE((
      SELECT jsonb_agg(public.hp_plan_json(h.id) ORDER BY (h.status = 'active') DESC, h.created_at DESC)
      FROM public.hire_purchases h WHERE h.rider_id = v_uid), '[]'::jsonb));
END;
$$;

-- Pay the next unpaid instalment now, from the wallet
CREATE OR REPLACE FUNCTION public.pay_hire_purchase_instalment(p_plan_id UUID)
RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  h public.hire_purchases%ROWTYPE;
  i public.hire_purchase_instalments%ROWTYPE;
BEGIN
  SELECT * INTO h FROM public.hire_purchases WHERE id = p_plan_id AND rider_id = auth.uid() FOR UPDATE;
  IF h.id IS NULL THEN
    RAISE EXCEPTION 'Plan not found';
  END IF;
  IF h.status <> 'active' THEN
    RAISE EXCEPTION 'This plan is no longer active';
  END IF;
  SELECT * INTO i FROM public.hire_purchase_instalments
  WHERE plan_id = h.id AND status IN ('pending', 'overdue') ORDER BY instalment_no LIMIT 1;
  IF i.id IS NULL THEN
    RAISE EXCEPTION 'Nothing left to pay';
  END IF;
  IF NOT public.hp_collect(i, h, CASE WHEN i.due_date > CURRENT_DATE THEN 'wallet_early' ELSE 'wallet' END) THEN
    RAISE EXCEPTION 'Your wallet doesn''t have enough. You need %.', public.hp_naira(i.amount);
  END IF;
  PERFORM public.notify_user(h.rider_id, 'hire_purchase', 'Repayment made',
    format('You paid %s for instalment %s of %s of your “%s” plan.', public.hp_naira(i.amount), i.instalment_no, h.instalment_count, h.purpose));
  PERFORM public.hp_finish_if_done(h.id);
  RETURN i.amount;
END;
$$;

-- Pay the plan off now, from the wallet: what's due in full, the rest principal only
CREATE OR REPLACE FUNCTION public.pay_off_hire_purchase(p_plan_id UUID)
RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  h public.hire_purchases%ROWTYPE;
  v_amount NUMERIC;
  v_tx UUID;
BEGIN
  SELECT * INTO h FROM public.hire_purchases WHERE id = p_plan_id AND rider_id = auth.uid() FOR UPDATE;
  IF h.id IS NULL THEN
    RAISE EXCEPTION 'Plan not found';
  END IF;
  IF h.status <> 'active' THEN
    RAISE EXCEPTION 'This plan is no longer active';
  END IF;
  v_amount := public.hp_payoff_amount(h.id);
  v_tx := public.hp_take_from_wallet(h.rider_id, v_amount, h.id, format('Hire purchase: %s paid off', h.purpose),
                                     jsonb_build_object('payoff', true));
  IF v_tx IS NULL THEN
    RAISE EXCEPTION 'Your wallet doesn''t have enough. You need %.', public.hp_naira(v_amount);
  END IF;

  UPDATE public.hire_purchase_instalments
  SET status = 'paid',
      paid_amount = CASE WHEN due_date <= CURRENT_DATE THEN amount ELSE principal END,
      interest_waived = CASE WHEN due_date <= CURRENT_DATE THEN 0 ELSE interest END,
      paid_via = 'payoff', paid_at = now(), transaction_id = v_tx
  WHERE plan_id = h.id AND status IN ('pending', 'overdue');

  PERFORM public.hp_finish_if_done(h.id);
  RETURN v_amount;
END;
$$;

-- Callable by signed-in users only (each checks who's calling)
REVOKE EXECUTE ON FUNCTION public.admin_hire_purchase_preview(NUMERIC, NUMERIC, TEXT, TEXT, INTEGER, DATE) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_create_hire_purchase(UUID, TEXT, NUMERIC, NUMERIC, TEXT, TEXT, INTEGER, DATE, TEXT) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_hire_purchases() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_hire_purchase_summary() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_hire_purchase_detail(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_mark_instalment_paid(UUID, TEXT, TEXT) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_record_hire_purchase_payoff(UUID, TEXT, TEXT) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_cancel_hire_purchase(UUID, TEXT) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.my_hire_purchases() FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.pay_hire_purchase_instalment(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.pay_off_hire_purchase(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_hire_purchase_preview(NUMERIC, NUMERIC, TEXT, TEXT, INTEGER, DATE) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_create_hire_purchase(UUID, TEXT, NUMERIC, NUMERIC, TEXT, TEXT, INTEGER, DATE, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_hire_purchases() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_hire_purchase_summary() TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_hire_purchase_detail(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_mark_instalment_paid(UUID, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_record_hire_purchase_payoff(UUID, TEXT, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_cancel_hire_purchase(UUID, TEXT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_hire_purchases() TO authenticated;
GRANT EXECUTE ON FUNCTION public.pay_hire_purchase_instalment(UUID) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pay_off_hire_purchase(UUID) TO authenticated;

-- ===================================================================
-- 5. Admin -> Money -> Wallets: what riders repaid from their wallet
--    (so earned - withdrawn - repaid adds up to the balance)
-- ===================================================================
DROP FUNCTION IF EXISTS public.admin_wallets(TEXT, TEXT, INTEGER, INTEGER);
CREATE FUNCTION public.admin_wallets(p_role TEXT DEFAULT NULL, p_search TEXT DEFAULT NULL, p_limit INTEGER DEFAULT 20, p_offset INTEGER DEFAULT 0)
RETURNS TABLE (
  role TEXT, profile_id UUID, name TEXT, email TEXT, available_balance NUMERIC, total_earned NUMERIC,
  total_withdrawn NUMERIC, total_repaid NUMERIC, updated_at TIMESTAMPTZ, total_count BIGINT
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.require_admin();
  RETURN QUERY
  WITH w AS (
    SELECT 'customer'::text AS kind, cw.customer_id AS pid, cw.available_balance AS bal, NULL::numeric AS earned, NULL::numeric AS withdrawn, cw.updated_at AS changed FROM public.customer_wallet cw
    UNION ALL SELECT 'vendor', vw.vendor_id, vw.available_balance, vw.total_earned, vw.total_withdrawn, vw.updated_at FROM public.vendor_wallet vw
    UNION ALL SELECT 'rider', rw.rider_id, rw.available_balance, rw.total_earned, rw.total_withdrawn, rw.updated_at FROM public.rider_wallet rw
  )
  SELECT w.kind, w.pid, p.name, p.email, w.bal, w.earned, w.withdrawn,
         CASE WHEN w.kind = 'rider' THEN
           (SELECT COALESCE(sum(t.amount), 0) FROM public.rider_transactions t WHERE t.rider_id = w.pid AND t.type = 'repayment' AND t.status = 'completed')
         END,
         w.changed, count(*) OVER ()
  FROM w JOIN public.profiles p ON p.id = w.pid
  WHERE (p_role IS NULL OR w.kind = p_role)
    AND (NULLIF(trim(p_search), '') IS NULL OR p.name ILIKE '%' || trim(p_search) || '%' OR p.email ILIKE '%' || trim(p_search) || '%')
  ORDER BY w.bal DESC NULLS LAST, p.name
  LIMIT p_limit OFFSET p_offset;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_wallets(TEXT, TEXT, INTEGER, INTEGER) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_wallets(TEXT, TEXT, INTEGER, INTEGER) TO authenticated;
