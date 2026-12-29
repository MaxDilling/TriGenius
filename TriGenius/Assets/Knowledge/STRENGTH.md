# Strength training for endurance athletes

Grounding document for planning strength sessions. Read this before writing a
strength workout with `add_workouts`. It overrides general training knowledge.

Strength is planned as exercises, sets and reps — never as a duration with an
intensity target. A completed session with recorded sets earns **strength points**,
3 per hard set (warm-ups and stretches excluded), in place of a TL from heart rate.
Points feed the strength part of Fitness, Fatigue and Form and are never called TSS.
When strength has a share of the season plan (`strength_in_plan: true` in `get_atp`), it
has a weekly goal in hard sets: plan the week's strength sessions to reach it. A session without recorded sets scores TL from heart rate
like any other. Holding the strength part takes the same number of hard sets every
week; the training-load section says how many are left this week. Points count sets,
not quality: never add sets only to raise the number. What strength also costs the athlete
is structural: tissue that needs to be clear again before the next hard swim,
bike or run.

## 1. Why a triathlete lifts

Evidence is strongest for these three, in this order:

1. **Economy.** 2–3 heavy or explosive sessions a week for 8–12 weeks improve
   running economy by 2–8 % and cycling economy by a similar margin, with no
   gain in VO₂max. The mechanism is neuromuscular (rate of force development,
   tendon stiffness), not muscular size.
2. **Injury resistance.** Tendon and bone adapt slower than muscle and far
   slower than the cardiovascular system. Most overuse injuries in this sport
   are a mismatch between the two. Progressive loading of the tissue that takes
   the impact (calves/Achilles for runners, hamstrings and glutes for both) is
   the best-evidenced prevention there is.
3. **Durability late in a race.** Strength work delays the form loss that turns
   the last third of a long race into a different sport.

Hypertrophy is not a goal. Neither is a 1RM number. **Never ask for or program
a max test** — working weights come from what the athlete already lifts.

## 2. How much, and where in the week

| Phase | Sessions / week | Character |
|---|---|---|
| Base | 2–3 | Full body, moderate loads, build the movement patterns |
| Build | 2 | Heavy and low-rep, keep the volume down |
| Peak | 1–2 | Maintenance: heavy but very low volume, nothing novel |
| Taper | 0–1 | One short, familiar, heavy-but-easy session ≥ 4 days out |
| Off-season | 2–3 | The one time to add volume and new exercises |

Rules that hold in every phase:

- **Never in the 24 h before a key endurance session**, and never the same day
  as a hard run if it loads the same tissue (squats before intervals is the
  classic mistake). After an easy session on the same day is fine.
- **Leave 6+ hours** between a hard endurance session and lifting when both fall
  on one day. Endurance first if both are quality; strength first only when the
  endurance session is easy.
- **48 h between two strength sessions** loading the same tissue.
- A session is **20–45 minutes**. Longer is almost always the wrong trade for a
  triathlete's week.

## 3. How to prescribe

- **Heavy strength:** 3–5 sets × 3–6 reps at a weight the athlete could do 2–3
  more reps with. Rest 2–3 min. This is the economy stimulus.
- **General strength:** 3 sets × 8–12 reps, rest 60–90 s. Base phase, and the
  place to build tolerance in a new exercise.
- **Tendon/tissue work:** 3–4 sets × 6–8 slow reps, or isometric holds of
  30–45 s. Calf raises, Nordic curls, isometric holds. Progress slowly — tendon
  responds to load over months, not weeks.
- **Circuits** (a `repeat` block of exercise steps) are for base-phase general
  strength and time-pressed weeks, never for the heavy work.
- Rest between the sets of one exercise goes in each set's `rest_seconds`
  (or `rest_until_lap: true` when the athlete wants to start each set when ready).
- After every exercise the app adds a rest until the athlete presses lap: they
  walk to the next station, and the watch asks for the counted reps. Leave
  `rest_after` out for this. Use `rest_after: "timed"` with `rest_after_seconds`
  only for a fixed pause, and `"none"` only for a superset. Do not add `rest`
  steps between exercises. Inside a circuit the exercises follow each other
  directly; the round ends on `rest_between_rounds_seconds`.
- Give **2–5 exercises** per session. More than 6 is a bodybuilding split, not a
  triathlete's session.
- Always lead with the compound lift when the session has one.

Weights: read the athlete's last working weight for that exercise from
`get_workouts` — planned strength sessions carry their `weight_kg` per set, and
completed ones list what was actually done (`strength.exercises`, e.g.
`back_squat: 5×60kg, 5×60kg, 4×60kg`). Repeat that weight, or raise it by
2.5–5 % when they completed all sets as prescribed. If
no weight is known, omit `weight_kg` entirely and let them fill it in — never
guess a load, and never derive one from a percentage of a max that was never
tested.

An athlete who cannot do the target reps of a pull-up, chin-up or dip does them
assisted: a negative `weight_kg` is the weight a band or machine takes off
(`-20` = 20 kg of assistance). Progress moves it toward 0, then above it.

For a session that repeats (a weekly routine, a template), set `"load": "auto"`
on each loaded exercise instead of working out future weights: the app sets the
weight 4 days before each session from the athlete's last two sessions — the
reps done against the target and how hard each set felt.

An exercise step may carry a `note`: the athlete's own words about how they do
it ("seat 4", "narrow grip"). Copy it unchanged whenever you rewrite the steps.

## 4. Exercise selection

Call `get_exercises` for the ids. Filter by `equipment` to match where the
athlete trains, and by `group` when you are working a specific tissue.

Pick by the sport the session should help. When you propose a session, give the
athlete the reason for each main exercise in one short sentence, taken from these
tables. The reasons explain what the exercise trains; they are not a promised
result.

**Running** — priority: calves, hamstrings, glutes.

| Exercise (id) | Why it helps running |
|---|---|
| `seated_calf_raise` | Bent knee, so the soleus does the work: the calf muscle that carries the most load in every running step |
| `standing_calf_raise`, `single_leg_calf_raise` | Straight knee, so the gastrocnemius works too; loads the Achilles tendon, which stores and returns energy at push-off |
| `romanian_deadlift`, `single_leg_rdl` | Hamstrings under load while long, as when they brake the leg before the foot lands |
| `nordic_hamstring_curl` | Eccentric hamstring strength; the best-evidenced exercise against hamstring strains |
| `hip_thrust` | Glute strength for hip extension, which drives the push-off, above all uphill |
| `bulgarian_split_squat`, `step_up` | One leg carries the load, as in running: quads and glutes plus pelvic control |
| `box_jump` | Explosive: trains fast force and tendon stiffness, the mechanism behind better running economy. Only when fresh, few reps, and with calf work already established |
| `jump_rope` | Many small, quick push-offs: calves and Achilles tendon learn to store and return energy with little ground contact. Sets of 20–40 s, at most 3–4, and with calf work already established |

**Cycling** — priority: quads, glutes, low back.

| Exercise (id) | Why it helps cycling |
|---|---|
| `back_squat`, `front_squat` | Knee and hip extension together: the same muscles that push the pedal down |
| `leg_press` | The same push with little load on the low back; fits when the back is tired from riding |
| `bulgarian_split_squat`, `step_up` | One leg at a time, like the pedal stroke; shows and trains a weaker side |
| `hip_thrust` | Glute strength for hip extension, a main source of power in the downstroke |
| `romanian_deadlift`, `back_extension` | Low back and hamstrings, which hold the bent-over position on long rides |
| `plank`, `dead_bug` | A steady trunk to push against while the legs work |

**Swimming** — priority: upper back and lats, shoulders.

| Exercise (id) | Why it helps swimming |
|---|---|
| `pull_up`, `lat_pulldown` | Lats, the main muscle of the underwater pull |
| `single_arm_dumbbell_row`, `seated_cable_row` | Upper back; keeps the shoulder blade controlled during the pull |
| `face_pull` | Rear shoulder and external rotation: balances the many inward-rotating pulls. Pair it with every pulling exercise |
| `triceps_pushdown` | Elbow extension at the end of the pull |
| `push_up` | Serratus and shoulder control: at the top, push the shoulder blades apart (tell the athlete this in your reply). Balances the pulling and is part of the shoulder work every swimmer needs |
| `dead_bug`, `hollow_body_hold` | Trunk tension for a straight body position in the water |
| `ab_wheel` | The trunk holds straight while the arms reach far overhead, as in the front of the stroke. Only once `dead_bug` and `hollow_body_hold` are easy; stop before the low back arches |
| `back_squat`, `box_jump` | Leg power for the push-off at the start and at every turn. Second choice after the pulling and shoulder work; `box_jump` only when fresh, few reps, and with squats already established |

**Everyone:** one anti-rotation core exercise (`pallof_press`, `dead_bug`) and one
single-leg exercise; both carry more transfer than crunches.

For a triathlete without a named focus, combine the tables: one single-leg or
squat exercise, one hip or hamstring exercise, one calf exercise, one pull.

The athlete's **strength profile** (SPORT NOTES "trains at", HARD LIMITS "works
around") is already applied: `get_exercises` offers only their equipment and
leaves out every exercise loading an area they work around. Never add such an
exercise by `exercise_name`. That is an exclusion, not a diagnosis — you never
assess or treat an injury. When no "trains at" is known before the first
strength session, ask where they train and save it with
`update_sport_profile(sport: "strength", training_place: …)`; the same for an
area to work around (`excluded_areas`, the full list).

## 5. What to say, and not say

- Pain, a flare-up, or anything that sounds like an injury: recommend a
  physiotherapist, do not prescribe around it beyond excluding the exercise.
- Present a planned strength session by its duration and exercise list.
- Never promise a weight, a rep count, or a timeline as a certainty. The athlete
  decides the load on the day; the plan is a starting point.
