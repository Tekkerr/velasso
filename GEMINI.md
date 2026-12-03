# Velasso — Project Memory & Engineering Contract

## Product Summary
**Velasso** is a street-loop territory capture game and telemetry platform for cyclists (Android + Web).
- Cyclists capture real urban city blocks along streets by closing GPS loops (within ~250 m start/end or self-intersecting lasso with tail trimming, technical anti-glitch ceiling 10,000 km² per ride).
- Only rides recorded within the last **14 days** claim or carve territory (`archive_only` older rides still save to telemetry history). Captured territories stay vivid up to 14 days, fade between 15 and 30 days, and turn gray (`#94A3B8`) after 30 days.
- Territories are held until another rider captures overlapping streets (`ST_Difference` + `ST_Union` in PostGIS, fragments `< 500 m²` auto-cleaned). Deleting a ride via `remove_my_ride` recalculates owner area (subtracting rival turf) and total distance.
- Map supports two territory layers (**Игроки** and **Сообщества**) and 4 map styles (`Схема (Атлас)`, `Улицы и парки (OSM)`, `Велотропы (CyclOSM)`, `Ночная`).
- Rides enter via `.FIT`/`.GPX` import (wrist-pedometer `<cad>` tags from Zepp/Amazfit and noise `< 35` RPM filtered) and built-in smartphone GPS recording.

## Architecture (Flutter MVVM + Repository)
```text
lib/
├── core/               # AppConfig (map styles, Supabase defines) & formatters
├── data/
│   ├── repositories/   # VelassoRepository (Isolate parsing, idempotent RPC calls)
│   └── services/       # SupabaseService (PostGIS RPCs, Telegram Auth, ride removal)
├── domain/
│   ├── models/         # Immutable Dart 3 domain types & sealed results
│   └── use_cases/      # Pure geometry (loop detection, tail trim) & FIT/GPX parsers
└── ui/
    ├── core/           # Daylight Atlas (default) & Night themes, compact wordmark
    └── features/       # Map, Record, Rides, Profile views & ChangeNotifier ViewModels
```
- Navigation: `go_router` with `StatefulShellRoute` and path URL strategy (`tg_state` & `velasso_token_hash` deep links).
- Responsive layout: `LayoutBuilder` (`56px` aligned wide sidebar + `AppBar`, `60px` compact mobile bottom bar).
- Auth: Telegram Bot (`@velasso_login_bot` via `telegram-auth` Edge Function with `verify_jwt: false`, opening bot in `_blank` + `tg_state` fallback, `telegram_id` anti-multiaccount, unique `@username` handles).

## Approved Design Tokens
- **Default Theme (Daylight Atlas)**: `#F8FAFC` background, `#FFFFFF` cards (`#DCE3EC` border), `#0F172A` ink, `#059669` / `#10B981` player loops, `#0284C7` / `#22D3EE` active GPS trace, `#EA580C` / `#9333EA` rivals.
- **Night Theme**: `#0B0F17` obsidian background, `#111827` cards, `#10B981` emerald, `#22D3EE` cyan.
- Always use `FontFeature.tabularFigures()` for speed, heart rate, power, cadence, distance, and area numbers.

## Engineering & Security Rules
- Follow `.agents/skills/ub-mode/SKILL.md`, `.agents/skills/frontend-design/SKILL.md`, `.agents/rules/vibe-coding-protocol.md`, and `docs/VIBE_CODING_GUIDE.md`.
- Every `.FIT`/`.GPX`/GPS submission must be **idempotent** (`unique (user_id, file_hash)`).
- Never commit `.env` or `.env.local` secrets; only publishable keys on clients.
- Enforce strict Dart typing (`strict-casts`, `strict-inference`, `strict-raw-types`) in `analysis_options.yaml`.
- All Supabase `public` tables MUST have RLS enabled: `rides` is owner-only `SELECT` and RPC-only writes; `profiles` grants `UPDATE` only on `(display_name, color_hex, avatar_url, club_id)`; `auth_sessions` has a restrictive deny-all client policy.
- Run `flutter analyze --fatal-infos` and `flutter test` before every commit.
