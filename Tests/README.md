# Testing Resistor Lens

Run `bash Tests/run_all.sh` at the repository root. The macOS run includes the production detector, endpoint recalculation and hover tests.

## Checks on a Mac

1. Launch a fresh install, click Request Access, and follow macOS through any restart. Confirm that setup resumes at Verify Access and no selection overlay opens.
2. Choose Verify Access, approve the direct screen access prompt if shown, and click Done.
3. Press Shift–Option–R, drag across a resistor, and check that the numbered endpoints are visible. Drag each tag and confirm the image is resampled on release. Hide the connecting line and repeat.
4. Close the result. Press Shift–Option–Control–R and confirm Hover Detect is checked. Pause over a resistor, then press the same shortcut to turn it off.
5. In Settings change each shortcut, try a duplicate, cancel a recording with Esc, and confirm both saved shortcuts still work after relaunch.
