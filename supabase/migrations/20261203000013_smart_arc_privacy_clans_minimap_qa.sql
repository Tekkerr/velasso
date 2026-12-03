-- Smart Arc closure (<= 300 m OR <= 25% of distance), metric sliver cleanup along bridges,
-- owner get_my_rides with simplified LineString/MultiPolygon preview, Clubs overview RPC,
-- Strava-style profile privacy (default closed + 200 m route trim), and QA account isolation.

-- 1. Profile privacy (closed by default) and QA account isolation flags
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_public_profile boolean NOT NULL DEFAULT false;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_qa boolean NOT NULL DEFAULT false;

REVOKE UPDATE ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
GRANT UPDATE (display_name, color_hex, avatar_url, club_id, is_public_profile) ON TABLE public.profiles TO authenticated;

ALTER POLICY "profiles_public_read" ON public.profiles
  USING ((SELECT auth.uid()) = id OR is_public_profile = true);

-- 2. Metric sliver & thin-strip cleanup along bridges and road intersections
CREATE OR REPLACE FUNCTION public.clean_territory_slivers(
  p_geom extensions.geometry
)
RETURNS extensions.geometry
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, extensions
AS $$
DECLARE
  v_norm extensions.geometry;
  v_opened extensions.geometry;
  v_cleaned extensions.geometry;
BEGIN
  v_norm := public.normalize_multipolygon_4326(p_geom);
  IF v_norm IS NULL THEN
    RETURN NULL;
  END IF;

  -- Metric morphological opening (18 m) strips narrow curb crusts left by parallel bridge GPS traces
  v_opened := public.normalize_multipolygon_4326(
    extensions.ST_Transform(
      extensions.ST_Buffer(
        extensions.ST_Buffer(
          extensions.ST_Transform(v_norm, 3857),
          -18.0
        ),
        18.0
      ),
      4326
    )
  );

  IF v_opened IS NOT NULL THEN
    SELECT public.normalize_multipolygon_4326(extensions.ST_Collect(d.geom))
    INTO v_cleaned
    FROM extensions.ST_Dump(v_opened) AS d
    WHERE extensions.ST_Area(d.geom::extensions.geography) >= 2500
      AND (
        2.0 * extensions.ST_Area(d.geom::extensions.geography)
        / NULLIF(extensions.ST_Perimeter(d.geom::extensions.geography), 0)
      ) >= 18.0;

    IF v_cleaned IS NOT NULL AND NOT extensions.ST_IsEmpty(v_cleaned) THEN
      RETURN v_cleaned;
    END IF;
  END IF;

  -- Fallback preserves valid narrow co-ride diagonal stripes >= 500 m2
  SELECT public.normalize_multipolygon_4326(extensions.ST_Collect(d.geom))
  INTO v_cleaned
  FROM extensions.ST_Dump(v_norm) AS d
  WHERE extensions.ST_Area(d.geom::extensions.geography) >= 500;

  RETURN v_cleaned;
END;
$$;

REVOKE ALL ON FUNCTION public.clean_territory_slivers(extensions.geometry) FROM PUBLIC, anon, authenticated;

-- 3. Apply batch with ~22 m road-width tolerance on cuts so opposite-lane bridge passes carve cleanly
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

  -- Co-ride Venn decomposition: extract pure linework before ST_Node/ST_Polygonize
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

-- 4. Persist sliver-cleaned polygons inside recompute_territories_for_component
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

-- 5. Smart Arc loop extraction in PostGIS (gap <= 300 m OR dist >= 1000 m AND gap <= 25% of dist)
CREATE OR REPLACE FUNCTION public.extract_closed_loop_from_route(
  p_route extensions.geometry
)
RETURNS extensions.geometry
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, extensions
AS $$
DECLARE
  v_gap_m double precision;
  v_dist_m double precision;
  v_is_smart_arc boolean := false;
  v_closed extensions.geometry;
  v_area double precision := 0;
BEGIN
  IF p_route IS NULL OR extensions.ST_IsEmpty(p_route) THEN
    RETURN NULL;
  END IF;

  v_gap_m := extensions.ST_Distance(
    extensions.ST_StartPoint(p_route)::extensions.geography,
    extensions.ST_EndPoint(p_route)::extensions.geography
  );
  v_dist_m := extensions.ST_Length(p_route::extensions.geography);

  v_is_smart_arc := (v_gap_m <= 300.0)
    OR (v_dist_m >= 1000.0 AND v_gap_m <= v_dist_m * 0.25);

  IF NOT v_is_smart_arc THEN
    RETURN NULL;
  END IF;

  SELECT public.normalize_multipolygon_4326(extensions.ST_Union(d.geom))
  INTO v_closed
  FROM (
    SELECT extensions.ST_SetSRID(t.geom, 4326) AS geom
    FROM extensions.ST_Dump(
      extensions.ST_Polygonize(ARRAY[
        extensions.ST_Node(
          extensions.ST_AddPoint(p_route, extensions.ST_StartPoint(p_route))
        )
      ])
    ) AS t
  ) AS d
  WHERE extensions.ST_Area(d.geom::extensions.geography) >= 1500
    AND (
      2.0 * extensions.ST_Area(d.geom::extensions.geography)
      / NULLIF(extensions.ST_Perimeter(d.geom::extensions.geography), 0)
    ) >= 16.0;

  IF v_closed IS NULL OR extensions.ST_IsEmpty(v_closed) THEN
    RETURN NULL;
  END IF;

  v_area := extensions.ST_Area(v_closed::extensions.geography);
  IF v_area < 1500 OR v_area > 10000000000 THEN
    RETURN NULL;
  END IF;

  RETURN v_closed;
END;
$$;

REVOKE ALL ON FUNCTION public.extract_closed_loop_from_route(extensions.geometry) FROM PUBLIC, anon, authenticated;

-- 6. Privacy helper: trim 200 m from route start and end for rival viewers
CREATE OR REPLACE FUNCTION public.trim_route_privacy_zone(
  p_route extensions.geometry,
  p_trim_m double precision DEFAULT 200.0
)
RETURNS extensions.geometry
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, extensions
AS $$
DECLARE
  v_len_m double precision;
  v_frac double precision;
BEGIN
  IF p_route IS NULL OR extensions.ST_IsEmpty(p_route) THEN
    RETURN NULL;
  END IF;

  v_len_m := extensions.ST_Length(p_route::extensions.geography);
  IF v_len_m <= p_trim_m * 3.0 THEN
    RETURN NULL;
  END IF;

  v_frac := LEAST(p_trim_m / v_len_m, 0.45);
  RETURN extensions.ST_LineSubstring(p_route, v_frac, 1.0 - v_frac);
END;
$$;

REVOKE ALL ON FUNCTION public.trim_route_privacy_zone(extensions.geometry, double precision) FROM PUBLIC, anon, authenticated;

-- 7. Map territories RPC with SECURITY DEFINER and masked @username on closed profiles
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
        WHERE ap.id = auth.uid() AND ap.is_admin = true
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
                WHEN p.is_public_profile OR p.id = vw.uid OR vw.is_admin THEN p.username
                ELSE NULL
              END AS masked_username,
              (p.is_public_profile OR p.id = vw.uid OR vw.is_admin) AS can_view_routes,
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

-- 8. Owner-only rides list RPC with simplified preview polylines & polygons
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

-- 9. Privacy-aware Rider Showcase RPC (masks closed profiles; trims 200 m on public profiles)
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

-- 10. Tournament leaderboard excluding is_qa bots and masking closed usernames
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
        WHERE ap.id = auth.uid() AND ap.is_admin = true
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
        WHEN p.is_public_profile OR p.id = vw.uid OR vw.is_admin THEN p.username
        ELSE ''
      END AS username,
      (p.is_public_profile OR p.id = vw.uid OR vw.is_admin) AS is_public_profile,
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

-- 11. Clubs (clans) overview & roster RPC for Map sidebar
CREATE OR REPLACE FUNCTION public.get_clubs_leaderboard_and_members()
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
        WHERE ap.id = auth.uid() AND ap.is_admin = true
      ) AS is_admin
  ),
  club_geoms AS (
    SELECT
      c.id AS club_id,
      c.name,
      c.slug,
      c.color_hex,
      COUNT(DISTINCT p.id) FILTER (WHERE NOT p.is_qa)::integer AS members_count,
      COUNT(DISTINCT t.user_id) FILTER (
        WHERE NOT p.is_qa AND NOT extensions.ST_IsEmpty(t.geom) AND t.area_m2 > 0
      )::integer AS active_riders_count,
      COALESCE(SUM(p.season_points) FILTER (WHERE NOT p.is_qa), 0)::integer AS season_points,
      COALESCE(SUM(p.total_distance_m) FILTER (WHERE NOT p.is_qa), 0)::double precision AS total_distance_m,
      public.normalize_multipolygon_4326(
        extensions.ST_Union(t.geom) FILTER (WHERE NOT p.is_qa AND NOT extensions.ST_IsEmpty(t.geom))
      ) AS union_geom
    FROM public.clubs c
    LEFT JOIN public.profiles p ON p.club_id = c.id
    LEFT JOIN public.territories t ON t.user_id = p.id
    GROUP BY c.id, c.name, c.slug, c.color_hex
  ),
  club_rows AS (
    SELECT
      cg.*,
      CASE
        WHEN cg.union_geom IS NOT NULL AND NOT extensions.ST_IsEmpty(cg.union_geom)
        THEN round(extensions.ST_Area(cg.union_geom::extensions.geography))::double precision
        ELSE 0
      END AS club_area_m2,
      CASE
        WHEN cg.union_geom IS NOT NULL AND NOT extensions.ST_IsEmpty(cg.union_geom)
        THEN jsonb_build_array(
          extensions.ST_XMin(cg.union_geom),
          extensions.ST_YMin(cg.union_geom),
          extensions.ST_XMax(cg.union_geom),
          extensions.ST_YMax(cg.union_geom)
        )
        ELSE NULL
      END AS bbox,
      COALESCE((
        SELECT jsonb_agg(
          jsonb_build_object(
            'id', m.id,
            'display_name', m.display_name,
            'username', CASE
              WHEN m.is_public_profile OR m.id = vw.uid OR vw.is_admin THEN m.username
              ELSE ''
            END,
            'is_public_profile', (m.is_public_profile OR m.id = vw.uid OR vw.is_admin),
            'color_hex', m.color_hex,
            'total_area_m2', m.total_area_m2,
            'season_points', m.season_points
          ) ORDER BY m.total_area_m2 DESC, m.season_points DESC
        )
        FROM public.profiles m
        CROSS JOIN viewer vw
        WHERE m.club_id = cg.club_id
          AND NOT m.is_qa
      ), '[]'::jsonb) AS members
    FROM club_geoms cg
    WHERE cg.members_count > 0
    ORDER BY club_area_m2 DESC, cg.season_points DESC
    LIMIT 100
  )
  SELECT COALESCE(jsonb_agg(
    jsonb_build_object(
      'id', cr.club_id,
      'name', cr.name,
      'slug', cr.slug,
      'color_hex', cr.color_hex,
      'members_count', cr.members_count,
      'active_riders_count', cr.active_riders_count,
      'club_area_m2', cr.club_area_m2,
      'season_points', cr.season_points,
      'total_distance_m', cr.total_distance_m,
      'bbox', cr.bbox,
      'members', cr.members
    )
  ), '[]'::jsonb)
  FROM club_rows cr;
$$;

REVOKE ALL ON FUNCTION public.get_clubs_leaderboard_and_members() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_clubs_leaderboard_and_members() TO anon, authenticated;

-- 12. Update submit_ride_and_claim_territory with Smart Arc + QA daily quota bypass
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
  v_is_qa boolean := false;
  v_daily_limit integer := 5;
  v_daily_count integer := 0;
  v_is_archive boolean := false;
  v_route extensions.geometry(LineString, 4326);
  v_gap_m double precision := 0;
  v_route_len_m double precision := 0;
  v_is_smart_arc boolean := false;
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

  v_gap_m := extensions.ST_Distance(
    extensions.ST_StartPoint(v_route)::extensions.geography,
    extensions.ST_EndPoint(v_route)::extensions.geography
  );
  v_route_len_m := GREATEST(COALESCE(p_distance_m, 0), extensions.ST_Length(v_route::extensions.geography));
  v_is_smart_arc := (v_gap_m <= 300.0)
    OR (v_route_len_m >= 1000.0 AND v_gap_m <= v_route_len_m * 0.25);

  v_is_archive := (p_started_at < now() - interval '14 days');

  IF NOT v_is_archive AND v_is_smart_arc AND p_polygon_geojson IS NOT NULL THEN
    v_new_poly := public.normalize_multipolygon_4326(
      extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_polygon_geojson::text), 4326)
    );

    IF v_new_poly IS NOT NULL THEN
      v_captured_area := extensions.ST_Area(v_new_poly::extensions.geography);
      IF v_captured_area > 10000000000 THEN
        RAISE EXCEPTION 'Captured loop exceeds 10000 km2 technical GPS limit';
      END IF;
      IF v_captured_area < 500 THEN
        v_new_poly := NULL;
        v_captured_area := 0;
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

  IF v_new_poly IS NOT NULL THEN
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
      captured_area_m2, stolen_area_m2
    ) VALUES (
      v_uid, p_title, p_source, p_file_hash, p_storage_path, p_started_at,
      p_duration_sec, p_distance_m, p_avg_speed_kmh, p_max_speed_kmh,
      p_elevation_gain_m, p_avg_hr, p_max_hr, p_avg_power_w, p_avg_cadence,
      p_telemetry_samples, v_route, v_new_poly,
      v_captured_area, 0
    )
    RETURNING id INTO v_ride_id;
  ELSE
    UPDATE public.rides
    SET archived_by_owner_at = NULL,
        captured_polygon = v_new_poly,
        captured_area_m2 = v_captured_area,
        stolen_area_m2 = 0
    WHERE id = v_ride_id;
  END IF;

  IF v_new_poly IS NOT NULL THEN
    PERFORM public.recompute_territories_for_component(v_new_poly, ARRAY[v_uid]);

    FOR v_rival IN
      SELECT
        t.user_id,
        COALESCE((v_prev_areas ->> t.user_id::text)::double precision, 0) AS prev_area,
        t.area_m2 AS curr_area
      FROM public.territories t
      WHERE t.user_id <> v_uid
        AND v_prev_areas ? t.user_id::text
    LOOP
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
      AND r.captured_polygon IS NOT NULL
      AND extensions.ST_Intersects(r.captured_polygon, v_new_poly)
      AND abs(EXTRACT(EPOCH FROM ((r.started_at + make_interval(secs => GREATEST(r.duration_sec, 0) / 2.0)) - v_new_mid))) <= 3600;

    SELECT EXISTS (
      SELECT 1
      FROM public.rides r
      WHERE r.user_id <> v_uid
        AND r.archived_by_owner_at IS NULL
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

  IF v_new_poly IS NOT NULL THEN
    PERFORM public.award_daily_territory_points();
  END IF;

  RETURN jsonb_build_object(
    'status', 'claimed',
    'ride_id', v_ride_id,
    'captured_area_m2', v_captured_area,
    'effective_gain_m2', v_own_gain,
    'stolen_area_m2', v_total_stolen,
    'shared_with_count', v_shared_with_count,
    'blocked_by_newer', v_blocked_by_newer,
    'total_area_m2', v_own_area,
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

-- 13. Update Admin RPCs to expose QA stats & reset_qa_rides action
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
          AND captured_polygon IS NOT NULL
          AND captured_area_m2 > 0
      ),
      'open_rides', (
        SELECT count(*)::integer FROM public.rides
        WHERE archived_by_owner_at IS NULL
          AND (captured_polygon IS NULL OR captured_area_m2 <= 0)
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
          'captured_area_m2', r.captured_area_m2,
          'stolen_area_m2', r.stolen_area_m2,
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
        ORDER BY r.started_at DESC
        LIMIT 200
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
  v_new_dist double precision := 0;
BEGIN
  PERFORM public.assert_is_admin();

  IF p_action = 'strip_territory' AND p_ride_id IS NOT NULL THEN
    UPDATE public.rides
    SET captured_polygon = NULL,
        captured_area_m2 = 0,
        stolen_area_m2 = 0
    WHERE id = p_ride_id;
  ELSIF p_action = 'archive' AND p_ride_id IS NOT NULL THEN
    UPDATE public.rides
    SET archived_by_owner_at = now(),
        captured_polygon = NULL,
        captured_area_m2 = 0,
        stolen_area_m2 = 0
    WHERE id = p_ride_id
    RETURNING user_id INTO v_owner_id;

    IF v_owner_id IS NOT NULL THEN
      SELECT COALESCE(sum(distance_m), 0)
      INTO v_new_dist
      FROM public.rides
      WHERE user_id = v_owner_id
        AND archived_by_owner_at IS NULL;

      UPDATE public.profiles
      SET total_distance_m = v_new_dist
      WHERE id = v_owner_id;
    END IF;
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

-- 14. Backfill recent active rides under Smart Arc rule and recompute cleaned territories & points
DO $$
DECLARE
  v_row record;
  v_poly extensions.geometry;
  v_area double precision;
BEGIN
  FOR v_row IN
    SELECT id, route_line, distance_m
    FROM public.rides
    WHERE archived_by_owner_at IS NULL
      AND started_at >= now() - interval '14 days'
      AND route_line IS NOT NULL
  LOOP
    v_poly := public.extract_closed_loop_from_route(v_row.route_line);
    IF v_poly IS NOT NULL THEN
      v_area := extensions.ST_Area(v_poly::extensions.geography);
      UPDATE public.rides
      SET captured_polygon = v_poly,
          captured_area_m2 = v_area
      WHERE id = v_row.id
        AND (captured_polygon IS NULL OR captured_area_m2 <= 0);
    ELSE
      UPDATE public.rides
      SET captured_polygon = NULL,
          captured_area_m2 = 0,
          stolen_area_m2 = 0
      WHERE id = v_row.id
        AND (captured_polygon IS NOT NULL OR captured_area_m2 > 0);
    END IF;
  END LOOP;

  PERFORM public.recompute_all_territories();
  PERFORM public.award_daily_territory_points();
END $$;
