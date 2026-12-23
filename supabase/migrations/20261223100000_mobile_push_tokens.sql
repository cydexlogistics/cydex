-- ===================================================================
-- Push notifications for the mobile apps (Cydex Rider, Vendor, Customer)
--
-- Browsers keep using Web Push (push_subscriptions). Phones register an
-- Expo push token here, and send-push sends each notification and support
-- message to both. See docs/NOTIFICATIONS.md → Mobile apps.
-- ===================================================================

CREATE TABLE IF NOT EXISTS public.mobile_push_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  profile_id UUID NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  -- ExponentPushToken[...]: one per app install
  token TEXT NOT NULL UNIQUE,
  app TEXT NOT NULL CHECK (app IN ('rider', 'vendor', 'customer')),
  platform TEXT NOT NULL CHECK (platform IN ('ios', 'android')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_mobile_push_tokens_profile ON public.mobile_push_tokens (profile_id);
ALTER TABLE public.mobile_push_tokens ENABLE ROW LEVEL SECURITY;
CREATE POLICY "Users see their phones" ON public.mobile_push_tokens
  FOR SELECT USING (profile_id = auth.uid());
CREATE POLICY "Users remove their phones" ON public.mobile_push_tokens
  FOR DELETE USING (profile_id = auth.uid());
GRANT SELECT, DELETE ON public.mobile_push_tokens TO authenticated;

-- Saves this phone's token for the signed-in user. A phone that was signed in
-- to another account moves to this one, so pushes never reach the wrong person.
CREATE OR REPLACE FUNCTION public.register_push_token(p_token TEXT, p_app TEXT, p_platform TEXT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Log in first';
  END IF;
  IF p_token IS NULL OR p_token !~ '^Expo(nent)?PushToken\[.+\]$' THEN
    RAISE EXCEPTION 'That isn''t a push token';
  END IF;

  INSERT INTO public.mobile_push_tokens (profile_id, token, app, platform)
  VALUES (auth.uid(), p_token, p_app, p_platform)
  ON CONFLICT (token) DO UPDATE
    SET profile_id = auth.uid(), app = EXCLUDED.app, platform = EXCLUDED.platform, updated_at = now();

  -- Allowing notifications on a phone turns push on for the account, as on the web
  INSERT INTO public.notification_settings (profile_id, push_enabled)
  VALUES (auth.uid(), true)
  ON CONFLICT (profile_id) DO UPDATE SET push_enabled = true, updated_at = now();
END;
$$;
REVOKE EXECUTE ON FUNCTION public.register_push_token(TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.register_push_token(TEXT, TEXT, TEXT) TO authenticated;

-- Any device that can receive a push: a browser or a phone
CREATE OR REPLACE FUNCTION public.has_push_device(p_profile_id UUID)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (SELECT 1 FROM public.push_subscriptions WHERE profile_id = p_profile_id)
      OR EXISTS (SELECT 1 FROM public.mobile_push_tokens WHERE profile_id = p_profile_id);
$$;
REVOKE EXECUTE ON FUNCTION public.has_push_device(UUID) FROM PUBLIC, anon, authenticated;

-- The two push triggers now also fire for people who only have the mobile app
CREATE OR REPLACE FUNCTION public.push_new_notification()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url TEXT;
BEGIN
  IF NEW.user_id IS NULL
     OR NOT COALESCE((SELECT push_enabled FROM public.notification_settings WHERE profile_id = NEW.user_id), false)
     OR NOT public.has_push_device(NEW.user_id)
     OR to_regnamespace('net') IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT value INTO v_url FROM public.app_config WHERE key = 'functions_url';
  IF v_url IS NULL THEN
    RETURN NEW;
  END IF;

  BEGIN
    EXECUTE 'SELECT net.http_post(url := $1, body := $2, headers := $3)'
    USING v_url || '/send-push',
          jsonb_build_object('notification_id', NEW.id),
          jsonb_build_object('Content-Type', 'application/json');
  EXCEPTION WHEN OTHERS THEN
    -- A push that can't be sent never blocks the notification itself
    RAISE WARNING 'push not queued for notification %: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.push_new_support_message()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url TEXT;
BEGIN
  IF to_regnamespace('net') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM public.support_message_recipients(NEW.id) r(profile_id)
       JOIN public.notification_settings s ON s.profile_id = r.profile_id AND s.push_enabled
       WHERE public.has_push_device(r.profile_id)) THEN
    RETURN NEW;
  END IF;

  SELECT value INTO v_url FROM public.app_config WHERE key = 'functions_url';
  IF v_url IS NULL THEN
    RETURN NEW;
  END IF;

  BEGIN
    EXECUTE 'SELECT net.http_post(url := $1, body := $2, headers := $3)'
    USING v_url || '/send-push',
          jsonb_build_object('support_message_id', NEW.id),
          jsonb_build_object('Content-Type', 'application/json');
  EXCEPTION WHEN OTHERS THEN
    -- A push that can't be sent never blocks the message itself
    RAISE WARNING 'push not queued for support message %: %', NEW.id, SQLERRM;
  END;
  RETURN NEW;
END;
$$;
