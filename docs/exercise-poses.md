# Writing an exercise pose

One entry in `TriGenius/Assets/Exercises/exercise-poses.json`, keyed by the exercise's `id` in `exercise-library.json`.
Nothing else is edited. The renderer handles depth, muscles (from Garmin's data), clothing and framing; you only
describe the movement. An exercise without a pose shows no figure, never a stand-in.

## World
Metres. Floor at y = 0. The figure faces +x, y is up, z is across the body, the near side (toward the camera) at z > 0.
**In hands, elbows, knees and feet z points outward from the body's middle on both sides**; a hand across the midline
has a negative z. These four are lists of one entry for both sides, or [near, far]. `cable`, `pads` and `tubes` use world z.
Angles are degrees from +x, counter-clockwise: 0 = +x, 90 = up, 180 = −x.

Body: torso (pelvis → shoulder line) 0.5, shoulder line → head centre 0.222, upper arm 0.3, forearm 0.33,
thigh 0.44, shin 0.44. Shoulders at z ±0.172, hips at z ±0.1. Trunk about 0.11 thick front and back of the spine.
Ankle 0.08 above the sole. Longest arm reach 0.63, longest leg reach 0.88.

Elbows and knees are computed (IK). You never give them, only the side they bend to.

## Fields
- `tempo`: seconds [first key → last key, hold, back to the first key, hold]
- `prop` (optional): "barbell" (along z, centred between the hands), "dumbbells", "dumbbell" (near hand only),
  "goblet" (one dumbbell upright between both hands), "kettlebell" (held by both hands, 0.075 or less from the middle;
  the ball hangs 0.17 beyond them in line with the forearms), "trap_bar" (a hexagon around the legs, grip along, hands at z 0.28 to 0.35),
  "ab_wheel" (a wheel between the hands, both on its axle: hands at y 0.09, grip across), "jump_rope" (a loop from hand to hand
  that turns once around the body from the first key to the last, overhead at both and under the feet halfway: the jump
  peaks in the middle key, the last key equals the first and `tempo` is [turn, 0, 0, 0])
- `elbow`, `knee`: direction [x, y, z] the joint bends to
- `contacts`: what must touch through the whole rep: "feet:floor", "near_foot:floor", "far_foot:floor",
  "near_foot:bench", "far_foot:bench", "near_shin:bench", "far_shin:bench", "near_hand:bench", "far_hand:bench",
  "back:bench", "bar:hips", "hands:bar" (the pull-up bar). Allowed: gap 1.2 cm, pressing in 1.2 cm (back, shin 2 cm).
- `grip` (optional): direction of the handle in the fist: "across" (z), "along" (x), "up" (y),
  "neutral" (square to the forearm, thumb up: a hammer curl). Default: across for
  barbell, pull-up bar and cable, along for dumbbells. It must never run parallel to the forearm.
- `yaw`: the camera's turn in degrees: 30 = from the side and slightly behind (the default choice), −30 = slightly from
  the front. Stay within ±20…50; ±75 only for movements to the side (a lateral raise). The check wants at least half of
  the primary muscles the best angle would show
- `handles` (optional): true puts a short machine handle in each fist
- `keys`: 2 or more keyframes, evenly spaced over the rep, blended on a smooth curve. A blend between two keys is
  almost straight: a hinge or an arc needs keys in the middle (3 to 5 keys). Every key has the same fields.

Equipment, all optional:
- `bench`: {x, top, half_length, half_width}; a level pad 0.09 thick with legs. x = centre, top = height of the surface,
  half_length along x, half_width along z.
- `pullup_bar`: {x, y}; a bar along z with a post at z ±0.62
- `cable`: {"pulley": [x, y, z], "hand": "both", "near" or "ankle"}; the cable runs to a handle in the hand(s) or a cuff on the near ankle.
  `"handle"` (optional): "strap" is one D-handle both hands close around, one over the other (hands at z 0.037), "rope" a
  rope whose ends part with the hands; otherwise a straight bar through the hands
  The column under the pulley is drawn for you. The cable must run free of the body and the arms through the whole rep:
  place the pulley far enough in front of the figure. Two hands on one handle need 0.1 between them
- `band` (optional): true puts an elastic loop around both ankles
- `landmine` (optional): [x, y, z], the floor end of a barbell that ends in the near hand; its handle direction follows the
  bar. The bar has one length: every key's hand is equally far from this point
- `pads`: blocks {center [x, y, z], half [x, y, z], angle, on}; `on` "torso", "feet", "knees", "near_knee" or "far_knee" makes it ride along
  (center then relative to the pelvis as [front, along, z], to the ankle as [forward, up, z], to the knee as [x, y, z];
  only near_knee and far_knee also follow the knee sideways, z outward from it)
- `tubes`: metal tubes {from, to, r}. At most 12 blocks (a bench counts as 5) and 16 tubes (a cable counts as 4, a pull-up bar
  as 3, handles as 2)

## A key
- `torso`: angle pelvis → shoulders. 90 = upright, 0 = bent over to horizontal with the head at +x, 180 = lying on the
  back with the head at −x. The chest points to (torso − 90)°: at 90 to +x, at 0 down, at 180 up.
- `twist` (optional): degrees the shoulders turn against the pelvis; + turns the chest toward the near side
- `lean`, `curl` (optional): degrees the spine bends evenly between the hips and the shoulders, the hips staying level:
  `lean` to the side, + toward the near one; `curl` rounded forward. `torso` is then the direction at the pelvis, the
  shoulders point `curl` degrees further forward. `curl` is for crunches and stretches, a loaded back stays straight
- `shrug` (optional): metres the shoulders are pulled up, at most 0.06
- `roll` (optional): degrees the whole body, feet included, turns around its spine; + turns the front toward the camera.
  With `torso` 0 and `roll` 90 the figure lies on its far side with the near one on top. Hands and feet stay where they are given
- exactly one of
  - `pelvis`: [x, y], or [x, y, z] when the body moves sideways (z in the world, toward the near side)
  - `shoulders`: [x, y] of the shoulder line, the pelvis follows from `torso`; or just [x]: the height is computed so
    that the upper back rests on the bench. For a bench that carries only the upper back, x = the bench edge
    (bench.x + half_length).
- `head`: angle shoulder line → head, at most 50° from `torso`. Lying on the back, less than `torso` tucks the chin.
- `hands`, each one of
  - {"at": [x, y, z]} in the world: the middle of the fist, where the bar or handle passes through
  - {"hang": [dx, z]}: straight down below the shoulder, z outward
  - {"hips": [along, z]}: holding a bar resting on the hips; its height is computed. along 0.08 is the hip crease
  - {"back": [along, z]}: holding a bar resting on the upper back; its distance is computed. along 0.45 is a squat bar
  - {"trunk": [front, along, z]}: fixed to the turned trunk, for hands held at the chest
  - {"bar": [z]}: on the pull-up bar; z = half the grip width, 0.3 is a normal overhand grip
  - {"palm": [x, y, z]}: flat hand pressing down, fingers to +x. Give y = surface height + 0.03; the surface must reach 0.15 past x
- `feet`, each one of
  - {"ankle": [x, y, z], "pitch", "toe_out"}: pitch 0 = flat with the toes at +x, −40 = toes pointing down
  - {"ankle": [0, 0, z], "kneel": "bench" or "floor"}: shin lying on the surface, toes at −x. The knee is placed 0.44 from the hip,
    so the hip must be less than 0.49 above the surface; the thigh is vertical at 0.49.

## Working
1. Think through the real movement first: what is fixed, what moves, where are the joints at the start, middle, end.
2. Write the entry and run the check, which holds every pose to its geometry (`PoseCheck`: nothing passes through
   anything, contacts hold, targets are reached, no part jumps) and its camera:
   `xcodebuild test -project TriGenius.xcodeproj -scheme TriGenius -destination 'platform=macOS'
   -only-testing:"TriGeniusTests/everyPoseIsSound(id:)" -only-testing:"TriGeniusTests/everyPoseShowsItsMuscles(id:)"
   -only-testing:"TriGeniusTests/everyBundledPoseDecodes()" -allowProvisioningUpdates`
3. `Scripts/pose-sheet.sh <id>` draws it into one PNG and prints the bend of elbows and knees at every key, 0° = straight:
   a straight arm is under 20°. The chin is 0.07 in front of and 0.07 below the head centre.
4. The check proves geometry, not good form. Compare your angles with how the exercise is really done, and look at the
   sheet. Every pose is reviewed by eye before it ships — in motion under Settings → Developer →
   Exercise Animations.
