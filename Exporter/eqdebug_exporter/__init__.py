"""EqDebug Exporter: turns EqDebug's SavedVariables into a diagnostic ZIP.

The addon cannot write files, so it leaves a structured report in its
SavedVariables. This package reads that file as untrusted data (it is never
executed), builds the report files and writes or reads the ZIP archive.
"""

__version__ = "1.0.0"
REPORT_SCHEMA = 1
