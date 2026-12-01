#!/usr/bin/env python3
"""Lua 5.0 / Vanilla 1.12 compatibility lint for EqDebug.

The test suite runs on LuaJIT (Lua 5.1), which accepts syntax and library
calls that the 1.12 client rejects. A single syntax error fails the whole
file in game and nothing in the suite would say so. This lint reads the addon
sources, blanks out comments and strings, and fails on anything the target
client does not have.

    python Scripts/lint_lua50.py            # lint the addon's Lua files
    python Scripts/lint_lua50.py --self-test

Exit status 0 = clean, 1 = findings, 2 = usage error.
"""
from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# (regex, message) applied to code with strings and comments blanked out.
CODE_RULES = [
    (re.compile(r"\.\.\."), "`...` is Lua 5.1; 1.12 has no vararg expression (use fixed parameters)"),
    (re.compile(r"#"), "`#` length operator is Lua 5.1; use table.getn / string.len"),
    (re.compile(r"%"), "`%` modulo operator is Lua 5.1; use math.mod or Util.mod"),
    (re.compile(r"\bselect\s*\("), "select() is Lua 5.1"),
    (re.compile(r"\bstring\.(match|gmatch)\b|\bstrmatch\b|\bgmatch\b"), "string.match/gmatch are Lua 5.1; use string.find / string.gfind"),
    (re.compile(r":\s*(sub|find|gsub|format|lower|upper|len|rep|byte|match|gmatch)\s*\("), "method calls on strings need ClassicAPI; use string.xxx(s, ...)"),
    (re.compile(r"\bxpcall\b"), "xpcall in 5.0 takes no arguments; use pcall"),
    (re.compile(r"\bmath\.huge\b"), "math.huge is Lua 5.1; use 1/0"),
    (re.compile(r"\btable\.(maxn|wipe|count|create|freeze)\b|(?<![.\w])wipe\s*\(|\bstrsplit\b|\bstrjoin\b|\bstrtrim\b|\bMixin\b"), "ClassicAPI-only helper; use EqDebug.Util"),
    (re.compile(r"\bgoto\b|\bcontinue\b"), "no goto/continue in Lua 5.0"),
    (re.compile(r"\b(os|io)\s*\."), "os and io do not exist in the game client"),
    (re.compile(r":SetSize\s*\("), "Frame:SetSize does not exist in 1.12; use SetWidth and SetHeight"),
    (re.compile(r":(SetShown|SetColorTexture|SetColorFill|SetWordWrap|SetMaxLines|SetNonSpaceWrap)\s*\("), "method not present in 1.12"),
    (re.compile(r"\bhooksecurefunc\b|\bC_Timer\b"), "not present in 1.12"),
    (re.compile(r"\bunpack\s*\(\s*arg\s*\)"), "arg is the command line under LuaJIT; use fixed parameters"),
    (re.compile(r"getn\s*\([^)]*\)\s*do\s+[\w.]+\[\w+\]\s*=\s*nil"),
     "trimming an array with = nil leaves table.getn stale on Lua 5.0; use Util.truncate"),
]

# Files that may use ClassicAPI-only calls because they are guarded by Compat.caps.
GUARDED = {
    "Profiler/Deep.lua": [r":HookScript\b", r"RegisterAllEvents"],
    "Compatibility/Compat.lua": [r":HookScript\b"],
}

STRING_ESCAPES = re.compile(r"\\(x[0-9a-fA-F]{2}|z|u\{)")


def blank(src: str):
    """Return (code, strings) with comments removed and string bodies blanked.
    Line structure is preserved so findings carry real line numbers."""
    out = []
    bad_escapes = []
    i, n = 0, len(src)
    line = 1
    while i < n:
        c = src[i]
        two = src[i:i + 2]
        if two == "--":
            m = re.match(r"--\[(=*)\[", src[i:])
            if m:
                close = "]" + m.group(1) + "]"
                j = src.find(close, i + len(m.group(0)))
                j = n if j < 0 else j + len(close)
            else:
                j = src.find("\n", i)
                j = n if j < 0 else j
            seg = src[i:j]
            out.append("".join("\n" if ch == "\n" else " " for ch in seg))
            line += seg.count("\n")
            i = j
        elif c == "[" and re.match(r"\[(=*)\[", src[i:]):
            m = re.match(r"\[(=*)\[", src[i:])
            close = "]" + m.group(1) + "]"
            j = src.find(close, i + len(m.group(0)))
            j = n if j < 0 else j + len(close)
            seg = src[i:j]
            out.append("".join("\n" if ch == "\n" else " " for ch in seg))
            line += seg.count("\n")
            i = j
        elif c in "\"'":
            q = c
            j = i + 1
            while j < n and src[j] != q:
                if src[j] == "\\":
                    j += 1
                if j < n and src[j] == "\n":
                    break
                j += 1
            seg = src[i:j + 1]
            if STRING_ESCAPES.search(seg):
                bad_escapes.append(line)
            out.append(q + " " * (len(seg) - 2) + q)
            line += seg.count("\n")
            i = j + 1
        else:
            out.append(c)
            if c == "\n":
                line += 1
            i += 1
    return "".join(out), bad_escapes


def lint_source(rel: str, src: str):
    findings = []
    code, bad = blank(src)
    for ln in bad:
        findings.append((ln, "string escape \\x \\z \\u is not Lua 5.0"))
    allowed = [re.compile(p) for p in GUARDED.get(rel, [])]
    for lineno, text in enumerate(code.split("\n"), 1):
        for rx, msg in CODE_RULES:
            m = rx.search(text)
            if not m:
                continue
            if any(a.search(text) for a in allowed):
                continue
            findings.append((lineno, msg))
    for rx_text in (r"\.\s*HookScript\b",):
        pass
    # HookScript / RegisterAllEvents anywhere else
    for lineno, text in enumerate(code.split("\n"), 1):
        if re.search(r":HookScript\b|RegisterAllEvents", text) and rel not in GUARDED:
            findings.append((lineno, "HookScript/RegisterAllEvents are ClassicAPI features; only guarded files may use them"))
    return findings


def compile_check(path: Path):
    """Syntax check with luajit -bl when it is installed (5.1 grammar: a superset
    of 5.0, so it catches typos; the rules above catch the 5.1-only part)."""
    try:
        r = subprocess.run(["luajit", "-bl", str(path)], capture_output=True, text=True)
    except FileNotFoundError:
        return None
    if r.returncode != 0:
        return r.stderr.strip().splitlines()[-1] if r.stderr else "syntax error"
    return ""


UPVALUE_LIMIT = 32          # Lua 5.0's LUAI_MAXUPVALUES (ClassicAPI raises it; a stock client does not)
_PROTO = re.compile(r"^-- BYTECODE -- (.*)$", re.M)
_UP = re.compile(r"^\d+\s+(?:UGET|USETV|USETS|USETN|USETP)\s+(?:\d+\s+)?(\d+)", re.M)


def upvalue_check(path: Path):
    """Functions that use more upvalues than a stock 1.12 client allows."""
    try:
        r = subprocess.run(["luajit", "-bl", str(path)], capture_output=True, text=True)
    except FileNotFoundError:
        return []
    out = []
    parts = _PROTO.split(r.stdout)
    # split() with a capture group alternates: [pre, header, body, header, body, ...]
    for i in range(1, len(parts) - 1, 2):
        header, body = parts[i], parts[i + 1]
        idx = [int(m.group(1)) for m in _UP.finditer(body)]
        # UGET D = upvalue index; USETx A D = upvalue index in the first operand
        used = {int(m.group(1)) for m in re.finditer(r"^\d+\s+UGET\s+\d+\s+(\d+)", body, re.M)}
        used |= {int(m.group(1)) for m in re.finditer(r"^\d+\s+USET[VSNP]\s+(\d+)", body, re.M)}
        if len(used) > UPVALUE_LIMIT:
            out.append((header.strip(), len(used)))
    return out


def addon_files():
    """The Lua files the addon loads: the TOC is the list, so tests and scripts are never linted."""
    toc = (ROOT / "EqDebug.toc").read_text(encoding="utf-8")
    names = [l.strip().replace(chr(92), "/") for l in toc.splitlines() if l.strip() and not l.startswith("#")]
    return sorted(ROOT / n for n in names if n.endswith(".lua"))


def run(paths):
    total = 0
    for path in paths:
        rel = path.relative_to(ROOT).as_posix()
        src = path.read_text(encoding="utf-8")
        found = lint_source(rel, src)
        syntax = compile_check(path)
        if syntax:
            found.append((0, "syntax: " + syntax))
        for header, n in upvalue_check(path):
            found.append((0, f"function {header} uses {n} upvalues; Lua 5.0 allows {UPVALUE_LIMIT}"))
        for ln, msg in sorted(set(found)):
            print(f"{rel}:{ln}: {msg}")
            total += 1
    return total


def self_test():
    cases = [
        ("local a = #t", True), ("local a = x % 2", True), ("local a = 'x%d' .. y", False),
        ("-- uses # and %", False), ("local s = \"...\"", False), ("function f(...) return ... end", True),
        ("local x = select(1, a)", True), ("s:sub(1, 2)", True), ("local a = string.sub(s, 1, 2)", False),
        ("frame:SetSize(1, 2)", True), ("local m = math.huge", True), ("--[[ # % ... ]] local a = 1", False),
        ("local s = [[ # % ]]", False), ("f:SetShown(true)", True), ("local x = a .. b .. c", False),
        ("for i = 6, getn(out) do out[i] = nil end", True), ("for i = 1, n do a[i] = nil end", False),
    ]
    bad = 0
    for src, expect in cases:
        got = bool(lint_source("x.lua", src))
        if got != expect:
            print("SELF-TEST FAIL:", src, "expected", expect, "got", got)
            bad += 1
    print("self-test:", "ok" if not bad else f"{bad} failures")
    return 1 if bad else 0


if __name__ == "__main__":
    if "--self-test" in sys.argv:
        sys.exit(self_test())
    n = run(addon_files())
    print(f"lint: {n} finding(s) in {len(addon_files())} files")
    sys.exit(1 if n else 0)
