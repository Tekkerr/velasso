-- Strict <= 300 m start-finish territory capture rule, seasonal radius-weighted points (pg_cron),
-- owner/admin open-track showcase visibility, and Zero-Trust admin console (@daniillls).

-- 1. Enable pg_cron for automated daily radius-weighted scoring
CREATE EXTENSION IF NOT EXISTS pg_cron;

-- 2. Protect new profile fields via column-level GRANT UPDATE whitelist
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_admin boolean NOT NULL DEFAULT false;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS season_points integer NOT NULL DEFAULT 0;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS total_points integer NOT NULL DEFAULT 0;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS max_radius_km double precision NOT NULL DEFAULT 0;

REVOKE UPDATE ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
GRANT UPDATE (display_name, color_hex, avatar_url, club_id) ON TABLE public.profiles TO authenticated;

UPDATE public.profiles
SET is_admin = true
WHERE username = 'daniillls';

-- 3. Seasonal tournament & daily radius-weighted points tables
CREATE TABLE IF NOT EXISTS public.seasons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text NOT NULL UNIQUE,
  title text NOT NULL,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.seasons ENABLE ROW LEVEL SECURITY;
REVOKE INSERT, UPDATE, DELETE ON TABLE public.seasons FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'seasons' AND policyname = 'seasons_public_read'
  ) THEN
    CREATE POLICY "seasons_public_read"
      ON public.seasons
      FOR SELECT
      TO anon, authenticated
      USING (true);
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.daily_zone_awards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  season_id uuid NOT NULL REFERENCES public.seasons(id),
  user_id uuid NOT NULL REFERENCES public.profiles(id),
  award_date date NOT NULL,
  active_area_m2 double precision NOT NULL DEFAULT 0,
  mean_radius_km double precision NOT NULL DEFAULT 0,
  max_radius_km double precision NOT NULL DEFAULT 0,
  points_awarded integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, award_date)
);

CREATE INDEX IF NOT EXISTS daily_zone_awards_season_user_idx
  ON public.daily_zone_awards (season_id, user_id);
CREATE INDEX IF NOT EXISTS daily_zone_awards_user_date_idx
  ON public.daily_zone_awards (user_id, award_date DESC);

ALTER TABLE public.daily_zone_awards ENABLE ROW LEVEL SECURITY;
REVOKE INSERT, UPDATE, DELETE ON TABLE public.daily_zone_awards FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'daily_zone_awards' AND policyname = 'daily_zone_awards_public_read'
  ) THEN
    CREATE POLICY "daily_zone_awards_public_read"
      ON public.daily_zone_awards
      FOR SELECT
      TO anon, authenticated
      USING (true);
  END IF;
END $$;

-- 4. Strict <= 300 m loop extraction in PostGIS (disables open chord & Paper.io base annex)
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

  IF v_gap_m > 300.0 THEN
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
  WHERE extensions.ST_Area(d.geom::extensions.geography) >= 500
    AND (
      2.0 * extensions.ST_Area(d.geom::extensions.geography)
      / NULLIF(extensions.ST_Perimeter(d.geom::extensions.geography), 0)
    ) >= 12.0;

  IF v_closed IS NULL OR extensions.ST_IsEmpty(v_closed) THEN
    RETURN NULL;
  END IF;

  v_area := extensions.ST_Area(v_closed::extensions.geography);
  IF v_area < 500 OR v_area > 10000000000 THEN
    RETURN NULL;
  END IF;

  RETURN v_closed;
END;
$$;

REVOKE ALL ON FUNCTION public.extract_closed_loop_from_route(extensions.geometry) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.extract_closed_loop_with_base(
  p_route extensions.geometry,
  p_base_geom extensions.geometry DEFAULT NULL
)
RETURNS extensions.geometry
LANGUAGE sql
IMMUTABLE
SET search_path = public, extensions
AS $$
  SELECT public.extract_closed_loop_from_route(p_route);
$$;

REVOKE ALL ON FUNCTION public.extract_closed_loop_with_base(extensions.geometry, extensions.geometry) FROM PUBLIC, anon, authenticated;

-- 5. Keep battle feed restricted to valid closed captures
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
      AND r.captured_polygon IS NOT NULL
      AND r.captured_area_m2 > 0
    ORDER BY e.created_at DESC
    LIMIT LEAST(GREATEST(p_limit, 1), 50)
  ) recent;
$$;

REVOKE ALL ON FUNCTION public.get_recent_battles(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_recent_battles(integer) TO anon, authenticated;

-- 6. Rider showcase: public shows closed captures (<= 300 m); owner & admin also see open tracks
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
      ) AS show_open_rides
  ),
  rider AS (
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
      SELECT r.*
      FROM public.rides r
      CROSS JOIN viewer vw
      WHERE r.user_id = p_user_id
        AND r.archived_by_owner_at IS NULL
        AND (
          vw.show_open_rides
          OR (r.captured_polygon IS NOT NULL AND r.captured_area_m2 > 0)
        )
      ORDER BY r.started_at DESC
      LIMIT 40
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

-- 7. Season management & nightly radius-weighted points engine
CREATE OR REPLACE FUNCTION public.ensure_current_season()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_local_now timestamp := now() AT TIME ZONE 'Asia/Yekaterinburg';
  v_month_start_local timestamp := date_trunc('month', v_local_now);
  v_month_end_local timestamp := v_month_start_local + interval '1 month';
  v_starts_at timestamptz := v_month_start_local AT TIME ZONE 'Asia/Yekaterinburg';
  v_ends_at timestamptz := v_month_end_local AT TIME ZONE 'Asia/Yekaterinburg';
  v_slug text := to_char(v_local_now, 'YYYY-MM');
  v_month_idx integer := EXTRACT(MONTH FROM v_local_now)::integer;
  v_year_str text := to_char(v_local_now, 'YYYY');
  v_month_ru text;
  v_title text;
  v_season_id uuid;
BEGIN
  v_month_ru := CASE v_month_idx
    WHEN 1 THEN 'Январь'
    WHEN 2 THEN 'Февраль'
    WHEN 3 THEN 'Март'
    WHEN 4 THEN 'Апрель'
    WHEN 5 THEN 'Май'
    WHEN 6 THEN 'Июнь'
    WHEN 7 THEN 'Июль'
    WHEN 8 THEN 'Август'
    WHEN 9 THEN 'Сентябрь'
    WHEN 10 THEN 'Октябрь'
    WHEN 11 THEN 'Ноябрь'
    ELSE 'Декабрь'
  END;
  v_title := 'Сезон · ' || v_month_ru || ' ' || v_year_str;

  UPDATE public.seasons
  SET is_active = false
  WHERE slug <> v_slug AND is_active = true;

  INSERT INTO public.seasons (slug, title, starts_at, ends_at, is_active)
  VALUES (v_slug, v_title, v_starts_at, v_ends_at, true)
  ON CONFLICT (slug) DO UPDATE
  SET title = EXCLUDED.title,
      starts_at = EXCLUDED.starts_at,
      ends_at = EXCLUDED.ends_at,
      is_active = true
  RETURNING id INTO v_season_id;

  RETURN v_season_id;
END;
$$;

REVOKE ALL ON FUNCTION public.ensure_current_season() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.award_daily_territory_points(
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
  v_season_id := public.ensure_current_season();

  UPDATE public.daily_zone_awards a
  SET season_id = v_season_id,
      active_area_m2 = 0,
      mean_radius_km = 0,
      max_radius_km = 0,
      points_awarded = 0
  WHERE a.award_date = p_award_date
    AND NOT EXISTS (
      SELECT 1 FROM public.territories t
      WHERE t.user_id = a.user_id
        AND t.area_m2 > 0
        AND NOT extensions.ST_IsEmpty(t.geom)
    );

  FOR v_row IN
    SELECT t.user_id, t.geom, t.area_m2, t.updated_at
    FROM public.territories t
    WHERE t.area_m2 > 0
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
      season_id,
      user_id,
      award_date,
      active_area_m2,
      mean_radius_km,
      max_radius_km,
      points_awarded
    ) VALUES (
      v_season_id,
      v_row.user_id,
      p_award_date,
      v_row.area_m2,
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
    ), 0);

  RETURN jsonb_build_object(
    'season_id', v_season_id,
    'award_date', p_award_date,
    'awarded_users', v_awarded_users
  );
END;
$$;

REVOKE ALL ON FUNCTION public.award_daily_territory_points(date) FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'cron') THEN
    IF NOT EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'velasso-daily-zone-points') THEN
      PERFORM cron.schedule(
        'velasso-daily-zone-points',
        '5 0 * * *',
        $cmd$SELECT public.award_daily_territory_points();$cmd$
      );
    END IF;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.get_tournament_leaderboard()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  WITH active_season AS (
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
      p.username,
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
    LEFT JOIN public.clubs c ON c.id = p.club_id
    LEFT JOIN today_awards ta ON ta.user_id = p.id
    LEFT JOIN closed_counts cc ON cc.user_id = p.id
    WHERE p.total_area_m2 > 0
       OR p.season_points > 0
       OR p.total_distance_m > 0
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

-- 8. Server-side enforcement of <= 300 m closure & automatic point refresh on submit/delete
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
  v_gap_m double precision := 0;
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

  v_route := extensions.ST_SetSRID(extensions.ST_GeomFromGeoJSON(p_route_geojson::text), 4326);
  IF v_route IS NULL OR extensions.ST_GeometryType(v_route) <> 'ST_LineString' THEN
    RAISE EXCEPTION 'p_route_geojson must be a valid LineString';
  END IF;

  v_gap_m := extensions.ST_Distance(
    extensions.ST_StartPoint(v_route)::extensions.geography,
    extensions.ST_EndPoint(v_route)::extensions.geography
  );

  v_is_archive := (p_started_at < now() - interval '14 days');

  IF NOT v_is_archive AND v_gap_m <= 300.0 AND p_polygon_geojson IS NOT NULL THEN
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

  IF v_old_poly IS NOT NULL AND NOT extensions.ST_IsEmpty(v_old_poly) THEN
    PERFORM public.award_daily_territory_points();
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

-- 9. Zero-Trust Admin RPCs
CREATE OR REPLACE FUNCTION public.assert_is_admin()
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_is_admin boolean := false;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Admin authentication required';
  END IF;

  SELECT p.is_admin INTO v_is_admin
  FROM public.profiles p
  WHERE p.id = v_uid;

  IF COALESCE(v_is_admin, false) = false THEN
    RAISE EXCEPTION 'Admin access denied';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.assert_is_admin() FROM PUBLIC, anon, authenticated;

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

-- 10. Backfill: strip captured polygons on existing open rides (> 300 m gap) and recompute map + points
DO $$
BEGIN
  UPDATE public.rides
  SET captured_polygon = NULL,
      captured_area_m2 = 0,
      stolen_area_m2 = 0
  WHERE archived_by_owner_at IS NULL
    AND route_line IS NOT NULL
    AND extensions.ST_Distance(
      extensions.ST_StartPoint(route_line)::extensions.geography,
      extensions.ST_EndPoint(route_line)::extensions.geography
    ) > 300.0;

  PERFORM public.recompute_all_territories();
  PERFORM public.award_daily_territory_points();
END $$;
