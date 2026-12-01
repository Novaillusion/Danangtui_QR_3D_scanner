extends Node
## Tiny local web server (127.0.0.1 only) for the live video preview in the browser.
## Godot can't play .mp4 videos, so the preview runs in the browser using the website's own
## rendering code (preview/preview.html + preview/chroma.js) and reads the current settings
## from this app every few hundred milliseconds.
##
## Routes:
##   GET  /            preview page
##   GET  /chroma.js   green-screen shader (copy of the website's chroma.js)
##   GET  /settings    current settings as JSON (from host.preview_settings())
##   GET  /video       the selected local video file (supports Range requests for seeking)
##   GET  /target      the selected local trigger picture
##   POST /pick        {"color":"#rrggbb"}  → host.on_preview_pick(color)
##   POST /info        {"w":..,"h":..}       → host.on_preview_info(w, h)

var host = null                    # main.gd (untyped: we call its own methods)
var port := 0
var _server := TCPServer.new()
var _clients: Array = []

const CHUNK := 262144


func start() -> int:
	if port != 0:
		return port
	for p in range(47810, 47840):
		if _server.listen(p, "127.0.0.1") == OK:
			port = p
			return port
	return 0


func _process(_delta: float) -> void:
	if port == 0:
		return
	while _server.is_connection_available():
		var peer := _server.take_connection()
		_clients.append({"peer": peer, "in": PackedByteArray(), "handled": false,
			"out": PackedByteArray(), "file": null, "remain": 0, "idle": 0.0})
	for c in _clients.duplicate():
		_service(c, _delta)


func _service(c: Dictionary, delta: float) -> void:
	var peer: StreamPeerTCP = c["peer"]
	peer.poll()
	if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		_close(c)
		return
	# read the request
	if not c["handled"]:
		var avail := peer.get_available_bytes()
		if avail > 0:
			var r: Array = peer.get_partial_data(avail)
			if r[0] == OK:
				var inb: PackedByteArray = c["in"]   # packed arrays are values: copy, append, store back
				inb.append_array(r[1])
				c["in"] = inb
				c["idle"] = 0.0
		else:
			c["idle"] += delta
			if c["idle"] > 10.0:
				_close(c)
				return
		var raw: PackedByteArray = c["in"]
		var head_end := _find_header_end(raw)
		if head_end >= 0:
			var head := raw.slice(0, head_end).get_string_from_utf8()
			var lines := head.split("\r\n")
			var parts := lines[0].split(" ")
			var method: String = parts[0] if parts.size() > 0 else ""
			var path: String = parts[1] if parts.size() > 1 else "/"
			var headers := {}
			for i in range(1, lines.size()):
				var k := lines[i].find(":")
				if k > 0:
					headers[lines[i].left(k).strip_edges().to_lower()] = lines[i].substr(k + 1).strip_edges()
			var body_len := int(headers.get("content-length", "0"))
			if raw.size() - (head_end + 4) >= body_len:
				var body := raw.slice(head_end + 4, head_end + 4 + body_len).get_string_from_utf8()
				c["handled"] = true
				_handle(c, method, path.split("?")[0], headers, body)
	# write the response
	var out: PackedByteArray = c["out"]
	if out.size() > 0:
		var w: Array = peer.put_partial_data(out)
		if w[0] != OK:
			_close(c)
			return
		c["out"] = out.slice(w[1])
	elif c["file"] != null and c["remain"] > 0:
		var f: FileAccess = c["file"]
		var chunk := f.get_buffer(mini(CHUNK, c["remain"]))
		if chunk.is_empty():
			c["remain"] = 0
		else:
			c["remain"] -= chunk.size()
			c["out"] = chunk
	elif c["handled"]:
		_close(c)


func _find_header_end(b: PackedByteArray) -> int:
	for i in range(0, b.size() - 3):
		if b[i] == 13 and b[i + 1] == 10 and b[i + 2] == 13 and b[i + 3] == 10:
			return i
	return -1


func _close(c: Dictionary) -> void:
	var peer: StreamPeerTCP = c["peer"]
	peer.disconnect_from_host()
	if c["file"] != null:
		(c["file"] as FileAccess).close()
		c["file"] = null
	_clients.erase(c)


func _handle(c: Dictionary, method: String, path: String, headers: Dictionary, body: String) -> void:
	if method == "POST":
		var data = JSON.parse_string(body)
		if data is Dictionary and host != null:
			if path == "/pick" and data.has("color"):
				host.on_preview_pick(str(data["color"]))
			elif path == "/info" and data.has("w") and data.has("h"):
				host.on_preview_info(float(data["w"]), float(data["h"]))
		_send_text(c, 200, "application/json", "{}")
		return
	match path:
		"/", "/index.html":
			_send_res_file(c, "res://preview/preview.html", "text/html; charset=utf-8")
		"/chroma.js":
			_send_res_file(c, "res://preview/chroma.js", "application/javascript; charset=utf-8")
		"/settings":
			var s: Dictionary = host.preview_settings() if host != null else {}
			_send_text(c, 200, "application/json", JSON.stringify(s))
		"/video":
			_send_disk_file(c, host.preview_video_path() if host != null else "", headers)
		"/target":
			_send_disk_file(c, host.preview_target_path() if host != null else "", headers)
		_:
			_send_text(c, 404, "text/plain", "not found")


func _send_text(c: Dictionary, code: int, ctype: String, text: String) -> void:
	var body := text.to_utf8_buffer()
	var status := "200 OK" if code == 200 else ("404 Not Found" if code == 404 else str(code))
	var head := "HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" % [status, ctype, body.size()]
	var out := head.to_utf8_buffer()
	out.append_array(body)
	c["out"] = out


func _send_res_file(c: Dictionary, res_path: String, ctype: String) -> void:
	var f := FileAccess.open(res_path, FileAccess.READ)
	if f == null:
		_send_text(c, 404, "text/plain", "missing " + res_path)
		return
	_send_text(c, 200, ctype, f.get_as_text())


## Serve a file from disk, honouring "Range: bytes=a-b" so the browser can stream and loop video.
func _send_disk_file(c: Dictionary, path: String, headers: Dictionary) -> void:
	if path == "" or not FileAccess.file_exists(path):
		_send_text(c, 404, "text/plain", "no file")
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_send_text(c, 404, "text/plain", "cannot open")
		return
	var size := f.get_length()
	var start := 0
	var end := size - 1
	var partial := false
	var rng := str(headers.get("range", ""))
	if rng.begins_with("bytes="):
		var spec := rng.substr(6).split(",")[0].split("-")
		if spec.size() == 2:
			if spec[0] != "":
				start = int(spec[0])
				if spec[1] != "":
					end = mini(int(spec[1]), size - 1)
			elif spec[1] != "":
				start = maxi(0, size - int(spec[1]))
			partial = true
	if start > end or start >= size:
		_send_text(c, 416, "text/plain", "bad range")
		return
	var length := end - start + 1
	var head := ""
	if partial:
		head = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes %d-%d/%d\r\n" % [start, end, size]
	else:
		head = "HTTP/1.1 200 OK\r\n"
	head += "Content-Type: %s\r\nContent-Length: %d\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n" % [_mime(path), length]
	f.seek(start)
	c["out"] = head.to_utf8_buffer()
	c["file"] = f
	c["remain"] = length


func _mime(path: String) -> String:
	match path.get_extension().to_lower():
		"mp4", "m4v":
			return "video/mp4"
		"webm":
			return "video/webm"
		"mov":
			return "video/quicktime"
		"png":
			return "image/png"
		"jpg", "jpeg":
			return "image/jpeg"
		"webp":
			return "image/webp"
	return "application/octet-stream"
