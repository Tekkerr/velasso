-- INTVL-inspired upgrade:
-- 1. Ride moderation quarantine & 22-signal bike anti-cheat metadata on public.rides
-- 2. Zero-Trust server-side polygon-to-route corridor verification (supporting Smart Arc & Auto Tail-Trim)
-- 3. Component-scoped daily points helper (award_daily_territory_points_for_users) for fast uploads/moderation
-- 4. Admin Console manual_review queue & approve_ride action
-- 5. QA isolation fixes in get_map_territories (players) and get_recent_battles
-- 6. Reclaim lost blocks RPC (get_my_reclaim_targets)

-- 1. Non-destructive schema additions on public.rides
ALTER TABLE public.rides
  ADD COLUMN IF NOT EXISTS moderation_status text NOT NULL DEFAULT 'approved',
  ADD COLUMN IF NOT EXISTS anti_cheat_score integer NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS anti_cheat_flags jsonb NOT NULL DEFAULT '[]'::jsonb,
  ADD COLUMN IF NOT EXISTS is_mocked boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS creator_device text;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint
    WHERE conname = 'rides_moderation_status_check'
      AND conrelid = 'public.rides'::regclass
  ) THEN
    ALTER TABLE public.rides
      ADD CONSTRAINT rides_moderation_status_check
      CHECK (moderation_status IN ('approved', 'manual_review', 'rejected'));
  END IF;
END;
$$;

CREATE INDEX IF NOT EXISTS rides_manual_review_idx
  ON public.rides (started_at DESC)
  WHERE archived_by_owner_at IS NULL AND moderation_status = 'manual_review';

-- 2. Zero-Trust polygon-to-route corridor verifier (supports proximity, Smart Arc & Auto Tail-Trim)
CREATE OR REPLACE FUNCTION public.verify_loop_polygon_against_route(
  p_route extensions.geometry,
  p_poly extensions.geometry,
  p_closing_chord_geojson jsonb DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_full_gap_m double precision;
  v_route_len_m double precision;
  v_is_full_smart_arc boolean := false;
  v_guide extensions.geometry;
  v_chord extensions.geometry;
  v_c1 extensions.geometry;
  v_c2 extensions.geometry;
  v_chord_m double precision;
  v_corridor extensions.geometry;
  v_boundary extensions.geometry;
  v_b_len double precision;
  v_cov_len double precision;
BEGIN
  IF p_route IS NULL OR extensions.ST_IsEmpty(p_route)
     OR p_poly IS NULL OR extensions.ST_IsEmpty(p_poly) THEN
    RETURN false;
  END IF;

  v_full_gap_m := extensions.ST_Distance(
    extensions.ST_StartPoint(p_route)::extensions.geography,
    extensions.ST_EndPoint(p_route)::extensions.geography
  );
  v_route_len_m := extensions.ST_Length(p_route::extensions.geography);
  v_is_full_smart_arc := (v_full_gap_m <= 300.0)
    OR (v_route_len_m >= 1000.0 AND v_full_gap_m <= v_route_len_m * 0.25);

  v_guide := p_route;

  IF v_is_full_smart_arc AND v_full_gap_m > 1.0 THEN
    v_guide := extensions.ST_Collect(
      v_guide,
      extensions.ST_MakeLine(extensions.ST_EndPoint(p_route), extensions.ST_StartPoint(p_route))
    );
  END IF;

  IF p_closing_chord_geojson IS NOT NULL THEN
    BEGIN
      v_chord := extensions.ST_SetSRID(
        extensions.ST_GeomFromGeoJSON(p_closing_chord_geojson::text),
        4326
      );
    EXCEPTION WHEN OTHERS THEN
      v_chord := NULL;
    END;

    IF v_chord IS NOT NULL
       AND extensions.ST_GeometryType(v_chord) = 'ST_LineString'
       AND extensions.ST_NPoints(v_chord) >= 2 THEN
      v_c1 := extensions.ST_StartPoint(v_chord);
      v_c2 := extensions.ST_EndPoint(v_chord);
      v_chord_m := extensions.ST_Distance(v_c1::extensions.geography, v_c2::extensions.geography);

      IF extensions.ST_Distance(p_route::extensions.geography, v_c1::extensions.geography) <= 50.0
         AND extensions.ST_Distance(p_route::extensions.geography, v_c2::extensions.geography) <= 50.0
         AND (
           v_chord_m <= 310.0
           OR (v_is_full_smart_arc AND v_chord_m <= v_route_len_m * 0.26)
         ) THEN
        v_guide := extensions.ST_Collect(v_guide, extensions.ST_MakeLine(v_c1, v_c2));
      END IF;
    END IF;
  END IF;

  v_boundary := extensions.ST_Boundary(p_poly);
  IF v_boundary IS NULL OR extensions.ST_IsEmpty(v_boundary) THEN
    RETURN false;
  END IF;

  v_b_len := extensions.ST_Length(v_boundary::extensions.geography);
  IF v_b_len IS NULL OR v_b_len <= 0 THEN
    RETURN false;
  END IF;

  v_corridor := extensions.ST_Buffer(v_guide::extensions.geography, 48.0)::extensions.geometry;
  v_cov_len := extensions.ST_Length(
    extensions.ST_Intersection(v_boundary, v_corridor)::extensions.geography
  );

  RETURN COALESCE(v_cov_len / v_b_len, 0) >= 0.88;
END;
$$;

REVOKE ALL ON FUNCTION public.verify_loop_polygon_against_route(extensions.geometry, extensions.geometry, jsonb) FROM PUBLIC, anon, authenticated;

-- 3. Enforce moderation_status = 'approved' in chronological territory replay
CREATE OR REPLACE FUNCTION public.apply_chronological_batch_to_pool(
  p_batch_ride_ids uuid[],
  INOUT p_pool_users uuid[],
  INOUT p_pool_geoms extensions.geometry[],
  INOUT p_pool_latest timestamptz[]
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_batch_users uuid[] := ARRAY[]::uuid[];
  v_batch_geoms extensions.geometry[] := ARRAY[]::extensions.geometry[];
  v_batch_latest timestamptz[] := ARRAY[]::timestamptz[];
  v_batch_union extensions.geometry;
  v_cut_mask extensions.geometry;

  v_b_row record;
  v_face_row record;
  v_pt extensions.geometry;
  v_owners uuid[];
  v_owner_idx integer;
  v_slot integer;
  v_owner_count integer;
  v_part extensions.geometry;
  v_diff extensions.geometry;
  v_idx integer;
BEGIN
  IF p_batch_ride_ids IS NULL OR cardinality(p_batch_ride_ids) = 0 THEN
    RETURN;
  END IF;

  FOR v_b_row IN
    SELECT
      r.user_id,
      public.normalize_multipolygon_4326(extensions.ST_Union(r.captured_polygon)) AS geom,
      MAX(r.started_at) AS latest_started
    FROM public.rides r
    WHERE r.id = ANY(p_batch_ride_ids)
      AND r.archived_by_owner_at IS NULL
      AND r.moderation_status = 'approved'
    GROUP BY r.user_id
    ORDER BY r.user_id
  LOOP
    IF v_b_row.geom IS NOT NULL THEN
      v_batch_users := array_append(v_batch_users, v_b_row.user_id);
      v_batch_geoms := array_append(v_batch_geoms, v_b_row.geom);
      v_batch_latest := array_append(v_batch_latest, v_b_row.latest_started);
    END IF;
  END LOOP;

  IF cardinality(v_batch_users) = 0 THEN
    RETURN;
  END IF;

  v_batch_union := public.normalize_multipolygon_4326(extensions.ST_Union(v_batch_geoms));

  IF v_batch_union IS NOT NULL THEN
    v_cut_mask := COALESCE(
      public.normalize_multipolygon_4326(
        extensions.ST_Transform(
          extensions.ST_Buffer(extensions.ST_Transform(v_batch_union, 3857), 22.0),
          4326
        )
      ),
      v_batch_union
    );

    FOR v_idx IN 1 .. cardinality(p_pool_users) LOOP
      IF p_pool_geoms[v_idx] IS NOT NULL
         AND extensions.ST_Intersects(p_pool_geoms[v_idx], v_cut_mask) THEN
        v_diff := public.normalize_multipolygon_4326(
          extensions.ST_Difference(p_pool_geoms[v_idx], v_cut_mask)
        );
        p_pool_geoms[v_idx] := v_diff;
      END IF;
    END LOOP;
  END IF;

  IF cardinality(v_batch_users) = 1 THEN
    v_idx := array_position(p_pool_users, v_batch_users[1]);
    IF p_pool_geoms[v_idx] IS NULL THEN
      p_pool_geoms[v_idx] := v_batch_geoms[1];
    ELSE
      p_pool_geoms[v_idx] := public.normalize_multipolygon_4326(
        extensions.ST_Union(p_pool_geoms[v_idx], v_batch_geoms[1])
      );
    END IF;
    p_pool_latest[v_idx] := GREATEST(COALESCE(p_pool_latest[v_idx], v_batch_latest[1]), v_batch_latest[1]);
    RETURN;
  END IF;

  FOR v_face_row IN
    WITH boundaries AS (
      SELECT extensions.ST_Node(
        extensions.ST_CollectionExtract(
          extensions.ST_Collect(extensions.ST_Boundary(g)),
          2
        )
      ) AS lines
      FROM unnest(v_batch_geoms) AS g
    ),
    faces AS (
      SELECT (extensions.ST_Dump(extensions.ST_Polygonize(ARRAY[lines]))).geom AS face
      FROM boundaries
      WHERE lines IS NOT NULL AND NOT extensions.ST_IsEmpty(lines)
    )
    SELECT public.normalize_multipolygon_4326(extensions.ST_SetSRID(face, 4326)) AS face
    FROM faces
    WHERE face IS NOT NULL
      AND NOT extensions.ST_IsEmpty(face)
      AND extensions.ST_Area(extensions.ST_SetSRID(face, 4326)::extensions.geography) >= 500
  LOOP
    IF v_face_row.face IS NULL THEN
      CONTINUE;
    END IF;

    v_pt := extensions.ST_PointOnSurface(v_face_row.face);
    v_owners := ARRAY[]::uuid[];
    FOR v_owner_idx IN 1 .. cardinality(v_batch_users) LOOP
      IF extensions.ST_Intersects(v_batch_geoms[v_owner_idx], v_pt) THEN
        v_owners := array_append(v_owners, v_batch_users[v_owner_idx]);
      END IF;
    END LOOP;

    v_owner_count := cardinality(v_owners);
    IF v_owner_count = 1 THEN
      v_idx := array_position(p_pool_users, v_owners[1]);
      IF p_pool_geoms[v_idx] IS NULL THEN
        p_pool_geoms[v_idx] := v_face_row.face;
      ELSE
        p_pool_geoms[v_idx] := public.normalize_multipolygon_4326(
          extensions.ST_Union(p_pool_geoms[v_idx], v_face_row.face)
        );
      END IF;
      v_owner_idx := array_position(v_batch_users, v_owners[1]);
      p_pool_latest[v_idx] := GREATEST(COALESCE(p_pool_latest[v_idx], v_batch_latest[v_owner_idx]), v_batch_latest[v_owner_idx]);
    ELSIF v_owner_count >= 2 THEN
      FOR v_slot IN 0 .. (v_owner_count - 1) LOOP
        v_part := public.stripe_partition_geom(v_face_row.face, v_slot, v_owner_count);
        IF v_part IS NOT NULL THEN
          v_idx := array_position(p_pool_users, v_owners[v_slot + 1]);
          IF p_pool_geoms[v_idx] IS NULL THEN
            p_pool_geoms[v_idx] := v_part;
          ELSE
            p_pool_geoms[v_idx] := public.normalize_multipolygon_4326(
              extensions.ST_Union(p_pool_geoms[v_idx], v_part)
            );
          END IF;
          v_owner_idx := array_position(v_batch_users, v_owners[v_slot + 1]);
          p_pool_latest[v_idx] := GREATEST(COALESCE(p_pool_latest[v_idx], v_batch_latest[v_owner_idx]), v_batch_latest[v_owner_idx]);
        END IF;
      END LOOP;
    END IF;
  END LOOP;
END;
$$;

REVOKE ALL ON FUNCTION public.apply_chronological_batch_to_pool(uuid[], uuid[], extensions.geometry[], timestamptz[]) FROM PUBLIC, anon, authenticated;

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
  v_batch_first_mid timestamptz := NULL;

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
      r.started_at + make_interval(secs => GREATEST(r.duration_sec, 0) / 2.0) AS midpoint_at
    FROM public.rides r
    WHERE r.user_id = ANY(v_affected_users)
      AND r.archived_by_owner_at IS NULL
      AND r.moderation_status = 'approved'
      AND r.captured_polygon IS NOT NULL
    ORDER BY (r.started_at + make_interval(secs => GREATEST(r.duration_sec, 0) / 2.0)) ASC, r.id ASC
  LOOP
    IF v_batch_first_mid IS NULL THEN
      v_batch_first_mid := v_ride.midpoint_at;
      v_batch_ride_ids := ARRAY[v_ride.id];
    ELSIF (v_ride.midpoint_at - v_batch_first_mid) <= interval '60 minutes' THEN
      v_batch_ride_ids := array_append(v_batch_ride_ids, v_ride.id);
    ELSE
      SELECT p_pool_users, p_pool_geoms, p_pool_latest
      INTO v_pool_users, v_pool_geoms, v_pool_latest
      FROM public.apply_chronological_batch_to_pool(
        v_batch_ride_ids, v_pool_users, v_pool_geoms, v_pool_latest
      );
      v_batch_first_mid := v_ride.midpoint_at;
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

CREATE OR REPLACE FUNCTION public.recompute_all_territories()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_all_users uuid[];
  v_all_geom extensions.geometry;
BEGIN
  SELECT COALESCE(array_agg(DISTINCT u ORDER BY u), ARRAY[]::uuid[])
  INTO v_all_users
  FROM (
    SELECT user_id AS u
    FROM public.rides
    WHERE archived_by_owner_at IS NULL
      AND moderation_status = 'approved'
      AND captured_polygon IS NOT NULL
    UNION
    SELECT user_id AS u
    FROM public.territories
    WHERE NOT extensions.ST_IsEmpty(geom)
  ) s;

  IF cardinality(v_all_users) = 0 THEN
    RETURN;
  END IF;

  SELECT public.normalize_multipolygon_4326(extensions.ST_Union(captured_polygon))
  INTO v_all_geom
  FROM public.rides
  WHERE archived_by_owner_at IS NULL
    AND moderation_status = 'approved'
    AND captured_polygon IS NOT NULL;

  PERFORM public.recompute_territories_for_component(v_all_geom, v_all_users);
END;
$$;

REVOKE ALL ON FUNCTION public.recompute_all_territories() FROM PUBLIC, anon, authenticated;

-- 4. Fast component-scoped daily radius points helper (avoids full-DB scan on every upload)
CREATE OR REPLACE FUNCTION public.award_daily_territory_points_for_users(
  p_user_ids uuid[],
  p_award_date date DEFAULT (now() AT TIME ZONE 'Asia/Yekaterinburg')::date
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_season_id uuid;
  v_row record;
  v_piece record;
  v_hub_pt extensions.geometry;
  v_age_days double precision;
  v_fresh_mult double precision;
  v_piece_km2 double precision;
  v_center_km double precision;
  v_reach_km double precision;
  v_eff_km double precision;
  v_weight double precision;
  v_sum_weighted double precision;
  v_sum_area_km2 double precision;
  v_sum_area_x_km double precision;
  v_max_reach_km double precision;
  v_mean_radius_km double precision;
  v_points integer;
  v_awarded_users integer := 0;
BEGIN
  IF p_user_ids IS NULL OR cardinality(p_user_ids) = 0 THEN
    RETURN jsonb_build_object('awarded_users', 0);
  END IF;

  v_season_id := public.ensure_current_season();

  UPDATE public.daily_zone_awards a
  SET season_id = v_season_id,
      active_area_m2 = 0,
      mean_radius_km = 0,
      max_radius_km = 0,
      points_awarded = 0
  WHERE a.award_date = p_award_date
    AND a.user_id = ANY(p_user_ids)
    AND NOT EXISTS (
      SELECT 1 FROM public.territories t
      WHERE t.user_id = a.user_id
        AND t.area_m2 > 0
        AND NOT extensions.ST_IsEmpty(t.geom)
    );

  FOR v_row IN
    SELECT t.user_id, t.geom, t.area_m2, t.updated_at
    FROM public.territories t
    WHERE t.user_id = ANY(p_user_ids)
      AND t.area_m2 > 0
      AND NOT extensions.ST_IsEmpty(t.geom)
  LOOP
    v_age_days := GREATEST(EXTRACT(EPOCH FROM (now() - v_row.updated_at)) / 86400.0, 0);
    IF v_age_days <= 14.0 THEN
      v_fresh_mult := 1.0;
    ELSIF v_age_days <= 30.0 THEN
      v_fresh_mult := 0.5;
    ELSE
      v_fresh_mult := 0.0;
    END IF;

    SELECT extensions.ST_StartPoint(r.route_line)
    INTO v_hub_pt
    FROM public.rides r
    WHERE r.user_id = v_row.user_id
      AND r.archived_by_owner_at IS NULL
      AND r.route_line IS NOT NULL
    ORDER BY r.started_at ASC
    LIMIT 1;

    IF v_hub_pt IS NULL THEN
      v_hub_pt := extensions.ST_SetSRID(extensions.ST_MakePoint(55.9678, 54.7388), 4326);
    END IF;

    v_sum_weighted := 0;
    v_sum_area_km2 := 0;
    v_sum_area_x_km := 0;
    v_max_reach_km := 0;

    FOR v_piece IN
      SELECT d.geom AS poly
      FROM extensions.ST_Dump(v_row.geom) AS d
    LOOP
      v_piece_km2 := extensions.ST_Area(v_piece.poly::extensions.geography) / 1000000.0;
      IF v_piece_km2 <= 0 THEN
        CONTINUE;
      END IF;

      v_center_km := extensions.ST_Distance(
        v_hub_pt::extensions.geography,
        extensions.ST_PointOnSurface(v_piece.poly)::extensions.geography
      ) / 1000.0;

      SELECT COALESCE(
        MAX(
          extensions.ST_Distance(
            v_hub_pt::extensions.geography,
            dp.geom::extensions.geography
          )
        ) / 1000.0,
        v_center_km
      )
      INTO v_reach_km
      FROM extensions.ST_DumpPoints(
        extensions.ST_SimplifyPreserveTopology(v_piece.poly, 0.0005)
      ) AS dp;

      v_eff_km := 0.5 * v_center_km + 0.5 * v_reach_km;
      IF v_eff_km <= 3.0 THEN
        v_weight := 0.30;
      ELSE
        v_weight := power(v_eff_km / 3.0, 1.35) * 2.5;
      END IF;

      v_sum_weighted := v_sum_weighted + (v_piece_km2 * v_weight);
      v_sum_area_km2 := v_sum_area_km2 + v_piece_km2;
      v_sum_area_x_km := v_sum_area_x_km + (v_piece_km2 * v_eff_km);
      IF v_reach_km > v_max_reach_km THEN
        v_max_reach_km := v_reach_km;
      END IF;
    END LOOP;

    v_mean_radius_km := CASE
      WHEN v_sum_area_km2 > 0 THEN v_sum_area_x_km / v_sum_area_km2
      ELSE 0
    END;

    v_points := CASE
      WHEN v_fresh_mult > 0 AND v_sum_weighted > 0
      THEN GREATEST(1, round(v_sum_weighted * v_fresh_mult)::integer)
      ELSE 0
    END;

    INSERT INTO public.daily_zone_awards (
      season_id, user_id, award_date, active_area_m2,
      mean_radius_km, max_radius_km, points_awarded
    ) VALUES (
      v_season_id, v_row.user_id, p_award_date, v_row.area_m2,
      round(v_mean_radius_km::numeric, 2)::double precision,
      round(v_max_reach_km::numeric, 2)::double precision,
      v_points
    )
    ON CONFLICT (user_id, award_date) DO UPDATE
    SET season_id = EXCLUDED.season_id,
        active_area_m2 = EXCLUDED.active_area_m2,
        mean_radius_km = EXCLUDED.mean_radius_km,
        max_radius_km = EXCLUDED.max_radius_km,
        points_awarded = EXCLUDED.points_awarded;

    v_awarded_users := v_awarded_users + 1;
  END LOOP;

  UPDATE public.profiles p
  SET
    season_points = COALESCE((
      SELECT sum(a.points_awarded)::integer
      FROM public.daily_zone_awards a
      WHERE a.user_id = p.id
        AND a.season_id = v_season_id
    ), 0),
    total_points = COALESCE((
      SELECT sum(a.points_awarded)::integer
      FROM public.daily_zone_awards a
      WHERE a.user_id = p.id
    ), 0),
    max_radius_km = COALESCE((
      SELECT a.max_radius_km
      FROM public.daily_zone_awards a
      WHERE a.user_id = p.id
        AND a.award_date = p_award_date
    ), 0)
  WHERE p.id = ANY(p_user_ids);

  RETURN jsonb_build_object(
    'season_id', v_season_id,
    'award_date', p_award_date,
    'awarded_users', v_awarded_users
  );
END;
$$;

REVOKE ALL ON FUNCTION public.award_daily_territory_points_for_users(uuid[], date) FROM PUBLIC, anon, authenticated;

-- 5. Upgraded ride submission v2 (Zero-Trust loop verification + 22-signal anti-cheat quarantine)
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
  v_new_mid timestamptz;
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

    v_new_mid := p_started_at + make_interval(secs => GREATEST(p_duration_sec, 0) / 2.0);

    SELECT COUNT(DISTINCT r.user_id)::integer
    INTO v_shared_with_count
    FROM public.rides r
    WHERE r.user_id <> v_uid
      AND r.archived_by_owner_at IS NULL
      AND r.moderation_status = 'approved'
      AND r.captured_polygon IS NOT NULL
      AND extensions.ST_Intersects(r.captured_polygon, v_new_poly)
      AND abs(EXTRACT(EPOCH FROM ((r.started_at + make_interval(secs => GREATEST(r.duration_sec, 0) / 2.0)) - v_new_mid))) <= 3600;

    SELECT EXISTS (
      SELECT 1
      FROM public.rides r
      WHERE r.user_id <> v_uid
        AND r.archived_by_owner_at IS NULL
        AND r.moderation_status = 'approved'
        AND r.captured_polygon IS NOT NULL
        AND extensions.ST_Intersects(r.captured_polygon, v_new_poly)
        AND (r.started_at + make_interval(secs => GREATEST(r.duration_sec, 0) / 2.0)) > v_new_mid + interval '60 minutes'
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

-- Keep legacy 17-arg signature delegating cleanly to v2 (zero PGRST203 overload ambiguity)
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
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  SELECT public.submit_ride_and_claim_territory_v2(
    p_title, p_source, p_file_hash, p_started_at, p_duration_sec, p_distance_m,
    p_route_geojson, p_polygon_geojson, NULL, p_storage_path,
    p_avg_speed_kmh, p_max_speed_kmh, p_elevation_gain_m, p_avg_hr, p_max_hr,
    p_avg_power_w, p_avg_cadence, p_telemetry_samples,
    0, '[]'::jsonb, 'approved', false, NULL
  );
$$;

REVOKE ALL ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) TO authenticated;

-- 6. Fast component-scoped points on remove_my_ride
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
  v_old_poly extensions.geometry;
  v_old_status text;
  v_affected_users uuid[] := ARRAY[]::uuid[];
  v_new_dist double precision := 0;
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

  v_old_poly := v_ride.captured_polygon;
  v_old_status := v_ride.moderation_status;

  IF v_old_poly IS NOT NULL AND NOT extensions.ST_IsEmpty(v_old_poly) AND v_old_status = 'approved' THEN
    SELECT COALESCE(array_agg(DISTINCT u), ARRAY[v_uid])
    INTO v_affected_users
    FROM (
      SELECT v_uid AS u
      UNION
      SELECT r.user_id AS u
      FROM public.rides r
      WHERE r.archived_by_owner_at IS NULL
        AND r.moderation_status = 'approved'
        AND r.captured_polygon IS NOT NULL
        AND extensions.ST_Intersects(r.captured_polygon, v_old_poly)
    ) s;
  END IF;

  UPDATE public.rides
  SET archived_by_owner_at = now(),
      captured_polygon = NULL,
      captured_area_m2 = 0,
      stolen_area_m2 = 0
  WHERE id = p_ride_id;

  IF v_old_poly IS NOT NULL AND NOT extensions.ST_IsEmpty(v_old_poly) AND v_old_status = 'approved' THEN
    PERFORM public.recompute_territories_for_component(v_old_poly, ARRAY[v_uid]);
  END IF;

  SELECT COALESCE(sum(distance_m), 0)
  INTO v_new_dist
  FROM public.rides
  WHERE user_id = v_uid
    AND archived_by_owner_at IS NULL;

  SELECT COALESCE(area_m2, 0)
  INTO v_new_area
  FROM public.territories
  WHERE user_id = v_uid;
  v_new_area := COALESCE(v_new_area, 0);

  UPDATE public.profiles
  SET total_distance_m = v_new_dist
  WHERE id = v_uid;

  IF cardinality(v_affected_users) > 0 THEN
    PERFORM public.award_daily_territory_points_for_users(v_affected_users);
  END IF;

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

-- 7. Update read RPCs: QA filtering, moderation_status & get_my_rides anti-cheat fields
CREATE OR REPLACE FUNCTION public.get_my_rides(
  p_limit integer DEFAULT 60
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  SELECT COALESCE(jsonb_agg(item), '[]'::jsonb)
  FROM (
    SELECT jsonb_build_object(
      'id', r.id,
      'user_id', r.user_id,
      'title', r.title,
      'source', r.source,
      'started_at', r.started_at,
      'duration_sec', r.duration_sec,
      'distance_m', r.distance_m,
      'captured_area_m2', r.captured_area_m2,
      'stolen_area_m2', r.stolen_area_m2,
      'moderation_status', r.moderation_status,
      'anti_cheat_score', r.anti_cheat_score,
      'anti_cheat_flags', COALESCE(r.anti_cheat_flags, '[]'::jsonb),
      'avg_speed_kmh', r.avg_speed_kmh,
      'max_speed_kmh', r.max_speed_kmh,
      'elevation_gain_m', r.elevation_gain_m,
      'avg_hr', r.avg_hr,
      'max_hr', r.max_hr,
      'avg_power_w', r.avg_power_w,
      'avg_cadence', r.avg_cadence,
      'telemetry_samples', COALESCE(r.telemetry_samples, '[]'::jsonb),
      'start_finish_gap_m', CASE
        WHEN r.route_line IS NOT NULL THEN round(
          extensions.ST_Distance(
            extensions.ST_StartPoint(r.route_line)::extensions.geography,
            extensions.ST_EndPoint(r.route_line)::extensions.geography
          )::numeric,
          1
        )::double precision
        ELSE 0
      END,
      'route_geojson', CASE
        WHEN r.route_line IS NOT NULL THEN extensions.ST_AsGeoJSON(
          extensions.ST_SimplifyPreserveTopology(r.route_line, 0.00012)
        )::jsonb
        ELSE NULL
      END,
      'polygon_geojson', CASE
        WHEN r.captured_polygon IS NOT NULL AND NOT extensions.ST_IsEmpty(r.captured_polygon)
        THEN extensions.ST_AsGeoJSON(
          extensions.ST_SimplifyPreserveTopology(r.captured_polygon, 0.00012)
        )::jsonb
        ELSE NULL
      END
    ) AS item
    FROM public.rides r
    WHERE auth.uid() IS NOT NULL
      AND r.user_id = auth.uid()
      AND r.archived_by_owner_at IS NULL
    ORDER BY r.started_at DESC
    LIMIT LEAST(GREATEST(p_limit, 1), 150)
  ) sub;
$$;

REVOKE ALL ON FUNCTION public.get_my_rides(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_rides(integer) TO authenticated;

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
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  WITH viewer AS (
    SELECT
      auth.uid() AS uid,
      EXISTS (
        SELECT 1 FROM public.profiles ap
        WHERE auth.uid() IS NOT NULL AND ap.id = auth.uid() AND ap.is_admin = true
      ) AS is_admin
  ),
  bbox AS (
    SELECT
      extensions.ST_MakeEnvelope(min_lng, min_lat, max_lng, max_lat, 4326) AS env,
      CASE
        WHEN GREATEST(ABS(max_lng - min_lng), ABS(max_lat - min_lat)) <= 0.02 THEN 0.0
        ELSE LEAST(GREATEST(ABS(max_lng - min_lng), ABS(max_lat - min_lat)) / 800.0, 0.001)
      END AS tol
  ),
  features AS (
    SELECT
      CASE
        WHEN layer_mode = 'clubs' THEN (
          SELECT COALESCE(jsonb_agg(
            jsonb_build_object(
              'type', 'Feature',
              'geometry', extensions.ST_AsGeoJSON(simplified_geom)::jsonb,
              'properties', jsonb_build_object(
                'club_id', club_id,
                'name', club_name,
                'color_hex', club_color,
                'area_m2', area_m2,
                'members_count', members_count,
                'updated_at', latest_updated_at,
                'age_days', round((EXTRACT(EPOCH FROM (now() - latest_updated_at)) / 86400.0)::numeric, 1)::double precision
              )
            ) ORDER BY area_m2 DESC
          ), '[]'::jsonb)
          FROM (
            SELECT
              club_id,
              club_name,
              club_color,
              members_count,
              latest_updated_at,
              round(extensions.ST_Area(club_geom::extensions.geography))::double precision AS area_m2,
              CASE
                WHEN tol > 0 THEN extensions.ST_SimplifyPreserveTopology(club_geom, tol)
                ELSE club_geom
              END AS simplified_geom
            FROM (
              SELECT
                c.id AS club_id,
                c.name AS club_name,
                c.color_hex AS club_color,
                COUNT(DISTINCT t.user_id) AS members_count,
                MAX(t.updated_at) AS latest_updated_at,
                MAX(bbox.tol) AS tol,
                public.normalize_multipolygon_4326(extensions.ST_Union(t.geom)) AS club_geom
              FROM public.territories t
              JOIN public.profiles p ON p.id = t.user_id
              JOIN public.clubs c ON c.id = p.club_id
              CROSS JOIN bbox
              WHERE t.geom && bbox.env
                AND NOT p.is_qa
                AND NOT extensions.ST_IsEmpty(t.geom)
              GROUP BY c.id, c.name, c.color_hex
            ) raw_clubs
            WHERE club_geom IS NOT NULL AND NOT extensions.ST_IsEmpty(club_geom)
            ORDER BY round(extensions.ST_Area(club_geom::extensions.geography)) DESC
            LIMIT 250
          ) top_clubs
        )
        ELSE (
          SELECT COALESCE(jsonb_agg(
            jsonb_build_object(
              'type', 'Feature',
              'geometry', extensions.ST_AsGeoJSON(simplified_geom)::jsonb,
              'properties', jsonb_build_object(
                'user_id', user_id,
                'username', masked_username,
                'display_name', display_name,
                'is_public_profile', can_view_routes,
                'club_id', club_id,
                'color_hex', color_hex,
                'area_m2', area_m2,
                'updated_at', updated_at,
                'age_days', round((EXTRACT(EPOCH FROM (now() - updated_at)) / 86400.0)::numeric, 1)::double precision
              )
            ) ORDER BY area_m2 DESC
          ), '[]'::jsonb)
          FROM (
            SELECT
              t.user_id,
              CASE
                WHEN p.is_public_profile OR (vw.uid IS NOT NULL AND p.id = vw.uid) OR vw.is_admin THEN p.username
                ELSE NULL
              END AS masked_username,
              COALESCE(p.is_public_profile OR (vw.uid IS NOT NULL AND p.id = vw.uid) OR vw.is_admin, false) AS can_view_routes,
              p.display_name,
              p.club_id,
              p.color_hex,
              t.area_m2,
              t.updated_at,
              CASE
                WHEN bbox.tol > 0 THEN extensions.ST_SimplifyPreserveTopology(t.geom, bbox.tol)
                ELSE t.geom
              END AS simplified_geom
            FROM public.territories t
            JOIN public.profiles p ON p.id = t.user_id
            CROSS JOIN bbox
            CROSS JOIN viewer vw
            WHERE t.geom && bbox.env
              AND (NOT p.is_qa OR (vw.uid IS NOT NULL AND p.id = vw.uid) OR vw.is_admin)
              AND NOT extensions.ST_IsEmpty(t.geom)
            ORDER BY t.area_m2 DESC
            LIMIT 250
          ) top_players
        )
      END AS items
  )
  SELECT jsonb_build_object(
    'type', 'FeatureCollection',
    'features', items
  )
  FROM features;
$$;

REVOKE ALL ON FUNCTION public.get_map_territories(double precision, double precision, double precision, double precision, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_map_territories(double precision, double precision, double precision, double precision, text) TO anon, authenticated;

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
      AND r.moderation_status = 'approved'
      AND r.captured_polygon IS NOT NULL
      AND r.captured_area_m2 > 0
      AND NOT a.is_qa
    ORDER BY e.created_at DESC
    LIMIT LEAST(GREATEST(p_limit, 1), 50)
  ) recent;
$$;

REVOKE ALL ON FUNCTION public.get_recent_battles(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_recent_battles(integer) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_rider_map_showcase(
  p_user_id uuid
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  WITH viewer AS (
    SELECT
      auth.uid() AS uid,
      (
        auth.uid() IS NOT NULL AND (
          auth.uid() = p_user_id
          OR EXISTS (
            SELECT 1 FROM public.profiles ap
            WHERE ap.id = auth.uid() AND ap.is_admin = true
          )
        )
      ) AS priv_access
  ),
  rider AS (
    SELECT
      p.id,
      p.username,
      p.display_name,
      p.color_hex,
      p.is_public_profile,
      p.total_area_m2,
      p.total_distance_m,
      c.name AS club_name,
      t.geom AS active_geom
    FROM public.profiles p
    LEFT JOIN public.clubs c ON c.id = p.club_id
    LEFT JOIN public.territories t ON t.user_id = p.id
    WHERE p.id = p_user_id
  ),
  full_poly AS (
    SELECT
      public.normalize_multipolygon_4326(extensions.ST_Union(r.captured_polygon)) AS geom
    FROM public.rides r
    WHERE r.user_id = p_user_id
      AND r.archived_by_owner_at IS NULL
      AND r.moderation_status = 'approved'
      AND r.captured_polygon IS NOT NULL
      AND r.captured_area_m2 > 0
  ),
  rider_rides AS (
    SELECT COALESCE(jsonb_agg(
      jsonb_build_object(
        'id', r.id,
        'title', r.title,
        'started_at', r.started_at,
        'duration_sec', r.duration_sec,
        'distance_m', r.distance_m,
        'captured_area_m2', r.captured_area_m2,
        'moderation_status', r.moderation_status,
        'start_finish_gap_m', round(
          extensions.ST_Distance(
            extensions.ST_StartPoint(r.route_line)::extensions.geography,
            extensions.ST_EndPoint(r.route_line)::extensions.geography
          )::numeric,
          1
        )::double precision,
        'route_geojson', CASE
          WHEN vw.priv_access THEN extensions.ST_AsGeoJSON(
            extensions.ST_SimplifyPreserveTopology(r.route_line, 0.00005)
          )::jsonb
          ELSE (
            SELECT CASE
              WHEN tr IS NOT NULL THEN extensions.ST_AsGeoJSON(
                extensions.ST_SimplifyPreserveTopology(tr, 0.00005)
              )::jsonb
              ELSE NULL
            END
            FROM public.trim_route_privacy_zone(r.route_line, 200.0) AS tr
          )
        END,
        'polygon_geojson', CASE
          WHEN r.captured_polygon IS NOT NULL AND NOT extensions.ST_IsEmpty(r.captured_polygon)
          THEN extensions.ST_AsGeoJSON(
            extensions.ST_SimplifyPreserveTopology(r.captured_polygon, 0.00005)
          )::jsonb
          ELSE NULL
        END
      ) ORDER BY r.started_at DESC
    ), '[]'::jsonb) AS items
    FROM (
      SELECT r.*
      FROM public.rides r
      CROSS JOIN viewer vw
      CROSS JOIN rider rd
      WHERE r.user_id = p_user_id
        AND r.archived_by_owner_at IS NULL
        AND (
          vw.priv_access
          OR (
            rd.is_public_profile
            AND r.moderation_status = 'approved'
            AND r.captured_polygon IS NOT NULL
            AND r.captured_area_m2 > 0
          )
        )
      ORDER BY r.started_at DESC
      LIMIT 120
    ) r
    CROSS JOIN viewer vw
  )
  SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM rider) THEN NULL
    ELSE (
      SELECT jsonb_build_object(
        'user_id', rd.id,
        'username', CASE WHEN rd.is_public_profile OR vw.priv_access THEN rd.username ELSE '' END,
        'display_name', rd.display_name,
        'color_hex', rd.color_hex,
        'is_public_profile', (rd.is_public_profile OR vw.priv_access),
        'club_name', rd.club_name,
        'active_area_m2', rd.total_area_m2,
        'full_unclipped_area_m2', CASE
          WHEN (rd.is_public_profile OR vw.priv_access)
               AND fp.geom IS NOT NULL AND NOT extensions.ST_IsEmpty(fp.geom)
          THEN extensions.ST_Area(fp.geom::extensions.geography)
          ELSE rd.total_area_m2
        END,
        'total_distance_m', rd.total_distance_m,
        'active_territory_geojson', CASE
          WHEN rd.active_geom IS NOT NULL AND NOT extensions.ST_IsEmpty(rd.active_geom)
          THEN extensions.ST_AsGeoJSON(rd.active_geom)::jsonb
          ELSE NULL
        END,
        'full_territory_geojson', CASE
          WHEN (rd.is_public_profile OR vw.priv_access)
               AND fp.geom IS NOT NULL AND NOT extensions.ST_IsEmpty(fp.geom)
          THEN extensions.ST_AsGeoJSON(fp.geom)::jsonb
          WHEN rd.active_geom IS NOT NULL AND NOT extensions.ST_IsEmpty(rd.active_geom)
          THEN extensions.ST_AsGeoJSON(rd.active_geom)::jsonb
          ELSE NULL
        END,
        'rides', CASE
          WHEN rd.is_public_profile OR vw.priv_access THEN rr.items
          ELSE '[]'::jsonb
        END
      )
      FROM rider rd
      CROSS JOIN viewer vw
      CROSS JOIN full_poly fp
      CROSS JOIN rider_rides rr
    )
  END;
$$;

REVOKE ALL ON FUNCTION public.get_rider_map_showcase(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_rider_map_showcase(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_tournament_leaderboard()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH viewer AS (
    SELECT
      auth.uid() AS uid,
      EXISTS (
        SELECT 1 FROM public.profiles ap
        WHERE auth.uid() IS NOT NULL AND ap.id = auth.uid() AND ap.is_admin = true
      ) AS is_admin
  ),
  active_season AS (
    SELECT
      s.id,
      s.slug,
      s.title,
      s.starts_at,
      s.ends_at,
      GREATEST(0, ceil(EXTRACT(EPOCH FROM (s.ends_at - now())) / 86400.0)::integer) AS days_left
    FROM public.seasons s
    WHERE s.is_active = true
    ORDER BY s.starts_at DESC
    LIMIT 1
  ),
  today_awards AS (
    SELECT
      a.user_id,
      a.points_awarded,
      a.max_radius_km
    FROM public.daily_zone_awards a
    WHERE a.award_date = (now() AT TIME ZONE 'Asia/Yekaterinburg')::date
  ),
  closed_counts AS (
    SELECT
      r.user_id,
      count(*)::integer AS cnt
    FROM public.rides r
    WHERE r.archived_by_owner_at IS NULL
      AND r.moderation_status = 'approved'
      AND r.captured_polygon IS NOT NULL
      AND r.captured_area_m2 > 0
    GROUP BY r.user_id
  ),
  ranked AS (
    SELECT
      DENSE_RANK() OVER (
        ORDER BY p.season_points DESC, p.total_area_m2 DESC, p.total_distance_m DESC
      )::integer AS rank,
      p.id,
      CASE
        WHEN p.is_public_profile OR (vw.uid IS NOT NULL AND p.id = vw.uid) OR vw.is_admin THEN p.username
        ELSE ''
      END AS username,
      COALESCE(p.is_public_profile OR (vw.uid IS NOT NULL AND p.id = vw.uid) OR vw.is_admin, false) AS is_public_profile,
      p.display_name,
      p.color_hex,
      c.name AS club_name,
      p.season_points,
      p.total_points,
      COALESCE(ta.points_awarded, 0) AS daily_points,
      COALESCE(ta.max_radius_km, p.max_radius_km) AS max_radius_km,
      p.total_area_m2,
      p.total_distance_m,
      COALESCE(cc.cnt, 0) AS closed_rides_count
    FROM public.profiles p
    CROSS JOIN viewer vw
    LEFT JOIN public.clubs c ON c.id = p.club_id
    LEFT JOIN today_awards ta ON ta.user_id = p.id
    LEFT JOIN closed_counts cc ON cc.user_id = p.id
    WHERE NOT p.is_qa
      AND (
        p.total_area_m2 > 0
        OR p.season_points > 0
        OR p.total_distance_m > 0
      )
    ORDER BY rank ASC, p.total_area_m2 DESC
    LIMIT 50
  )
  SELECT jsonb_build_object(
    'season', (
      SELECT jsonb_build_object(
        'id', s.id,
        'slug', s.slug,
        'title', s.title,
        'starts_at', s.starts_at,
        'ends_at', s.ends_at,
        'days_left', s.days_left
      )
      FROM active_season s
    ),
    'entries', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'rank', r.rank,
          'id', r.id,
          'username', r.username,
          'is_public_profile', r.is_public_profile,
          'display_name', r.display_name,
          'color_hex', r.color_hex,
          'club_name', r.club_name,
          'season_points', r.season_points,
          'total_points', r.total_points,
          'daily_points', r.daily_points,
          'max_radius_km', r.max_radius_km,
          'total_area_m2', r.total_area_m2,
          'total_distance_m', r.total_distance_m,
          'closed_rides_count', r.closed_rides_count
        )
      )
      FROM ranked r
    ), '[]'::jsonb)
  );
$$;

REVOKE ALL ON FUNCTION public.get_tournament_leaderboard() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_tournament_leaderboard() TO anon, authenticated;

-- 8. Upgraded Admin Console RPCs with manual_review queue & approve_ride action
CREATE OR REPLACE FUNCTION public.admin_get_dashboard()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  PERFORM public.assert_is_admin();

  RETURN jsonb_build_object(
    'stats', jsonb_build_object(
      'total_users', (SELECT count(*)::integer FROM public.profiles),
      'total_rides', (SELECT count(*)::integer FROM public.rides),
      'closed_rides', (
        SELECT count(*)::integer FROM public.rides
        WHERE archived_by_owner_at IS NULL
          AND moderation_status = 'approved'
          AND captured_polygon IS NOT NULL
          AND captured_area_m2 > 0
      ),
      'open_rides', (
        SELECT count(*)::integer FROM public.rides
        WHERE archived_by_owner_at IS NULL
          AND (captured_polygon IS NULL OR captured_area_m2 <= 0)
      ),
      'pending_review_rides', (
        SELECT count(*)::integer FROM public.rides
        WHERE archived_by_owner_at IS NULL
          AND moderation_status = 'manual_review'
      ),
      'archived_rides', (
        SELECT count(*)::integer FROM public.rides
        WHERE archived_by_owner_at IS NOT NULL
      ),
      'active_territories', (
        SELECT count(*)::integer FROM public.territories
        WHERE area_m2 > 0 AND NOT extensions.ST_IsEmpty(geom)
      ),
      'qa_active_rides', (
        SELECT count(*)::integer
        FROM public.rides r
        JOIN public.profiles p ON p.id = r.user_id
        WHERE p.is_qa = true
          AND r.archived_by_owner_at IS NULL
      )
    ),
    'rides', COALESCE((
      SELECT jsonb_agg(item)
      FROM (
        SELECT jsonb_build_object(
          'id', r.id,
          'user_id', r.user_id,
          'username', p.username,
          'display_name', p.display_name,
          'color_hex', p.color_hex,
          'is_qa', p.is_qa,
          'title', r.title,
          'source', r.source,
          'started_at', r.started_at,
          'duration_sec', r.duration_sec,
          'distance_m', r.distance_m,
          'avg_speed_kmh', r.avg_speed_kmh,
          'max_speed_kmh', r.max_speed_kmh,
          'elevation_gain_m', r.elevation_gain_m,
          'captured_area_m2', r.captured_area_m2,
          'stolen_area_m2', r.stolen_area_m2,
          'moderation_status', r.moderation_status,
          'anti_cheat_score', r.anti_cheat_score,
          'anti_cheat_flags', COALESCE(r.anti_cheat_flags, '[]'::jsonb),
          'is_mocked', r.is_mocked,
          'creator_device', r.creator_device,
          'start_finish_gap_m', CASE
            WHEN r.route_line IS NOT NULL THEN round(
              extensions.ST_Distance(
                extensions.ST_StartPoint(r.route_line)::extensions.geography,
                extensions.ST_EndPoint(r.route_line)::extensions.geography
              )::numeric,
              1
            )::double precision
            ELSE 0
          END,
          'is_archived', (r.archived_by_owner_at IS NOT NULL)
        ) AS item
        FROM public.rides r
        JOIN public.profiles p ON p.id = r.user_id
        ORDER BY
          (CASE WHEN r.archived_by_owner_at IS NULL AND r.moderation_status = 'manual_review' THEN 0 ELSE 1 END) ASC,
          r.started_at DESC
        LIMIT 250
      ) sub
    ), '[]'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_get_dashboard() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_get_dashboard() TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_moderate_ride(
  p_ride_id uuid DEFAULT NULL,
  p_action text DEFAULT 'recalculate_all'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_owner_id uuid;
  v_poly extensions.geometry;
  v_new_dist double precision := 0;
  v_affected_users uuid[];
BEGIN
  PERFORM public.assert_is_admin();

  IF p_action = 'approve_ride' AND p_ride_id IS NOT NULL THEN
    UPDATE public.rides
    SET moderation_status = 'approved'
    WHERE id = p_ride_id
      AND archived_by_owner_at IS NULL
    RETURNING user_id, captured_polygon INTO v_owner_id, v_poly;

    IF v_owner_id IS NOT NULL AND v_poly IS NOT NULL AND NOT extensions.ST_IsEmpty(v_poly) THEN
      PERFORM public.recompute_territories_for_component(v_poly, ARRAY[v_owner_id]);
      SELECT COALESCE(array_agg(DISTINCT u), ARRAY[v_owner_id])
      INTO v_affected_users
      FROM (
        SELECT v_owner_id AS u
        UNION
        SELECT t.user_id AS u
        FROM public.territories t
        WHERE extensions.ST_Intersects(t.geom, v_poly)
      ) s;
      PERFORM public.award_daily_territory_points_for_users(v_affected_users);
    END IF;

    RETURN jsonb_build_object('ok', true, 'action', p_action, 'ride_id', p_ride_id);
  ELSIF p_action = 'strip_territory' AND p_ride_id IS NOT NULL THEN
    SELECT user_id, captured_polygon INTO v_owner_id, v_poly
    FROM public.rides
    WHERE id = p_ride_id;

    UPDATE public.rides
    SET captured_polygon = NULL,
        captured_area_m2 = 0,
        stolen_area_m2 = 0,
        moderation_status = 'rejected'
    WHERE id = p_ride_id;

    IF v_owner_id IS NOT NULL AND v_poly IS NOT NULL AND NOT extensions.ST_IsEmpty(v_poly) THEN
      PERFORM public.recompute_territories_for_component(v_poly, ARRAY[v_owner_id]);
      PERFORM public.award_daily_territory_points();
    END IF;
    RETURN jsonb_build_object('ok', true, 'action', p_action, 'ride_id', p_ride_id);
  ELSIF p_action = 'archive' AND p_ride_id IS NOT NULL THEN
    SELECT user_id, captured_polygon INTO v_owner_id, v_poly
    FROM public.rides
    WHERE id = p_ride_id;

    UPDATE public.rides
    SET archived_by_owner_at = now(),
        captured_polygon = NULL,
        captured_area_m2 = 0,
        stolen_area_m2 = 0
    WHERE id = p_ride_id;

    IF v_owner_id IS NOT NULL THEN
      SELECT COALESCE(sum(distance_m), 0)
      INTO v_new_dist
      FROM public.rides
      WHERE user_id = v_owner_id
        AND archived_by_owner_at IS NULL;

      UPDATE public.profiles
      SET total_distance_m = v_new_dist
      WHERE id = v_owner_id;

      IF v_poly IS NOT NULL AND NOT extensions.ST_IsEmpty(v_poly) THEN
        PERFORM public.recompute_territories_for_component(v_poly, ARRAY[v_owner_id]);
        PERFORM public.award_daily_territory_points();
      END IF;
    END IF;
    RETURN jsonb_build_object('ok', true, 'action', p_action, 'ride_id', p_ride_id);
  ELSIF p_action = 'reset_qa_rides' THEN
    UPDATE public.rides r
    SET archived_by_owner_at = now(),
        captured_polygon = NULL,
        captured_area_m2 = 0,
        stolen_area_m2 = 0
    FROM public.profiles p
    WHERE r.user_id = p.id
      AND p.is_qa = true
      AND r.archived_by_owner_at IS NULL;

    UPDATE public.territories t
    SET geom = extensions.ST_GeomFromText('MULTIPOLYGON EMPTY', 4326),
        area_m2 = 0,
        updated_at = now()
    FROM public.profiles p
    WHERE t.user_id = p.id
      AND p.is_qa = true;

    UPDATE public.daily_zone_awards a
    SET active_area_m2 = 0,
        mean_radius_km = 0,
        max_radius_km = 0,
        points_awarded = 0
    FROM public.profiles p
    WHERE a.user_id = p.id
      AND p.is_qa = true;

    UPDATE public.profiles
    SET total_area_m2 = 0,
        total_distance_m = 0,
        season_points = 0,
        total_points = 0,
        max_radius_km = 0
    WHERE is_qa = true;
  ELSIF p_action <> 'recalculate_all' THEN
    RAISE EXCEPTION 'Unsupported admin moderation action: %', p_action;
  END IF;

  PERFORM public.recompute_all_territories();
  PERFORM public.award_daily_territory_points();

  RETURN jsonb_build_object(
    'ok', true,
    'action', p_action,
    'ride_id', p_ride_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.admin_moderate_ride(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_moderate_ride(uuid, text) TO authenticated;

-- 9. Reclaim Lost Blocks RPC ("Отбить территорию"): computes blocks the rider captured in the last 30 days
-- that are currently held by rival riders, compatible with chronological midpoints, 45° stripes & removals.
CREATE OR REPLACE FUNCTION public.get_my_reclaim_targets(
  p_limit integer DEFAULT 15
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_my_claims extensions.geometry;
  v_my_current extensions.geometry;
  v_lost_geom extensions.geometry;
BEGIN
  IF v_uid IS NULL THEN
    RETURN '[]'::jsonb;
  END IF;

  SELECT public.normalize_multipolygon_4326(extensions.ST_Union(r.captured_polygon))
  INTO v_my_claims
  FROM public.rides r
  WHERE r.user_id = v_uid
    AND r.archived_by_owner_at IS NULL
    AND r.moderation_status = 'approved'
    AND r.captured_polygon IS NOT NULL
    AND r.captured_area_m2 > 0
    AND r.started_at >= now() - interval '30 days';

  IF v_my_claims IS NULL OR extensions.ST_IsEmpty(v_my_claims) THEN
    RETURN '[]'::jsonb;
  END IF;

  SELECT t.geom
  INTO v_my_current
  FROM public.territories t
  WHERE t.user_id = v_uid;

  IF v_my_current IS NOT NULL AND NOT extensions.ST_IsEmpty(v_my_current) THEN
    v_lost_geom := public.normalize_multipolygon_4326(
      extensions.ST_Difference(v_my_claims, v_my_current)
    );
  ELSE
    v_lost_geom := v_my_claims;
  END IF;

  IF v_lost_geom IS NULL OR extensions.ST_IsEmpty(v_lost_geom) THEN
    RETURN '[]'::jsonb;
  END IF;

  RETURN COALESCE((
    SELECT jsonb_agg(
      jsonb_build_object(
        'rival_user_id', sub.rival_id,
        'rival_display_name', sub.display_name,
        'rival_username', sub.masked_username,
        'rival_color_hex', sub.color_hex,
        'lost_area_m2', sub.lost_area_m2,
        'center_lat', extensions.ST_Y(sub.center_pt),
        'center_lng', extensions.ST_X(sub.center_pt),
        'polygon_geojson', extensions.ST_AsGeoJSON(
          extensions.ST_SimplifyPreserveTopology(sub.patch_geom, 0.00005)
        )::jsonb
      ) ORDER BY sub.lost_area_m2 DESC
    )
    FROM (
      SELECT
        t.user_id AS rival_id,
        p.display_name,
        CASE WHEN p.is_public_profile THEN p.username ELSE '' END AS masked_username,
        p.color_hex,
        patch.geom AS patch_geom,
        round(extensions.ST_Area(patch.geom::extensions.geography))::double precision AS lost_area_m2,
        extensions.ST_PointOnSurface(patch.geom) AS center_pt
      FROM public.territories t
      JOIN public.profiles p ON p.id = t.user_id
      CROSS JOIN LATERAL (
        SELECT public.normalize_multipolygon_4326(extensions.ST_Intersection(v_lost_geom, t.geom)) AS geom
      ) patch
      WHERE t.user_id <> v_uid
        AND NOT p.is_qa
        AND t.area_m2 > 0
        AND NOT extensions.ST_IsEmpty(t.geom)
        AND extensions.ST_Intersects(v_lost_geom, t.geom)
        AND patch.geom IS NOT NULL
        AND NOT extensions.ST_IsEmpty(patch.geom)
        AND extensions.ST_Area(patch.geom::extensions.geography) >= 1500
      ORDER BY extensions.ST_Area(patch.geom::extensions.geography) DESC
      LIMIT LEAST(GREATEST(p_limit, 1), 30)
    ) sub
  ), '[]'::jsonb);
END;
$$;

REVOKE ALL ON FUNCTION public.get_my_reclaim_targets(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_reclaim_targets(integer) TO authenticated;
