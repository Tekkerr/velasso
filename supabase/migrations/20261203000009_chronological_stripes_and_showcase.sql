-- Chronological territory resolution by ride midpoint, 60-min co-ride diagonal striping,
-- safe chronological recomputation on upload/delete, and rider showcase RPC.

-- 1. Partial GiST index on active captured polygons for fast intersection queries
CREATE INDEX IF NOT EXISTS rides_active_captured_polygon_gist_idx
  ON public.rides USING gist (captured_polygon)
  WHERE archived_by_owner_at IS NULL AND captured_polygon IS NOT NULL;

-- 2. Normalize any geometry into valid SRID-4326 MultiPolygon (or NULL when empty)
CREATE OR REPLACE FUNCTION public.normalize_multipolygon_4326(
  p_geom extensions.geometry
)
RETURNS extensions.geometry
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, extensions
AS $$
DECLARE
  v_res extensions.geometry;
BEGIN
  IF p_geom IS NULL OR extensions.ST_IsEmpty(p_geom) THEN
    RETURN NULL;
  END IF;
  v_res := extensions.ST_SetSRID(
    extensions.ST_Multi(
      extensions.ST_CollectionExtract(extensions.ST_MakeValid(p_geom), 3)
    ),
    4326
  );
  IF v_res IS NULL OR extensions.ST_IsEmpty(v_res) THEN
    RETURN NULL;
  END IF;
  RETURN v_res;
END;
$$;

REVOKE ALL ON FUNCTION public.normalize_multipolygon_4326(extensions.geometry) FROM PUBLIC, anon, authenticated;

-- 3. Partition a shared polygon into 45-degree diagonal stripes for equal co-ride sharing
CREATE OR REPLACE FUNCTION public.stripe_partition_geom(
  p_geom extensions.geometry,
  p_slot_index integer,
  p_slot_count integer
)
RETURNS extensions.geometry
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, extensions
AS $$
DECLARE
  v_clean extensions.geometry;
  v_xmin double precision;
  v_ymin double precision;
  v_xmax double precision;
  v_ymax double precision;
  v_cos_lat double precision;
  v_w double precision;
  v_h double precision;
  v_span double precision;
  v_area double precision;
  v_bands_per_user integer;
  v_total_bands integer;
  v_step double precision;
  v_pad double precision;
  v_d0 double precision;
  v_d1 double precision;
  v_x0 double precision;
  v_y0 double precision;
  v_x1 double precision;
  v_y1 double precision;
  v_x2 double precision;
  v_y2 double precision;
  v_x3 double precision;
  v_y3 double precision;
  v_polys extensions.geometry[] := ARRAY[]::extensions.geometry[];
  v_band extensions.geometry;
  v_bands_union extensions.geometry;
  k integer;
BEGIN
  v_clean := public.normalize_multipolygon_4326(p_geom);
  IF v_clean IS NULL OR p_slot_count <= 1 THEN
    RETURN v_clean;
  END IF;

  v_xmin := extensions.ST_XMin(v_clean);
  v_ymin := extensions.ST_YMin(v_clean);
  v_xmax := extensions.ST_XMax(v_clean);
  v_ymax := extensions.ST_YMax(v_clean);

  v_cos_lat := GREATEST(cos(radians((v_ymin + v_ymax) / 2.0)), 0.1);
  v_w := (v_xmax - v_xmin) * v_cos_lat;
  v_h := v_ymax - v_ymin;
  v_span := v_w + v_h;
  IF v_span <= 0 THEN
    RETURN v_clean;
  END IF;

  v_area := extensions.ST_Area(v_clean::extensions.geography);
  IF v_area < 20000 THEN
    v_bands_per_user := 2;
  ELSIF v_area < 500000 THEN
    v_bands_per_user := 4;
  ELSE
    v_bands_per_user := 6;
  END IF;

  v_total_bands := LEAST(GREATEST(p_slot_count * v_bands_per_user, p_slot_count * 2), 24);
  v_step := v_span / v_total_bands;
  v_pad := GREATEST(v_w, v_h) * 0.25 + 0.001;

  FOR k IN 0 .. (v_total_bands - 1) LOOP
    IF (k % p_slot_count) = p_slot_index THEN
      v_d0 := k * v_step;
      v_d1 := (k + 1) * v_step;

      -- 45-degree diagonal band in local (u, v) plane where u = (lon - xmin) * cos_lat, v = lat - ymin
      v_x0 := v_xmin + (v_d0 + v_pad) / v_cos_lat;
      v_y0 := v_ymin - v_pad;
      v_x1 := v_xmin + (v_d1 + v_pad) / v_cos_lat;
      v_y1 := v_ymin - v_pad;
      v_x2 := v_xmin + (v_d1 - v_h - v_pad) / v_cos_lat;
      v_y2 := v_ymin + v_h + v_pad;
      v_x3 := v_xmin + (v_d0 - v_h - v_pad) / v_cos_lat;
      v_y3 := v_ymin + v_h + v_pad;

      v_band := extensions.ST_SetSRID(
        extensions.ST_MakePolygon(
          extensions.ST_MakeLine(ARRAY[
            extensions.ST_MakePoint(v_x0, v_y0),
            extensions.ST_MakePoint(v_x1, v_y1),
            extensions.ST_MakePoint(v_x2, v_y2),
            extensions.ST_MakePoint(v_x3, v_y3),
            extensions.ST_MakePoint(v_x0, v_y0)
          ])
        ),
        4326
      );
      v_polys := array_append(v_polys, v_band);
    END IF;
  END LOOP;

  IF cardinality(v_polys) = 0 THEN
    RETURN NULL;
  END IF;

  v_bands_union := extensions.ST_SetSRID(extensions.ST_Union(v_polys), 4326);
  RETURN public.normalize_multipolygon_4326(
    extensions.ST_Intersection(v_clean, v_bands_union)
  );
END;
$$;

REVOKE ALL ON FUNCTION public.stripe_partition_geom(extensions.geometry, integer, integer) FROM PUBLIC, anon, authenticated;

-- 4. Apply one chronological batch to the in-memory pool arrays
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
    FOR v_idx IN 1 .. cardinality(p_pool_users) LOOP
      IF p_pool_geoms[v_idx] IS NOT NULL
         AND extensions.ST_Intersects(p_pool_geoms[v_idx], v_batch_union) THEN
        v_diff := public.normalize_multipolygon_4326(
          extensions.ST_Difference(p_pool_geoms[v_idx], v_batch_union)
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

  -- Co-ride Venn decomposition: non-overlapping parts stay whole, overlapping parts become 45-degree stripes
  FOR v_face_row IN
    WITH boundaries AS (
      SELECT extensions.ST_Node(
        extensions.ST_Collect(extensions.ST_Boundary(g))
      ) AS lines
      FROM unnest(v_batch_geoms) AS g
    ),
    faces AS (
      SELECT (extensions.ST_Dump(extensions.ST_Polygonize(lines))).geom AS face
      FROM boundaries
      WHERE lines IS NOT NULL
    )
    SELECT public.normalize_multipolygon_4326(face) AS face
    FROM faces
    WHERE face IS NOT NULL
      AND NOT extensions.ST_IsEmpty(face)
      AND extensions.ST_Area(extensions.ST_SetSRID(face, 4326)::extensions.geography) >= 100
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

-- 5. Chronological replay for an affected spatial component (without DROP/DELETE/TRUNCATE)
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

  -- Expand transitive component across active rides & current territories so partial edges stay consistent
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

  -- Lock affected territory rows in deterministic order to prevent deadlocks
  PERFORM 1
  FROM public.territories
  WHERE user_id = ANY(v_affected_users)
  ORDER BY user_id
  FOR UPDATE;

  -- Initialize in-memory pool arrays
  FOR v_idx IN 1 .. cardinality(v_affected_users) LOOP
    v_pool_users := array_append(v_pool_users, v_affected_users[v_idx]);
    v_pool_geoms := array_append(v_pool_geoms, NULL::extensions.geometry);
    v_pool_latest := array_append(v_pool_latest, NULL::timestamptz);
  END LOOP;

  -- Replay all active rides of the affected component chronologically by ride midpoint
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

  -- Persist cleaned territories and profile totals
  FOR v_idx IN 1 .. cardinality(v_pool_users) LOOP
    v_uid := v_pool_users[v_idx];
    v_geom := v_pool_geoms[v_idx];
    v_latest := COALESCE(v_pool_latest[v_idx], now());
    v_cleaned := NULL;

    IF v_geom IS NOT NULL AND NOT extensions.ST_IsEmpty(v_geom) THEN
      SELECT extensions.ST_SetSRID(extensions.ST_Multi(extensions.ST_Collect(d.geom)), 4326)
      INTO v_cleaned
      FROM extensions.ST_Dump(v_geom) AS d
      WHERE extensions.ST_Area(d.geom::extensions.geography) >= 500;

      IF v_cleaned IS NULL OR extensions.ST_IsEmpty(v_cleaned) THEN
        SELECT extensions.ST_SetSRID(extensions.ST_Multi(extensions.ST_Collect(d.geom)), 4326)
        INTO v_cleaned
        FROM extensions.ST_Dump(v_geom) AS d
        WHERE extensions.ST_Area(d.geom::extensions.geography) >= 100;
      END IF;
    END IF;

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

-- 6. Helper to recompute the entire map chronologically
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
    SELECT user_id AS u FROM public.rides WHERE archived_by_owner_at IS NULL AND captured_polygon IS NOT NULL
    UNION
    SELECT user_id AS u FROM public.territories WHERE NOT extensions.ST_IsEmpty(geom)
  ) s;

  IF cardinality(v_all_users) = 0 THEN
    RETURN;
  END IF;

  SELECT public.normalize_multipolygon_4326(extensions.ST_Union(captured_polygon))
  INTO v_all_geom
  FROM public.rides
  WHERE archived_by_owner_at IS NULL AND captured_polygon IS NOT NULL;

  PERFORM public.recompute_territories_for_component(v_all_geom, v_all_users);
END;
$$;

REVOKE ALL ON FUNCTION public.recompute_all_territories() FROM PUBLIC, anon, authenticated;

-- 7. Update submit_ride_and_claim_territory with chronological replay & co-ride sharing metadata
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

  v_is_archive := (p_started_at < now() - interval '14 days');

  IF NOT v_is_archive AND p_polygon_geojson IS NOT NULL THEN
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

    IF v_daily_count >= 5 THEN
      RAISE EXCEPTION 'Daily ride upload limit reached (max 5 rides per 24 hours)';
    END IF;

    v_route := extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_route_geojson::text), 4326);
    IF v_route IS NULL OR extensions.ST_GeometryType(v_route) <> 'ST_LineString' THEN
      RAISE EXCEPTION 'p_route_geojson must be a valid LineString';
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

-- 8. Update remove_my_ride to recompute affected component chronologically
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

  UPDATE public.rides
  SET archived_by_owner_at = now(),
      captured_polygon = NULL,
      captured_area_m2 = 0,
      stolen_area_m2 = 0
  WHERE id = p_ride_id;

  IF v_old_poly IS NOT NULL AND NOT extensions.ST_IsEmpty(v_old_poly) THEN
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

-- 9. Rider Showcase RPC: full unclipped territory + simplified ride lines without exposing raw private fields
CREATE OR REPLACE FUNCTION public.get_rider_map_showcase(
  p_user_id uuid
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  WITH rider AS (
    SELECT
      p.id,
      p.username,
      p.display_name,
      p.color_hex,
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
        'route_geojson', extensions.ST_AsGeoJSON(
          extensions.ST_SimplifyPreserveTopology(r.route_line, 0.00005)
        )::jsonb,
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
      SELECT *
      FROM public.rides
      WHERE user_id = p_user_id
        AND archived_by_owner_at IS NULL
      ORDER BY started_at DESC
      LIMIT 30
    ) r
  )
  SELECT CASE
    WHEN NOT EXISTS (SELECT 1 FROM rider) THEN NULL
    ELSE (
      SELECT jsonb_build_object(
        'user_id', rd.id,
        'username', rd.username,
        'display_name', rd.display_name,
        'color_hex', rd.color_hex,
        'club_name', rd.club_name,
        'active_area_m2', rd.total_area_m2,
        'full_unclipped_area_m2', CASE
          WHEN fp.geom IS NOT NULL AND NOT extensions.ST_IsEmpty(fp.geom)
          THEN extensions.ST_Area(fp.geom::extensions.geography)
          ELSE 0
        END,
        'total_distance_m', rd.total_distance_m,
        'active_territory_geojson', CASE
          WHEN rd.active_geom IS NOT NULL AND NOT extensions.ST_IsEmpty(rd.active_geom)
          THEN extensions.ST_AsGeoJSON(rd.active_geom)::jsonb
          ELSE NULL
        END,
        'full_territory_geojson', CASE
          WHEN fp.geom IS NOT NULL AND NOT extensions.ST_IsEmpty(fp.geom)
          THEN extensions.ST_AsGeoJSON(fp.geom)::jsonb
          ELSE NULL
        END,
        'rides', rr.items
      )
      FROM rider rd
      CROSS JOIN full_poly fp
      CROSS JOIN rider_rides rr
    )
  END;
$$;

REVOKE ALL ON FUNCTION public.get_rider_map_showcase(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_rider_map_showcase(uuid) TO anon, authenticated;

-- 10. Backfill existing territories chronologically (including 50/50 co-ride striping)
SELECT public.recompute_all_territories();
