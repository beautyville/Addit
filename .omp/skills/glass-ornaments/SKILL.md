---
name: glass-ornaments
description: Addit's house style of raymarched 3D glass ornaments instead of glyphs — the shared GlassRoom lighting rig, PlasmaOrb/GlassLogo/AccessIcons, the playing-track globe (GlobeBeatOrb — a wire globe rippled by drum hits read off the audio output, around a plasma core in the album's colours, seen from the eye at the row's place on screen; the fluid orb PlasmaBeatOrb before it, kept unused), still-rendered UIMenu icons (MenuIcons.metal + MenuIconRenderer), scroll-driven motion via ScrollOffsetBox/ScrollTorque, and Liquid Glass that has to move every frame (GlassDisc). READ THIS before adding or changing an ornament, a menu icon, GlassRoom.h, the playing-track globe or its drum detector (GlobeBeatOrb, Globe.swift, Globe.metal, TransientDetector, AudioTransients), the unused fluid orb (PlasmaFluid.metal, PlasmaFluidSim), anything reading the scroll offset, or Liquid Glass on something that moves every frame.
---

# Glass ornaments (Addit)

Where another app would use an SF Symbol, Addit usually uses a small raymarched
object. These are the rules that keep them a set and keep them cheap.

## Raymarched glass

**Raymarched glass** (`Shaders/`, auto-added by the synchronized file group):
`PlasmaOrb.metal` (toolbar bauble) and `GlassLogo.metal`'s local-storage slab
share the lighting rig in `GlassRoom.h` — keep the room, film and tone map
there so the ornaments stay a set. `GlassLogo.metal`'s **brand marks** are the
other deliberate exception (2026-11-11, replacing the app's approximations at
the user's ask): Google Drive's and OneDrive's own logo files made solid — the
same solids as hollowpoint.tv/addit's Fig. 4 — as half-clear plastic painted
with the files' gradients, under a camera-fixed room and no tone map, because
square on they must be the logo's exact outline and colours. Their outlines
and paint are generated (`GlassLogoData.h`, by `tools/glasslogo/bake.py`;
never hand-edit), and `tools/glasslogo/check.sh` checks them head-on against
the files — run it after touching either. A live `colorEffect` gets
`position`/`size` in points, so anything sampled per pixel needs the display
scale passed in. Scroll-driven motion is shared too:
`ScrollTorque` owns the velocity-derived twist, each view derives its own
orientation from the offset. Brand marks *rock*, they don't spin, and rest
square on at the top of the content: they turn from `ScrollOffsetBox.scrolled`
with both sines through zero there (2026-11-12; from `value` they started ~30°
turned and ~8° tipped) —
`AccessIcons.metal` (globe / hazard plate / chrome chain, on the Access sheet)
follows that too, the turning globe being the deliberate exception.
`Eyeball.metal` (the tracking button, `EyeOrnament`) is the deliberate
exception to the glass look: an anatomical model, asked for as "medical grade"
(2026-10-07). Real proportions — a separate corneal sphere through the limbus
over a recessed iris disc seen *through* it, refracted, so the iris has
parallax — a blue stroma, meridional conjunctival vessels (ridged noise in
around-the-gaze coordinates; plain 3D ridges close into loops and read as
crazed porcelain), the optic nerve at the back, and a **neutral** studio room
rather than `GlassRoom`'s coloured ones, since colour cast reads as a toy. It
still takes `softbox` and `glassTonemap` (whites fed well over 1, or the roll-off
greys them). It has a home position, so it turns from `ScrollOffsetBox.scrolled`
— measured from the top of the content — not from `value`, which rests at minus
the top inset (~−140pt; turned the eye ~90° away). Rests ~10° right. Turns at a third
of the orb's rate; a flick tips it and widens the pupil. `renderEyeball` sits beside the
stitchable entry so it can be rendered on a Mac, as `tools/ripplepreview` does.

## 3D ornaments instead of glyphs

**3D ornaments instead of glyphs** is the house style, and it comes in two
deliveries. *Live* (a shader view under `TimelineView`) wherever the app draws
the surface itself — the Access sheet. *Still* wherever UIKit draws it: a `Menu`
becomes a `UIMenu`, whose icons are `UIImage`s with no SwiftUI host to run a
`colorEffect`, so a live shader in a menu is impossible, not merely slow.
`MenuIcons.metal` + `MenuIconRenderer` are that second path — one compute
kernel, rendered offscreen 3×3-supersampled into a `UIImage` the first time any
icon is asked for, all thirteen in one command buffer. Being still buys the
pose: each model is turned to the one angle that names it.

Two rules when extending the set: give `MenuIcon.label` the SF Symbol you
replaced as its `fallback` (it is what a device with no render shows), and mark
menu images `.alwaysOriginal` or `UIMenu` template-tints them flat. Provider
rows reuse `GlassLogo.metal`'s real brand marks through that file's own
`glassLogoKernel` — never model a second cloud. `tools/iconpreview` runs both
kernels on macOS and writes a contact sheet, including a row at the true 20pt
delivered size, which is the only row that decides whether a model works.

## The playing-track globe

The playing track's mark in an album's tracklist (`GlobeBeatOrb`, in
`TrackRow`; 2026-12-10). A wire globe — its outline, and five meridians and
five parallels across its near face — in **the weight and grey of the track
numbers**, around a small **core of plasma in the album's colours**, its
lines **rippling like a liquid's surface** when the music hits. It reached
this in four rounds the same day, each at the user's ask: three wire rings
that swung, nodded and spun ("a sphere that is just 3 perpendicular
circles"); then flat, 24pt, squashed by hits and never turned, seen from a
real eye ("completely monochromatic… never spin… more realistic"); then this
("more of a globe, like give it 2 lines either side of the middle for each
axis… a small glowing orb on the inside… more of a ripply fluid plasma
effect" — the squash read as "this bouncy ball effect"). What each round
threw out stays out unless asked: depth shading, any turning, the squash,
the big tilt.

**The lines** (`GlobeLines`, `Utilities/Globe.swift`): in the globe's own
frame — X right, Y up (the poles), Z straight out of the glass — the outline
is the ring around Z, and the rest lie on the face toward the glass: the
middle meridian and the equator, and two more of each either side, placed to
cross the middle a third of the radius apart, as evenly as a globe icon's.
**Only the near face is drawn**, as on a globe icon: drawn through, nearly
every line has its far twin a point or two off it, and the face reads as a
mesh. A bonus: seen from above the parallels curve one way and from below the
other, so — though monochrome — up reads differently from down. The wire is
Inter Regular's 12pt stem (1.08pt, measured off the font — '1', '0', 'l' all
1.05–1.09), an `@ScaledMetric(relativeTo: .caption)`, in
`UIColor.secondaryLabel` (the numbers' `.secondary`) for the scheme and
contrast; every pixel takes its distance to the nearest chord, so crossings
don't double up.

**The ripples** (`GlobeMotion`): every hit starts a train of waves running
over the surface at 3.6 rad/s (the near face in under half a second), crest
to crest 0.85 rad, about one swell either side of its middle, dying away with
a 0.55 s e-folding. The lines ride it as floating things ride water: round in
little loops, up off the surface (70%) and along it — along is what shows on
the face, where up is toward the viewer; up is what shows at the outline.
A kick's ripple starts at the middle of the face, out of the core, and runs
to the outline as a ring; a snare's lands 35–70° off to the side; a hat's is
a fleck; and while it plays, faint ones keep landing every 0.2–0.4 s, more
and stronger the louder it is, so it's never quite still. Heights: a kick's
up to a tenth of the radius (just over a point at 24pt, a third of the way
between lines). **At a 0.5 rad wavelength (the first cut) the lines kinked
like scribbles** — a ripple as steep as it's tall — and an outline sampled
at 64 chords let the ends of lines poke past it as a ripple carried both; it
has 112. Reduce Motion: no ripples, no swirl, the core's flare kept.

**The core**: a ball 0.42 × the globe's radius at its middle, behind the
wire: three bands of sines, each bent by another, drifting over its surface
(`globePlasma`), between the album's two colours (`PlasmaOrbColors` from
`CoverColor.palette`, read on the album page as the fluid orb's were —
`readOrbColors`), deeper toward its edge, a hot spot in its middle, flaring
on every hit (`heat`), swirling faster when loud or just struck; in dark mode
a glow past its edge in the first colour. Paused it greys and stops.

**Where it faces: the globe never turns; only the eye's line to it does.**
X right, Y up, Z out of the glass, always — seen from an eye in front of the
middle of the screen, 32 cm away (about where people hold a phone to read;
1930pt at an iPhone's 0.166 mm a point) (`globeOrientation(seenAt:)`, a
look-at from the eye to the globe, orthographic from there). High on the
screen it's seen from below, low from above, and — sitting left of the
middle, where the numbers are — a little from the left: rows 100–780pt down
on an 874pt screen are seen ~10° from below to ~10° from above, 5° from the
left. The place on screen is read without SwiftUI, which was the user's
condition ("make sure this does not fuck up the scroll at all"): the view
finds the nearest `UIScrollView` (the tracklist's) and key-value-observes its
`contentOffset`; each change converts the view's centre to the window and
hands over its offset from the window's middle, when it's moved a point. In
the simulator: 44 changes in a drag, 8–12 µs each on main (`[Orb] scroll:`).
Not `onGeometryChange` in `.scrollView` space, nor the page's scroll handler —
the page's body is the whole List. Reduce Motion faces it straight ahead.

**Its frames** (`GlobeFrameLoop`, `GlobeRenderer`): on a thread of their own
with their own display link, as the fluid orb's were and for the same reason
(below); the main thread only hands each view's state over (`GlobeTarget`)
behind a lock, and wakes the thread only if it had stopped (a count of the
hand-overs settles the race with it stopping). A frame is all GPU: a compute
pass (`globeCarry`) carries the 443 points of the lines with the ripples and
projects them — one threadgroup a line, which also reduces that line's box —
then one triangle over the canvas whose pixels skip the lines whose box is
nowhere near. The CPU's part is the ripples' few dozen numbers. **Carrying
the points on the CPU cost ~1 ms a frame in the simulator's Debug build**
(Swift's unoptimised numeric loops; 0.17 ms at -O); on the GPU, the globe's
thread spends 0.34–0.45 ms a frame in all there, and the GPU 0.16 ms on the
Mac at 90 px. While it plays the core swirls, so every frame draws; paused,
the ripples run out and the core greys, and once settled and handed nothing
new for 0.4 s it stops its link — frames are compared by their inputs
(`GlobeFrame`, Equatable), so a still globe draws nothing new while a scroll
wakes it.

**Checking it**: `tools/globeorb/preview.sh` runs the app's own `Globe.metal`,
`GlobeMotion` and `globeOrientation` on the Mac and writes `globe-poses.png`
(24pt beside a mocked row, at five places down an 874pt screen, both grounds,
two albums' colours) and `globe-hits.png` (at 2×, every 1/30 s: a kick, a
snare and a busy bar), and times the GPU and the CPU's part.

### The fluid orb (2026-12-04 to 12-10; kept, unused)

`PlasmaBeatOrb` and everything only it uses — `PlasmaFluid.metal`,
`PlasmaFluidSim`, `OrbFrameLoop`, `tools/plasmaorb` — are still in the
project, drawn nowhere: kept while they were uncommitted, then committed with
the globe on 2026-12-10, so deleting them now loses nothing git doesn't have.
Its colours outlived it: `PlasmaOrbColors` and `CoverColor.palette`, read on
the album page (`readOrbColors`), light the globe's core. What follows is how
it worked.

It replaced the 6×6 pixel meter at the user's ask: "a plasma orb… fully fluid
simulation… kick-like transients spread it horizontally, snare-like
vertically… cutting edge of efficiency and beauty". A drop of the toolbar
orb's glass — `PlasmaFluid.metal`'s `plasmaRoom` is `PlasmaOrb.metal`'s room —
with plasma inside, simulated as a real fluid and struck by the drums. Paused,
it settled and greyed and its display link stopped.

**Where it sits** (same day, at the user's ask): in place of the playing
track's number, **centred on the number's own text** — `TrackRow` lays the
number out `.hidden()` (so the 24pt column and the row keep their measure)
and puts the orb in an `.overlay` on it, which centres on the text itself,
over a "1" or a "23", not on the column. A 40pt box (twice the meter's 20),
drawn on a 96pt canvas (`canvasRatio` 2.4, which `bodyRadius` 0.375 is
tuned to: the drop at rest is 0.9 × the box). It spills past the row; it
takes no touches. (The numbers are `.uiCaption` again; they were the
titles' size for an hour.)

**Its colours are the album's**: `CoverColor.palette(from:)` — the accent
`accent(from:)` always picked (hue bins scored on area and saturation), and
the next most vibrant hue ≥45° from it (or the accent turned 40° on a
one-colour sleeve) — read off main on the album page whenever its cover
lands (`readOrbColors`), and turned into glows by `PlasmaOrbColors(primary:
secondary:)`: kicks in the first, snares in the second, the drop's body a
deep shade of the first; each saturated and evened out in luminance (a yellow
doesn't blaze, a navy doesn't sink). The body isn't turned toward the second
hue the way the standard violet sits between magenta and cyan — orange to
teal runs through olive. The shader's room is lit in the same three
(`OrbStyle.kick/snare/body`); `.standard` is the toolbar orb's set, for a
colourless cover. The harness's `orb-album-*.png` sheets show two albums.

**It runs on its own thread** (`OrbFrameLoop`): a `CADisplayLink` on a run
loop of its own; reading the hits (the detector runs as they're read),
stepping the fluid, `nextDrawable()` and drawing all happen there. The main
thread only hands each view's state over (`OrbTarget`, behind a lock) and
asks it to wake. On the phone the frame cost main ~1 ms, two-thirds of it
waiting for a drawable. So the sim, conductor, detector and feed are all
`nonisolated` (the target's default isolation is `MainActor`), and
`AudioTransients` is a locked feed: installed on main, read on the frame
thread. Never touch a `UIView` from that thread — the target carries the
`CAMetalLayer` and plain values.

**The fluid** (`PlasmaFluid.metal`, `PlasmaFluidSim`): stable fluids on an
88² grid over the 96pt canvas (a hit throws the drop clear of the box
without moving any layout). The drop is a phase
field held together by **gravity toward the centre in proportion to the
phase** — a central pull alone is a gradient the pressure solve cancels, so
scaled by the phase it acts only where the drop isn't round, and a stretched
drop falls back and sloshes. **Surface tension was tried first and is the
wrong tool here**: explicit CSF on an 88-cell grid is only stable under
~0.5 ms steps, and at 60 Hz the drop shattered into speckle. Damping is thick
outside the drop and thin inside it, so it settles in a few swings while the
swirl inside lives on; vorticity confinement is inside-only. A hit is two
jets out along its axis toward the drop's edge (incompressibility draws fluid
in along the other axis: two lobes and a waist), each carrying the hit's
colour (the kick colour or the snare colour) and a flash. **The pressure solve is one
dispatch**: a single threadgroup holding the whole grid in threadgroup memory
(88² floats = 31 KB of 32 — why the grid is 88, not 96), red-black SOR, 10
sweeps warm-started. As 28 Jacobi dispatches it was most of the frame. A
frame is ~0.13 ms of GPU to step and 0.03 to draw at 288 px (Mac,
`tools/plasmaorb`).

### The drum hits (the globe's now, the fluid orb's before)

**The hits** (`TransientDetector`, `AudioTransients`): never the analyzer's
FFT tap — node taps deliver 100–400 ms at a time, so every hit would land
late. Samples come off the engine's output unit by **render notification**
(`AudioUnitAddRenderNotify` on `engine.outputNode.audioUnit`), every render
cycle, with the host time the buffer plays at; the notification writes a
lock-free ring (`TransientTap`: no allocation, locks or refcounting on the
render thread — `_withUnsafeGuaranteedRef`), drained on main each frame.
Adding the route's `outputLatency` makes every hit's time when it's *heard*,
so the orb is in sync on the speaker, Bluetooth (~0.2 s) and AirPlay (~2 s).
Three biquad bands, power every 128 samples, an onset where a band jumps
above its own envelope by more than the song usually jumps. The per-sample
work (filters, power sums) is vDSP over whole buffers (`BiquadCascade`):
Accelerate is optimised in a Debug build too, so the detector costs 0.009 ms a
frame there, not the 0.098 a Swift loop per sample did (Mac, -Onone). It's a
class because its filters' state is. What it took to be right, each from a
failure in the harness:
- **The kick band's power is smoothed over most of a cycle** (6 ms): a
  2.7 ms step is a seventh of a 55 Hz wave, and its power swung ±10 dB with
  the phase — each swing a "kick".
- **Hysteresis**: a band must fall below half its threshold before firing
  again, or the tail of one hit fires a second when the refractory ends.
- **Snares are judged in linear power, not dB**, against what the kick and
  hat bands gained around them: the hat band starts from near silence and
  jumps 50 dB on anything, so a dB comparison threw away every snare that
  landed with a hat. A snare must bring 1.4–5.5 kHz half of what arrived
  above 8 kHz and a fifth of what a kick at that moment brought its band,
  and still be within 20 dB of its peak 18 ms later (a beater click is gone
  in under 10). It was 9 dB until the mix test: a struck snare's crack alone
  falls 10–15 dB in 18 ms, and half of Logic's sampled snares read as clicks.
- **A kick must bring its band at least 0.3× what the snare band gained**
  in the 12 ms around it: a snare's shell and room carry plenty below
  130 Hz, and on drums alone a quarter of the "kicks" were snares.
- **The kick band's envelope rises in 20 ms**, so a swelling bass (a
  dubstep wobble) stays under it and only a kick's few-ms rise clears it.
- **Kick minimum jump 4.5 dB** (was 5.5): over a held bass note a kick only
  adds 3–5 dB. On the phone (2026-12-04) 5.5 gave ~0.5 kicks/s across real
  songs, some nearly still; 4.5 trades six points of precision for seven of
  recall. The adaptive half of the threshold (`spread`) almost never binds —
  the minimum is the dial.
- Hits are timed where they cross the threshold (the kick band's delay,
  calibrated against the harness, taken off).

Known and left: a soft kick on top of a sustained bass note barely rises
(missed); hats under an open hat are missed (they only glint); a long 808
boom on every beat (each kick lands on the last's tail) isn't seen at all;
and bass notes read as kicks, strums and keys as snares — the backing alone
fires ~1.4 "kicks" and ~1.2 "snares" a second. Band energy can't tell a kick
from a bass note within the few ms it has; the orb moves with them, in time.

**What didn't beat it** (2026-12-04): a classifier learned from labelled
mixes — logistic and a small MLP over eight bands' jumps, rise shapes and
levels, then with spectral flux (mean, median and share of bins rising) from a
1024-point FFT — cross-validated on unseen songs at kicks F≈55–58 and snares
F≈30–37, against the hand-built rules' F≈66 and F≈44. The rules stayed.

**Checking it**: `tools/plasmaorb/preview.sh` scores the detector against a
synthetic loop with known hits and decoys (bass, pad, guitar stabs, a beater
click, hats bleeding into the snare band) — 8/12 kicks (the four misses are
the buried soft ones), 8/8 snares, no false hits — runs it over any audio file
given (Logic's drum loops in `~/Music/Logic Pro Library.bundle/…/Drum Loops`
are real kits), then runs the app's own `PlasmaBeatConductor` and sim over the
loop and writes contact sheets at the true 3× size on both grounds, and times
the GPU.

`tools/plasmaorb/mixtest.sh` is the one that says how *well* it does: real
sampled kits (Logic's Drum Kit Designer kits at every velocity, and the 808)
played in seven styles' patterns over Apple Loops stems of seven songs —
never their drums — drums-forward and buried, raw and loudly mastered: 28
mixes whose every hit is known, then the drums alone and the backing alone.
It prints, per kind, the share found (R), the share of what was found that
was real (P), timing, and where the false ones came from. Now: kicks R74 P59,
snares R62 P34, hats R94 P99 in the mixes; R82 P88, R65 P64, R94 P99 on the
drums alone. Run it before and after any change to the detector. What it took
to be a fair test, each a fake result first: drums laid 50 ms off the backing
made every downbeat's bass note "a kick" and pushed the real one into the
refractory; a consolidated kit file's "hits" include rolls and flams whose
loudest strike is seconds after the first (kept now: one clean strike each);
and a drum machine's kick cuts the last one off (choke), or long booms pile up.

On the phone, `[Orb]` logs (DEBUG) say whether the output hook installed, how
early hits reach the queue before they're heard (negative = shown late), what
the globe was struck by every 4 s and what its frames cost its thread (waiting
for a drawable, and the rest), and — every 4 s of scrolling — what following
the scroll cost main (`[Orb] scroll:`). The fluid orb's frames, on the phone,
were ~1.0 ms, of which ~0.66 was the wait for a drawable — on main, until a
split like this showed it and the frames moved to their own thread. Read the
split, don't guess.

## Scroll-driven ornaments

The library's toolbar orb and brand mark follow the scroll through
`ScrollOffsetBox` (`ScrollTorque.swift`), an `@Observable` box, and **the screen
that owns the box must never read `value`**. As a `@State CGFloat` it made
`LibraryView.body` — two filtering passes over every album, each a SwiftData
read — a dependency of the scroll, re-run every frame. Reading it inside the
ornaments puts that dependency where the value is used. In the library's
grid the box is fed by the label host (`revealsLibraryLabels`), not
`tracksScrollOffset`: a label growing on a row above the visible ones moves
the scroll view's offset to keep the screen still, and `value` leaves those moves
out, handing them back a quarter of the scroll's pace (`follow(_:shifted:)`),
so the eye is home again at the top. Fed raw, the orb would snap ~25° per
label and its twist read a flick (`skill://library-screen`). These two keep moving in
Low Power Mode — settled; they're small, they're the app's signature, and the
box is what made them cheap. `GlassRim`'s gyro highlight is the one that holds
still there (`PowerState.shared.isLowPower`), because there can be a screenful
of them — it was on every library cover until 2026-10-01, and is on every
folder tile still: it *doesn't read* the gravity in that state, so it stops
being invalidated rather than merely stopping moving. Covers now wear a still
hairline of their own (`AlbumArtworkThumbnail.edge`).

The **playing-track globe** reads the scroll without the box or any SwiftUI:
it key-value-observes the tracklist's `UIScrollView.contentOffset` from its
own `UIView` and converts its centre to the window (see "Where it faces",
above) — microseconds a frame on main, and no view's body involved. Reach for
that when something drawn off the main thread needs its place on screen.

The **album page's bar** picks up from the scroll (`AlbumScrollChrome.swift`):
once the header's shuffle and play are under the bar, a cover thumbnail on the
bar's glass (as the library's centre menu is) appears, which scrolls back to
the top. **Anything that appears in a bar mid-scroll has to cost nothing on
the frame it arrives** — the album title in the bar once, and this cover at
first, both lagged there. Two rules make it free: the flag lives in an
`@Observable` object (`AlbumChrome`) that only the button reads, never in
`@State` on the page, whose body is the whole List; and the toolbar item is
always present at a fixed size with only its content fading in — adding an
item reconfigures the bar (~120 ms, per the folder zoom). And it's drawn,
at 1.1% opacity, from just after the page settles: at 0 a layer isn't drawn at
all, so its glass and its texture were set up on the frame it first appeared —
which lagged the first arrival only. The threshold is
computed in `onScrollGeometryChange`'s transform. Tried and reverted
(2026-10-09): folding the header away as the page scrolled (a List row
changing height every frame was choppy), copies of shuffle and play in the
bar, and the button rebuilt in UIKit (`UIGlassEffect`, shown by a Core
Animation spring, its flag observed by no view). Profiled in the simulator,
that version took the first arrival's extra main-thread work from +28 ms to
nothing — a SwiftUI update in a bar item's hosting view makes the bar
re-measure itself (`_layoutHeightsForNavigationItem`) and the navigation
controller recompute the page's insets — but it was reverted at the user's
ask, so the remaining first-arrival lag is known and lives there.

## Liquid Glass that moves

SwiftUI's `glassEffect` is re-resolved — shape bounds, its container's, the
material — on every frame its transform changes; counter-rotating a jiggling
badge back upright, so only a translation was left, cost just as much. One
moving glass button is nothing; a screenful of them, moving every frame, is
not: the library's arrange-mode delete badges ride each card's jiggle and were
a third of that mode's main-thread time. Glass that has to move with
per-frame motion is UIKit's (`UIGlassEffect` in a `UIVisualEffectView`, see
`GlassDisc` in `LibraryArrange.swift`): moved by a transform, it's a layer
moving, and the glass is the render server's business. It renders and fades
like SwiftUI's; it just doesn't respond to touches it doesn't receive, so give
its button a press style.
