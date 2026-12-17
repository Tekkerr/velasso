-- Zero-Trust Dodofo (dodofo.ru) sync connections.
-- Stores only AES-256-GCM encrypted session cookies (never user passwords)
-- and tracks already-imported activity IDs per user.

CREATE TABLE IF NOT EXISTS public.dodofo_connections (
  user_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  account_label text NOT NULL,
  dodofo_user_id text NOT NULL,
  encrypted_cookies text NOT NULL,
  synced_activity_ids text[] NOT NULL DEFAULT ARRAY[]::text[],
  auto_sync_enabled boolean NOT NULL DEFAULT true,
  last_sync_at timestamptz,
  last_sync_status text CHECK (
    last_sync_status IS NULL OR last_sync_status IN ('ok', 'error', 'token_expired')
  ),
  last_sync_error text,
  last_imported_count integer NOT NULL DEFAULT 0 CHECK (last_imported_count >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.dodofo_connections ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.dodofo_connections FROM PUBLIC, anon, authenticated;

CREATE POLICY "dodofo_connections_service_only"
  ON public.dodofo_connections
  AS RESTRICTIVE
  FOR ALL
  TO anon, authenticated
  USING (false)
  WITH CHECK (false);
