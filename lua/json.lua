-- Minimal JSON for the Godot <-> Lua boundary. Defines the global CG_JSON.
-- Portable across Lua 5.1-5.5 / LuaJIT. Empty tables encode as [].
local J = {}

local esc = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
              ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }

local function quote(s)
	return '"' .. s:gsub('[%c"\\]', function(c)
		return esc[c] or string.format('\\u%04x', c:byte())
	end) .. '"'
end

local function num(n)
	if n ~= n or n == math.huge or n == -math.huge then return "null" end
	if n == math.floor(n) and math.abs(n) < 2 ^ 53 then return string.format("%d", n) end
	return string.format("%.14g", n)
end

local function is_array(t)
	local n = 0
	for k in pairs(t) do
		if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then return false end
		n = n + 1
	end
	return n == #t
end

local function enc(v, out, depth)
	if depth > 64 then error("json: nesting too deep (cycle?)", 0) end
	local t = type(v)
	if t == "nil" then out[#out + 1] = "null"
	elseif t == "boolean" then out[#out + 1] = v and "true" or "false"
	elseif t == "number" then out[#out + 1] = num(v)
	elseif t == "string" then out[#out + 1] = quote(v)
	elseif t == "table" then
		if is_array(v) then
			out[#out + 1] = "["
			for i = 1, #v do
				if i > 1 then out[#out + 1] = "," end
				enc(v[i], out, depth + 1)
			end
			out[#out + 1] = "]"
		else
			out[#out + 1] = "{"
			local first = true
			for k, val in pairs(v) do
				if type(val) ~= "function" and type(val) ~= "userdata" then
					if not first then out[#out + 1] = "," end
					first = false
					out[#out + 1] = quote(tostring(k))
					out[#out + 1] = ":"
					enc(val, out, depth + 1)
				end
			end
			out[#out + 1] = "}"
		end
	else
		error("json: cannot encode " .. t, 0)
	end
end

function J.encode(v)
	local out = {}
	enc(v, out, 0)
	return table.concat(out)
end

local function utf8_char(cp)
	if cp < 0x80 then return string.char(cp)
	elseif cp < 0x800 then
		return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
	elseif cp < 0x10000 then
		return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
	end
	return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
		0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

local unesc = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }

function J.decode(s)
	local pos = 1
	local function err(m) error("json: " .. m .. " at " .. pos, 0) end
	local function ws() pos = s:find("[^ \t\r\n]", pos) or #s + 1 end

	local function str()
		local out, i = {}, pos + 1
		while true do
			local j = s:find('["\\]', i)
			if not j then err("unterminated string") end
			out[#out + 1] = s:sub(i, j - 1)
			if s:sub(j, j) == '"' then pos = j + 1; return table.concat(out) end
			local c = s:sub(j + 1, j + 1)
			if c == "u" then
				local cp = tonumber(s:sub(j + 2, j + 5), 16)
				if not cp then err("bad \\u escape") end
				i = j + 6
				if cp >= 0xD800 and cp < 0xDC00 and s:sub(i, i + 1) == "\\u" then
					local lo = tonumber(s:sub(i + 2, i + 5), 16)
					if lo and lo >= 0xDC00 and lo < 0xE000 then
						cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
						i = i + 6
					end
				end
				out[#out + 1] = utf8_char(cp)
			else
				if not unesc[c] then err("bad escape") end
				out[#out + 1] = unesc[c]
				i = j + 2
			end
		end
	end

	local value
	local function arr()
		local r = {}
		pos = pos + 1; ws()
		if s:sub(pos, pos) == "]" then pos = pos + 1; return r end
		while true do
			r[#r + 1] = value(); ws()
			local c = s:sub(pos, pos)
			pos = pos + 1
			if c == "]" then return r end
			if c ~= "," then err("expected , or ]") end
		end
	end
	local function obj()
		local r = {}
		pos = pos + 1; ws()
		if s:sub(pos, pos) == "}" then pos = pos + 1; return r end
		while true do
			ws()
			if s:sub(pos, pos) ~= '"' then err("expected string key") end
			local k = str(); ws()
			if s:sub(pos, pos) ~= ":" then err("expected :") end
			pos = pos + 1
			r[k] = value(); ws()
			local c = s:sub(pos, pos)
			pos = pos + 1
			if c == "}" then return r end
			if c ~= "," then err("expected , or }") end
		end
	end

	function value()
		ws()
		local c = s:sub(pos, pos)
		if c == "{" then return obj()
		elseif c == "[" then return arr()
		elseif c == '"' then return str()
		elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
		elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
		elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
		end
		local n = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
		if not n or n == "" then err("unexpected character") end
		pos = pos + #n
		return tonumber(n)
	end

	local v = value()
	ws()
	if pos <= #s then err("trailing characters") end
	return v
end

CG_JSON = J
return J
