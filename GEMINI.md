# Velasso — Project Memory & Engineering Contract

## Product Summary
**Velasso** is a street-loop territory capture game and telemetry platform for cyclists (Android + Web).
- Cyclists capture real urban city blocks along streets by closing GPS loops (within ~250 m start/end or self-intersecting lasso with tail trimming, max 50 km² per ride).
- Territories are held until another rider captures overlapping streets (`ST_Difference` + `ST_Union` in PostGIS, fragments `< 500 m²` auto-cleaned).
- Map supports two layers: **Игроки** (personal turf) and **Сообщества** (club union turf).
- Rides enter via `.FIT`/`.GPX` import (Web + Android share sheet) and built-in smartphone GPS recording.

## Architecture (Flutter MVVM + Repository)
```text
lib/
├── data/
│   ├── models/         # DTOs for Supabase, FIT, GPX, GeoJSON
│   ├── repositories/   # Single source of truth, caching, idempotent sync
│   └── services/       # Supabase client, MapLibre, FIT/GPX parsers, GPS
├── domain/
│   ├── models/         # Immutable Dart 3 domain types
│   └── use_cases/      # Pure geometry (loop detection, tail trim) & ride logic
└── ui/
    ├── core/           # Approved Daylight Atlas & Night themes, shared widgets
    └── features/       # Feature-grouped views & ChangeNotifier view models
```
- Navigation: `go_router` with `StatefulShellRoute` and path URL strategy.
- Responsive layout: `LayoutBuilder` (desktop/web split view vs mobile bottom HUD).

## Approved Design Tokens
- **Default Theme (Daylight Atlas)**: `#F8FAFC` / `#F4F6F3` background, `#FFFFFF` cards (`#DCE3EC` border), `#0F172A` text, `#059669` / `#10B981` player loops, `#0284C7` / `#22D3EE` active GPS trace, `#EA580C` / `#9333EA` rivals.
- **Night Theme**: `#0B0F17` obsidian background, `#111827` cards, `#10B981` emerald, `#22D3EE` cyan.
- Always use `FontFeature.tabularFigures()` for speed, heart rate, power, cadence, distance, and area numbers.

## Engineering & Security Rules
- Follow `.agents/skills/ub-mode/SKILL.md` and `.agents/skills/frontend-design/SKILL.md`.
- Every `.FIT`/`.GPX`/GPS submission must be **idempotent** (`unique (user_id, file_hash)`).
- Never commit `.env` or `.env.local` secrets; only publishable keys on clients.
- All Supabase `public` tables MUST have RLS enabled (`TO authenticated` / `TO anon`, `(select auth.uid())`, never `auth.role()`).
- Run `dart analyze` and `flutter test` before every commit.
