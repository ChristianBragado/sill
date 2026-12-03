# Shared keyboard and trackpad on the Duo

The Keyboard button opens the shared surface from each stream layout. Tap and release to type, slide one finger to move the pointer, and slide two fingers to scroll. Hold Click and move another finger to drag. Hold a modifier while typing or clicking. The 123 key opens numbers and punctuation. System opens normal iOS text entry. Trackpad opens Sill's separate pad.

The fold reported by iOS determines where the controls go. A horizontal fold puts the desktop above the keys. A vertical fold puts it on the left page and the keys on the right. The available space determines the panel height on flat and cover screens. The stream reports its actual picture pane to the host after each change.

## Verification

- The touch model typed the test sentence exactly and accepted two overlapping taps. Twenty swipes produced zero characters and zero clicks. The check also exercised drag, right-click, scroll phases, rolled shortcuts and cancellation.
- The Mac key event checks cover committed text, punctuation, space, Delete, Return, Command-A and typing while Shift remains held. Hardware-keyboard, text-composition and pointer-presence checks passed.
- A simulator UI test opened the shared keyboard through the ordinary stream button, tapped a key, dragged across several keys, used both click controls, switched between letters and numbers, selected Trackpad, and returned to the shared keyboard. It then showed and hid the system keyboard and closed the shared controls.
- The iOS 27.1 Duo simulator rendered the mock stream in laptop, book, cover and flat postures. Reproduce the four views with the cases in `Tests/checks/shared-keyboard/postures.cases`. The harness reads the installed build's bundle ID and relaunches the mock after the display changes.
- Build 7 ran on a physical Duo. An in-app test fed the mounted keyboard the same six gesture cases in four fixture layouts. The phone produced the exact phrase, 80 pointer-only swipes across the four runs, and the expected click, scroll, shortcut and cancel messages. Fixture geometry and generated contacts do not measure physical hinge motion or touch latency.
- In a separate run, the physical Duo received and decoded a moving test pattern from the MacBook using Sill pairing over Tailscale. USB controlled deployment. The median of 30 client frame-rate reports was 60 fps.
- A temporary QA build ran the six cases on the physical Duo and sent the resulting 42 input frames over a paired TLS connection through Tailscale. The MacBook’s synthetic host computed the same digest as the phone. It then confirmed Shift and the primary mouse button were held, the phone dropped that socket, and the host released both. The synthetic host kept these events away from macOS apps. The ordinary client was restored after the test.
- Physical touch feel, Finder dragging, reading real cover-screen text and non-US text composition remain open.
