# EqDebug Exporter

Turns the report EqDebug leaves in SavedVariables into a diagnostic ZIP. Python 3.9 or newer, no
dependencies.

```text
python -m eqdebug_exporter                         # the window
python -m eqdebug_exporter locate                  # find installs and SavedVariables
python -m eqdebug_exporter sessions [FILE]         # list the prepared report and saved sessions
python -m eqdebug_exporter export [FILE] [--session KEY] [-o DIR] [--open]
python -m eqdebug_exporter extract REPORT.zip [-o DIR]
python -m eqdebug_exporter validate REPORT.zip
python -m eqdebug_exporter summary REPORT.zip|FILE
python -m eqdebug_exporter compare A.zip B.zip     # or FILE::session:0 FILE::session:1
```

Exit status: 0 success, 1 failure (nothing found, unsafe archive, invalid report), 2 bad usage.

It reads SavedVariables **as data**: tables, strings, numbers, booleans and nil only; anything else
(calls, operators, `function`, `os`, `io`, ...) is refused, and size, depth and node limits apply. It never
executes the file. ZIPs are validated before use; see `eqdebug_exporter/zipio.py` for the limits.

It does not need EqUpdater. Its pieces (`discover`, `report`, `zipio`, `compare`) have no GUI dependency, so
they can be reused by a Troubleshooting page in another tool.

Tests: `python -m pytest tests` (needs `pytest`; the cross-language tests also need LuaJIT and skip without it).
