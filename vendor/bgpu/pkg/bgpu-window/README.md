# Relative mouse motion

Call `window.hold_mouse(true)` to request first-person controls. While
`window.is_mouse_held()` is true the cursor is hidden and `MouseMotion`
replaces `MouseMoved`. Buttons and scrolling still work. Release with
`window.hold_mouse(false)` when opening a menu or leaving first-person mode.
Closing the window also requests release.

A true result means the window accepted the request. A window waiting for
keyboard focus can accept it before capture starts. Keep polling
`next_event()` on **every** window, including inactive ones. Polling handles
focus loss and reacquisition, and retries incomplete cleanup. The held state
reflects the last poll or request. If capture is refused, the request is
cancelled. If release fails, keep polling or retry release before closing.

## Compatibility

Adding `Event.MouseMotion` requires a new arm in exhaustive matches, even
in applications that never request capture. Handle it explicitly or add a
wildcard. For example, an application that uses only absolute coordinates
can add `.MouseMotion { .. } => (),`.

Positive `dx` goes right and positive `dy` goes down. Accumulate all motion
events between frames. Sensitivity can differ across platforms.

| Platform | Behavior |
| --- | --- |
| Windows | Raw device counts without pointer acceleration. Absolute packets from some pens and remote desktops are ignored. Capture needs the process's raw mouse registration. Existing mouse registrations can prevent capture. |
| X11 | Pointer motion in pixels with recentering. Drain the queue each frame to allow recentering. On Linux, request `display: .X11` to select this backend explicitly. |
| macOS | AppKit deltas scaled to backing pixels. Cursor positioning uses screen points. |
| Wayland and browsers | Both requests return false. Use absolute pointer events instead. |

## Manual checks

Use a test application that releases on Escape. Check repeated enable and
disable, movement across screen edges, dragging, scrolling, focus changes,
minimizing, restoring and closing while held. With two windows, poll the
newly focused one first and check that closing the old one leaves the new
capture intact. On mixed-DPI displays, check the capture point after moving
the window and compare motion at each scale. Verify that the cursor is
visible and free after each release.
