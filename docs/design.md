# TriGenius UI/UX Design System

This document defines the visual language and the SwiftUI implementation rules for TriGenius. Follow it whenever you create or modify UI.

The design system is **code-backed**: tokens and surfaces live in `TriGenius/Shared/DesignSystem/` (`Theme.swift`, `Color+App.swift`, `Surfaces.swift`). Use those instead of hand-rolling values.

## Goals

Modern, compact, data-dense — and deliberately **not** "AI-looking". We integrate AI deeply but signal it quietly. The look is **native and adaptive** (light + dark), not a force-dark neon dashboard.

## 1. Liquid Glass — the real thing

"Liquid Glass" here means **Apple's system API** (`glassEffect(_:in:)`, `GlassEffectContainer`, `.buttonStyle(.glass)`), available on our iOS 27 / macOS 27 deployment target. We use it — we do **not** reimplement glass with stacked `Material` + blurred color blobs.

**Two layers, kept separate:**

| Layer | What | How |
|---|---|---|
| **Content** | Everything with data in it: tiles, cards, lists, detail rows, charts | Opaque via `.cardSurface()` / `.contentCard()` (→ `Color.appSecondaryBackground`). All of the app's data lives here. |
| **Control / Navigation** | Floating chrome: header pills, toolbars, segmented pickers, buttons, the coach chat bubble, a day-column container | Real glass via `.glassSurface(tint:)`, `.headerPill()`, `.buttonStyle(.glass)`. |

Rules:
- **Never put a card on glass** and never stack glass on glass — over the plain app background glass has nothing to refract, reads as muddy grey, and costs the most to render. Glass is the floating control layer, not the content layer.
- Prefer **one** glass container over many glass cards (e.g. a whole day column as a single `GlassEffectContainer`, not N glass boxes).
- **No manual ambient blobs / `.blur(radius: 100)` behind glass.** System glass refracts the real content behind it; use `backgroundExtensionEffect()` if you need bleed.
- App background is the **grouped system background** (`Color.appBackground`): grey page, white cards in light mode, as in Apple Health — never forced `Color.black`. Every screen hosting cards sets `.background(Color.appBackground)` on its root; the default page is plain white and swallows the cards.

## 2. Typography & contrast

- Information density matters — favor tight layouts (`VStack(spacing: Theme.Spacing.xs)`) for metric lists.
- Use the standard type hierarchy (`.largeTitle`, `.title2`, `.subheadline`, `.caption`). **Avoid `.font(.system(size:))`** with fixed sizes.
- **Never apply opacity/translucency to text or data metrics.** The container may be translucent; the numbers on it stay opaque and sharp for outdoor legibility.

## 3. The "Silent AI" approach

We avoid AI-UI clichés. **No** ✨/spark icons, **no** "AI Generated" tags, **no** pulsing/animated glows.

To mark an element the CoachBrain created or modified, use `.coachAccent(_:)` — a **static** tinted hairline border around the surface. That's the whole signal.

**Coach chat:** coach/system replies use a translucent **glass** bubble (`.glassSurface()`); the user's own messages use a **solid** flat color. The material difference is what separates AI insight from user input.

## 4. Cards & navigation

The Apple Health model: summaries in tiles, a tap pushes the full page.

- **`SummaryTile`** (`Shared/Charts/SummaryTile.swift`) is the one summary card — PMC values, ramp rate, every physiological marker, on the dashboard, in Statistics and in chat. Anatomy: `CardHeader` (title in the metric's colour · date of the reading · `Chevron`), value over its unit with an optional delta and status line, full-bleed sparkline footer (plain paths, not a `Chart` — a screen of tiles has to resize smoothly). Hovering the sparkline moves the readout to the point under the pointer — hover only, so a tap still opens the detail. A tile shows a date only for a *reading* (a marker), never for a daily value (PMC, ramp, recovery). Noisy daily signals (recovery) show their `SignalLevel`: the average as value ("avg" in the unit) and line, the newest reading in the status line, and a delta only where the change is real; the sparkline's height stands for at least the usual range, so scatter never fills it. A tile that compares with another period (the season) draws it as a grey `reference` line behind its own. Signed series (Form, ramp rate) set `zeroLine`: zero stays in view as a dotted line and the area fills toward it. A catalogue of tiles flows in `LazyVGrid(columns: SummaryTile.columns(wide:))`; a fixed or hand-picked set (the PMC tiles, the Pinned section) in a `SpanGrid`: as many equal columns as the width holds at `SummaryTile.compactMinWidth`, four at most, short lines balanced and stretched — with `gridWidth(_:)`, the least width a wider card needs. Column counts follow from the width, never from the size class: a regular-width iPad window can be too narrow for four.
- **`TrendCard`** says one change in a sentence, over the single days or weeks in grey and the two averages compared as bars: columns from zero for amounts, dots for levels. It wears the metric's colour and never judges.
- **Every card titles itself with `.cardTitle(_:systemImage:accessory:)`** — `.headline`, the same size on every card, 16 pt above the content; a picker or Edit button rides in the accessory slot. Tiles use the coloured `CardHeader` at the same size. No card title lives outside its card.
- **Colour means category**: a sport marker wears its discipline colour (`SportFamily.color`), the others `Theme.Palette.body` / `.recovery`; the gamification layer wears `.streak`; PMC series keep `fitness` / `fatigue` / `form`.
- **Header controls hit on their whole slice.** `.headerPill()` draws the glass capsule around one or more controls; each control's *label* wears `.headerSegment()` (full height, 8 pt each side; the pill adds 4 pt at its ends), so the whole slice is the hit target — never only the glyph's strokes.
- **An explanation of how figures are made sits behind an `InfoButton`** beside its heading. What a figure leaves out stays in view.
- **Anything that leads somewhere carries a `Chevron`** — tiles, rows, the plan line, a card that switches tabs.
- **Drilling into data pushes a page; creating or editing opens a sheet.** A detail page puts its readout at the top — the latest value over the span charted, the scrubbed reading and its date while scrubbing (no tooltip) — then the chart on the plain background, then "About" text; adding a value is the `+` in the navigation bar.
- **One `TimeRange`** (1, 3, 6 months, 1 year, all time) for every analysis page, as a menu in the toolbar (`.rangeMenu(_:)`), so a view switch and a range never look alike; a detail page opens at the range of the screen it came from.
- **One `SegmentedPicker`** for every view switch in a heading, card or toolbar — in a toolbar always as `SegmentedToolbarItem`, never inside a plain `ToolbarItem`: the segmented control brings its own glass capsule, and the toolbar's shared background would put a second one under it. The one exception is the multisport leg pill on the workout page (`TrainingDetailView.segmentPill`): a glass capsule whose segments stack an icon over the leg's duration and tint in the leg's color, which a text segment cannot carry.
- **The milestone celebration is one of two loud moments** (`MilestoneCelebration`): full screen, on a sky in the sport's colour that stays dark in both appearances — dusk in light mode, night in dark. The other is the year in review, which the athlete opens themselves (`docs/app.md`). Nothing else covers the app or moves for its own sake.
- **Fitness with strength is a stack.** Endurance below in `fitness` blue, strength on top in `Theme.Palette.strength`, from zero, the top edge being Fitness (`FitnessCard`, `PMCDetailView`); the two parts always stand beside the total, as text ink with a coloured dot. Nothing of it shows for an athlete without strength.
- **One secondary axis, only for Form.** Form (TSB) is signed and rides the trailing axis centred on zero, filled from zero in the Form amber, faded beneath the load lines (`ATPSeasonChart`, `PMCDetailView`). Any other series on a different scale becomes its own chart sharing the time axis.

## 5. Layout paradigms (Calendar & Workouts)

- **Planned is pale, done is filled.** In a `WorkoutRow` the sport's icon stands on a tint while the session is open and on the full colour once it is done.
- **Reduce vertical scrolling.** Prefer compact horizontal rows over bulky vertical cards in lists; separate entries with thin translucent dividers (`DividedRows`).
- **Color tinting over icons.** Don't use large discipline icons (swim/bike/run). Use a small icon and lightly **tint** the row/glass with the discipline color.
- **Life vs. training.** Non-training calendar events (Work, Uni) must be visually subordinate: colorless, flat, minimal height — so colored training sessions stand out as the day's anchors.
- **Hero metrics.** In detail views, lift the 2–3 most important metrics (TL, Duration, IF/TE) into a hero row (`HeroMetricsRow`) at the top, left-aligned with the title and on the page background rather than a metric card — in the wide layout's rail inside the header card, under the title; keep secondary metrics in a compact list below.

## 6. Tokens (`Theme.swift`)

Resolve every spacing / radius / status color to a token — no magic numbers.

- **Spacing:** `Theme.Spacing` — `xs 4 · s 8 · m 10 · l 16 · xl 24`. Favor the tight end.
- **Radius:** `Theme.Radius` — `s 8 · m 12 · l 16` (continuous corners, applied by the surface modifiers). Every card uses `l` for its corners (fixed in `cardSurface()`); `s` / `m` are for controls and tooltips. The one card that is active right now (the live workout's current exercise) passes `cardSurface(tint:)` instead of wearing a badge.
- **Insets:** every card insets by `Theme.Spacing.l` (the `cardSurface()` default). A card's title row — `cardTitle`, `CardHeader`, the Tissue lead — tucks up by `Theme.Spacing.titleTuck`: a headline carries ~3 pt of air above its capitals, so the title then reads as the same 16 pt as the sides, as on Apple Fitness's cards.
- **Status colors:** `Theme.Palette` — `warning · success · info · danger` instead of raw `.orange` / `.green` / `.red`.
- **Surfaces:** `.cardSurface()`, `.contentCard()`, `.glassSurface(tint:)`, `.headerPill()` + `.headerSegment()`, `.coachAccent(_:)` from `Surfaces.swift`.
- **System colors:** `Color.appBackground` / `appSecondaryBackground` / `appTertiaryBackground` / `appTertiaryLabel` (cross-platform, in `Color+App.swift`).

## 7. Cross-platform (macOS)

The app is multiplatform. Glass, sidebars and window backgrounds behave differently on macOS — the `Color.app*` helpers already map to AppKit equivalents. Don't assume iOS-only chrome; test the macOS destination for any new surface.

## Summary for UI code generation

- All content on **`.cardSurface()` / `.contentCard()`** (opaque); **`.glassSurface()`** only for the floating control/nav layer.
- Summaries are **`SummaryTile`s**; anything tappable that navigates shows a **`Chevron`**; drill-down pushes, editing is a sheet.
- Use **real `glassEffect`**, never hand-rolled material+blob glass.
- Pull every value from **`Theme`**; never hardcode spacing/radius/status colors.
- Keep it **adaptive** (light + dark), compact, and data-dense.
- Signal AI with a **static** `.coachAccent()` hairline — never a badge or a pulse.
