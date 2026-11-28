# FlowNote

An iPad-only prototype for trying out how Apple Pencil handwriting feels on top of a PDF.
It uses only Apple's standard frameworks (PencilKit, PDFKit, UIKit).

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
