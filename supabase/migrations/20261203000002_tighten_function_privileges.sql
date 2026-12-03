-- Revoke unnecessary EXECUTE grants from handle_new_user() and anon role on submit_ride_and_claim_territory
REVOKE ALL ON FUNCTION public.handle_new_user() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) TO authenticated;
