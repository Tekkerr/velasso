-- Remove restrictive 50 km2 cycling loop cap (raise to 10,000 km2 anti-GPS-glitch ceiling)
-- and allow upgrading previously saved rides with 0 captured area when re-uploaded.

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
    IF v_existing.captured_area_m2 = 0 AND v_new_poly IS NOT NULL AND NOT v_is_archive THEN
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

    IF v_is_upgrade THEN
      UPDATE public.rides
      SET captured_polygon = v_new_poly,
          captured_area_m2 = v_captured_area,
          stolen_area_m2 = v_total_stolen
      WHERE id = v_ride_id;
    ELSE
      UPDATE public.rides SET stolen_area_m2 = v_total_stolen WHERE id = v_ride_id;
    END IF;
  ELSE
    SELECT COALESCE(area_m2, 0) INTO v_own_area FROM public.territories WHERE user_id = v_uid;
  END IF;

  UPDATE public.profiles
  SET
    total_area_m2 = COALESCE(v_own_area, total_area_m2),
    total_distance_m = CASE WHEN v_is_upgrade THEN total_distance_m ELSE total_distance_m + p_distance_m END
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
