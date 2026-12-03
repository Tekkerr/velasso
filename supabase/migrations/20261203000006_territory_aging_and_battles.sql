-- Territory aging metadata (age_days for gradual graying out) and recent battles feed RPC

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
                'updated_at', updated_at,
                'age_days', round((EXTRACT(EPOCH FROM (now() - updated_at)) / 86400.0)::numeric, 1)::double precision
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

CREATE OR REPLACE FUNCTION public.get_recent_battles(
  p_limit integer DEFAULT 15
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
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
    ORDER BY e.created_at DESC
    LIMIT LEAST(GREATEST(p_limit, 1), 50)
  ) recent;
$$;
