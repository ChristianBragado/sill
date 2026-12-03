# Shared keyboard input check

The installed Debug Sill Duo app can exercise the mounted keyboard without a Mac host, a test runner app or a second signing slot. A fixed script sends synthetic contacts to the keyboard view. The mock client serializes each resulting Sill input message on its normal network queue. A receiver in the same process decodes the frames. The mock sends nothing to the network.

The six cases check the exact phrase `duo ok`, 20 alternating swipes across letters with no stray text or clicks, a primary drag and secondary click, two-finger scrolling, Command-A, and cancellation while holding Shift and the primary button. The check writes its case results and decoded input events to its own cache. Each run has a fresh ID. The driver copies only the matching receipt. The four posture fixtures are `laptop`, `book`, `flat` and `cover`.

## Simulator

Build the Sill scheme for Debug and install it in the designated simulator. Start the simulator without opening Simulator.app. From this worktree, run the driver using that simulator's UDID and a new receipt path.

```sh
python3 Scripts/shared-keyboard-check/run.py \
  --simulator "$TEST_SIMULATOR_UDID" --posture laptop --output /tmp/sill-laptop-check.json
```

## Paired physical Duo

Use the usual signed Debug build with the existing Sill Duo bundle identity. Install that build in place once it is available to Xcode. The following launch opens the app's local fixture and replaces its current app session. It requires access to the unlocked device. No separate developer-signed test application is required.

```sh
python3 Scripts/shared-keyboard-check/run.py \
  --device "$TEST_DUO_DEVICE_ID" --posture laptop --output /tmp/sill-device-check.json
```

Launch Sill Duo normally to leave the fixture. The driver does not sign or install builds. A physical-device run still uses synthetic contacts and fixture geometry. Assess real touch delivery, hardware hinge behavior, readability and host input separately.
