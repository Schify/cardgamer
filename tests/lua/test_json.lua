local J = CG_JSON
T.group("json")

T.test("json: scalars round-trip", function()
	T.eq(J.decode(J.encode(42)), 42)
	T.eq(J.decode(J.encode(-7)), -7)
	T.eq(J.decode(J.encode(0.5)), 0.5)
	T.eq(J.decode(J.encode(true)), true)
	T.eq(J.decode(J.encode(false)), false)
	T.eq(J.decode('"hi"'), "hi")
end)

T.test("json: integers are written without a decimal point", function()
	T.eq(J.encode(3), "3")
	T.eq(J.encode(3.0), "3")
	T.eq(J.encode(1e15), "1000000000000000")
end)

T.test("json: non-finite numbers become null instead of invalid json", function()
	T.eq(J.encode(0 / 0), "null")
	T.eq(J.encode(math.huge), "null")
end)

T.test("json: arrays vs objects", function()
	T.eq(J.encode({ 1, 2, 3 }), "[1,2,3]")
	T.eq(J.encode({}), "[]")
	T.eq(J.decode("[1,[2,[3]]]")[2][2][1], 3)
	T.eq(J.decode('{"a":{"b":[true]}}').a.b[1], true)
	T.eq(J.encode({ a = 1 }), '{"a":1}')
end)

T.test("json: string escapes and control characters", function()
	local s = 'quote " backslash \\ newline \n tab \t bell \7'
	T.eq(J.decode(J.encode(s)), s)
	T.eq(J.decode('"\\u0041\\u00e9"'), "A\195\169")
end)

T.test("json: utf-8 and surrogate pairs", function()
	T.eq(J.decode(J.encode("héllo ♥ 日本")), "héllo ♥ 日本")
	T.eq(J.decode('"\\ud83d\\ude00"'), "\240\159\152\128") -- U+1F600
end)

T.test("json: whitespace is ignored", function()
	T.eq(J.decode(' \n\t{ "a" : [ 1 , 2 ] } \r\n').a[2], 2)
end)

T.test("json: malformed input raises a clear error, never a hang", function()
	for _, bad in ipairs({ "", "{", "[1,", '{"a"}', '{"a":}', "tru", '"abc', "[1 2]", "{} x", '"\\x"', '"\\u12"' }) do
		local ok = pcall(J.decode, bad)
		T.no(ok, "should reject: " .. bad)
	end
end)

T.test("json: functions and cycles", function()
	T.eq(J.encode({ a = 1, f = function() end }), '{"a":1}') -- functions are skipped
	local t = {}
	t.self = t
	T.raises(function() J.encode(t) end, "nesting too deep")
end)

T.test("json: negative numbers, exponents, large ints", function()
	T.eq(J.decode("-12.5e1"), -125)
	T.eq(J.decode("1E3"), 1000)
	T.eq(J.decode("12345678901"), 12345678901)
end)
