-- ===================================================================
-- Admins register vendors and riders
--   Admin -> Users -> Register vendor or rider takes the sign-up details and
--   everything onboarding asks for. The admin-register Edge Function:
--     1. admin_register_check: checks it all, before any account exists
--     2. creates the account the normal way (Supabase sends its usual
--        "confirm your email" email; the link opens /auth/set-password, where
--        they choose a password)
--     3. moves the uploaded files from the admin's folder into theirs
--     4. admin_register_complete: saves their onboarding, already reviewed
--   Riders, and vendors with a business licence, are verified straight away;
--   vendors without a licence are live as unverified, like a vendor who signs
--   up without one. Nothing goes to Verifications.
-- See docs/ADMIN.md -> Users.
-- ===================================================================

-- Opening hours: { mon: { open: 'HH:MM', close: 'HH:MM' } | null, ... }
-- (the same rules as set_vendor_hours)
CREATE OR REPLACE FUNCTION public.check_vendor_hours(p_prep_time_minutes INTEGER, p_opening_hours JSONB)
RETURNS VOID
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public
AS $$
DECLARE
  d TEXT;
  v_day JSONB;
  v_any BOOLEAN := false;
BEGIN
  IF p_prep_time_minutes IS NULL OR p_prep_time_minutes < 0 OR p_prep_time_minutes > 240 THEN
    RAISE EXCEPTION 'Preparation time must be between 0 and 240 minutes';
  END IF;
  IF p_opening_hours IS NULL OR jsonb_typeof(p_opening_hours) <> 'object' THEN
    RAISE EXCEPTION 'Set the opening hours';
  END IF;
  FOREACH d IN ARRAY ARRAY['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'] LOOP
    v_day := p_opening_hours -> d;
    IF v_day IS NULL OR jsonb_typeof(v_day) = 'null' THEN
      CONTINUE;
    END IF;
    IF (v_day ->> 'open') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' OR (v_day ->> 'close') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' THEN
      RAISE EXCEPTION 'Enter opening and closing times for each open day';
    END IF;
    IF (v_day ->> 'open') = (v_day ->> 'close') THEN
      RAISE EXCEPTION 'Opening and closing times can''t be the same';
    END IF;
    v_any := true;
  END LOOP;
  IF NOT v_any THEN
    RAISE EXCEPTION 'Choose at least one day the store is open';
  END IF;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.check_vendor_hours(INTEGER, JSONB) FROM PUBLIC, anon, authenticated;

-- Everything the form sends, checked. Files must be in p_owner's folder: the
-- admin's while checking, the new account's once they've been moved.
--   p_data: name (store name for vendors), phone, address { formatted_address,
--   latitude, longitude, place_name, street, city, state, country, place_id,
--   directions }
--   vendors: category_id, is_registered, license_path, logo_url, banner_url,
--            prep_time_minutes, opening_hours
--   riders:  vehicle_type, vehicle_color, vehicle_photo_path, vehicle_registration,
--            registration_doc_path, id_document_type, id_document_path
CREATE OR REPLACE FUNCTION public.admin_register_validate(p_role TEXT, p_data JSONB, p_owner UUID)
RETURNS VOID
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_type public.vehicle_types%ROWTYPE;
  v_mine TEXT := p_owner::text || '/';
  v_addr JSONB := p_data -> 'address';
  v_logo TEXT := NULLIF(p_data ->> 'logo_url', '');
  v_banner TEXT := NULLIF(p_data ->> 'banner_url', '');
BEGIN
  IF p_role IS NULL OR p_role NOT IN ('vendor', 'rider') THEN
    RAISE EXCEPTION 'Choose vendor or rider';
  END IF;
  IF length(trim(COALESCE(p_data ->> 'name', ''))) < 2 THEN
    RAISE EXCEPTION '%', CASE WHEN p_role = 'vendor' THEN 'Enter the store name' ELSE 'Enter their full name' END;
  END IF;
  IF NOT public.is_valid_phone(p_data ->> 'phone') THEN
    RAISE EXCEPTION 'Enter a valid phone number';
  END IF;
  IF v_addr IS NULL OR NULLIF(trim(v_addr ->> 'formatted_address'), '') IS NULL
     OR (v_addr ->> 'latitude') IS NULL OR (v_addr ->> 'longitude') IS NULL THEN
    RAISE EXCEPTION '%', CASE WHEN p_role = 'vendor' THEN 'Add the store address' ELSE 'Add their home address' END;
  END IF;

  IF p_role = 'vendor' THEN
    IF NOT EXISTS (SELECT 1 FROM public.business_categories WHERE id = NULLIF(p_data ->> 'category_id', '')::uuid AND is_active) THEN
      RAISE EXCEPTION 'Choose a business category';
    END IF;
    IF v_logo IS NULL OR position('/store-images/' || v_mine IN v_logo) = 0 THEN
      RAISE EXCEPTION 'Upload the store logo';
    END IF;
    IF v_banner IS NOT NULL AND position('/store-images/' || v_mine IN v_banner) = 0 THEN
      RAISE EXCEPTION 'Upload the store banner again';
    END IF;
    PERFORM public.check_vendor_hours((p_data ->> 'prep_time_minutes')::integer, p_data -> 'opening_hours');
    IF (p_data ->> 'is_registered') IS NULL THEN
      RAISE EXCEPTION 'Say whether it''s a registered business';
    END IF;
    IF (p_data ->> 'is_registered')::boolean
       AND (NULLIF(p_data ->> 'license_path', '') IS NULL OR NOT starts_with(p_data ->> 'license_path', v_mine)) THEN
      RAISE EXCEPTION 'Upload the business licence';
    END IF;
  ELSE
    SELECT * INTO v_type FROM public.vehicle_types WHERE key = p_data ->> 'vehicle_type' AND is_active;
    IF v_type.key IS NULL THEN
      RAISE EXCEPTION 'Choose how they deliver';
    END IF;
    IF v_type.needs_details THEN
      IF NULLIF(trim(p_data ->> 'vehicle_color'), '') IS NULL THEN
        RAISE EXCEPTION 'Enter the vehicle''s colour';
      END IF;
      IF NULLIF(p_data ->> 'vehicle_photo_path', '') IS NULL OR NOT starts_with(p_data ->> 'vehicle_photo_path', v_mine) THEN
        RAISE EXCEPTION 'Upload a photo of the vehicle';
      END IF;
    END IF;
    IF v_type.needs_registration THEN
      IF NULLIF(trim(p_data ->> 'vehicle_registration'), '') IS NULL THEN
        RAISE EXCEPTION 'Enter the vehicle''s registration number';
      END IF;
      IF NULLIF(p_data ->> 'registration_doc_path', '') IS NULL OR NOT starts_with(p_data ->> 'registration_doc_path', v_mine) THEN
        RAISE EXCEPTION 'Upload the vehicle registration document';
      END IF;
    END IF;
    IF (p_data ->> 'id_document_type') IS NULL
       OR (p_data ->> 'id_document_type') NOT IN ('national_id', 'passport', 'voters_card', 'drivers_license') THEN
      RAISE EXCEPTION 'Choose their ID type';
    END IF;
    IF NULLIF(p_data ->> 'id_document_path', '') IS NULL OR NOT starts_with(p_data ->> 'id_document_path', v_mine) THEN
      RAISE EXCEPTION 'Upload their ID document';
    END IF;
  END IF;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_register_validate(TEXT, JSONB, UUID) FROM PUBLIC, anon, authenticated;

-- Step 1: everything is right and the email is free (files in the admin's folder)
CREATE OR REPLACE FUNCTION public.admin_register_check(p_role TEXT, p_email TEXT, p_data JSONB)
RETURNS VOID
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email TEXT := lower(trim(COALESCE(p_email, '')));
BEGIN
  PERFORM public.require_admin();
  IF v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;
  IF EXISTS (SELECT 1 FROM public.profiles WHERE lower(email) = v_email)
     OR EXISTS (SELECT 1 FROM auth.users WHERE lower(email) = v_email) THEN
    RAISE EXCEPTION 'This email already has a Cydex account';
  END IF;
  PERFORM public.admin_register_validate(p_role, p_data, auth.uid());
END;
$$;

-- Step 4: saves the onboarding of an account just created by admin-register
-- (files already moved into its folder), already reviewed
CREATE OR REPLACE FUNCTION public.admin_register_complete(p_profile_id UUID, p_data JSONB)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  p public.profiles%ROWTYPE;
  v_role TEXT;
  v_type public.vehicle_types%ROWTYPE;
  v_addr JSONB := p_data -> 'address';
  v_status TEXT;
BEGIN
  PERFORM public.require_admin();
  SELECT * INTO p FROM public.profiles WHERE id = p_profile_id FOR UPDATE;
  IF p.id IS NULL THEN
    RAISE EXCEPTION 'Account not found';
  END IF;
  v_role := lower(p.role);
  IF v_role NOT IN ('vendor', 'rider') THEN
    RAISE EXCEPTION 'Only new vendor and rider accounts can be set up here';
  END IF;
  -- Only for a brand-new account: never overwrites someone's own onboarding
  IF EXISTS (SELECT 1 FROM public.verifications WHERE profile_id = p.id)
     OR EXISTS (SELECT 1 FROM public.addresses WHERE profile_id = p.id)
     OR p.created_at < now() - interval '1 hour' THEN
    RAISE EXCEPTION 'This account has already been set up';
  END IF;
  PERFORM public.admin_register_validate(v_role, p_data, p.id);

  UPDATE public.profiles
  SET name = trim(p_data ->> 'name'),
      phone = trim(p_data ->> 'phone'),
      avatar = CASE WHEN v_role = 'vendor' THEN p_data ->> 'logo_url' ELSE avatar END,
      store_banner_url = CASE WHEN v_role = 'vendor' THEN NULLIF(p_data ->> 'banner_url', '') ELSE store_banner_url END
  WHERE id = p.id;

  INSERT INTO public.addresses (profile_id, label, is_default, formatted_address, latitude, longitude,
                                place_name, street, city, state, country, place_id, directions)
  VALUES (p.id, CASE WHEN v_role = 'vendor' THEN 'Store' ELSE 'Home' END, true,
          trim(v_addr ->> 'formatted_address'), (v_addr ->> 'latitude')::double precision, (v_addr ->> 'longitude')::double precision,
          NULLIF(v_addr ->> 'place_name', ''), NULLIF(v_addr ->> 'street', ''), NULLIF(v_addr ->> 'city', ''),
          NULLIF(v_addr ->> 'state', ''), NULLIF(v_addr ->> 'country', ''), NULLIF(v_addr ->> 'place_id', ''),
          NULLIF(trim(COALESCE(v_addr ->> 'directions', '')), ''));

  IF v_role = 'vendor' THEN
    INSERT INTO public.vendor_hours (vendor_id, prep_time_minutes, opening_hours, updated_at)
    VALUES (p.id, (p_data ->> 'prep_time_minutes')::integer, p_data -> 'opening_hours', now())
    ON CONFLICT (vendor_id) DO UPDATE
    SET prep_time_minutes = EXCLUDED.prep_time_minutes, opening_hours = EXCLUDED.opening_hours, updated_at = now();

    -- With a licence: verified (the admin has it in hand). Without: live as unverified, as at sign-up.
    v_status := CASE WHEN (p_data ->> 'is_registered')::boolean THEN 'verified' ELSE 'unverified' END;
    INSERT INTO public.verifications (
      profile_id, role, status, access_while_pending, business_category_id, is_registered_business,
      business_license_path, submitted_at, reviewed_at, reviewed_by, updated_at
    ) VALUES (
      p.id, 'vendor', v_status, false, (p_data ->> 'category_id')::uuid, (p_data ->> 'is_registered')::boolean,
      CASE WHEN (p_data ->> 'is_registered')::boolean THEN p_data ->> 'license_path' END,
      now(), CASE WHEN v_status = 'verified' THEN now() END, CASE WHEN v_status = 'verified' THEN auth.uid() END, now()
    );
  ELSE
    SELECT * INTO v_type FROM public.vehicle_types WHERE key = p_data ->> 'vehicle_type';
    INSERT INTO public.rider_profiles (id) VALUES (p.id) ON CONFLICT (id) DO NOTHING;
    v_status := 'verified';
    INSERT INTO public.verifications (
      profile_id, role, status, vehicle_type, vehicle_color, vehicle_photo_path, vehicle_registration,
      vehicle_registration_doc_path, id_document_type, id_document_path, submitted_at, reviewed_at, reviewed_by, updated_at
    ) VALUES (
      p.id, 'rider', 'verified', v_type.key,
      CASE WHEN v_type.needs_details THEN trim(p_data ->> 'vehicle_color') END,
      CASE WHEN v_type.needs_details THEN p_data ->> 'vehicle_photo_path' END,
      CASE WHEN v_type.needs_registration THEN trim(p_data ->> 'vehicle_registration') END,
      CASE WHEN v_type.needs_registration THEN p_data ->> 'registration_doc_path' END,
      p_data ->> 'id_document_type', p_data ->> 'id_document_path', now(), now(), auth.uid(), now()
    );
  END IF;

  PERFORM public.log_admin_action('register_user', 'profile', p.id::text, NULL,
    jsonb_build_object('role', v_role, 'email', p.email, 'name', trim(p_data ->> 'name'), 'status', v_status));
  RETURN v_status;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_register_check(TEXT, TEXT, JSONB) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.admin_register_complete(UUID, JSONB) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_register_check(TEXT, TEXT, JSONB) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_register_complete(UUID, JSONB) TO authenticated;
