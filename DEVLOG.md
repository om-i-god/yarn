# yarn — devlog

A running design log, written from the project's current state (v1.3) rather
than as a dated release history. The repo carries a single commit
(2026-05-07, "yarn v1.3 — live-buffer granular sampler for norns"), so the
notes below describe how the code stands now and the reasoning visible in it,
not a blow-by-blow chronology.

## The idea

yarn is a **live-buffer granular sampler** for norns. There is no file loading
and no sampler in the load-a-wav sense: live input is continuously written into
a 30-second circular buffer, and six independent grain voices read back out of
that same buffer. The fiber-arts vocabulary is the conceptual hook and runs all
the way through the code — the voices are **bobbins**, their parameters are
**weight**, **tension**, **twist**, **length**, **density**, **scatter**, the
one-shot trigger is a **stitch**, and the fade-out gesture is a **drop**. The
header comment states the metaphor plainly: input feeds the buffer and the six
bobbins "weave it back into cloth."

It is a single audio path with no MIDI, no pitch tracking, and no clock-locked
sequencing — `engine.name = "Yarn"` and the Lua file never touches `clock`
beyond two free-running housekeeping loops. The instrument is something you
play continuously into and shape, not something you trigger in time.

## Signal flow

The whole chain lives in `lib/Engine_Yarn.sc`:

```
input → yarn_rec (RecordBuf, 30s mono buffer) → 6 × yarn_grain → yarn_crush → out
```

- **Recorder** (`\yarn_rec`): sums the stereo input to mono, scales it by
  `rec_lvl`, and writes it into a `bufDur * sampleRate` mono buffer via
  `RecordBuf` with `loop: 1` — a true circular buffer. `bufDur` is a classvar
  set to 30. The `rec_on` argument gates recording, and that gate is also
  multiplied into a `Phasor` so that a normalized record-head position can be
  published for the screen.
- **Amp tracker** (`\yarn_amp`): an `Amplitude.kr` on the input, written to a
  control bus purely so the screen can draw an input meter.
- **Six grain streams** (`\yarn_grain`): allocated in a tail group as an
  `Array.fill(numBobbins, ...)`, all reading the one shared buffer and summing
  to the engine output. Each starts at `level: 0` (silent until you give it
  weight).
- **Master crush** (`\yarn_crush`): a single in-place SynthDef placed at the
  tail of the engine group, so it processes the combined output of all bobbins.

The recorder and amp tracker are placed at the head of the group, the grains in
a tail group after them, and the crush after that — ordering the in-place
processing correctly so crush always runs last.

## The bobbin as a continuous cloud, not a one-shot

The central design choice is that each bobbin is a **continuous grain stream**,
not a triggered sample player. `\yarn_grain` runs an `Impulse.kr(density)` that
fires grains forever; the bobbin is always sounding (once it has weight), and
you sculpt the texture by moving its parameters. This is what makes the
"weaving" metaphor literal — six clouds of grains pulled continuously out of the
live buffer.

Each grain reads its parameters per-trigger using `TRand.kr(..., trig)`, so all
the jitter and probability decisions are re-rolled on every grain:

- **position** plus **twist** (position jitter): the grain reads from `position`
  scattered by `position_jit`, clipped to the buffer.
- **stutter**: with probability `stutter`, the grain ignores `position`
  entirely and jumps to a fully random point in the buffer (`Select.kr` between
  the smooth position and a random one). This is a glitch surface — a knob that
  shreds continuity into scattered fragments.
- **reverse**: with probability `reverse`, the grain's playback rate sign flips
  (`(doReverse * -2) + 1` yields ±1), so a fraction of grains play backwards.
- **rate** (driven by tension) plus rate jitter, **size** (length) plus size
  jitter, **pan** plus pan jitter — all per-grain.

The stutter/reverse design is worth calling out: rather than a mode switch,
glitch is **probabilistic per grain**. At 0 the bobbin is clean; at 1 every
grain glitches; in between you get an adjustable density of disruption woven
through an otherwise coherent stream. That keeps the instrument's character
continuous rather than binary.

## Tension is a free knob, deliberately

`tension` is grain pitch, expressed in semitones (−24..+24) and converted to a
playback rate in Lua via `2^(st/12)` before being sent as `bobbin_rate`. It does
**not** track the input. The buffer is just material; each bobbin re-pitches it
freely. This is consistent with the "free-tweakable cloth" framing — yarn is
about transforming captured sound, not transcribing it.

## Per-bobbin tilt EQ

Each grain stream carries its own **tilt** control (−1..+1). It's implemented as
a true tilt: a high shelf and a low shelf both at 1.2 kHz, driven with opposite
gains (`tiltLag * 6` and `tiltLag.neg * 6`), so positive tilt brightens and
negative tilt darkens, pivoting around the same frequency. The tilt value is
lagged (`Lag.kr(tilt, 0.05)`) so sweeping the knob doesn't zipper. Giving each
bobbin its own tone lets the six clouds occupy different spectral regions — one
dark and bedded, another bright and airy — without a global EQ flattening them
together.

## Stitch — the one manual gesture

Everything above is continuous. The single discrete gesture is the **stitch**
(`\yarn_stitch`): a one-shot grain triggered by `Impulse.kr(0)` with a short
percussive envelope (`Env([0,1,1,0], [0.002, size+0.05, 0.002])`, `doneAction:
2`) so the synth frees itself. It fires at the selected bobbin's current
position, tension-derived rate, length, and pan — a single deliberate pluck from
the cloth. K3 short-press stitches; K3 long-press (> 0.5 s) instead **drops** the
selected bobbin.

## Drop — a Lua-side fade

The **drop** is a 4-second fade-out of the selected bobbin's weight, handled
entirely in Lua. `drop_selected` snapshots the current weight and start time
into `state.drops`; a free-running `main_loop` (50 ms tick) interpolates the
weight down to zero and, importantly, writes the faded value back into the
param with `params:set(..., true)` so the on-screen weight bar tracks the fade.
There is no engine-side envelope for this — the fade is driven from the host,
which keeps the engine's grain streams dumb and continuous and puts the gesture
logic where the UI state already lives.

## The crush curve

The master crush is a `Decimator` (bit-reduce + sample-rate decimate) mixed
against the dry signal. Two small decisions shape its feel:

- The control is **squared** before mapping (`c2 = c * c`), so low knob values
  stay subtle and the aggressive crushing is pushed toward the top of the
  travel — a more musical taper than linear.
- The wet/dry mix is **linear** in the raw knob value, so you can dial in a hint
  of crush without the bit/rate reduction already being severe.

It's `ReplaceOut` in place at the tail, so it crushes the full ensemble at once
rather than per-bobbin.

## Controls: tap-cycled pages

The control scheme reaches eight per-bobbin params through three encoders
without any held-modifier chords:

- **E1** selects the bobbin (1–6).
- **K1** taps to advance through four pages.
- **E2 / E3** edit the two params on the current page.

The five pages are `weight | tension`, `density | tilt`, `position | length`,
`reverse | stutter`, `scatter | twist`. **K2** toggles freeze; **K3** stitches (long-press drops).
Encoder edits don't write bobbin state directly — they call
`params:delta(...)`, so the PARAMS menu and the encoders are always the same
source of truth. The remaining fine-tuning params (twist, scatter, pan) live
only in the PARAMS menu; scatter is a convenience macro that fans one value out
to rate, pan, and size jitter at once.

## Freeze

**Freeze** (K2) stops the recorder by setting `rec_on` to 0 (the command sends
`1 - msg[1]`, so freeze=1 means record=0). Because the grains read the buffer
independently of whether it's being written, freezing holds the last 30 seconds
of captured sound as a fixed bed the bobbins keep weaving — the canonical
granular-freeze move, here expressed as "stop the recorder, keep the looms
running."

## Screen

The 128×64 layout is dense and functional, all text-based (no rotation tricks):
six 8-pixel **bobbin rows** across the top, each showing index, a weight bar,
the tension label, and a position dot, with a faint fill behind the selected
row. Below that, a **page readout** for the selected bobbin shows both currently
editable param values and `page N/5`. The bottom strip carries **REC/FROZEN**, an
input amp meter, the moving **rec-head** dot (driven by the `rec_phase` poll, dimmer
when frozen), and a small **crush indicator** that brightens with the crush amount.
Two polls feed it — `amp_in` and `rec_phase` — and a separate redraw loop runs at
15 fps.

## Safety net in init

`init()` enables the norns master limiter (`audio.comp_*`, 6:1, −3 dB threshold,
fast attack) before anything else — a guardrail against six grain streams plus
freeze plus crush stacking into clipping. It also turns on the global reverb
with a long-ish `rt60` of 4 s and `dry_level` of 0 (the engine signal is the dry
path; the reverb send is purely a wet bloom), exposed to the player as a single
`reverb mix` param that sets `audio.level_eng_rev`.

## Design intent

The identity is a **live granular loom**: capture the room (or whatever you feed
it) into a short circular buffer, then pull six continuous, independently-tuned
threads of grains back out and shape them — pitch, position, grain size, density,
spectral tilt — with glitch (stutter/reverse) available as a per-grain
probability rather than a mode. The few discrete gestures (stitch, drop, freeze)
are deliberately spare, and the fiber-arts vocabulary is load-bearing: it's the
script's identity and is carried consistently from the param names through to the
screen labels.

## Repo

The single tagged state (v1.3, committed 2026-05-07) has a configured git remote
at `github.com/om-i-god/yarn.git`.

