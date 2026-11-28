"""A parser for WoW SavedVariables files that never executes anything.

SavedVariables are Lua source, but the game only ever writes a restricted
subset: assignments of tables, strings, numbers, booleans and nil. This parser
accepts exactly that subset and rejects everything else (function calls,
operators, `function`, `require`, loops, varargs...). A file can be edited by
anyone, so every limit below is enforced while parsing, not after.

    parse(text) -> {"EqDebugDB": {...}}

Tables become dicts; a table whose keys are exactly 1..n becomes a list, and an
empty table becomes an empty list (use `as_dict` / `as_list` when reading).
"""
from __future__ import annotations

import re

MAX_BYTES = 128 * 1024 * 1024
MAX_DEPTH = 64
MAX_NODES = 6_000_000
MAX_STRING = 4 * 1024 * 1024
MAX_STATEMENTS = 10_000

_KEYWORDS = {"function", "local", "return", "if", "for", "while", "do", "end", "repeat", "goto", "and", "or", "not", "then", "else", "elseif", "until", "in", "break"}


class LuaParseError(ValueError):
    """The file is not a plain SavedVariables file."""


_WS = re.compile(r"(?:\s+|--\[(=*)\[.*?\]\1\]|--[^\n]*)+", re.S)
_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_NUMBER = re.compile(r"-?(?:0[xX][0-9a-fA-F]+|\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?)")
_LONG_OPEN = re.compile(r"\[=*\[")
_ESC = {"n": "\n", "r": "\r", "t": "\t", "a": "\a", "b": "\b", "f": "\f", "v": "\v", "\\": "\\", '"': '"', "'": "'", "\n": "\n"}


class _Parser:
    def __init__(self, text: str):
        self.s = text
        self.i = 0
        self.n = len(text)
        self.nodes = 0

    def err(self, msg: str):
        line = self.s.count("\n", 0, self.i) + 1
        raise LuaParseError(f"line {line}: {msg}")

    def ws(self):
        m = _WS.match(self.s, self.i)
        if m:
            self.i = m.end()

    def peek(self) -> str:
        return self.s[self.i] if self.i < self.n else ""

    def expect(self, ch: str):
        self.ws()
        if self.peek() != ch:
            self.err(f"expected {ch!r}")
        self.i += 1

    def statements(self) -> dict:
        out: dict = {}
        count = 0
        while True:
            self.ws()
            if self.i >= self.n:
                return out
            count += 1
            if count > MAX_STATEMENTS:
                self.err("too many statements")
            m = _NAME.match(self.s, self.i)
            if not m:
                self.err("expected a variable name")
            name = m.group(0)
            if name in _KEYWORDS:
                self.err(f"'{name}' is not allowed in a SavedVariables file")
            self.i = m.end()
            self.ws()
            if self.peek() != "=" or self.s[self.i:self.i + 2] == "==":
                self.err("only plain assignments are allowed")
            self.i += 1
            out[name] = self.value(0)
            self.ws()
            if self.peek() == ";":
                self.i += 1

    def value(self, depth: int):
        if depth > MAX_DEPTH:
            self.err("tables nested too deeply")
        self.nodes += 1
        if self.nodes > MAX_NODES:
            self.err("file too large")
        self.ws()
        c = self.peek()
        if c == "{":
            v = self.table(depth)
        elif c in ("\"", "'"):
            v = self.string()
        elif c == "[" and _LONG_OPEN.match(self.s, self.i):
            v = self.long_string()
        elif c.isdigit() or c in "-.":
            m = _NUMBER.match(self.s, self.i)
            if not m:
                self.err("bad number")
            self.i = m.end()
            tok = m.group(0)
            if tok.lower().lstrip("-").startswith("0x"):
                v = int(tok, 16)
            elif re.fullmatch(r"-?\d+", tok):
                v = int(tok)
            else:
                v = float(tok)
        else:
            m = _NAME.match(self.s, self.i)
            if not m:
                self.err("unexpected character " + repr(c))
            word = m.group(0)
            if word == "true":
                v = True
            elif word == "false":
                v = False
            elif word == "nil":
                v = None
            else:
                self.err(f"'{word}' is not a value a SavedVariables file may contain")
            self.i = m.end()
        self.after_value()
        return v

    def after_value(self):
        # A value is followed by a separator, a closing brace, the next statement
        # or the end of the file. An operator, call or index would follow it
        # directly (`1 + 2`, `f()`, `"a" .. "b"`), and is refused.
        self.ws()
        c = self.peek()
        if c and c in "+-*/%^#<>=~.:(" or c in ("\"", "'"):
            self.err("operators, calls and concatenation are not allowed")

    def string(self) -> str:
        q = self.s[self.i]
        self.i += 1
        out = []
        while True:
            if self.i >= self.n:
                self.err("unterminated string")
            c = self.s[self.i]
            if c == q:
                self.i += 1
                break
            if c == "\n":
                self.err("newline in string")
            if c == "\\":
                self.i += 1
                if self.i >= self.n:
                    self.err("unterminated string")
                e = self.s[self.i]
                if e in _ESC:
                    out.append(_ESC[e])
                    self.i += 1
                elif e.isdigit():
                    j = self.i
                    while j < self.n and j < self.i + 3 and self.s[j].isdigit():
                        j += 1
                    code = int(self.s[self.i:j])
                    if code > 255:
                        self.err("bad escape")
                    out.append(chr(code))
                    self.i = j
                else:
                    self.err("unknown escape \\" + e)
            else:
                out.append(c)
                self.i += 1
            if len(out) > MAX_STRING:
                self.err("string too long")
        return "".join(out)

    def long_string(self) -> str:
        m = _LONG_OPEN.match(self.s, self.i)
        level = m.group(0)[1:-1]
        close = "]" + level + "]"
        start = m.end()
        end = self.s.find(close, start)
        if end < 0:
            self.err("unterminated long string")
        if end - start > MAX_STRING:
            self.err("string too long")
        self.i = end + len(close)
        return self.s[start:end].lstrip("\n")

    def table(self, depth: int):
        self.expect("{")
        items: dict = {}
        pos = 1
        while True:
            self.ws()
            c = self.peek()
            if c == "}":
                self.i += 1
                break
            if not c:
                self.err("unterminated table")
            if c == "[" and not _LONG_OPEN.match(self.s, self.i):
                self.i += 1
                key = self.value(depth + 1)
                self.expect("]")
                self.expect("=")
                if isinstance(key, bool) or not isinstance(key, (str, int, float)):
                    self.err("table keys must be strings or numbers")
                val = self.value(depth + 1)
            else:
                m = _NAME.match(self.s, self.i)
                named = False
                if m and m.group(0) not in ("true", "false", "nil"):
                    ws = _WS.match(self.s, m.end())
                    k = ws.end() if ws else m.end()
                    if self.s[k:k + 1] == "=" and self.s[k:k + 2] != "==":
                        key = m.group(0)
                        self.i = k + 1
                        named = True
                if named:
                    val = self.value(depth + 1)
                else:
                    val = self.value(depth + 1)
                    key = pos
                    pos += 1
            if isinstance(key, float) and key.is_integer():
                key = int(key)
            if val is not None:
                items[key] = val
            self.ws()
            c = self.peek()
            if c in (",", ";"):
                self.i += 1
            elif c != "}":
                self.err("expected ',' or '}' after a table item")
        return _normalize(items)


def _normalize(items: dict):
    if not items:
        return []
    if all(isinstance(k, int) for k in items):
        n = len(items)
        if all(i in items for i in range(1, n + 1)):
            return [items[i] for i in range(1, n + 1)]
    return items


def parse(text: str) -> dict:
    """Parse SavedVariables text. Raises LuaParseError on anything unexpected."""
    if len(text) > MAX_BYTES:
        raise LuaParseError("file too large")
    if text.startswith("﻿"):
        text = text[1:]
    if "\x00" in text:
        raise LuaParseError("binary data")
    return _Parser(text).statements()


def load(path, max_bytes: int = MAX_BYTES) -> dict:
    """Read and parse a file, never reading more than max_bytes."""
    with open(path, "rb") as fh:
        raw = fh.read(max_bytes + 1)
    if len(raw) > max_bytes:
        raise LuaParseError("file too large")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        text = raw.decode("latin-1")
    return parse(text)


def as_list(v):
    if isinstance(v, list):
        return v
    if isinstance(v, dict) and not v:
        return []
    return [] if v is None else [v]


def as_dict(v):
    return v if isinstance(v, dict) else {}
