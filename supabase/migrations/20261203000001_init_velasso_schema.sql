-- Velasso initial schema: PostGIS street-loop territory capture, clubs, rides, RLS & RPCs

CREATE EXTENSION IF NOT EXISTS postgis WITH SCHEMA extensions;

-- 1. Clubs (communities)
CREATE TABLE public.clubs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  slug text NOT NULL UNIQUE,
  color_hex text NOT NULL DEFAULT '#059669' CHECK (color_hex ~ '^#[0-9A-Fa-f]{6}$'),
  owner_id uuid NOT NULL,
  invite_code text NOT NULL UNIQUE DEFAULT substr(replace(gen_random_uuid()::text, '-', ''), 1, 8),
  created_at timestamptz NOT NULL DEFAULT now()
);

-- 2. Rider profiles
CREATE TABLE public.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  username text NOT NULL UNIQUE,
  display_name text NOT NULL,
  color_hex text NOT NULL DEFAULT '#10B981' CHECK (color_hex ~ '^#[0-9A-Fa-f]{6}$'),
  avatar_url text,
  club_id uuid REFERENCES public.clubs(id) ON DELETE SET NULL,
  total_area_m2 double precision NOT NULL DEFAULT 0 CHECK (total_area_m2 >= 0),
  total_distance_m double precision NOT NULL DEFAULT 0 CHECK (total_distance_m >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.clubs
  ADD CONSTRAINT clubs_owner_id_fkey
  FOREIGN KEY (owner_id) REFERENCES public.profiles(id) ON DELETE RESTRICT;

CREATE INDEX profiles_club_id_idx ON public.profiles(club_id);
CREATE INDEX clubs_owner_id_idx ON public.clubs(owner_id);

-- 3. Rides (idempotent per user_id + file_hash)
CREATE TABLE public.rides (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  title text NOT NULL,
  source text NOT NULL CHECK (source IN ('fit', 'gpx', 'phone_gps', 'intervals')),
  file_hash text NOT NULL,
  storage_path text,
  started_at timestamptz NOT NULL,
  duration_sec integer NOT NULL CHECK (duration_sec >= 0),
  distance_m double precision NOT NULL CHECK (distance_m >= 0),
  avg_speed_kmh double precision,
  max_speed_kmh double precision,
  elevation_gain_m double precision,
  avg_hr integer,
  max_hr integer,
  avg_power_w integer,
  avg_cadence integer,
  telemetry_samples jsonb,
  route_line extensions.geometry(LineString, 4326) NOT NULL,
  captured_polygon extensions.geometry(MultiPolygon, 4326),
  captured_area_m2 double precision NOT NULL DEFAULT 0 CHECK (captured_area_m2 >= 0),
  stolen_area_m2 double precision NOT NULL DEFAULT 0 CHECK (stolen_area_m2 >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT rides_user_file_hash_unique UNIQUE (user_id, file_hash)
);

CREATE INDEX rides_user_id_started_at_idx ON public.rides(user_id, started_at DESC);
CREATE INDEX rides_route_line_gist_idx ON public.rides USING gist (route_line);

-- 4. Active rider territories (one MultiPolygon row per rider)
CREATE TABLE public.territories (
  user_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  geom extensions.geometry(MultiPolygon, 4326) NOT NULL,
  area_m2 double precision NOT NULL DEFAULT 0 CHECK (area_m2 >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX territories_geom_gist_idx ON public.territories USING gist (geom);

-- 5. Territory steal / capture battle log
CREATE TABLE public.territory_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ride_id uuid NOT NULL REFERENCES public.rides(id) ON DELETE CASCADE,
  attacker_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  victim_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  stolen_area_m2 double precision NOT NULL CHECK (stolen_area_m2 >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX territory_events_ride_id_idx ON public.territory_events(ride_id);
CREATE INDEX territory_events_attacker_id_idx ON public.territory_events(attacker_id);
CREATE INDEX territory_events_victim_id_idx ON public.territory_events(victim_id);

-- 6. Auto-create profile on auth.users signup
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_username text;
  v_display text;
BEGIN
  v_username := 'rider_' || substr(replace(NEW.id::text, '-', ''), 1, 10);
  v_display := COALESCE(NULLIF(trim(NEW.raw_user_meta_data ->> 'display_name'), ''), v_username);

  INSERT INTO public.profiles (id, username, display_name)
  VALUES (NEW.id, v_username, v_display)
  ON CONFLICT (id) DO NOTHING;

  RETURN NEW;
END;
$$;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- 7. Enable RLS on every public table
ALTER TABLE public.clubs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rides ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.territories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.territory_events ENABLE ROW LEVEL SECURITY;

-- Profiles policies
CREATE POLICY "profiles_public_read"
  ON public.profiles FOR SELECT
  TO anon, authenticated
  USING (true);

CREATE POLICY "profiles_owner_update"
  ON public.profiles FOR UPDATE
  TO authenticated
  USING ((SELECT auth.uid()) = id)
  WITH CHECK ((SELECT auth.uid()) = id);

-- Clubs policies
CREATE POLICY "clubs_public_read"
  ON public.clubs FOR SELECT
  TO anon, authenticated
  USING (true);

CREATE POLICY "clubs_owner_insert"
  ON public.clubs FOR INSERT
  TO authenticated
  WITH CHECK ((SELECT auth.uid()) = owner_id);

CREATE POLICY "clubs_owner_update"
  ON public.clubs FOR UPDATE
  TO authenticated
  USING ((SELECT auth.uid()) = owner_id)
  WITH CHECK ((SELECT auth.uid()) = owner_id);

CREATE POLICY "clubs_owner_delete"
  ON public.clubs FOR DELETE
  TO authenticated
  USING ((SELECT auth.uid()) = owner_id);

-- Rides policies
CREATE POLICY "rides_public_read"
  ON public.rides FOR SELECT
  TO anon, authenticated
  USING (true);

CREATE POLICY "rides_owner_insert"
  ON public.rides FOR INSERT
  TO authenticated
  WITH CHECK ((SELECT auth.uid()) = user_id);

CREATE POLICY "rides_owner_update"
  ON public.rides FOR UPDATE
  TO authenticated
  USING ((SELECT auth.uid()) = user_id)
  WITH CHECK ((SELECT auth.uid()) = user_id);

CREATE POLICY "rides_owner_delete"
  ON public.rides FOR DELETE
  TO authenticated
  USING ((SELECT auth.uid()) = user_id);

-- Territories policies (read-only for clients; mutated atomically via RPC)
CREATE POLICY "territories_public_read"
  ON public.territories FOR SELECT
  TO anon, authenticated
  USING (true);

-- Territory events policies (read-only for clients; written via RPC)
CREATE POLICY "territory_events_public_read"
  ON public.territory_events FOR SELECT
  TO anon, authenticated
  USING (true);

-- 8. Map GeoJSON RPC (Players or Clubs layer)
CREATE OR REPLACE FUNCTION public.get_map_territories(
  min_lng double precision,
  min_lat double precision,
  max_lng double precision,
  max_lat double precision,
  layer_mode text DEFAULT 'players'
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public, extensions
AS $$
  WITH bbox AS (
    SELECT extensions.ST_MakeEnvelope(min_lng, min_lat, max_lng, max_lat, 4326) AS env
  ),
  features AS (
    SELECT
      CASE
        WHEN layer_mode = 'clubs' THEN (
          SELECT COALESCE(jsonb_agg(
            jsonb_build_object(
              'type', 'Feature',
              'geometry', extensions.ST_AsGeoJSON(club_geom)::jsonb,
              'properties', jsonb_build_object(
                'club_id', club_id,
                'name', club_name,
                'color_hex', club_color,
                'area_m2', round(extensions.ST_Area(club_geom::extensions.geography))::double precision,
                'members_count', members_count
              )
            )
          ), '[]'::jsonb)
          FROM (
            SELECT
              c.id AS club_id,
              c.name AS club_name,
              c.color_hex AS club_color,
              COUNT(DISTINCT t.user_id) AS members_count,
              extensions.ST_Multi(
                extensions.ST_CollectionExtract(
                  extensions.ST_MakeValid(extensions.ST_Union(t.geom)),
                  3
                )
              ) AS club_geom
            FROM public.territories t
            JOIN public.profiles p ON p.id = t.user_id
            JOIN public.clubs c ON c.id = p.club_id
            CROSS JOIN bbox
            WHERE t.geom && bbox.env
            GROUP BY c.id, c.name, c.color_hex
          ) clubs_agg
          WHERE club_geom IS NOT NULL AND NOT extensions.ST_IsEmpty(club_geom)
        )
        ELSE (
          SELECT COALESCE(jsonb_agg(
            jsonb_build_object(
              'type', 'Feature',
              'geometry', extensions.ST_AsGeoJSON(t.geom)::jsonb,
              'properties', jsonb_build_object(
                'user_id', t.user_id,
                'username', p.username,
                'display_name', p.display_name,
                'club_id', p.club_id,
                'color_hex', p.color_hex,
                'area_m2', t.area_m2,
                'updated_at', t.updated_at
              )
            )
          ), '[]'::jsonb)
          FROM public.territories t
          JOIN public.profiles p ON p.id = t.user_id
          CROSS JOIN bbox
          WHERE t.geom && bbox.env
            AND NOT extensions.ST_IsEmpty(t.geom)
        )
      END AS items
  )
  SELECT jsonb_build_object(
    'type', 'FeatureCollection',
    'features', items
  )
  FROM features;
$$;

-- 9. Idempotent ride submit & street-loop territory capture RPC
CREATE OR REPLACE FUNCTION public.submit_ride_and_claim_territory(
  p_title text,
  p_source text,
  p_file_hash text,
  p_started_at timestamptz,
  p_duration_sec integer,
  p_distance_m double precision,
  p_route_geojson jsonb,
  p_polygon_geojson jsonb DEFAULT NULL,
  p_storage_path text DEFAULT NULL,
  p_avg_speed_kmh double precision DEFAULT NULL,
  p_max_speed_kmh double precision DEFAULT NULL,
  p_elevation_gain_m double precision DEFAULT NULL,
  p_avg_hr integer DEFAULT NULL,
  p_max_hr integer DEFAULT NULL,
  p_avg_power_w integer DEFAULT NULL,
  p_avg_cadence integer DEFAULT NULL,
  p_telemetry_samples jsonb DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_existing public.rides%ROWTYPE;
  v_route extensions.geometry(LineString, 4326);
  v_new_poly extensions.geometry(MultiPolygon, 4326);
  v_captured_area double precision := 0;
  v_total_stolen double precision := 0;
  v_ride_id uuid;
  v_rival record;
  v_stolen double precision;
  v_diff extensions.geometry;
  v_cleaned extensions.geometry(MultiPolygon, 4326);
  v_rival_area double precision;
  v_own_area double precision := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF p_file_hash IS NULL OR length(trim(p_file_hash)) = 0 THEN
    RAISE EXCEPTION 'file_hash is required';
  END IF;

  -- Idempotency check
  SELECT * INTO v_existing
  FROM public.rides
  WHERE user_id = v_uid AND file_hash = p_file_hash;

  IF FOUND THEN
    RETURN jsonb_build_object(
      'status', 'duplicate',
      'ride_id', v_existing.id,
      'captured_area_m2', v_existing.captured_area_m2,
      'stolen_area_m2', v_existing.stolen_area_m2
    );
  END IF;

  -- Validate route geometry
  v_route := extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_route_geojson::text), 4326);
  IF v_route IS NULL OR extensions.ST_GeometryType(v_route) <> 'ST_LineString' THEN
    RAISE EXCEPTION 'p_route_geojson must be a valid LineString';
  END IF;

  -- Validate optional captured loop polygon (max 50 km^2 per ride)
  IF p_polygon_geojson IS NOT NULL THEN
    v_new_poly := extensions.ST_Multi(
      extensions.ST_CollectionExtract(
        extensions.ST_MakeValid(
          extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_polygon_geojson::text), 4326)
        ),
        3
      )
    );

    IF v_new_poly IS NOT NULL AND NOT extensions.ST_IsEmpty(v_new_poly) THEN
      v_captured_area := extensions.ST_Area(v_new_poly::extensions.geography);
      IF v_captured_area > 50000000 THEN
        RAISE EXCEPTION 'Captured loop exceeds 50 km2 limit per ride';
      END IF;
      IF v_captured_area < 500 THEN
        v_new_poly := NULL;
        v_captured_area := 0;
      END IF;
    ELSE
      v_new_poly := NULL;
    END IF;
  END IF;

  INSERT INTO public.rides (
    user_id, title, source, file_hash, storage_path, started_at,
    duration_sec, distance_m, avg_speed_kmh, max_speed_kmh,
    elevation_gain_m, avg_hr, max_hr, avg_power_w, avg_cadence,
    telemetry_samples, route_line, captured_polygon,
    captured_area_m2, stolen_area_m2
  ) VALUES (
    v_uid, p_title, p_source, p_file_hash, p_storage_path, p_started_at,
    p_duration_sec, p_distance_m, p_avg_speed_kmh, p_max_speed_kmh,
    p_elevation_gain_m, p_avg_hr, p_max_hr, p_avg_power_w, p_avg_cadence,
    p_telemetry_samples, v_route, v_new_poly,
    v_captured_area, 0
  )
  RETURNING id INTO v_ride_id;

  IF v_new_poly IS NOT NULL THEN
    -- Carve overlapping rival territories and drop sliver fragments < 500 m^2
    FOR v_rival IN
      SELECT user_id, geom
      FROM public.territories
      WHERE user_id <> v_uid
        AND extensions.ST_Intersects(geom, v_new_poly)
      FOR UPDATE
    LOOP
      v_stolen := extensions.ST_Area(
        extensions.ST_Intersection(v_rival.geom, v_new_poly)::extensions.geography
      );

      IF v_stolen > 0 THEN
        v_total_stolen := v_total_stolen + v_stolen;

        INSERT INTO public.territory_events (ride_id, attacker_id, victim_id, stolen_area_m2)
        VALUES (v_ride_id, v_uid, v_rival.user_id, v_stolen);

        v_diff := extensions.ST_Difference(v_rival.geom, v_new_poly);

        SELECT extensions.ST_Multi(extensions.ST_Collect(d.geom))
        INTO v_cleaned
        FROM extensions.ST_Dump(
          extensions.ST_CollectionExtract(extensions.ST_MakeValid(v_diff), 3)
        ) AS d
        WHERE extensions.ST_Area(d.geom::extensions.geography) >= 500;

        IF v_cleaned IS NULL OR extensions.ST_IsEmpty(v_cleaned) THEN
          UPDATE public.territories
          SET geom = extensions.ST_GeomFromText('MULTIPOLYGON EMPTY', 4326),
              area_m2 = 0,
              updated_at = now()
          WHERE user_id = v_rival.user_id;
          UPDATE public.profiles SET total_area_m2 = 0 WHERE id = v_rival.user_id;
        ELSE
          v_rival_area := extensions.ST_Area(v_cleaned::extensions.geography);
          UPDATE public.territories
          SET geom = v_cleaned, area_m2 = v_rival_area, updated_at = now()
          WHERE user_id = v_rival.user_id;

          UPDATE public.profiles SET total_area_m2 = v_rival_area WHERE id = v_rival.user_id;
        END IF;
      END IF;
    END LOOP;

    -- Union into attacker's territory
    INSERT INTO public.territories (user_id, geom, area_m2, updated_at)
    VALUES (v_uid, v_new_poly, v_captured_area, now())
    ON CONFLICT (user_id) DO UPDATE
    SET
      geom = extensions.ST_Multi(
        extensions.ST_CollectionExtract(
          extensions.ST_MakeValid(extensions.ST_Union(public.territories.geom, EXCLUDED.geom)),
          3
        )
      ),
      updated_at = now();

    SELECT extensions.ST_Area(geom::extensions.geography)
    INTO v_own_area
    FROM public.territories
    WHERE user_id = v_uid;

    UPDATE public.territories SET area_m2 = v_own_area WHERE user_id = v_uid;
    UPDATE public.rides SET stolen_area_m2 = v_total_stolen WHERE id = v_ride_id;
  ELSE
    SELECT COALESCE(area_m2, 0) INTO v_own_area FROM public.territories WHERE user_id = v_uid;
  END IF;

  UPDATE public.profiles
  SET
    total_area_m2 = COALESCE(v_own_area, total_area_m2),
    total_distance_m = total_distance_m + p_distance_m
  WHERE id = v_uid;

  RETURN jsonb_build_object(
    'status', 'claimed',
    'ride_id', v_ride_id,
    'captured_area_m2', v_captured_area,
    'stolen_area_m2', v_total_stolen,
    'total_area_m2', COALESCE(v_own_area, 0)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) TO authenticated;

-- 10. Private Storage bucket for raw .fit/.gpx ride files
INSERT INTO storage.buckets (id, name, public)
VALUES ('ride-files', 'ride-files', false)
ON CONFLICT (id) DO NOTHING;

CREATE POLICY "ride_files_owner_select"
  ON storage.objects FOR SELECT
  TO authenticated
  USING (bucket_id = 'ride-files' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);

CREATE POLICY "ride_files_owner_insert"
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (bucket_id = 'ride-files' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);

CREATE POLICY "ride_files_owner_update"
  ON storage.objects FOR UPDATE
  TO authenticated
  USING (bucket_id = 'ride-files' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text)
  WITH CHECK (bucket_id = 'ride-files' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);

CREATE POLICY "ride_files_owner_delete"
  ON storage.objects FOR DELETE
  TO authenticated
  USING (bucket_id = 'ride-files' AND (storage.foldername(name))[1] = (SELECT auth.uid())::text);
