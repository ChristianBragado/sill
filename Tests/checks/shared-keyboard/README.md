# `shared-keyboard`

**Checks:** A known sentence, two overlapping taps, twenty swipes across letter keys, click-drag, secondary click, two-finger scrolling, modifier chords and cancellation. The check feeds point samples in batches, including staggered moves, final movement on lift and stale events after a cancellation.

**Compiles:** The client's SharedKeyboardGestures touch model.

Run `Tests/checks/shared-keyboard/run.sh` on macOS. This check uses synthetic touches and sends no input to a Mac or Duo.
