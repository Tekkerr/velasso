-- Fix ST_Node input in apply_chronological_batch_to_pool to extract pure linework (type 2),
-- extract closed loop polygon from any existing route_line (closing finish->start when open),
-- and backfill recent active rides so open loops like the 62.41 km ride become captured territories.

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
  v_lasso extensions.geometry;
  v_lasso_area double precision := 0;
  v_chord extensions.geometry;
  v_chord_area double precision := 0;
  v_selected extensions.geometry;
  v_selected_area double precision := 0;
BEGIN
  IF p_route IS NULL OR extensions.ST_IsEmpty(p_route) THEN
    RETURN NULL;
  END IF;

  v_gap_m := extensions.ST_Distance(
    extensions.ST_StartPoint(p_route)::extensions.geography,
    extensions.ST_EndPoint(p_route)::extensions.geography
  );

  SELECT public.normalize_multipolygon_4326(extensions.ST_Union(d.geom))
  INTO v_lasso
  FROM (
    SELECT extensions.ST_SetSRID(t.geom, 4326) AS geom
    FROM extensions.ST_Dump(
      extensions.ST_Polygonize(ARRAY[extensions.ST_Node(p_route)])
    ) AS t
  ) AS d
  WHERE extensions.ST_Area(d.geom::extensions.geography) >= 500
    AND (
      2.0 * extensions.ST_Area(d.geom::extensions.geography)
      / NULLIF(extensions.ST_Perimeter(d.geom::extensions.geography), 0)
    ) >= 12.0;

  IF v_lasso IS NOT NULL AND NOT extensions.ST_IsEmpty(v_lasso) THEN
    v_lasso_area := extensions.ST_Area(v_lasso::extensions.geography);
  END IF;

  SELECT public.normalize_multipolygon_4326(extensions.ST_Union(d.geom))
  INTO v_chord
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

  IF v_chord IS NOT NULL AND NOT extensions.ST_IsEmpty(v_chord) THEN
    v_chord_area := extensions.ST_Area(v_chord::extensions.geography);
  END IF;

  IF v_chord IS NOT NULL AND (
    v_gap_m <= 250.0
    OR v_lasso IS NULL
    OR v_chord_area > v_lasso_area * 3.0
  ) THEN
    v_selected := v_chord;
    v_selected_area := v_chord_area;
  ELSIF v_lasso IS NOT NULL THEN
    v_selected := v_lasso;
    v_selected_area := v_lasso_area;
  END IF;

  IF v_selected IS NULL OR extensions.ST_IsEmpty(v_selected) THEN
    RETURN NULL;
  END IF;
  IF v_selected_area < 500 OR v_selected_area > 10000000000 THEN
    RETURN NULL;
  END IF;

  RETURN v_selected;
END;
$$;

REVOKE ALL ON FUNCTION public.extract_closed_loop_from_route(extensions.geometry) FROM PUBLIC, anon, authenticated;

DO $$
DECLARE
  v_row record;
  v_poly extensions.geometry;
  v_area double precision;
  v_updated integer := 0;
BEGIN
  FOR v_row IN
    SELECT id, captured_area_m2, route_line
    FROM public.rides
    WHERE archived_by_owner_at IS NULL
      AND started_at >= now() - interval '14 days'
      AND route_line IS NOT NULL
  LOOP
    v_poly := public.extract_closed_loop_from_route(v_row.route_line);
    IF v_poly IS NOT NULL THEN
      v_area := extensions.ST_Area(v_poly::extensions.geography);
      IF v_area > COALESCE(v_row.captured_area_m2, 0) + 100 THEN
        UPDATE public.rides
        SET captured_polygon = v_poly,
            captured_area_m2 = v_area
        WHERE id = v_row.id;
        v_updated := v_updated + 1;
      END IF;
    END IF;
  END LOOP;

  IF v_updated > 0 THEN
    PERFORM public.recompute_all_territories();
  END IF;
END;
$$;
