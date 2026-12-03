-- Audit hardening: owner-only rides SELECT, RPC-only rides mutations,
-- column-level profile UPDATE grants, explicit auth_sessions policy,
-- clean Telegram @username handles, and remove_my_ride RPC.

ALTER TABLE public.rides ADD COLUMN IF NOT EXISTS archived_by_owner_at timestamptz;

-- 1. Rides: protect GPS tracks from public scraping and enforce RPC-only mutations
ALTER POLICY "rides_public_read" ON public.rides
  TO authenticated
  USING ((SELECT auth.uid()) = user_id AND archived_by_owner_at IS NULL);

ALTER POLICY "rides_owner_insert" ON public.rides
  WITH CHECK (false);

ALTER POLICY "rides_owner_update" ON public.rides
  USING (false)
  WITH CHECK (false);

ALTER POLICY "rides_owner_delete" ON public.rides
  USING (false);

CREATE POLICY "rides_restrict_owner_active"
  ON public.rides
  AS RESTRICTIVE
  FOR ALL
  TO anon, authenticated
  USING ((SELECT auth.uid()) = user_id AND archived_by_owner_at IS NULL)
  WITH CHECK (false);

REVOKE INSERT, UPDATE ON TABLE public.rides FROM PUBLIC, anon, authenticated;

-- 2. Profiles: prevent tampering with leaderboard scores or bound Telegram/Yandex IDs via REST PATCH
REVOKE UPDATE ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
GRANT UPDATE (display_name, color_hex, avatar_url, club_id) ON TABLE public.profiles TO authenticated;

-- 3. Auth sessions: add explicit restrictive deny-all policy so security advisor stays clean
CREATE POLICY "auth_sessions_service_only"
  ON public.auth_sessions
  AS RESTRICTIVE
  FOR ALL
  TO anon, authenticated
  USING (false)
  WITH CHECK (false);

-- 4. Battle feed RPC: SECURITY DEFINER to read safe ride titles after rides became owner-only
CREATE OR REPLACE FUNCTION public.get_recent_battles(
  p_limit integer DEFAULT 15
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(jsonb_agg(item), '[]'::jsonb)
  FROM (
    SELECT jsonb_build_object(
      'id', e.id,
      'attacker_name', a.display_name,
      'attacker_color', a.color_hex,
      'victim_name', COALESCE(v.display_name, 'Свободная зона'),
      'ride_title', r.title,
      'stolen_area_m2', e.stolen_area_m2,
      'created_at', e.created_at
    ) AS item
    FROM public.territory_events e
    JOIN public.profiles a ON a.id = e.attacker_id
    LEFT JOIN public.profiles v ON v.id = e.victim_id
    JOIN public.rides r ON r.id = e.ride_id
    WHERE r.archived_by_owner_at IS NULL
    ORDER BY e.created_at DESC
    LIMIT LEAST(GREATEST(p_limit, 1), 50)
  ) recent;
$$;

REVOKE ALL ON FUNCTION public.get_recent_battles(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_recent_battles(integer) TO anon, authenticated;

-- 5. Clean unique @username from Telegram on signup + safe backfill
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_username text;
  v_base text;
  v_display text;
  v_telegram_id bigint;
  v_telegram_username text;
  v_yandex_id text;
  v_provider text;
BEGIN
  v_telegram_username := NULLIF(trim(NEW.raw_user_meta_data ->> 'telegram_username'), '');

  IF v_telegram_username IS NOT NULL AND v_telegram_username ~ '^[A-Za-z0-9_]{3,32}$' THEN
    v_base := lower(v_telegram_username);
    IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE username = v_base) THEN
      v_username := v_base;
    ELSE
      v_username := v_base || '_' || substr(replace(NEW.id::text, '-', ''), 1, 4);
    END IF;
  ELSE
    v_username := 'rider_' || substr(replace(NEW.id::text, '-', ''), 1, 8);
  END IF;

  v_display := COALESCE(
    NULLIF(trim(NEW.raw_user_meta_data ->> 'display_name'), ''),
    NULLIF(trim(NEW.raw_user_meta_data ->> 'full_name'), ''),
    NULLIF(trim(NEW.raw_user_meta_data ->> 'name'), ''),
    v_username
  );

  IF NULLIF(trim(NEW.raw_user_meta_data ->> 'telegram_id'), '') ~ '^[0-9]+$' THEN
    v_telegram_id := (trim(NEW.raw_user_meta_data ->> 'telegram_id'))::bigint;
  END IF;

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

DO $$
DECLARE
  v_row record;
  v_clean text;
BEGIN
  FOR v_row IN
    SELECT id, telegram_username
    FROM public.profiles
    WHERE username LIKE 'rider\_%' ESCAPE '\'
      AND telegram_username IS NOT NULL
      AND telegram_username ~ '^[A-Za-z0-9_]{3,32}$'
  LOOP
    v_clean := lower(v_row.telegram_username);
    IF NOT EXISTS (
      SELECT 1 FROM public.profiles p2 WHERE p2.username = v_clean AND p2.id <> v_row.id
    ) THEN
      UPDATE public.profiles SET username = v_clean WHERE id = v_row.id;
    END IF;
  END LOOP;
END;
$$;

-- 6. Update submit_ride_and_claim_territory to support restoring removed rides safely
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
  v_is_upgrade boolean := false;
  v_daily_count integer := 0;
  v_is_archive boolean := false;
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
  v_total_dist double precision := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF p_file_hash IS NULL OR length(trim(p_file_hash)) = 0 THEN
    RAISE EXCEPTION 'file_hash is required';
  END IF;

  IF p_started_at > now() + interval '1 day' THEN
    RAISE EXCEPTION 'Ride timestamp cannot be in the future';
  END IF;

  IF p_avg_speed_kmh IS NOT NULL AND p_avg_speed_kmh > 60 THEN
    RAISE EXCEPTION 'Average speed exceeds cycling limit (60 km/h)';
  END IF;

  v_is_archive := (p_started_at < now() - interval '14 days');

  IF NOT v_is_archive AND p_polygon_geojson IS NOT NULL THEN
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
      IF v_captured_area > 10000000000 THEN
        RAISE EXCEPTION 'Captured loop exceeds 10000 km2 technical GPS limit';
      END IF;
      IF v_captured_area < 500 THEN
        v_new_poly := NULL;
        v_captured_area := 0;
      END IF;
    ELSE
      v_new_poly := NULL;
    END IF;
  END IF;

  SELECT * INTO v_existing
  FROM public.rides
  WHERE user_id = v_uid AND file_hash = p_file_hash;

  IF FOUND THEN
    IF v_existing.archived_by_owner_at IS NOT NULL
       OR (v_existing.captured_area_m2 = 0 AND v_new_poly IS NOT NULL AND NOT v_is_archive) THEN
      v_is_upgrade := true;
      v_ride_id := v_existing.id;
    ELSE
      RETURN jsonb_build_object(
        'status', 'duplicate',
        'ride_id', v_existing.id,
        'captured_area_m2', v_existing.captured_area_m2,
        'stolen_area_m2', v_existing.stolen_area_m2,
        'archive_only', (v_existing.started_at < now() - interval '14 days')
      );
    END IF;
  END IF;

  IF NOT v_is_upgrade THEN
    SELECT count(*)::integer INTO v_daily_count
    FROM public.rides
    WHERE user_id = v_uid
      AND created_at > now() - interval '24 hours';

    IF v_daily_count >= 5 THEN
      RAISE EXCEPTION 'Daily ride upload limit reached (max 5 rides per 24 hours)';
    END IF;

    v_route := extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_route_geojson::text), 4326);
    IF v_route IS NULL OR extensions.ST_GeometryType(v_route) <> 'ST_LineString' THEN
      RAISE EXCEPTION 'p_route_geojson must be a valid LineString';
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
  END IF;

  IF v_new_poly IS NOT NULL THEN
    FOR v_rival IN
      SELECT user_id, geom
      FROM public.territories
      WHERE user_id <> v_uid
        AND extensions.ST_Intersects(geom, v_new_poly)
      ORDER BY user_id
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
  ELSE
    SELECT COALESCE(area_m2, 0) INTO v_own_area FROM public.territories WHERE user_id = v_uid;
  END IF;

  IF v_is_upgrade THEN
    UPDATE public.rides
    SET archived_by_owner_at = NULL,
        captured_polygon = v_new_poly,
        captured_area_m2 = v_captured_area,
        stolen_area_m2 = v_total_stolen
    WHERE id = v_ride_id;
  ELSIF v_new_poly IS NOT NULL THEN
    UPDATE public.rides SET stolen_area_m2 = v_total_stolen WHERE id = v_ride_id;
  END IF;

  SELECT COALESCE(sum(distance_m), 0)
  INTO v_total_dist
  FROM public.rides
  WHERE user_id = v_uid
    AND archived_by_owner_at IS NULL;

  UPDATE public.profiles
  SET
    total_area_m2 = COALESCE(v_own_area, total_area_m2),
    total_distance_m = v_total_dist
  WHERE id = v_uid;

  RETURN jsonb_build_object(
    'status', 'claimed',
    'ride_id', v_ride_id,
    'captured_area_m2', v_captured_area,
    'stolen_area_m2', v_total_stolen,
    'total_area_m2', COALESCE(v_own_area, 0),
    'archive_only', v_is_archive
  );
END;
$$;

REVOKE ALL ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) TO authenticated;

-- 7. Safe owner ride removal with territory and distance recalculation
CREATE OR REPLACE FUNCTION public.remove_my_ride(
  p_ride_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_ride public.rides%ROWTYPE;
  v_new_dist double precision := 0;
  v_rebuilt extensions.geometry;
  v_rivals extensions.geometry;
  v_cleaned extensions.geometry(MultiPolygon, 4326);
  v_new_area double precision := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT * INTO v_ride
  FROM public.rides
  WHERE id = p_ride_id
    AND user_id = v_uid
    AND archived_by_owner_at IS NULL
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Ride not found or access denied';
  END IF;

  UPDATE public.rides
  SET archived_by_owner_at = now(),
      captured_polygon = NULL,
      captured_area_m2 = 0,
      stolen_area_m2 = 0
  WHERE id = p_ride_id;

  SELECT COALESCE(sum(distance_m), 0)
  INTO v_new_dist
  FROM public.rides
  WHERE user_id = v_uid
    AND archived_by_owner_at IS NULL;

  SELECT extensions.ST_Multi(
    extensions.ST_CollectionExtract(
      extensions.ST_MakeValid(extensions.ST_Union(captured_polygon)),
      3
    )
  )
  INTO v_rebuilt
  FROM public.rides
  WHERE user_id = v_uid
    AND archived_by_owner_at IS NULL
    AND captured_polygon IS NOT NULL;

  IF v_rebuilt IS NOT NULL AND NOT extensions.ST_IsEmpty(v_rebuilt) THEN
    SELECT extensions.ST_Union(geom)
    INTO v_rivals
    FROM public.territories
    WHERE user_id <> v_uid
      AND NOT extensions.ST_IsEmpty(geom)
      AND extensions.ST_Intersects(geom, v_rebuilt);

    IF v_rivals IS NOT NULL AND NOT extensions.ST_IsEmpty(v_rivals) THEN
      v_rebuilt := extensions.ST_Difference(v_rebuilt, v_rivals);
    END IF;

    IF v_rebuilt IS NOT NULL AND NOT extensions.ST_IsEmpty(v_rebuilt) THEN
      SELECT extensions.ST_Multi(extensions.ST_Collect(d.geom))
      INTO v_cleaned
      FROM extensions.ST_Dump(
        extensions.ST_CollectionExtract(extensions.ST_MakeValid(v_rebuilt), 3)
      ) AS d
      WHERE extensions.ST_Area(d.geom::extensions.geography) >= 500;
    END IF;
  END IF;

  IF v_cleaned IS NULL OR extensions.ST_IsEmpty(v_cleaned) THEN
    v_new_area := 0;
    UPDATE public.territories
    SET geom = extensions.ST_GeomFromText('MULTIPOLYGON EMPTY', 4326),
        area_m2 = 0,
        updated_at = now()
    WHERE user_id = v_uid;
  ELSE
    v_new_area := extensions.ST_Area(v_cleaned::extensions.geography);
    INSERT INTO public.territories (user_id, geom, area_m2, updated_at)
    VALUES (v_uid, v_cleaned, v_new_area, now())
    ON CONFLICT (user_id) DO UPDATE
    SET geom = EXCLUDED.geom,
        area_m2 = EXCLUDED.area_m2,
        updated_at = now();
  END IF;

  UPDATE public.profiles
  SET total_area_m2 = v_new_area,
      total_distance_m = v_new_dist
  WHERE id = v_uid;

  RETURN jsonb_build_object(
    'removed', true,
    'storage_path', v_ride.storage_path,
    'total_area_m2', v_new_area,
    'total_distance_m', v_new_dist
  );
END;
$$;

REVOKE ALL ON FUNCTION public.remove_my_ride(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.remove_my_ride(uuid) TO authenticated;
