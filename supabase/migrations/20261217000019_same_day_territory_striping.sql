-- Switch shared-territory (45-degree diagonal stripe) grouping from a 60-minute
-- midpoint window to the same local calendar ride day (Asia/Yekaterinburg),
-- matching daily_zone_awards and seasonal boundaries.

-- 1. Single source of truth for a ride's calendar territory day
CREATE OR REPLACE FUNCTION public.ride_territory_day(
  p_started_at timestamptz,
  p_duration_sec integer
)
RETURNS date
LANGUAGE sql
STABLE
SET search_path = public, extensions
AS $$
  SELECT ((p_started_at + make_interval(secs => GREATEST(COALESCE(p_duration_sec, 0), 0) / 2.0)) AT TIME ZONE 'Asia/Yekaterinburg')::date;
$$;

REVOKE ALL ON FUNCTION public.ride_territory_day(timestamptz, integer) FROM PUBLIC, anon, authenticated;

-- 2. Group chronological territory replay batches by ride calendar day
CREATE OR REPLACE FUNCTION public.recompute_territories_for_component(
  p_seed_geom extensions.geometry,
  p_extra_user_ids uuid[] DEFAULT ARRAY[]::uuid[]
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_seed extensions.geometry;
  v_affected_users uuid[] := ARRAY[]::uuid[];
  v_footprint extensions.geometry;
  v_prev_count integer := -1;

  v_pool_users uuid[] := ARRAY[]::uuid[];
  v_pool_geoms extensions.geometry[] := ARRAY[]::extensions.geometry[];
  v_pool_latest timestamptz[] := ARRAY[]::timestamptz[];

  v_ride record;
  v_batch_ride_ids uuid[] := ARRAY[]::uuid[];
  v_batch_day date := NULL;

  v_uid uuid;
  v_idx integer;
  v_geom extensions.geometry;
  v_cleaned extensions.geometry(MultiPolygon, 4326);
  v_area double precision;
  v_latest timestamptz;
BEGIN
  v_seed := public.normalize_multipolygon_4326(p_seed_geom);

  SELECT COALESCE(array_agg(DISTINCT u ORDER BY u), ARRAY[]::uuid[])
  INTO v_affected_users
  FROM (
    SELECT unnest(COALESCE(p_extra_user_ids, ARRAY[]::uuid[])) AS u
    UNION
    SELECT r.user_id AS u
    FROM public.rides r
    WHERE v_seed IS NOT NULL
      AND r.archived_by_owner_at IS NULL
      AND r.moderation_status = 'approved'
      AND r.captured_polygon IS NOT NULL
      AND extensions.ST_Intersects(r.captured_polygon, v_seed)
    UNION
    SELECT t.user_id AS u
    FROM public.territories t
    WHERE v_seed IS NOT NULL
      AND NOT extensions.ST_IsEmpty(t.geom)
      AND extensions.ST_Intersects(t.geom, v_seed)
  ) s
  WHERE u IS NOT NULL;

  IF cardinality(v_affected_users) = 0 THEN
    RETURN;
  END IF;

  WHILE cardinality(v_affected_users) <> v_prev_count LOOP
    v_prev_count := cardinality(v_affected_users);

    SELECT public.normalize_multipolygon_4326(extensions.ST_Union(g))
    INTO v_footprint
    FROM (
      SELECT v_seed AS g WHERE v_seed IS NOT NULL
      UNION ALL
      SELECT r.captured_polygon AS g
      FROM public.rides r
      WHERE r.user_id = ANY(v_affected_users)
        AND r.archived_by_owner_at IS NULL
        AND r.moderation_status = 'approved'
        AND r.captured_polygon IS NOT NULL
    ) fp
    WHERE g IS NOT NULL AND NOT extensions.ST_IsEmpty(g);

    IF v_footprint IS NOT NULL THEN
      SELECT COALESCE(array_agg(DISTINCT u ORDER BY u), ARRAY[]::uuid[])
      INTO v_affected_users
      FROM (
        SELECT unnest(v_affected_users) AS u
        UNION
        SELECT r.user_id AS u
        FROM public.rides r
        WHERE r.archived_by_owner_at IS NULL
          AND r.moderation_status = 'approved'
          AND r.captured_polygon IS NOT NULL
          AND extensions.ST_Intersects(r.captured_polygon, v_footprint)
        UNION
        SELECT t.user_id AS u
        FROM public.territories t
        WHERE NOT extensions.ST_IsEmpty(t.geom)
          AND extensions.ST_Intersects(t.geom, v_footprint)
      ) s
      WHERE u IS NOT NULL;
    END IF;
  END LOOP;

  PERFORM 1
  FROM public.territories
  WHERE user_id = ANY(v_affected_users)
  ORDER BY user_id
  FOR UPDATE;

  FOR v_idx IN 1 .. cardinality(v_affected_users) LOOP
    v_pool_users := array_append(v_pool_users, v_affected_users[v_idx]);
    v_pool_geoms := array_append(v_pool_geoms, NULL::extensions.geometry);
    v_pool_latest := array_append(v_pool_latest, NULL::timestamptz);
  END LOOP;

  FOR v_ride IN
    SELECT
      r.id,
      public.ride_territory_day(r.started_at, r.duration_sec) AS ride_day
    FROM public.rides r
    WHERE r.user_id = ANY(v_affected_users)
      AND r.archived_by_owner_at IS NULL
      AND r.moderation_status = 'approved'
      AND r.captured_polygon IS NOT NULL
    ORDER BY public.ride_territory_day(r.started_at, r.duration_sec) ASC, r.started_at ASC, r.id ASC
  LOOP
    IF v_batch_day IS NULL THEN
      v_batch_day := v_ride.ride_day;
      v_batch_ride_ids := ARRAY[v_ride.id];
    ELSIF v_ride.ride_day = v_batch_day THEN
      v_batch_ride_ids := array_append(v_batch_ride_ids, v_ride.id);
    ELSE
      SELECT p_pool_users, p_pool_geoms, p_pool_latest
      INTO v_pool_users, v_pool_geoms, v_pool_latest
      FROM public.apply_chronological_batch_to_pool(
        v_batch_ride_ids, v_pool_users, v_pool_geoms, v_pool_latest
      );
      v_batch_day := v_ride.ride_day;
      v_batch_ride_ids := ARRAY[v_ride.id];
    END IF;
  END LOOP;

  IF cardinality(v_batch_ride_ids) > 0 THEN
    SELECT p_pool_users, p_pool_geoms, p_pool_latest
    INTO v_pool_users, v_pool_geoms, v_pool_latest
    FROM public.apply_chronological_batch_to_pool(
      v_batch_ride_ids, v_pool_users, v_pool_geoms, v_pool_latest
    );
  END IF;

  FOR v_idx IN 1 .. cardinality(v_pool_users) LOOP
    v_uid := v_pool_users[v_idx];
    v_geom := v_pool_geoms[v_idx];
    v_latest := COALESCE(v_pool_latest[v_idx], now());
    v_cleaned := public.clean_territory_slivers(v_geom);

    IF v_cleaned IS NULL OR extensions.ST_IsEmpty(v_cleaned) THEN
      v_area := 0;
      UPDATE public.territories
      SET geom = extensions.ST_GeomFromText('MULTIPOLYGON EMPTY', 4326),
          area_m2 = 0,
          updated_at = now()
      WHERE user_id = v_uid;
    ELSE
      v_area := extensions.ST_Area(v_cleaned::extensions.geography);
      INSERT INTO public.territories (user_id, geom, area_m2, updated_at)
      VALUES (v_uid, v_cleaned, v_area, v_latest)
      ON CONFLICT (user_id) DO UPDATE
      SET geom = EXCLUDED.geom,
          area_m2 = EXCLUDED.area_m2,
          updated_at = EXCLUDED.updated_at;
    END IF;

    UPDATE public.profiles
    SET total_area_m2 = v_area
    WHERE id = v_uid;
  END LOOP;
END;
$$;

REVOKE ALL ON FUNCTION public.recompute_territories_for_component(extensions.geometry, uuid[]) FROM PUBLIC, anon, authenticated;

-- 3. Update submit_ride_and_claim_territory_v2 to evaluate shared/newer rivals by ride_territory_day
CREATE OR REPLACE FUNCTION public.submit_ride_and_claim_territory_v2(
  p_title text,
  p_source text,
  p_file_hash text,
  p_started_at timestamptz,
  p_duration_sec integer,
  p_distance_m double precision,
  p_route_geojson jsonb,
  p_polygon_geojson jsonb DEFAULT NULL,
  p_closing_chord_geojson jsonb DEFAULT NULL,
  p_storage_path text DEFAULT NULL,
  p_avg_speed_kmh double precision DEFAULT NULL,
  p_max_speed_kmh double precision DEFAULT NULL,
  p_elevation_gain_m double precision DEFAULT NULL,
  p_avg_hr integer DEFAULT NULL,
  p_max_hr integer DEFAULT NULL,
  p_avg_power_w integer DEFAULT NULL,
  p_avg_cadence integer DEFAULT NULL,
  p_telemetry_samples jsonb DEFAULT NULL,
  p_anti_cheat_score integer DEFAULT 0,
  p_anti_cheat_flags jsonb DEFAULT '[]'::jsonb,
  p_moderation_status text DEFAULT 'approved',
  p_is_mocked boolean DEFAULT false,
  p_creator_device text DEFAULT NULL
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
  v_is_qa boolean := false;
  v_daily_limit integer := 5;
  v_daily_count integer := 0;
  v_is_archive boolean := false;
  v_route extensions.geometry(LineString, 4326);
  v_poly_len_m double precision := 0;
  v_srv_speed_kmh double precision := 0;
  v_srv_vam double precision := 0;
  v_score integer := GREATEST(COALESCE(p_anti_cheat_score, 0), 0);
  v_flags text[] := ARRAY[]::text[];
  v_mod_status text := 'approved';
  v_new_poly extensions.geometry(MultiPolygon, 4326);
  v_captured_area double precision := 0;
  v_total_stolen double precision := 0;
  v_ride_id uuid;
  v_prev_areas jsonb := '{}'::jsonb;
  v_prev_own_area double precision := 0;
  v_own_area double precision := 0;
  v_own_gain double precision := 0;
  v_total_dist double precision := 0;
  v_rival record;
  v_lost double precision;
  v_new_day date;
  v_shared_with_count integer := 0;
  v_has_newer_rival boolean := false;
  v_blocked_by_newer boolean := false;
  v_affected_point_users uuid[];
  v_flag_elem text;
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

  SELECT COALESCE(p.is_qa, false) INTO v_is_qa
  FROM public.profiles p
  WHERE p.id = v_uid;
  IF v_is_qa THEN
    v_daily_limit := 100;
  END IF;

  v_route := extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_route_geojson::text), 4326);
  IF v_route IS NULL OR extensions.ST_GeometryType(v_route) <> 'ST_LineString' THEN
    RAISE EXCEPTION 'p_route_geojson must be a valid LineString';
  END IF;

  v_poly_len_m := extensions.ST_Length(v_route::extensions.geography);
  IF COALESCE(p_duration_sec, 0) >= 30 AND v_poly_len_m >= 500 THEN
    v_srv_speed_kmh := (v_poly_len_m / GREATEST(p_duration_sec, 1)) * 3.6;
    IF v_srv_speed_kmh > 62.0 THEN
      RAISE EXCEPTION 'Average speed exceeds cycling limit (60 km/h)';
    END IF;
  END IF;

  -- Merge client anti-cheat flags with independent server checks
  IF p_anti_cheat_flags IS NOT NULL AND jsonb_typeof(p_anti_cheat_flags) = 'array' THEN
    FOR v_flag_elem IN SELECT jsonb_array_elements_text(p_anti_cheat_flags) LOOP
      IF NOT (v_flag_elem = ANY(v_flags)) THEN
        v_flags := array_append(v_flags, v_flag_elem);
      END IF;
    END LOOP;
  END IF;

  IF COALESCE(p_is_mocked, false) THEN
    IF NOT ('mocked_gps' = ANY(v_flags)) THEN
      v_flags := array_append(v_flags, 'mocked_gps');
    END IF;
    v_score := GREATEST(v_score, 120);
  END IF;

  IF v_srv_speed_kmh > 42.0 AND v_poly_len_m >= 3000 AND NOT v_is_qa THEN
    IF NOT ('whole_ride_avg_42' = ANY(v_flags)) THEN
      v_flags := array_append(v_flags, 'whole_ride_avg_42');
      v_score := v_score + 50;
    END IF;
  END IF;

  IF COALESCE(p_max_speed_kmh, 0) > 105.0 AND NOT v_is_qa THEN
    IF NOT ('flat_peak_105' = ANY(v_flags)) THEN
      v_flags := array_append(v_flags, 'flat_peak_105');
      v_score := v_score + 70;
    END IF;
  END IF;

  IF COALESCE(p_elevation_gain_m, 0) >= 150.0 AND COALESCE(p_duration_sec, 0) >= 150 AND NOT v_is_qa THEN
    v_srv_vam := (p_elevation_gain_m / p_duration_sec) * 3600.0;
    IF v_srv_vam > 3500.0 THEN
      IF NOT ('vam_hard_3500' = ANY(v_flags)) THEN
        v_flags := array_append(v_flags, 'vam_hard_3500');
      END IF;
      v_score := GREATEST(v_score, 120);
    ELSIF v_srv_vam > 2000.0 THEN
      IF NOT ('vam_review_2000' = ANY(v_flags)) THEN
        v_flags := array_append(v_flags, 'vam_review_2000');
        v_score := GREATEST(v_score, 55);
      END IF;
    END IF;
  END IF;

  IF p_moderation_status = 'rejected' OR v_score >= 100 OR COALESCE(p_is_mocked, false) THEN
    v_mod_status := 'rejected';
  ELSIF p_moderation_status = 'manual_review' OR v_score >= 45 THEN
    v_mod_status := 'manual_review';
  ELSE
    v_mod_status := 'approved';
  END IF;

  v_is_archive := (p_started_at < now() - interval '14 days');

  IF NOT v_is_archive AND v_mod_status <> 'rejected' AND p_polygon_geojson IS NOT NULL THEN
    v_new_poly := public.normalize_multipolygon_4326(
      extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_polygon_geojson::text), 4326)
    );

    IF v_new_poly IS NOT NULL THEN
      IF NOT public.verify_loop_polygon_against_route(v_route, v_new_poly, p_closing_chord_geojson) THEN
        v_new_poly := NULL;
        v_captured_area := 0;
      ELSE
        v_captured_area := extensions.ST_Area(v_new_poly::extensions.geography);
        IF v_captured_area > 10000000000 THEN
          RAISE EXCEPTION 'Captured loop exceeds 10000 km2 technical GPS limit';
        END IF;
        IF v_captured_area < 500 THEN
          v_new_poly := NULL;
          v_captured_area := 0;
        ELSIF v_captured_area >= 1500000 AND extensions.ST_NPoints(v_route) <= 6 AND NOT v_is_qa THEN
          IF NOT ('degenerate_distance' = ANY(v_flags)) THEN
            v_flags := array_append(v_flags, 'degenerate_distance');
          END IF;
          v_score := GREATEST(v_score, 55);
          IF v_mod_status = 'approved' THEN
            v_mod_status := 'manual_review';
          END IF;
        END IF;
      END IF;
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
        'moderation_status', v_existing.moderation_status,
        'anti_cheat_flags', COALESCE(v_existing.anti_cheat_flags, '[]'::jsonb),
        'archive_only', (v_existing.started_at < now() - interval '14 days')
      );
    END IF;
  END IF;

  IF NOT v_is_upgrade THEN
    SELECT count(*)::integer INTO v_daily_count
    FROM public.rides
    WHERE user_id = v_uid
      AND created_at > now() - interval '24 hours';

    IF v_daily_count >= v_daily_limit THEN
      RAISE EXCEPTION 'Daily ride upload limit reached (max % rides per 24 hours)', v_daily_limit;
    END IF;
  END IF;

  SELECT COALESCE(area_m2, 0) INTO v_prev_own_area
  FROM public.territories
  WHERE user_id = v_uid;
  v_prev_own_area := COALESCE(v_prev_own_area, 0);

  IF v_new_poly IS NOT NULL AND v_mod_status = 'approved' THEN
    SELECT COALESCE(jsonb_object_agg(user_id::text, area_m2), '{}'::jsonb)
    INTO v_prev_areas
    FROM public.territories
    WHERE user_id <> v_uid
      AND area_m2 > 0
      AND extensions.ST_Intersects(geom, v_new_poly);
  END IF;

  IF NOT v_is_upgrade THEN
    INSERT INTO public.rides (
      user_id, title, source, file_hash, storage_path, started_at,
      duration_sec, distance_m, avg_speed_kmh, max_speed_kmh,
      elevation_gain_m, avg_hr, max_hr, avg_power_w, avg_cadence,
      telemetry_samples, route_line, captured_polygon,
      captured_area_m2, stolen_area_m2,
      moderation_status, anti_cheat_score, anti_cheat_flags,
      is_mocked, creator_device
    ) VALUES (
      v_uid, p_title, p_source, p_file_hash, p_storage_path, p_started_at,
      p_duration_sec, p_distance_m, p_avg_speed_kmh, p_max_speed_kmh,
      p_elevation_gain_m, p_avg_hr, p_max_hr, p_avg_power_w, p_avg_cadence,
      p_telemetry_samples, v_route, v_new_poly,
      v_captured_area, 0,
      v_mod_status, v_score, to_jsonb(v_flags),
      COALESCE(p_is_mocked, false), p_creator_device
    )
    RETURNING id INTO v_ride_id;
  ELSE
    UPDATE public.rides
    SET archived_by_owner_at = NULL,
        captured_polygon = v_new_poly,
        captured_area_m2 = v_captured_area,
        stolen_area_m2 = 0,
        moderation_status = v_mod_status,
        anti_cheat_score = v_score,
        anti_cheat_flags = to_jsonb(v_flags),
        is_mocked = COALESCE(p_is_mocked, false),
        creator_device = COALESCE(p_creator_device, creator_device)
    WHERE id = v_ride_id;
  END IF;

  IF v_new_poly IS NOT NULL AND v_mod_status = 'approved' THEN
    PERFORM public.recompute_territories_for_component(v_new_poly, ARRAY[v_uid]);

    v_affected_point_users := ARRAY[v_uid];

    FOR v_rival IN
      SELECT
        t.user_id,
        COALESCE((v_prev_areas ->> t.user_id::text)::double precision, 0) AS prev_area,
        t.area_m2 AS curr_area
      FROM public.territories t
      WHERE t.user_id <> v_uid
        AND v_prev_areas ? t.user_id::text
    LOOP
      v_affected_point_users := array_append(v_affected_point_users, v_rival.user_id);
      v_lost := v_rival.prev_area - v_rival.curr_area;
      IF v_lost > 1.0 THEN
        v_total_stolen := v_total_stolen + v_lost;
        INSERT INTO public.territory_events (ride_id, attacker_id, victim_id, stolen_area_m2)
        VALUES (v_ride_id, v_uid, v_rival.user_id, v_lost);
      END IF;
    END LOOP;

    SELECT COALESCE(area_m2, 0) INTO v_own_area FROM public.territories WHERE user_id = v_uid;
    v_own_area := COALESCE(v_own_area, 0);
    v_own_gain := GREATEST(v_own_area - v_prev_own_area, 0);

    v_new_day := public.ride_territory_day(p_started_at, p_duration_sec);

    SELECT COUNT(DISTINCT r.user_id)::integer
    INTO v_shared_with_count
    FROM public.rides r
    WHERE r.user_id <> v_uid
      AND r.archived_by_owner_at IS NULL
      AND r.moderation_status = 'approved'
      AND r.captured_polygon IS NOT NULL
      AND extensions.ST_Intersects(r.captured_polygon, v_new_poly)
      AND public.ride_territory_day(r.started_at, r.duration_sec) = v_new_day;

    SELECT EXISTS (
      SELECT 1
      FROM public.rides r
      WHERE r.user_id <> v_uid
        AND r.archived_by_owner_at IS NULL
        AND r.moderation_status = 'approved'
        AND r.captured_polygon IS NOT NULL
        AND extensions.ST_Intersects(r.captured_polygon, v_new_poly)
        AND public.ride_territory_day(r.started_at, r.duration_sec) > v_new_day
    ) INTO v_has_newer_rival;

    v_blocked_by_newer := (v_own_gain < 1.0 AND v_total_stolen < 1.0 AND v_has_newer_rival AND v_shared_with_count = 0);

    UPDATE public.rides SET stolen_area_m2 = v_total_stolen WHERE id = v_ride_id;
  ELSE
    SELECT COALESCE(area_m2, 0) INTO v_own_area FROM public.territories WHERE user_id = v_uid;
    v_own_area := COALESCE(v_own_area, 0);
  END IF;

  SELECT COALESCE(sum(distance_m), 0)
  INTO v_total_dist
  FROM public.rides
  WHERE user_id = v_uid
    AND archived_by_owner_at IS NULL;

  UPDATE public.profiles
  SET
    total_area_m2 = v_own_area,
    total_distance_m = v_total_dist
  WHERE id = v_uid;

  IF v_new_poly IS NOT NULL AND v_mod_status = 'approved' THEN
    PERFORM public.award_daily_territory_points_for_users(v_affected_point_users);
  END IF;

  RETURN jsonb_build_object(
    'status', 'claimed',
    'ride_id', v_ride_id,
    'captured_area_m2', CASE WHEN v_mod_status = 'approved' THEN v_captured_area ELSE 0 END,
    'pending_area_m2', CASE WHEN v_mod_status = 'manual_review' THEN v_captured_area ELSE 0 END,
    'effective_gain_m2', v_own_gain,
    'stolen_area_m2', v_total_stolen,
    'shared_with_count', v_shared_with_count,
    'blocked_by_newer', v_blocked_by_newer,
    'total_area_m2', v_own_area,
    'archive_only', v_is_archive,
    'moderation_status', v_mod_status,
    'anti_cheat_score', v_score,
    'anti_cheat_flags', to_jsonb(v_flags)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.submit_ride_and_claim_territory_v2(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb,
  integer, jsonb, text, boolean, text
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.submit_ride_and_claim_territory_v2(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb,
  integer, jsonb, text, boolean, text
) TO authenticated;

-- 4. Recompute existing territories and daily points using calendar-day grouping
SELECT public.recompute_all_territories();
SELECT public.award_daily_territory_points();
