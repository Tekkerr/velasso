-- Add social identity columns (anti-multiaccount uniqueness) and temporary Edge Function auth_sessions store
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS telegram_id BIGINT UNIQUE,
  ADD COLUMN IF NOT EXISTS telegram_username TEXT,
  ADD COLUMN IF NOT EXISTS yandex_id TEXT UNIQUE,
  ADD COLUMN IF NOT EXISTS auth_provider TEXT NOT NULL DEFAULT 'email';

CREATE TABLE IF NOT EXISTS public.auth_sessions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  provider TEXT NOT NULL CHECK (provider IN ('telegram', 'yandex')),
  state_token TEXT NOT NULL UNIQUE,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'completed', 'expired')),
  token_hash TEXT,
  auth_email TEXT,
  redirect_url TEXT,
  telegram_id BIGINT,
  display_name TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL DEFAULT (now() + interval '10 minutes')
);

CREATE INDEX IF NOT EXISTS idx_auth_sessions_expires_at
  ON public.auth_sessions (expires_at);

ALTER TABLE public.auth_sessions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.auth_sessions FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_username text;
  v_display text;
  v_telegram_id bigint;
  v_telegram_username text;
  v_yandex_id text;
  v_provider text;
BEGIN
  v_username := 'rider_' || substr(replace(NEW.id::text, '-', ''), 1, 10);
  v_display := COALESCE(
    NULLIF(trim(NEW.raw_user_meta_data ->> 'display_name'), ''),
    NULLIF(trim(NEW.raw_user_meta_data ->> 'full_name'), ''),
    NULLIF(trim(NEW.raw_user_meta_data ->> 'name'), ''),
    v_username
  );

  IF NULLIF(trim(NEW.raw_user_meta_data ->> 'telegram_id'), '') ~ '^[0-9]+$' THEN
    v_telegram_id := (trim(NEW.raw_user_meta_data ->> 'telegram_id'))::bigint;
  END IF;

  v_telegram_username := NULLIF(trim(NEW.raw_user_meta_data ->> 'telegram_username'), '');
  v_yandex_id := NULLIF(trim(NEW.raw_user_meta_data ->> 'yandex_id'), '');
  v_provider := COALESCE(
    NULLIF(trim(NEW.raw_user_meta_data ->> 'auth_provider'), ''),
    NULLIF(trim(NEW.raw_app_meta_data ->> 'provider'), ''),
    'email'
  );

  INSERT INTO public.profiles (
    id,
    username,
    display_name,
    telegram_id,
    telegram_username,
    yandex_id,
    auth_provider
  )
  VALUES (
    NEW.id,
    v_username,
    v_display,
    v_telegram_id,
    v_telegram_username,
    v_yandex_id,
    v_provider
  )
  ON CONFLICT (id) DO NOTHING;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;
