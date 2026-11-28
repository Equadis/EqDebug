import pytest

from eqdebug_exporter import luadata
from eqdebug_exporter.luadata import LuaParseError, parse


def test_game_format_roundtrip():
    text = '''
EqDebugDB = {
	["schema"] = 1,
	["settings"] = {
		["mode"] = "monitor",
		["window"] = {
			["w"] = 640.5,
			["x"] = -12,
		},
	},
	["list"] = {
		"a", -- [1]
		"b\\"q\\"\\\\c", -- [2]
		3.5e2, -- [3]
	},
	["flag"] = true,
	["gone"] = nil,
	["empty"] = {
	},
}
'''
    db = parse(text)["EqDebugDB"]
    assert db["schema"] == 1
    assert db["settings"]["window"] == {"w": 640.5, "x": -12}
    assert db["list"] == ["a", 'b"q"\\c', 350.0]
    assert db["flag"] is True
    assert "gone" not in db
    assert db["empty"] == []


def test_escapes_and_long_strings():
    db = parse('A = "line\\nbreak\\065\\009end"\nB = [[long\nstring]]\nC = [==[with ]] inside]==]\n')
    assert db["A"] == "line\nbreakA\tend"
    assert db["B"] == "long\nstring"
    assert db["C"] == "with ]] inside"


def test_comments_and_multiple_statements():
    db = parse("-- c\nA = 1 --[[ block\ncomment ]]\nB = {1, 2, 3} -- tail\n")
    assert db == {"A": 1, "B": [1, 2, 3]}


def test_array_and_hash_mix():
    db = parse('T = { 10, 20, ["k"] = 1, [5] = 50 }')["T"]
    assert db == {1: 10, 2: 20, "k": 1, 5: 50}


def test_bom_and_hex_numbers():
    assert parse("﻿A = 0x10")["A"] == 16


@pytest.mark.parametrize("src", [
    'A = os.execute("calc")',
    'A = 1 + 2',
    'A = "x" .. "y"',
    'A = function() end',
    'A = {f()}',
    'A = { ["k"] = print("x") }',
    'local A = 1',
    'A == 1',
    'A = 1 B',
    'return 1',
    'if x then A = 1 end',
    'for i = 1, 3 do end',
    'A = require("x")',
    'A = #t',
    'A = {',
    'A = "unterminated',
    'A = "bad\\qescape"',
    'A = "newline\nin string"',
    'A = [[never closed',
    'A = 1e',
    'A = {[true] = 1}',
    'A = {[{}] = 1}',
    'A = "a" "b"',
    'A = print "x"',
    'A = x',
    'A = {1,2 3}',
    'A = 999999999999999999999999999999999999 + 1',
    'A = "\\999"',
])
def test_refuses_anything_that_is_not_plain_data(src):
    with pytest.raises(LuaParseError):
        parse(src)


def test_binary_is_refused():
    with pytest.raises(LuaParseError):
        parse("A = 1\x00")


def test_nesting_limit():
    src = "A = " + "{" * 200 + "}" * 200
    with pytest.raises(LuaParseError):
        parse(src)


def test_size_limits(monkeypatch):
    monkeypatch.setattr(luadata, "MAX_BYTES", 100)
    with pytest.raises(LuaParseError):
        parse("A = " + '"' + "x" * 200 + '"')
    monkeypatch.setattr(luadata, "MAX_BYTES", 10_000_000)
    monkeypatch.setattr(luadata, "MAX_NODES", 50)
    with pytest.raises(LuaParseError):
        parse("A = {" + ",".join(["1"] * 100) + "}")
    monkeypatch.setattr(luadata, "MAX_NODES", 6_000_000)
    monkeypatch.setattr(luadata, "MAX_STRING", 10)
    with pytest.raises(LuaParseError):
        parse('A = "' + "x" * 20 + '"')


def test_load_limits_file_size(tmp_path, monkeypatch):
    p = tmp_path / "big.lua"
    p.write_text("A = " + '"' + "x" * 500 + '"')
    with pytest.raises(LuaParseError):
        luadata.load(p, max_bytes=100)


def test_load_never_executes_a_payload(tmp_path):
    marker = tmp_path / "pwned.txt"
    p = tmp_path / "EqDebug.lua"
    p.write_text('EqDebugDB = {}\nio.open([[%s]], "w"):write("x")\n' % str(marker).replace("\\", "/"))
    with pytest.raises(LuaParseError):
        luadata.load(p)
    assert not marker.exists()


def test_helpers():
    assert luadata.as_list([]) == []
    assert luadata.as_list({}) == []
    assert luadata.as_list(None) == []
    assert luadata.as_dict([]) == {}
    assert luadata.as_dict({"a": 1}) == {"a": 1}
