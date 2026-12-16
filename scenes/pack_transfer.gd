extends RefCounted
# Moving a pack from the host to a client over the reliable channel, in small ordered chunks.
# Pure logic (no networking): GameEngine.gd does the RPCs, tests/godot/t_transfer.gd exercises this.
const CHUNK := 15000                          # bytes per message: under the 16 KB WebRTC limit
const MAX_BYTES := 32 * 1024 * 1024           # keep equal to AssetStore.MAX_PACK_BYTES

static func chunk_count(total: int) -> int:
	return maxi(1, (total + CHUNK - 1) / CHUNK)

static func split(bytes: PackedByteArray) -> Array:
	var out: Array = []
	var n := chunk_count(bytes.size())
	for i in n:
		out.append(bytes.slice(i * CHUNK, mini((i + 1) * CHUNK, bytes.size())))
	return out

class Receiver:
	extends RefCounted
	# (an inner class cannot see the constants of its file: kept in step by t_transfer.gd)
	const CHUNK_SIZE := 15000
	const MAX_TOTAL := 32 * 1024 * 1024
	var hash := ""
	var total := 0
	var count := 0
	var data := PackedByteArray()
	var next := 0
	var error := ""

	func begin(h: String, total_bytes: int, chunks: int) -> String:
		hash = h
		if total_bytes <= 0 or total_bytes > MAX_TOTAL:
			return _fail("announced size %d is out of range" % total_bytes)
		if chunks != maxi(1, (total_bytes + CHUNK_SIZE - 1) / CHUNK_SIZE):
			return _fail("chunk count does not match the size")
		total = total_bytes
		count = chunks
		data = PackedByteArray()
		next = 0
		return ""

	# chunks must arrive in order (the channel is reliable and ordered); anything else is an error
	func add(index: int, chunk: PackedByteArray) -> String:
		if error != "":
			return error
		if count == 0:
			return _fail("data before the announcement")
		if index != next:
			return _fail("chunk %d arrived, expected %d" % [index, next])
		if chunk.size() > CHUNK_SIZE or chunk.size() == 0 or (index < count - 1 and chunk.size() != CHUNK_SIZE):
			return _fail("chunk %d has a bad size" % index)
		if data.size() + chunk.size() > total:
			return _fail("more data than announced")
		data.append_array(chunk)
		next += 1
		if next == count and data.size() != total:
			return _fail("the pack is shorter than announced")
		return ""

	func done() -> bool:
		return error == "" and count > 0 and next == count

	func progress() -> float:
		return 0.0 if total == 0 else float(data.size()) / float(total)

	func _fail(why: String) -> String:
		error = why
		return why
