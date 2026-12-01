# Changelog

## 1.0.0 (unreleased, pending review)

First release. Built on shagu/pfDebug and brues-code/pfDebug (see THIRD_PARTY_NOTICES.md).

### Added

- **Unified profiler** with three modes (Monitor, Profile, Deep Scan): one driver frame, one sampler,
  hooks installed once and gated by a flag. Capability detection for ClassicAPI, `scriptProfile` and
  `C_AddOnProfiler`; Monitor mode on a stock 1.12 client.
- **Frame-time spike detector** with a rolling baseline, four severities, grouping into incidents, fps
  before and after, and attribution that is measured, per-second, or absent but never invented.
- **Sustained CPU, memory leak, allocation churn, garbage collection, network and Lua error analysis**,
  with confidence levels (Measured, Likely, Inconclusive) and the evidence behind each finding.
- **One diagnostic model** feeding the window, troubleshooter, widget, history and report.
- **Interface**: flat dark window, interactive timeline (worst-value folding, incident selection,
  combat and collection markers, playback), twelve categories and combinable filters, expandable
  sortable results, per-addon profiles, history with compare, settings, `FPS | ms | MB` widget, 16 TGA icons.
- **Sessions**: versioned `EqDebugDB`, bounded series and incident storage, retention, rename, delete,
  compare.
- **Diagnostic ZIP**: report built in game, written to SavedVariables, converted by the standalone
  **EqDebug Exporter** (window and CLI) into 15 files; privacy scrubbing in both places.
- **Exporter hardening**: SavedVariables parsed as data and never executed; ZIP path traversal, links,
  duplicates, oversize files and decompression bombs refused.
- Reproducible packaging (`EqDebug.zip`, `EqDebug-Exporter.zip`), GitHub Actions (lint, tests, exporter
  tests on two OSes and Python versions, packaging, draft-only release on tags).
- Docs: architecture, measurements, report schema, testing, benchmarks, upstream audit, export API
  investigation.

### Fixed

- Installed copy had no `EqDebug.toc` and a nested `EqDebug/EqDebug/`: installers unpack the repository root
  as the addon, but the addon sat in an `EqDebug/` subfolder. The addon is now at the repository root. `Scripts/package.py` now refuses an archive that has a second top-level folder, a nested
  `EqDebug/EqDebug/`, any TOC other than `EqDebug/EqDebug.toc`, an `## Interface` other than 11200, a TOC entry
  that is missing, misspelled or duplicated, or a wrong load order (regression tests in `Exporter/tests/test_package.py`).

### Known limitations

- Not yet run in a real client. See README "Features that need in-game validation".
- No stock-client fallback for frame-level attribution (shagu's handler-replacing approach was not carried
  over; it changes `GetScript` for other addons). Frame, event and function attribution need ClassicAPI.
- In-game overhead of each mode is not measured; only a synthetic logic benchmark exists.
- File export goes through SavedVariables because no documented file API exists
  (`Docs/EXPORT_API_INVESTIGATION.md`).
- No screenshots yet.
