# Is there a supported way to write a file from the game?

**Conclusion: no documented, permitted file-export API was found, so EqDebug uses SavedVariables and
a separate exporter.** No DLL injection, native code or undocumented client modification is used.

## What was checked

- The stock 1.12 Lua environment has no `io`, `os` or `loadfile`. The only persistent write path
  an addon has is SavedVariables, flushed by the client at `/reload` and logout.
- ClassicAPI (commit `54c78d0a95ee8ad7bf958f0facf1e8ee0591b605`) documents `CopyToClipboard`, and its
  function catalogue lists three further stock-registered globals, `ReadFile`, `DeleteFile` and
  `AppendToFile` (`BlizzardScriptAPI.md`, "Time / file I/O"; addresses `0x00515F50`..`0x00515F90` in
  `raw_globals.txt`). The catalogue is a reverse-engineered list of what the client registers. **It
  does not document their behaviour**: which directory they may touch, whether the client restricts
  paths, what they return, or whether OctoWoW permits them.

## Decision

- `CopyToClipboard` is not used: a diagnostic report is hundreds of kilobytes of structured data, and
  pasting is not an export.
- `AppendToFile` / `ReadFile` / `DeleteFile` are **not used**. Their contract is undocumented and was
  not verified in a running client, and the requirement is to use a file API only if it is genuinely
  supported. A future version could probe them behind an explicit, off-by-default setting after someone
  confirms in game what they do and where; that is recorded as a follow-up, not a feature.
- Report path: addon writes the report into SavedVariables (`/eqd export`), the user reloads or logs
  out, and the standalone exporter reads the file as data and writes the ZIP.

## Consequences

- An export needs a reload or logout before the file exists.
- If the game crashes before SavedVariables are written, unsaved recordings are lost. The interface and
  README say so.
- SavedVariables size is bounded by design (sessions thinned to 1800 rows, 10 sessions kept by default).
