-- 100+ player scaling: adaptive topology simplification, viewport limit 250, and deadlock-free territory locks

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
                'members_count', members_count
              )
            ) ORDER BY area_m2 DESC
          ), '[]'::jsonb)
          FROM (
            SELECT
              club_id,
              club_name,
              club_color,
              members_count,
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
                MAX(bbox.tol) AS tol,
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
                'username', username,
                'display_name', display_name,
                'club_id', club_id,
                'color_hex', color_hex,
                'area_m2', area_m2,
                'updated_at', updated_at
              )
            ) ORDER BY area_m2 DESC
          ), '[]'::jsonb)
          FROM (
            SELECT
              t.user_id,
              p.username,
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

  v_route := extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_route_geojson::text), 4326);
  IF v_route IS NULL OR extensions.ST_GeometryType(v_route) <> 'ST_LineString' THEN
    RAISE EXCEPTION 'p_route_geojson must be a valid LineString';
  END IF;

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
    -- Lock overlapping rival territories in canonical user_id order to avoid deadlocks under concurrency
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
) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.submit_ride_and_claim_territory(
  text, text, text, timestamptz, integer, double precision, jsonb, jsonb, text,
  double precision, double precision, double precision, integer, integer, integer, integer, jsonb
) TO authenticated;
