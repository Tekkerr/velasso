-- Paper.io base-annex helper in PostGIS: allows closing an open route against
-- a rider's existing base territory when start and finish touch or are within 250 m of it.

CREATE OR REPLACE FUNCTION public.extract_closed_loop_with_base(
  p_route extensions.geometry,
  p_base_geom extensions.geometry DEFAULT NULL
)
RETURNS extensions.geometry
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, extensions
AS $$
DECLARE
  v_solo extensions.geometry;
  v_solo_area double precision := 0;
  v_base extensions.geometry;
  v_bridged extensions.geometry;
  v_start_pt extensions.geometry;
  v_end_pt extensions.geometry;
  v_start_bridge extensions.geometry;
  v_end_bridge extensions.geometry;
  v_lines extensions.geometry;
  v_annex extensions.geometry;
  v_annex_area double precision := 0;
BEGIN
  IF p_route IS NULL OR extensions.ST_IsEmpty(p_route) THEN
    RETURN NULL;
  END IF;

  v_solo := public.extract_closed_loop_from_route(p_route);
  IF v_solo IS NOT NULL AND NOT extensions.ST_IsEmpty(v_solo) THEN
    v_solo_area := extensions.ST_Area(v_solo::extensions.geography);
  END IF;

  v_base := public.normalize_multipolygon_4326(p_base_geom);
  IF v_base IS NULL THEN
    RETURN v_solo;
  END IF;

  v_start_pt := extensions.ST_StartPoint(p_route);
  v_end_pt := extensions.ST_EndPoint(p_route);
  v_bridged := p_route;

  IF extensions.ST_Distance(v_start_pt::extensions.geography, v_base::extensions.geography) <= 250.0 THEN
    v_start_bridge := extensions.ST_ShortestLine(v_base, v_start_pt);
    IF extensions.ST_Length(v_start_bridge) > 0 THEN
      v_bridged := extensions.ST_MakeLine(extensions.ST_StartPoint(v_start_bridge), v_bridged);
    END IF;
  END IF;

  IF extensions.ST_Distance(v_end_pt::extensions.geography, v_base::extensions.geography) <= 250.0 THEN
    v_end_bridge := extensions.ST_ShortestLine(v_end_pt, v_base);
    IF extensions.ST_Length(v_end_bridge) > 0 THEN
      v_bridged := extensions.ST_MakeLine(v_bridged, extensions.ST_EndPoint(v_end_bridge));
    END IF;
  END IF;

  v_lines := extensions.ST_Node(
    extensions.ST_CollectionExtract(
      extensions.ST_Collect(
        extensions.ST_Boundary(v_base),
        v_bridged
      ),
      2
    )
  );

  IF v_lines IS NOT NULL AND NOT extensions.ST_IsEmpty(v_lines) THEN
    SELECT public.normalize_multipolygon_4326(extensions.ST_Union(d.geom))
    INTO v_annex
    FROM (
      SELECT extensions.ST_SetSRID(t.geom, 4326) AS geom
      FROM extensions.ST_Dump(extensions.ST_Polygonize(ARRAY[v_lines])) AS t
    ) AS d
    WHERE extensions.ST_Area(d.geom::extensions.geography) >= 500
      AND (
        2.0 * extensions.ST_Area(d.geom::extensions.geography)
        / NULLIF(extensions.ST_Perimeter(d.geom::extensions.geography), 0)
      ) >= 12.0
      AND NOT extensions.ST_Contains(v_base, extensions.ST_PointOnSurface(d.geom));

    IF v_annex IS NOT NULL AND NOT extensions.ST_IsEmpty(v_annex) THEN
      v_annex_area := extensions.ST_Area(v_annex::extensions.geography);
      IF v_annex_area <= 10000000000 AND v_annex_area > v_solo_area + 500 THEN
        RETURN v_annex;
      END IF;
    END IF;
  END IF;

  RETURN v_solo;
END;
$$;

REVOKE ALL ON FUNCTION public.extract_closed_loop_with_base(extensions.geometry, extensions.geometry) FROM PUBLIC, anon, authenticated;
