# Handover: the stabilizer

Written 2026-12-21. ReelPrep has a first stabilizer of its own. It works on strong shake, but on real, lightly shaky
clips it adds about as much jitter as it removes. The job is to find out which way of measuring and smoothing is best,
and build that in.

Everything marked **not tested** comes from reading docs and source, not from running it.

## Where things stand

The code is on the branch `stabilizer`, not in v0.2 or on `main`:

- **First version** (commit "Stabilize: ReelPrep steadies the shake itself…"): measures every clip, smooths the camera
  path over 1 s, applies it in the preview and in Export Video. Verdict on real clips: it made them worse.
- **Shake guard** (work in progress on top): only steadies clips that are clearly shaky, and smooths over 0.2 s so pans
  and walking are left alone. The unit tests have not been run or updated since this change, so expect some to fail.
  README and DECISIONS.md still describe the first version.

| What | Where |
|---|---|
| Camera path, shake guard, smoothing, zoom | `Sources/ReelCore/Stabilization.swift` |
| Measuring with Apple's Vision, cached per clip | `Sources/ReelMedia/MotionAnalyzer.swift` |
| Export Video, a transform per output frame | `Sources/ReelMedia/ReelRenderer.swift` (`build`, `placement`) |
| Preview | `Sources/ReelUI/CutEditorView.swift` (`FrameEffect`), `EditorView.swift` (`zoomEffect`) |
| When clips are measured, the switch per clip | `Sources/ReelUI/ReelProject.swift` (`measureMotion`, `measureForRender`, `unsteady`) |
| Tests | `StabilizerTests.swift`, `StabilizationTests.swift`, `MotionProbeTests.swift` |

The useful seam: a measurer produces a `CameraPath`, `Stabilizer` turns it into a `Steadying` (shift, turn and zoom over
time), and the preview and the renderer only know `Steadying`. A new measurer or smoother can be swapped in without
touching the rest, as long as shift, turn and one zoom are enough to describe it.

## Why the first version made things worse

- **The measuring is noisier than the shake.** On a perfectly smooth synthetic pan, Vision still reported about 0.02° of
  roll from frame to frame. iPhone and R6 clips are already steadied in the camera, so what's left is close to that.
  Correcting it mostly adds noise.
- **1 s of smoothing fought the camera's real moves**, so they floated.
- **The first score was misleading.** Smoothing over 1 s made it count changes in a pan as shake. It showed 35–65 % less
  "shake" on clips that looked worse. Trust your eyes before any number.

With the guard on, shake left in the picture (rms, % of the picture's width):

| Clip | Before | After |
|---|---|---|
| Strong shake added to a real clip | 0.126 | 0.055 |
| Real iPhone clip A | 0.060 | 0.066 |
| Real iPhone clip B | 0.070 | 0.080 |

One question is still open: whether the corrections land on exactly the right frame in the export. A test with the
steadying shifted by one and two frames gave no usable result. Check this early, since an error of one frame would look
like added jitter.

## Three candidates

### 1. Our own, with ideas from FilmCraft

[FilmCraft](https://github.com/storytold/filmcraft) is an open source editor in Rust (MIT or Apache 2.0). Its shipped
stabilizer is simple and slow, but [pull request 6861](https://github.com/storytold/filmcraft/pull/6861) by
`fiftymm-coder` tackles our problem: a handheld interior clip where the measuring itself adds jitter. It was open and
not merged on 2026-12-21. The ideas, to be written in Swift:

1. **Clean each frame before measuring:** a light blur (5-tap binomial), then even out local contrast (25×25 window).
   The author reports false movement going from 2.3 to 0.54 px on a 6K clip. Probably the cheapest thing to try, since
   it can go in front of Vision as it is.
2. **Track many points and distrust the odd ones:** up to 480 points, a RANSAC fit, then a reweighted fit (Cauchy
   weights) over all of them. This would replace Vision's registration.
3. **Refine against the whole picture:** a few Gauss–Newton steps aligning the full frame around that first answer.
   Helps small rotations most, which is our weakest measurement.
4. **Smooth with a local straight-line fit** (LOESS with Gaussian weights) instead of a plain average, so nothing kicks
   at the ends of a clip. Ours mirrors the path at the ends, which already handles an even pan, so expect less from this.

Credit FilmCraft and `fiftymm-coder` in the source and the README, and check the pull request's state and licence first.

### 2. vid.stab, built in

[vid.stab](https://github.com/georgmartius/vid.stab) is the C library behind FFmpeg's stabilizer.

- **FFmpeg isn't needed.** Give it our frames, take its motion or finished path, and keep our own rendering.
- **"Dolly" camera path:** it can plan the path as still, straight and gently curved moves (`VSOptimalL1`), which should
  suit interiors. The FFmpeg options in its README only list `gauss` and `avg`, so this may need the library itself.
- **Wide lenses:** there is a field-of-view setting for the wobble at the edges. A wrong value is worse than none.
- **Possible weak spot:** it compares frames in whole pixels and then averages, so it may miss very small jitter. Measure
  on a larger picture than our 480 px. **Not tested.**
- **Licence:** the current source is LGPL 2.1 or later; releases up to v1.1.2 are GPL 2 or later. Both work with ReelPrep's
  GPL v3. Pin a commit.

### 3. Gyroflow, for those who have it

[Gyroflow](https://github.com/gyroflow/gyroflow) (GPL v3, Rust).

- **Gyro mode** needs motion data in the file. Clips from the iPhone's Camera app and the original R6 have none. Its docs
  also want all in-camera and lens stabilization off.
- **Optical correction**, new in 1.7, measures the motion from the video alone. That's the one to test. It needs a lens
  profile, or **No distortion, focal length only** with the 35 mm equivalent focal length. **Not tested on our clips.**
- **Suggested fit:** run the user's own copy from the command line. Its app links a closed source component (mdk-sdk), so
  don't bundle it. The core library is separate, but its point tracking makes use of OpenCV, a large dependency.
- **Final Cut:** its plugin needs clips whose start isn't trimmed, and a reel's clips are. Keep Final Cut's own
  stabilization in the FCPXML.

## Start here: compare before building

If you have Gyroflow installed, this needs no code:

1. Pick 4–6 clips: two really shaky, two lightly shaky (handheld iPhone indoors), one smooth pan, one still shot.
2. In Gyroflow 1.7 or later, open a clip and set the lens profile or focal length. Under **Motion data**, turn on
   **Optical correction** and click **Analyze**. In the Stabilization panel, compare "Default" with "Optimal path".
   Use the same zoom limit as ReelPrep, 12 %.
3. Save what works as a preset. Then this should do the same from the command line (check with `--help`):

   ```sh
   gyroflow clip.mov --optical-correction 100 --preset my.gyroflow -t _gyroflow
   ```

4. Make ReelPrep's version from the `stabilizer` branch with Export Video, once with the clip's Stabilize switch on and
   once with it off.
5. Watch them side by side at full size, original included. Look for shake left over, floating, wobbling edges, a kick at
   the start or end, and how much is cropped.

To measure instead of look, this prints the shake ReelPrep finds in a file:

```sh
REELPREP_MOTION_CLIPS="a.mp4:b.mp4" scripts/test.sh --filter motionOnRealClips
```

It uses the same noisy measuring, so differences under about 0.02 % mean nothing.

**What decides it:** if Gyroflow is clearly best on lightly shaky clips, it's worth offering. If vid.stab gets close, build
that in first, because everyone gets it. If neither beats leaving lightly shaky clips alone, keep the guard strict and
only steady the strong shake.

## Wanted whichever way wins

- **Use only the part of the clip that's in the reel.** Measure the whole file once and cache it, as now, but judge the
  shake, smooth and set the zoom from the used part. Today a bump in a part that was cut away can zoom the part that was
  kept. `steadyings` is stored per file, so it needs to be per cut.
- **Leave steady clips alone.** No correction and no zoom unless it clearly helps.
- **Keep the pieces that work:** the Stabilize switch per clip, at most 12 % zoom, the same picture in preview and
  export, and reversed and slowed cuts using the right source time.
- **No upload:** all measuring stays on the Mac.
- When the measuring changes, raise `MotionAnalyzer.version` so old cached results are made again.

## Done when

- Clearly shaky clips look better, and lightly shaky, panning and still clips never look worse, by eye on real clips.
- Preview and export match, also for reversed, slowed, turned and landscape clips. No black edges.
- `scripts/test.sh` passes, with the stabilizer tests updated for the new behaviour.
- README and DECISIONS.md describe what it does now, and borrowed work is credited.
