# `shared-keyboard`

**Checks:** A known sentence, two overlapping taps, twenty swipes across letter keys, click-drag, secondary click, two-finger scrolling, modifier chords and cancellation. The check feeds point samples in batches, including staggered moves, final movement on lift and stale events after a cancellation.

**Compiles:** The client's SharedKeyboardGestures touch model.

Run `Tests/checks/shared-keyboard/run.sh` on macOS. This check uses synthetic touches and sends no input to a Mac or Duo.

To photograph the shared surface in the Duo's laptop, cover, book and flat postures, run
`Scripts/harness-photos.sh Tests/checks/shared-keyboard/postures.cases --out /tmp/sill-keyboard-photos`.
The gray picture is a mock source with a pointer. This harness does not connect to a Mac.

The production entry is the stream's Keyboard button. Choose Trackpad to use the separate pad,
System for composition or dictation, or the down chevron to return to the stream controls.
