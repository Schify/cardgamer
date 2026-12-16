extends Node
# Pack transfer logic (chunking, ordering, limits) without a network.
const PT := preload("res://scenes/pack_transfer.gd")
var _fails := 0

func _check(ok: bool, what: String) -> void:
	print(("PASS  " if ok else "FAIL  ") + what)
	if not ok:
		_fails += 1

func _bytes(n: int) -> PackedByteArray:
	var b := PackedByteArray()
	b.resize(n)
	for i in n:
		b[i] = (i * 31 + 7) % 256
	return b

func _ready() -> void:
	_check(PT.chunk_count(1) == 1 and PT.chunk_count(PT.CHUNK) == 1 and PT.chunk_count(PT.CHUNK + 1) == 2, "chunk_count rounds up")
	_check(PT.MAX_BYTES == AssetStore.MAX_PACK_BYTES, "the transfer limit equals the store's pack limit")
	_check(PT.Receiver.CHUNK_SIZE == PT.CHUNK and PT.Receiver.MAX_TOTAL == PT.MAX_BYTES, "receiver and sender limits agree")
	_check(PT.CHUNK <= 16000, "chunks stay under the 16 KB data channel message size")
	for n in [1, 14999, 15000, 15001, 100000, 333333]:
		var src := _bytes(n)
		var parts: Array = PT.split(src)
		var rx := PT.Receiver.new()
		var err := rx.begin("h", n, parts.size())
		var ok := err == ""
		for i in parts.size():
			ok = ok and rx.add(i, parts[i]) == ""
		_check(ok and rx.done() and rx.data == src, "%d bytes in %d chunks arrive intact" % [n, parts.size()])
	var src := _bytes(40000)
	var parts: Array = PT.split(src)
	var rx := PT.Receiver.new()
	rx.begin("h", 40000, 3)
	_check(rx.add(1, parts[1]) != "" and not rx.done(), "an out-of-order chunk is an error")
	rx = PT.Receiver.new()
	rx.begin("h", 40000, 3)
	rx.add(0, parts[0])
	_check(rx.add(0, parts[0]) != "", "a repeated chunk is an error")
	rx = PT.Receiver.new()
	_check(rx.add(0, parts[0]) != "", "data before the announcement is an error")
	_check(PT.Receiver.new().begin("h", 0, 1) != "", "a zero size is refused")
	_check(PT.Receiver.new().begin("h", PT.MAX_BYTES + 1, PT.chunk_count(PT.MAX_BYTES + 1)) != "", "an oversized pack is refused before any data")
	_check(PT.Receiver.new().begin("h", 40000, 99) != "", "a chunk count that does not fit the size is refused")
	rx = PT.Receiver.new()
	rx.begin("h", 40000, 3)
	rx.add(0, parts[0])
	_check(rx.add(1, parts[1].slice(0, 100)) != "", "a short middle chunk is an error")
	rx = PT.Receiver.new()
	rx.begin("h", 40000, 3)
	rx.add(0, parts[0]); rx.add(1, parts[1])
	_check(rx.add(2, _bytes(PT.CHUNK)) != "", "more data than announced is an error")
	rx = PT.Receiver.new()
	rx.begin("h", 40000, 3)
	rx.add(0, parts[0]); rx.add(1, parts[1])
	_check(rx.add(2, parts[2].slice(0, 5)) != "" and not rx.done(), "a pack that ends short is an error")
	rx = PT.Receiver.new()
	rx.begin("h", 40000, 3)
	_check(rx.add(0, _bytes(PT.CHUNK + 1)) != "", "an oversized chunk is an error")
	rx = PT.Receiver.new()
	rx.begin("h", 40000, 3)
	rx.add(0, parts[0])
	_check(absf(rx.progress() - 15000.0 / 40000.0) < 0.001, "progress is the share received")
	rx.add(5, parts[1])
	_check(rx.add(1, parts[1]) != "", "after an error the receiver stays failed")
	print("RESULT: ", "ALL PASS" if _fails == 0 else "%d FAILED" % _fails)
	get_tree().quit(_fails)
