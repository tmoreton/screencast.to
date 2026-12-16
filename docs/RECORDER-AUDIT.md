# Mac recorder audit

The recorder captures **one display or one region per movie**. Opening a
menu on another screen, moving the pointer, or focusing another app should
leave the capture source unchanged. System audio covers the whole Mac.

## Findings and changes

| Impact | Finding | Change |
|---|---|---|
| High | The first ScreenCaptureKit display could differ from the screen used for the crop, camera and zoom. | Match the chosen display ID at startup and use its local points, global origin and pixel scale. Stop on an incompatible display change. |
| High | A stale region or an out-of-bounds drag could select unintended content. | Constrain drags to the starting screen. Require a new selection after a disconnect or a size or scale change invalidates a region. |
| High | Capture depended on window sharing flags and the camera panel covering the desktop. | Filter out the recorder process with an exception for the camera. In Camera only, include just the camera window. Preserve that choice if startup fails. |
| High | A stream interruption could leave controls indicating a recording was still in progress. A silent static movie could be much shorter than the elapsed time. | Stop and attempt to finish the current file on interruption. Track active time independently of incoming frame cadence. |
| Medium | Preview could hide live controls. The setup menu showed stale settings while recording and could grow past a short screen. | Separate setup and recording states, keep the primary action visible and scroll long content. Show live format, target and audio while recording. |
| Medium | Closing setup could leave the Dock icon behind. A failed relaunch could quit the app. | Share cleanup between Finish and close, and keep setup open on relaunch failure. |
| Medium | An upload could race with Trash or a late progress update. Error text could obscure recovery instructions. | Disable Trash while uploading, ignore late progress, clear deleted links, and wrap recovery messages. |

## Checks

Run `scripts/check-displays.sh` for synthetic display geometry, edge drags,
aspect ratios, overlay placement, zoom, invalid crops and encoder sizing.
The H.264 output fits within 4096 × 2304 pixels, transposed for portrait,
with even pixel dimensions. Region sizes in the menu are points.

The other local checks are `scripts/check-presenter.sh`,
`scripts/check-recording-library.sh` and `scripts/check-website-sharing.sh`.
These run without a live camera, real recordings or hosted uploads.

## Hardware verification still needed

Use a signed build with screen recording permission. Put different,
non-sensitive test patterns on two extended displays with different scales.
Inspect each saved movie in QuickTime, including the first and last frames.

1. Select the secondary display, open the menu from the primary, and start.
   Move the pointer and focus between displays. Only the secondary pattern
   should appear. Try a monitor to the left, above and in portrait orientation.
2. Draw a region on the other display. Drag across the boundary, press Esc on
   a second attempt, then try 16:9 and 9:16. Check the blue outline, paused
   marker and saved crop. Hold ⌘⇧Z at each edge and release it.
3. Move the teleprompter preview to the other monitor. Start, pause, resume
   and stop. Check that the script and controls stay out of the movie.
4. Cycle formats with ⌘⇧C. Drag and resize the bubble near the crop edges.
   Check Camera only for desktop or pointer leakage. Repeat with microphone,
   system sound, both, and neither. Check sync after a pause on a static slide.
5. Disconnect the selected display during countdown, recording and pause.
   Startup should cancel or the current movie should finish if possible.
   No other screen should take over. Reconnect, choose a target, then retry.
6. Deny camera access and retry Camera only. No desktop movie should start.
   Verify that explicitly choosing Screen only still works.
