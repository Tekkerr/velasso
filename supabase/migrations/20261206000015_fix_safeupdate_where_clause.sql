-- Fix PostgREST pg-safeupdate error (code 21000: UPDATE requires a WHERE clause)
-- triggered inside award_daily_territory_points() during client ride submission/removal.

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
    ), 0)
  WHERE p.id IS NOT NULL;

  RETURN jsonb_build_object(
    'season_id', v_season_id,
    'award_date', p_award_date,
    'awarded_users', v_awarded_users
  );
END;
$$;

REVOKE ALL ON FUNCTION public.award_daily_territory_points(date) FROM PUBLIC, anon, authenticated;
