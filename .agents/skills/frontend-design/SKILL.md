---
name: frontend-design
description: Guidance for distinctive, intentional visual design when building Velasso UI across Flutter Mobile and Web. Prioritizes the approved Daylight Atlas theme with emerald-cyan accents and a toggleable dark mode.
---

# Frontend Design (Velasso Daylight Atlas Edition)

Approach every screen as a design lead crafting a dedicated product for road and gravel cyclists.

## Approved Theme & Palette

- **Default Mode (Daylight Atlas)**: crisp handlebar readability in direct sunlight.
  - Page background: `#F8FAFC` / `#F4F6F3`
  - Elevated cards & sheets: `#FFFFFF` with `#DCE3EC` hairline borders
  - Primary ink: `#0F172A`, secondary muted ink: `#475569`
  - Player primary territory & closed V-loop accent: `#059669` / `#10B981`
  - Active GPS trace & route-closure beacon: `#0284C7` / `#22D3EE`
  - Rival territory: `#EA580C` (warm burnt orange) or `#9333EA` (royal purple)
- **Toggleable Night Mode**: deep `#0B0F17` obsidian canvas with `#111827` cards, `#10B981` emerald and `#22D3EE` cyan route trace for low-light rides.

## Layout, Typography & Motion

- **Tabular telemetry**: always apply `FontFeature.tabularFigures()` to live speed, heart rate, power, cadence, distance, and captured `km²` counters so numbers never jitter.
- **No generic clutter**: avoid ALL-CAPS eyebrow labels above every card, avoid identical soft-shadowed boxes everywhere, and keep copy concise and action-driven ("Загрузить .FIT", "Замкнуть петлю", "Сообщества").
- **Adaptive layout**: use `LayoutBuilder` in Flutter so desktop/web shows map + telemetry side-by-side while mobile docks compact controls and bottom sheets cleanly (minimum `48x48` dp touch targets).
- **Purposeful motion**: animate only in response to rider actions (loop closure confirmation, switching `Игроки / Сообщества` layers, selecting a zone).
