# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

TriGenius is a SwiftUI multiplatform app (iOS / iPadOS / macOS) — an evidence-based AI triathlon coach. JSON keys and tool schemas use **snake_case** throughout.

UI strings, code comments, the system prompt, and tool descriptions are **English**; coach replies go back to the user in their own language (the system prompt instructs the model to "respond in the athlete's language").

TriGenius is intended to be an **open source project**. The model backing all AI features is assumed to be around **70B parameters** — when writing or extending the system prompt, tool descriptions, and the knowledge base (`TriGenius/Assets/Knowledge/`), favor explicit, unambiguous instructions and concrete structure over reasoning that depends on a much larger frontier model.

## Build & run

- Single Xcode project, two schemes share the `TriGenius` app target; a `TriGeniusTests` unit-test target (Swift Testing) covers the pure `Analytics/` + ingest core. Requires **Xcode-beta** (deployment targets iOS 27+/macOS 27+; the Apple Intelligence backend needs the iOS/macOS 27 FoundationModels framework). Prefer building/running through the IDE.
- Xcode **synchronized groups** (`PBXFileSystemSynchronizedRootGroup`): the `TriGenius/` and `TriGeniusTests/` trees map directly to their targets — new `.swift` files anywhere under them are picked up automatically; **do not** edit `project.pbxproj`.

```bash
# Simulator
xcodebuild -project TriGenius.xcodeproj -scheme TriGenius \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
# macOS
xcodebuild -project TriGenius.xcodeproj -scheme TriGenius \
  -destination 'platform=macOS' build
# Tests — run on macOS (pure logic, no simulator boot; the iOS-sim host install
# trips over the embedded widget's plugin data container).
xcodebuild test -project TriGenius.xcodeproj -scheme TriGenius \
  -destination 'platform=macOS' -only-testing:TriGeniusTests -allowProvisioningUpdates
```

**Tests are scoped to the algorithmic core, not the UI.** `TriGeniusTests/` mirrors `TriGenius/Analytics/` 1:1 (`Analytics/TSSCalculatorTests.swift` pins `Analytics/TSSCalculator.swift`), golden-master style: one `#expect` per case, expected values hand-computed from the formula. When you change a tested function in `Analytics/` (or the ingest pairing/TL scoring), **update the pinned values in the mirrored test file in the same change** — the pins are the spec. No UI/network/LLM tests. The suite is hosted by the app, so launch sync is guarded off under `XCTestConfigurationFilePath`.

**Don't render previews to check UI work** (no temporary `#Preview`s, no preview snapshots) unless explicitly asked — the user reviews the UI themselves afterwards, and renders cost tokens. Verify UI changes by building.

## Non-negotiables

The athlete trusts the numbers. These override convenience, every time:

- **Accuracy — compute exactly the value the variable is meant to hold.** Never write a plausible stand-in under a different key (the canonical trap: a stream-derived metric like normalized pace/power is unavailable, so the *average* gets written under the normalized key — a different number masquerading as the real one, which then corrupts TL → CTL/ATL/TSB invisibly). If a *measured* value doesn't exist, the field stays **empty/nil**. A substitute is only acceptable when it is a *genuinely different real computation from real data* (e.g. speed from the distance stream, or HR-zone TL when power/pace is absent) **and** its provenance is surfaced in the UI (a `Basis`/source label). Planned/target values are explicit estimates and fine when labelled (`isEstimatedTSS`, `~`) — this rule is about *actuals*.
- **Algorithms are source-independent.** A derived metric (normalized pace/speed/power, TL, time-in-zone, …) is computed by exactly *one* shared function in `Analytics/`, fed raw samples by each source. A source may only *shape* its raw data into the common input (parse a stream, expand to ~1 Hz) — never carry its own copy of the computation. Two sources must yield the same number for the same workout. (`NormalizedStream.normalized` is the single normalization core, `GradeAdjustedPace` the single run grade model; the Garmin/HealthKit extractors only produce `(speed, grade, seconds)` and defer to them.)
- **Fallbacks need explicit user approval.** They hide errors and cause surprising behavior. This includes keeping an old algorithm alongside a new one — don't add the fallback path on your own; ask first.
- **No legacy, no dead code, no dead comments.** Comments describe only current gotchas/specifics — never former functionality ("this used to…", "previously this duplicated…"). Don't narrate placement or restate the line below. **A fixed bug is not a gotcha:** if the failure mode is uncritical and unlikely to be reintroduced, explaining it is noise — the code already encodes the answer. Negative example, deleted from `ATPSeasonChart`:
  ```swift
  // Opaque like every other chart tooltip (see `ChartTooltip`): a
  // translucent backdrop over the plot smears stale pixels while the
  // enclosing scroll view moves.
  .background(Color.appSecondaryBackground, in: .rect(…))
  ```
  A comment earns its place only when it stops a *plausible* future edit (there: "never glass/material here" on the shared `ChartTooltip`, once, not at every call site).
- **One formatter per quantity.** Paces, spans and times of day go through `MMSS`/`HMMSS`/`MinuteOfDay` (`Shared/ClockFormatting.swift`), which round to the nearest unit, API costs through `USD` (`Shared/CostFormatting.swift`) — never an inline `String(format: "%d:%02d", …)`, or the coach and the UI show two values for one number.
- **Small and fast.** Favour the smaller, well-factored solution that keeps the app fast; no boilerplate, no unrequested scope.
- **Measure first, then optimize.** Never optimize from reading code alone: reproduce the slow path, record a baseline (Instruments, **Release** build, the same dataset each time; signposts via `Shared/Perf.swift`), change, re-measure. Without a before/after number the item isn't done; the numbers go into its Linear issue.

When data is missing or a change would touch the data flow / architecture, **check with the user first** — discuss whether to generalize rather than handle it as a one-off, before implementing.

## Architecture

> **Keep this current.** When you change the architecture or data flow (add/remove a store, change who reads/writes what, add a layer, move a responsibility), update this index **and** the detail doc named on the component's line, in the **same** change.

Three pluggable axes meet in `CoachBrain`: the **LLM backend** (who answers), the **read sources** (where athlete data comes from — Apple Health and/or Garmin, in *parallel*), and the **write target** (where planned workouts are pushed — Garmin or Apple Watch). All three swap at runtime from Settings without touching coach logic. Read and write are **independent** (read from Garmin, schedule onto Apple Watch).

### Data flow

A local **SwiftData store** sits between the sources and everything that reads athlete history. On launch and later syncs, `DataSyncCoordinator` pulls from *every enabled* read source into that store; the coach, analytics, and UI all read from it. Planned workouts are owned locally and pushed to the active write target — one with automatic values (`PlanResolution`) only once frozen, 4 days before the session, a recurring one from that day on; that freeze also lightens the plans of a recovery week (`Deload`).

```
Apple Health + Garmin ──syncAll──▶ SwiftData store (TrainingDatabase, default.store)
   (parallel read, deduped)            │  WorkoutRecord = planned + completed (one row)
            ┌──────────────────────────┼───────────────────────────┐
            ▼                          ▼                            ▼
   coach get_workouts /        Analytics (TL, PMC,         Dashboard / Calendar /
   get_metric_history          weekly targets, insights)    Performance UI
   (via DataSyncCoord.)               │
            ▲                          ▼
            │                 ProactiveCoach → system-prompt section
   coach add/modify/move/delete ──▶ local plan ──▶ WorkoutSyncTarget (Garmin / Apple Watch)
```

Three persistence layers, by purpose (details: **`docs/store.md`**):
- **SwiftData** (`default.store`) — historical time-series, the ATP (one `ATPConfig` per season; `FinishedWeekRecord` keeps the goal and plan of every finished week, never rewritten), the coach-memory rows, the workout library (`WorkoutTemplate`: dateless normalized `workout_data`, its edits reaching the plans made from it until they freeze; one that repeats carries its rule in `recurrenceJSON`), **and the coach's prompt context**. A single **`WorkoutRecord`** is a TrainingPeaks-style unified slot: optional **planned** section (targets + `stepsJSON`) + optional **completed** section (activity + TL + `tssBasis` + `powerCurveJSON` + `paceCurveJSON` + `streamsData`), with `deloadState` (whether the plan is lightened) and `overridesJSON` as the sparse athlete-edit layer and `date`/`startMinute` as the **effective** slot every reader consumes. A multisport session (triathlon/brick) is **one** row whose legs live in `segmentsJSON`, each a normal single-sport details dict — row TL is their sum, and per-sport aggregation goes through `sportContributions`, never `record.sport`. `PerformanceMetricRecord` holds performance markers *and* wellness signals, both from the single `metrics_source`. Every model **mirrors into the private CloudKit database** — hence no `@Attribute(.unique)`, all attributes defaulted, and `deduplicate()` as the merge-time safety net.
- **`UserDefaults`** — device-local app settings (backend/model, `read_sources`, `metrics_source`, `write_target`, watermarks), the marker milestones (`MarkerMilestoneStore`), the **threshold-calculation opt-ins**, the **dashboard layout, the phone's tab bar and the gamification switch** (all `AthleteSettingsSync`) **and the ignored-workout blacklist** (`IgnoredWorkouts`) — the last three mirrored cross-device via iCloud KVS, all kept here so they survive a DB clear.
- **Keychain** — OpenRouter API key + Garmin login (OAuth tokens + email) in `KeychainStore`, marked synchronizable so they ride iCloud Keychain, never plaintext UserDefaults.

Bugs and planned features live in **Linear** (see **Tickets**).

### Components

Each line is the resident summary; the linked doc carries the full contract, gotchas, and rationale — **read it before changing that area.**

**Coach → `docs/coach.md`**
- **`CoachBrain`** (`Coach/CoachBrain.swift`) — `@MainActor @Observable` orchestrator; owns `SYSTEM_PROMPT_TEMPLATE`, history, tool registry, active backend; freezes the prompt per session (cache-stable; time and profile edits arrive as user-message stamps). Two execution paths forked on the backend's `managesOwnConversation` (manual `runLoop()` vs. self-managing).
- **LLM backends** (`LLM/`) — the `LLMBackend` protocol; `OpenAICompatibleBackend` (OpenRouter + LM Studio as configs) and `AppleFoundationModelBackend` (on-device). `AppSettings.makeBackend()` builds them.
- **Tools** (`Coach/CoachTools.swift` holds the handler protocol + registry, each handler its own `Coach/*Tools.swift`) — JSON-Schema dicts, one definition serving both backends. Always on: `ActivityReadToolHandler` (source-agnostic reads: `get_power_curve`, `get_pace_curve`, `analyze_workout`, `get_metric_history`, `set_performance_metric`), `WorkoutSchedulingToolHandler` (`get_workouts` is the *single* unified read for completed + planned; writes delegate to `DataSyncCoordinator` plan CRUD and emit `ChatCard`s; the workout library is read, scheduled, repeated and written via `get_templates`/`schedule_template`/`repeat_template`/`stop_repeating_template`/`save_template`), `ProfileToolHandler`, `ATPToolHandler` (the **single** source of truth for season planning), `TrainingLoadToolHandler`, `CalendarToolHandler`, `WorkoutFeedbackToolHandler`, `ReminderToolHandler`, `DataQueryToolHandler` (`query_training_data`: one read-only SELECT over `CoachDatabase`, for what no fixed tool answers). Conditional: `GarminToolHandler`, `WebSearchToolHandler`, `LongTermCoachToolHandler` (one question per reply to the plan model on long-term topics).
- **`CoachMemory`** (`Coach/CoachMemory.swift`) — `@MainActor` façade over the SwiftData coach-memory rows; sole writer. Two authority tiers: HARD LIMITS (limitations + injuries) vs PREFERENCES (one free-text list). The athlete edits all of it in the Coach's Notebook. `contextSummary(history:)` feeds the prompt; "MISSING INFORMATION" drives onboarding.
- **Reply ratings** (`Coach/ReplyRatingStore.swift`, `Coach/FeedbackExport.swift`) — a 👍/👎 on a coach reply stores `CoachBrain.ratingContext` (conversation, tool traffic, frozen prompt, backend) as one device-local JSON file; `FeedbackExport` bundles them with the workout ratings, pain reports and the plan adherence (`PlanAdherence`) into the file Settings shares.
- **Pain reports** (`DataManagement/Local/PainReportStore.swift`) — the athlete's pain check-ins (`PainCheckView`, from the Tissue Load screen) as one device-local JSON file; feedback only — no forecast, prompt or HARD LIMIT reads them.
- **`WeekPlanner`** (`Coach/WeekPlanner.swift`) — sessions for the free days of the next 7 days: `WeekLayout` sets the frame, one AI call writes them, `PlanCheck` decides; written only once the athlete accepts, or without asking under the opt-in `fillsFreeDays`; never touches an existing session.
- **`TrainingContext`** (`Coach/TrainingContext.swift`) — a sport's last sessions and the open plans as text, for the knowledge read and the planner.
- **`ProactiveCoach`** (`Coach/ProactiveCoach.swift`) — evaluates PMC/form (and a short night before a hard session, or a hard session on loaded tissue) into proactive signals, split from the chat loop so one evaluation feeds several sinks.

**Data sources & write targets → `docs/data-sources.md`**
- **HealthKit** (`DataManagement/HealthKit/`) — the import only reads (live strength workouts are written by `LiveWorkoutRecorder`); per-workout records mirror the Garmin schema, run pace grade-adjusted, Garmin-authored workouts and the app's own live strength workouts dropped to avoid double-counting.
- **Garmin** (`DataManagement/Garmin/`) — layered `GarminAuth` / `GarminClient` / `GarminService` / `GarminTransformations` / builders. Reads and writes. Client + service are `nonisolated final class: Sendable`, deliberately **not** actors.
- **Write targets** (`DataManagement/Workouts/`) — the `WorkoutSyncTarget` protocol; `GarminWorkoutTarget`, `AppleWatchWorkoutTarget` (iOS/WorkoutKit), `UnavailableWorkoutTarget` (macOS); `WorkoutTargetFactory.make(_:)` picks the active one.
- **`DataManagement/Party/`** (iOS; doc: `docs/app.md`) — the link between two devices watching the year together: `PartyLink` (Bonjour, local or peer-to-peer), `PartyPairing` (key exchange with a compared code, encryption), `PartySession` (its state machine). Only a `PartySummary` is sent, and what arrives stays in memory.
- **`CalendarService`** (`DataManagement/Calendar/`) — read-only EventKit wrapper so the coach can plan around busy days.
- **`ref/`** — reference material, **never in the build**: vendored Python Garmin client, captured API payloads, 6 months of real test data, the `tss_lab` validation sandbox, TrainingPeaks screenshots, research notes.

**Local store & sync → `docs/store.md`**
- **`TrainingDataStore`** (`DataManagement/Local/`) — the SwiftData store: `TrainingDatabase.swift` holds the container, change notification and dedup, `TrainingDataStore+*.swift` one API area each (activities, plans, metrics, ATP, coach memory); models and DTOs have their own files. Planned↔completed pairing happens **at ingest, by explicit link only** (never date/sport matching), and **TL scoring plus time-in-zone bucketing live here, not in the sources** (`ingest` → `TSSScoring.score` → `ZoneBucketing`, against the thresholds current on the activity's own date); the streams are evaluated off the main actor, so `ingest` is async and keeps no row over a wait. A source hands over raw `zoneSamples`; it never buckets them, and a provider's own zone dicts are never ingested.
- **Race slots** — each ATP event owns one derived planned row (`race:<id>`, written only by `TrainingDataStore.syncRaceSlots`), its load resolved from the event via `RaceLoad` at read time; never pushed, refused by plan CRUD, paired with the race activity by the manual link.
- **Recurring workouts** — a template's `Recurrence` becomes ordinary plans 4 weeks ahead on every sync (`DataSyncCoordinator.planRecurrences`); the plan's id names template and day, so no device plans a moved, changed or deleted day again.
- **`CoachDatabase`** (`DataManagement/Local/CoachDatabase.swift`) — the in-memory SQLite copy the coach's SQL reads: readable tables without GPS or streams, read-only, rebuilt when the store changed.
- **`StreamCache`** (`DataManagement/Local/StreamCache.swift`) — what a screen needs of every workout's streams (the heatmap's `RouteLine`s, the grade-adjusted best times), one device-local JSON file per workout in Caches, built from `streamsData` on demand; `applyCompleted` invalidates a workout's files, "Delete all my data" clears them.
- **`MarkerMilestoneStore`** (`DataManagement/Local/MarkerMilestoneStore.swift`) — the improvements the dashboard celebrates and the baseline day each marker's next one is measured from; checked after every dashboard load, off the main actor.
- **`JSONFile`** (`Shared/JSONFile.swift`) — the one reader/writer behind the single-file JSON stores (chat, reports, pain reports, reminders).
- **`DataSyncCoordinator.swift`** — `@MainActor` singleton, the **only** writer of activity/metric data and the single write path for planned workouts (`addPlan`/`updatePlan`/`movePlan`/`deletePlan`, shared by coach tools, the calendar editor, and Siri). `reconcileWriteTarget(_:)` runs after every sync and prunes the target. Garmin syncs fetch only what's missing — a row stored below `GarminService.ingestVersion` counts as missing, so bumping it re-fetches history automatically; `resyncAppleHealth()` re-reads Apple Health.

**Analytics & charts → `docs/analytics.md`**
- **`Analytics/`** — pure, store-fed, no networking: `PMCEngine` (every value an endurance and a strength part and their sum; a race forecast reads endurance alone, the season plan the sum once strength has a share of it), `StrengthPoints` (3 points per hard set in place of a strength session's TL; the one hard-set rule), `MuscleVolume` (the week's hard sets per Garmin muscle against the 4-week average, push : pull), `TSS*`, `ZoneModel` (the single `ZoneMetric` definition — bounds, bucketing, details path), `HRZones` (the athlete's heart-rate zone model behind it, synced setting; load never reads it), `PowerCurve`, `PaceCurve` (a run's fastest time per distance from the recorded distance, computed at ingest, and the same at grade-adjusted pace from the stored streams; runs whose recording can't vouch for them are left out), `ZoneHistogram` (the stored value→seconds distribution that makes re-bucketing exact), `TrainingLoadAnalytics`, `StreamPlot` (the stream-chart geometry: bucketing, axis model, zone assignment), `MetricAxis` (the metric detail chart's y ticks — never finer than the labels show), `StrengthSets` (the one set model behind the strength table: plan structure, recorded sets, their pairing), `StrengthProgression` (an auto-load exercise's weight from its last sessions: reps against target, set ratings, an Epley estimate), `PlanResolution` (a plan's automatic values — auto weights, targets as a share of a threshold — frozen and only then pushed 4 days before the session), `StrengthInPlan` (strength joining an existing season plan: the proposed share, and the plan's numbers raised so endurance keeps its load), `Deload` (a session's lighter version for a recovery week — half the sets, automatic weights −10 %, about 35 % less endurance — applied once at that freeze), `Recurrence` (the days a repeating template stands for, and the plan ids they get), `StrengthSession` (the live strength workout's state), `ExercisePose` (an exercise's animation as keyframes from `exercise-poses.json`, solved into a 3D skeleton — writing one: `docs/exercise-poses.md`), the ATP engine, `WeeklyTarget`, `PlannedTSS`, `RaceLoad` (a planned race's expected TL per leg), `BikeRaceSpeed` (a planned bike leg's speed from the athlete's own races, else long rides, else a typical value; the source is always shown), `WeekLayout` (the free days of the next 7 days with sport, kind and load) and `PlanCheck` (whether written sessions fit it), `WorkoutAnalysis` (one session's splits, halves and heart-rate drift from its streams, for the coach), `RouteFraming` (the route map's camera, measured off MapKit's projection), `RouteLine` (a GPS track thinned to a drawable line — the heatmap's unit), `MarkerMilestone` (whether a performance marker improved enough to celebrate), `PlanStreak` (the weeks that reached 80 % of their goal's points, only with the gamification switch on), `ThisWeek` (the one sentence of the This Week card, and what is done, open or missed), `PartySummary` (the figures two athletes share to compare a year, and their comparison), `WhatsNew` (which releases an update brought), `SeasonProgress` (a calendar year's facts: volume and load in points against the same days of the year before, the load also with both years on today's thresholds, each marker's and recovery signal's change), `YearReview` (what the year in review tells and which pages it takes) and `YearFacts` (the facts only it computes: start times, records, climbing, heartbeats, the kind of year), `SeasonTechnique` (running form, distance per heartbeat and SWOLF over a season, only between sessions alike in speed, stroke, pool and device), `Trend` (whether a daily signal's or weekly volume's recent average left the time before it — the dashboard's Trends), `SignalLevel` (a recovery signal's average over a span the athlete picks, its usual range, and where the level really moved), `DashboardInsight`, and `Analytics/Estimates/` (`VO2maxEstimate` — the VO₂max filter, fed one observation per ride and, through `LTPaceEstimate`, per run — and `CriticalPowerEstimate` — CP/W′ from its prior plus every ride's W′ floors, FTP from CP, the W′ balance — then `LTHREstimate`/`LTPaceEstimate`; each reporting an `EstimateConfidence`; `PerformanceHistory.moves` tells what each workout did to them). `PlannedWorkoutStructure.swift` is the `@MainActor` display bridge whose `resolvedTargetTSS`/`plannedDurationMinutes`/`plannedDistance` every reader goes through. **`Analytics/Tissue/`** is the *second* load axis — the structural one, off by default until it is calibrated (`TissueLoad.isShown`, Settings → Developer): every session (strength included) maps onto tissue groups, each carrying a forecast of when it is clear for hard work (`TissueLoadModel`, `TissueLogic`, `TissueLeadLine`, `TissueImpact`, `TissueHint`, `CoachTissueContext`; every model constant in `TissueConstants`); `StrengthProfile` is the athlete's equipment + areas to work around — the coach's filter over `ExerciseLibrary`, the pickers' sort order. `TissueLoadModel` computes the forecasts on the fly from the store (`TissueCardModel.Input.live`): dose per session (TL × sport weights, strength in hard sets with groups from Garmin's catalog via `GarminMuscles`), exponential decay, levels relative to the athlete's own 28-day average, and conflicts as load spikes over the 30-day peak.
- **`Shared/Charts/`** — reusable charts over plain `Codable` value models with **no store access**, plus `SummaryTile` (the one summary card: dashboard, Statistics, chat), `TrendCard` (a trend as a sentence over its two averages), `StatStrip` (the figures row under a detail chart), the shared `chartScrubbing(_:snap:)` modifier and the Tissue Load primitives (`TissueMarks` — muscle bar, tendon diamond, unlogged hatch; `TissueGrid`; `TissueBodyMap` over `Assets/BodyMap/body-map-geometry.json`; `MuscleMap`, the strength card's primary/secondary figure from `TissueSession.targets`), `ExerciseAnimation` (an exercise's rep from its `ExercisePose`, raymarched by `ExerciseFigure.metal`, on the live set page and in the picker), `RouteMap` (the GPS track from `streamsData` behind the workout page's title, Apple Fitness style) and `RouteHeatMap` (every `RouteLine` of a range as stacking translucent strokes). `Features/Statistics/` is the single analysis screen in three views (Fitness, Training, Performance); each of its cards is a `StatCard`, which the dashboard's Pinned section shows the athlete's pick of.

**App, Settings & Siri → `docs/app.md`**
- `App/TriGeniusApp.swift` — builds `CoachBrain` once; `applyBackend` re-applies backend + sources + reconcile on any settings change. Tab UI in `App/RootTabView.swift` over `AppArea` (every destination): on the phone a configurable bar plus the More page (`Features/More/`), on iPad and Mac the system's sidebar; it turns any `router.selectedTab` into a tab that is on screen, and carries `measuringWindow()` — the scene root is the only place the window's size is knowable, and `\.windowSize` is how a sheet reads it (`Shared/DesignSystem/WindowSize.swift`).
- `Features/Dashboard/` — the home screen (`ThisWeekCard` and its page `ThisWeekView` tell where the running week stands); its cards and sections are moved in place (`DashboardEditing.swift`), the full list of cards is `DashboardLayoutView`.
- `Features/YearReview/` — the year in review, opened from the season page: `StoryPlayer` (bars, tap, hold, swipe) over pages of one number each; `PartyView`/`PartyPages` (iPhone and iPad) are the same for two athletes on two devices.
- `Shared/Squirrel/` — the gamification's squirrel: a rig drawn in code from a `SquirrelPose` (dashboard card, year in review).
- `Features/Setup/` — the first launch: welcome, medical disclaimer, data sources, sports and goal, AI model, in place of the app; nothing syncs before it is finished.
- `Features/WhatsNew/` — what an update brought, shown once; its content is written by hand per version (how: `docs/app.md`).
- `Features/Calendar/` — Week, Month and List of the same workouts, one button toggling calendar and list; the list (`WorkoutListView`) holds every workout, done and planned, in training weeks around a line for today, searchable and filterable by sport or to multisport sessions, over lightweight `ActivityListItem`s (`ActivityList` in `Analytics/`).
- `Features/WorkoutEditor/` — the plan/template editor (`WorkoutEditorSheet`; strength exercises edited in place as `ExerciseEditorRow`s, supersets as sections, dragged within and across them, all prefilled from one `StrengthHistory`; a new session for today starts live from here), the single `ExercisePickerView` every exercise choice goes through, the recorded-sets corrector, the repeat settings (`RepeatSection`), and the workout library (`TemplateLibraryView`, a column beside the calendar).
- `Features/WeekPlan/` — the sheet that shows the coach's sessions for the free days to accept, opened from Up Next and the calendar's "+".
- `Features/LiveStrength/` — the live strength workout: a planned strength session done set by set in the app over the pure `StrengthSession`, saved by `DataSyncCoordinator.saveLiveStrength` as an `app:` activity folded into its plan; on iOS mirrored into a Live Activity (`WidgetShared/LiveStrengthAttributes`, drawn by the widget extension) and recorded as an Apple Health workout by `LiveWorkoutRecorder` (background time; heart rate from AirPods, else a Bluetooth sensor), whose heart rate the saved activity reads back.
- `App/SparkleUpdater.swift` (macOS only) — Sparkle auto-update for the Developer-ID build; the one SPM dependency that lives in `project.pbxproj`.
- `Features/Notebook/` — the Coach's Notebook: everything `CoachMemory` keeps, editable by hand through its mutators.
- `Features/Settings/` — `AppSettings`; `SettingsView`, the hub root, and its sub-pages (`ConnectionsView`, `PerformanceSettingsView`, `WeeklyTargetsView`, `AIModelSettingsView`, `NotificationSettingsView`, `DeveloperView`); `PrivacyDataView` (incl. "Export my data" and "Delete all my data"); cloud-AI consent gate.
- `AppIntents/` — Siri get/schedule/move/delete over the same plan CRUD, so a Siri write gets the identical validation and target push as a coach write.

## Design

UI work follows **`docs/design.md`** (the normative design system) — modern, compact, data-dense, "Silent AI", Apple's real Liquid Glass (`glassEffect`, not hand-rolled materials). Use the code-backed tokens/surfaces in `TriGenius/Shared/DesignSystem/`: `Theme.Spacing`/`Theme.Radius`/`Theme.Palette` and `.cardSurface()`/`.glassSurface(tint:)`/`.coachAccent(_:)` over magic numbers or raw materials. Content goes on the opaque `.cardSurface()`/`.contentCard()` layer; glass is reserved for the floating control/nav layer. Summaries are `SummaryTile`s; anything that leads somewhere carries a `Chevron`. (Accessibility intentionally deferred.)

## Conventions when extending

The goal is *TrainingPeaks for individual athletes with an AI coach* — this app is meant to grow, so favour maintainable, well-factored solutions over quick fixes. (The **Non-negotiables** above govern correctness, fallbacks, and dead code.)

- **Adding a tool**: define it as a JSON-Schema dict in a `CoachToolHandler` — it works for *both* backends automatically. Parameter names snake_case.
- **Adding a read source**: add a `DataSource` case, ingest it from `DataSyncCoordinator.sync(source:)` (activities always; performance + wellness only when it's the `metrics_source`, ingested *before* /activities so TL scores against present thresholds), rely on the deterministic source-filter dedup. The source-agnostic read tools surface it automatically — no new tool.
- **Adding a write target**: add a `WriteTarget` case, implement `WorkoutSyncTarget`, wire it into `WorkoutTargetFactory`. The single scheduling API and local-first plan flow stay unchanged.
- **Backend differences** belong behind the `LLMBackend` protocol, not in `CoachBrain` — keep the orchestrator source/backend-agnostic.

## Tickets (Linear)

Every bug and planned feature is a Linear issue (team `MAX`, project **TriGenius**), never a list or plan file in the repo. A multi-phase feature is a parent issue: its sub-issues are the steps, its acceptance criteria sit in the parent, and rules the code must keep go into the area's `docs/` file.

- **Triage is the inbox** for raw tickets, often German and rough. Some belong to **Splity**, a separate project: set its project and leave it in Triage untouched.
- **Refining** a TriGenius ticket: set the project, translate to English, label `Bug` / `Feature` / `Improvement`, title the defect or the outcome. Body: Bug → Steps / Actual / Expected; otherwise target behaviour, then the current state. Whatever the author left open becomes an **Open decision:** line. Stay faithful — no added scope, no guessed solution, no priority; name code only after checking it in the repo. Then accept it into Backlog.
- **Status:** the user moves tickets to Todo. Starting one → In Progress; it builds and the tests pass → In Review (the user reviews the UI). Only the user sets Done.
