-- Zero-Trust OnelapFit (international onelap.com / Geoid / Magene) sync connections.
-- Stores only AES-256-GCM encrypted session tokens (never user passwords)
-- and tracks already-imported file keys per user.

CREATE TABLE IF NOT EXISTS public.onelap_connections (
  user_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  account_label text NOT NULL,
  onelap_uid text NOT NULL,
  onelap_region text NOT NULL DEFAULT '1',
  encrypted_token text NOT NULL,
  synced_file_keys text[] NOT NULL DEFAULT ARRAY[]::text[],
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

ALTER TABLE public.onelap_connections ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.onelap_connections FROM PUBLIC, anon, authenticated;

CREATE POLICY "onelap_connections_service_only"
  ON public.onelap_connections
  AS RESTRICTIVE
  FOR ALL
  TO anon, authenticated
  USING (false)
  WITH CHECK (false);
