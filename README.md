# Resistor Lens for macOS

**v9 · ©2026 Chris Athanas**

Resistor Lens is a menu bar utility for reading 4-, 5-, and 6-band resistors in photos, web pages and diagrams on your Mac. It shows the resistance, tolerance and, for six bands, temperature coefficient. Band names, numeric meanings, spoken results and high-contrast outlines make the reading usable even when colors are difficult to distinguish.

For example, **yellow · violet · red · gold** decodes to **4.7 kΩ ±5%**. You can check the pixels and correct each band by name.

## Install without Xcode

Requires **macOS 14 Sonoma or later** on Apple silicon or Intel.

1. Sign in to GitHub and open [Build Resistor Lens](https://github.com/realityexpander/Resistor-Lens-MacOS/actions/workflows/build.yml). Select the latest successful v9 run.
2. Under **Artifacts**, download **ResistorLens-macOS-v9**. Expand the downloaded archive and the inner `ResistorLens-v9.zip` if necessary.
3. Drag **ResistorLens.app** into **Applications** and open it. Look for the horizontal zigzag resistor in the menu bar. The app runs without a Dock icon.

The GitHub build uses an ad hoc signature and has no Apple notarization. macOS may ask you to verify the app before opening it. Only approve a build you trust.

## First launch

The setup guide opens on the first launch of v9, including when upgrading from v8. No resistor scan starts during setup.

1. **Screen Recording.** Click **Request Access**. In **System Settings → Privacy & Security → Screen & System Audio Recording**, allow Resistor Lens. Choose **Check Again** when you return. If macOS asks you to quit and reopen, the guide resumes on launch.
2. **Direct screen access.** Click **Verify Access**. If macOS asks whether Resistor Lens can bypass the private window picker, choose **Allow** to use direct readings. This is a separate macOS dialog, which may appear again later. The app checks access with one small 64 × 64 still and immediately discards it. Audio capture is disabled.
3. When access is verified, click **Done**. If you choose **Later**, setup resumes the next time you request a reading or launch the app. Choose **Screen Recording Access…** in the menu to repeat the check.

## Keyboard shortcuts

| Action | Default |
| --- | --- |
| Read resistor | **⇧⌥R** (Shift–Option–R) |
| Toggle Hover Detect on or off | **⌃⇧⌥R** (Control–Shift–Option–R) |
| Settings while Resistor Lens is active | **⌘,** |
| Cancel selection or close a window | **Esc** |

Both reading shortcuts work while other apps are active. In **Settings… → Activation**, choose **Record Shortcut…** next to either action to change it. Use two or more modifiers and a letter or number. If a previous custom manual shortcut already uses ⌃⇧⌥R, the app preserves it and assigns ⇧⌥R to Hover Detect.

## Read a resistor

1. Place your pointer on the display showing the resistor. Press **⇧⌥R** (Shift–Option–R) or choose **Read resistor** in the menu bar.
2. Drag along the resistor axis **from the center of the first band to the center of the last band**. Keep the leads outside the line. Press **Esc** to cancel.
3. Compare **Captured resistor · magnifier** with **Decoded resistor · live preview**. The left side shows the actual image rotated to the scan direction. The right side shows the decoded bands on a shaded blue resistor with metal leads. Each band updates as you change the selection.
4. Choose the band count if needed. Use **Reverse order** if the tolerance band is at the wrong end. In the band editor, choose a color by its printed name and role. The value and preview update immediately.
5. Choose **Copy**, **Speak**, or **Try again**. Press **Esc** to close the result.

### Adjust the scan without capturing again

Drag **1** (yellow, start) or **2** (cyan, end) directly in the magnifier. You can grab either the numbered tag or its small ring. Drag elsewhere on the image to draw a replacement line. Release to sample the new pixels and recalculate the bands, confidence and resistance. A very short line leaves the previous reading intact.

- **Reset line** rescans the original selection. **Scan line** hides or shows the connecting line. The numbered endpoints stay editable.
- Zoom up to 4×. **Option-drag** to pan. Double-click or choose **Fit** to bring both endpoints back into view. The initial zoom is reduced when necessary so both endpoints start on screen.
- Rescanning replaces manual color edits. An explicitly selected band count stays in effect. Use **Try again** if the missing band lies outside the crop.

## Hover Detect

Press **⌃⇧⌥R** or turn on **Hover Detect** in the menu bar. Close the result or settings window and pause over a resistor for about a third of a second. A small, click-through window near the pointer shows the decoded value, color strip and average confidence. Move the pointer away to dismiss it.

Hover Detect starts off. It checks the area around a stationary pointer for a complete, valid band sequence. A result appears only when the **unrounded average confidence is greater than 60%**. Exactly 60% stays hidden. The search pauses while the app's menus, guide, settings, selection or result are open.

In **Settings…** (⌘, while the app is active), choose **Low**, **Balanced** or **High** sensitivity. You can also require **Shift and Option** to be held during hover. Sensitivity changes the search for bands and leaves the 60% cutoff unchanged.

## Reading confidence

Confidence describes how closely the pixels match the reference colors. A score of 80% does not mean an 80% chance of a correct reading. Reflections, shadows, small photos, similar colors and other striped objects can produce missed or incorrect values. Enlarge the photo and try a manual scan if a reading looks wrong.

The yellow warning flags a missing band, a low average (default below 60%) or a weak individual band (default below 25%). Manually corrected bands are marked separately and excluded from the average. You can adjust the warning thresholds, speech, global shortcuts, startup behavior and magnifier defaults in Settings.

## Privacy

All image analysis runs on your Mac. A manual reading takes a still image of the selected display, then keeps only the small crop while the result is open. Hover Detect requests a region of up to 640 × 640 screen points around the pointer. The app excludes its own windows, omits the pointer and does not save or upload screenshots. Preferences are stored locally.

## Build and test

Browse the [Swift source](ResistorLens/), [Xcode project](ResistorLens.xcodeproj/), [tests](Tests/), [test data](Fixtures/) and [tools](Tools/) directly on GitHub. The [build workflow](.github/workflows/build.yml) compiles the checked-out files, checks both architectures, the icon, version and signature, runs the tests and packages just the built application. You can start it manually with **Run workflow** on the Actions page.

For a local developer build on a Mac with Xcode installed, run the following from the repository root.

```bash
bash Tests/run_all.sh
xcodebuild -project ResistorLens.xcodeproj -target ResistorLens \
  -configuration Release ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" CONFIGURATION_BUILD_DIR="$PWD/build" build
```

The local app is written to `build/ResistorLens.app`. The project uses AppKit, SwiftUI and ScreenCaptureKit. It has no external runtime dependencies.

| Test area | Coverage |
| --- | --- |
| Decoding | Digits, multipliers, tolerances, temperature coefficients and invalid sequences |
| Magnifier | Retina scaling, display offsets, orientation, zoom, pan and recalculation from edited endpoints |
| Hover Detect | Strict 60% boundary, reversed and angled bands, blank images and incomplete patterns |
| Image detector | 50 deterministic synthetic RGB profiles, 12 pigments and confidence summaries |

The macOS test suite writes `synthetic_detector_report.csv`. Synthetic cases cannot establish real-photo accuracy. For an optional separate photo audit, run `python3 Tools/import_roboflow_yolo.py --help` and supply a compatible labeled dataset. If `Fixtures/real_scans_50.json` exists, the suite also writes `real_photo_detector_report.csv`.

©2026 Chris Athanas
