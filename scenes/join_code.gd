extends RefCounted
# The text players copy between devices when connecting without a server.
#
#   "CG1" + base32( deflate(json) + first 4 bytes of sha256 )      letters A-Z and digits 2-7 only, no padding
#
# Why this shape: chat apps, mail clients and text boxes love to "fix" text. Plain base64 contains + / = and its length
# is a multiple of 4: links lose a trailing "=", forms turn "+" into a space, markdown eats underscores. Base32 survives
# all of that, and the check bytes tell a code that was cut off or altered from one that was never a code.
# Whitespace and "-" anywhere are ignored, and letters may be lower case.
# The old base64 format is still understood when there is no "CG1" prefix.

const PREFIX := "CG1"
const ALPHABET := "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
const MAX_CHARS := 40000
const MAX_JSON_BYTES := 60000

static func b32_encode(b: PackedByteArray) -> String:
	var out := ""
	var buf := 0
	var bits := 0
	for byte in b:
		buf = (buf << 8) | int(byte)
		bits += 8
		while bits >= 5:
			out += ALPHABET[(buf >> (bits - 5)) & 31]
			bits -= 5
		buf &= (1 << bits) - 1
	if bits > 0:
		out += ALPHABET[(buf << (5 - bits)) & 31]
	return out

# null when a character is not in the alphabet
static func b32_decode(s: String) -> Variant:
	var out := PackedByteArray()
	var buf := 0
	var bits := 0
	for ch in s:
		var v := ALPHABET.find(ch)
		if v < 0:
			return null
		buf = (buf << 5) | v
		bits += 5
		if bits >= 8:
			out.append((buf >> (bits - 8)) & 255)
			bits -= 8
		buf &= (1 << bits) - 1
	return out

static func _check(b: PackedByteArray) -> PackedByteArray:
	var c := HashingContext.new()
	c.start(HashingContext.HASH_SHA256)
	c.update(b)
	return c.finish().slice(0, 4)

static func encode(text: String) -> String:
	var raw := text.to_utf8_buffer()
	var packed := raw.compress(FileAccess.COMPRESSION_DEFLATE)
	var body := PackedByteArray()
	body.append_array(packed)
	body.append_array(_check(packed))
	return PREFIX + b32_encode(body)

# {ok: true, text} or {ok: false, error}
static func decode(code: String) -> Dictionary:
	var t := ""
	for ch in code.to_upper():
		if ch != " " and ch != "\n" and ch != "\r" and ch != "\t" and ch != "-":
			t += ch
	if t.is_empty():
		return {"ok": false, "error": "empty", "chars": 0, "head": "", "tail": ""}
	var head := t.left(9)
	var tail := t.right(6)
	if t.length() > MAX_CHARS:
		return {"ok": false, "error": "too long", "chars": t.length(), "head": head, "tail": tail}
	if not t.begins_with(PREFIX):
		return {"ok": false, "error": "not a code", "chars": t.length(), "head": head, "tail": tail}
	var body = b32_decode(t.substr(PREFIX.length()))
	if body == null:
		return {"ok": false, "error": "altered", "chars": t.length(), "head": head, "tail": tail}
	if body.size() < 6:
		return {"ok": false, "error": "cut off", "chars": t.length(), "head": head, "tail": tail}
	var packed: PackedByteArray = body.slice(0, body.size() - 4)
	if _check(packed) != body.slice(body.size() - 4):
		return {"ok": false, "error": "cut off or altered", "chars": t.length(), "head": head, "tail": tail}
	var raw := packed.decompress_dynamic(MAX_JSON_BYTES, FileAccess.COMPRESSION_DEFLATE)
	if raw.is_empty():
		return {"ok": false, "error": "not a code", "chars": t.length(), "head": head, "tail": tail}
	return {"ok": true, "text": raw.get_string_from_utf8(), "chars": t.length(), "head": head, "tail": tail}
