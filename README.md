# FlowNote

An iPad-only prototype for trying out how Apple Pencil handwriting feels on top of a PDF.

Two versions, switchable with the control in the top-right corner:

- **Ink** (default): input is smoothed and its latency hidden by Google's
  [Ink Stroke Modeler](https://github.com/google/ink-stroke-modeler); FlowNote draws the strokes
  itself (one constant-width black pen). PDF and ink are rendered with Metal in one pass per frame
  (PDF as background-rendered tiles, ink as anti-aliased capsules from a GPU buffer), so ink is
  sharp at every zoom, even mid-pinch, and never drifts from the PDF. The scroll view only supplies
  gestures and physics.
- **PencilKit**: the earlier version with the standard PencilKit canvas and tool palette.

- On launch it shows a bundled test PDF (`FlowNote/Resources/Sample.pdf`, 6 pages of mixed sizes).
- Apple Pencil writes; fingers only scroll and pinch-zoom.
- Pens and colors come from the standard PencilKit tool palette (`PKToolPicker`).
- Ink stays sharp when zoomed in, like the Notes app: the `PKCanvasView` itself does the zooming,
  and the PDF is drawn behind it by a `CATiledLayer` that re-renders at each zoom level.
- Portrait and landscape, and several windows at once (Split View / Stage Manager).
- No menus and no saving: ink disappears when the window closes.

## Layout

| Path | What it is |
| --- | --- |
| `project.yml` | XcodeGen spec; the Xcode project is generated in CI (`xcodegen generate`) |
| `FlowNote/App/` | App source (`NoteViewController` is the whole UI) |
| `scripts/generate_sample_pdf.py` | Draws the test PDF (no third-party content) |
| `scripts/generate_icon.py` | Draws the app icon |
| `FlowNote/Ink/` | Ink version: Pencil input, Stroke Modeler wrapper, stroke drawing |
| `ThirdParty/InkBridge/` | C bridge to the Ink Stroke Modeler; CMake fetches the modeler and Abseil at pinned commits |
| `scripts/ci/build_ink.sh` | Builds the bridge for iOS into `build/ink/FlowNoteInk.xcframework` (CI) |
| `scripts/ci/testflight_api.py` | App Store Connect API helper (bundle ID, app check, TestFlight group) |

## CI

- **Build and check on iPad simulator** (`build.yml`): every PR and push to `main`. Builds, launches the app
  on an iPad simulator and uploads screenshots (launch, 6x zoom with sample ink, landscape). No secrets.
- **Upload to TestFlight** (`testflight.yml`): started by hand from `main` only. Uses the
  `testflight` environment secrets `ASC_KEY_P8`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `APPLE_TEAM_ID`.
  It registers the bundle ID `com.tappoi800.flownote` if needed, archives, signs with automatic signing via the
  App Store Connect API key, uploads, and makes sure an internal TestFlight group exists.

The App Store Connect app record cannot be created through the API; create it once by hand
(Apps → + → New App, platform iOS, bundle ID `com.tappoi800.flownote`).

## Third-party code

- [Ink Stroke Modeler](https://github.com/google/ink-stroke-modeler) — Apache License 2.0
- [Abseil](https://github.com/abseil/abseil-cpp) (used by the modeler) — Apache License 2.0

Both are fetched and built in CI; they are not stored in this repository.
