-- Fix SQL three-valued NULL boolean when auth.uid() is NULL on anonymous map/leaderboard/club queries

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
        WHERE auth.uid() IS NOT NULL AND ap.id = auth.uid() AND ap.is_admin = true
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
              WHEN m.is_public_profile OR (vw.uid IS NOT NULL AND m.id = vw.uid) OR vw.is_admin THEN m.username
              ELSE ''
            END,
            'is_public_profile', COALESCE(m.is_public_profile OR (vw.uid IS NOT NULL AND m.id = vw.uid) OR vw.is_admin, false),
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
