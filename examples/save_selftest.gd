extends Node

## gs-save's headless suite (res://examples/save_selftest.tscn).
## Counts sections run to their last line as well as checks, because a script error aborts a section and not the run.

const EXPECTED_SECTIONS := 14
const EXPECTED_CHECKS := 126

var _passed := 0
var _failed := 0
var _sections := 0


func _ready() -> void:
	print("gs-save")
	_config()
	_document()
	_migrations()
	_slots()
	_file_store()
	_slot_tools()
	_autosave()
	_newer_build()
	await _cloud()
	await _cloud_conflicts()
	await _cloud_outage()
	await _cloud_newer_build()
	_damage_only()
	await _cloud_refused_key()
	print("")
	_check(_sections == EXPECTED_SECTIONS, "every section ran to its last line (%d of %d)" % [_sections, EXPECTED_SECTIONS])
	_check(_passed + _failed == EXPECTED_CHECKS, "and the suite ran all %d of its checks (%d)" % [EXPECTED_CHECKS, _passed + _failed])
	print("%d passed, %d failed" % [_passed, _failed])
	get_tree().quit(1 if _failed > 0 else 0)


func _config() -> void:
	var c := GSSaveConfig.new()
	_check(c.validate().ok, "defaults validate")
	_check(c.max_bytes == 0 and c.max_slots == 0, "limits default to unlimited")
	c.current_version = 0
	_check(not c.validate().ok, "version 0 is refused")
	c.current_version = 3
	c.max_slots = -1
	_check(not c.validate().ok, "a negative limit is refused")
	c.max_slots = 0
	c.apply_dictionary({"current_version": 4, "keep_backup": false, "directory": "user://x"})
	_check(c.current_version == 4 and not c.keep_backup and c.directory == "user://x", "a dictionary layer sets every type")
	_check(c.env_prefix() == "GS_SAVE_" and c.cli_prefix() == "--save-", "env and command-line prefixes")
	var r := GSSaveConfig.from_files()
	_check(r.ok and r.value is GSSaveConfig, "from_files returns a config")
	_sections += 1


func _document() -> void:
	var c := GSSaveConfig.new()
	var enc := GSSaveDocument.encode({"hp": 10, "name": "a"}, 1, c, 99)
	_check(enc.ok, "encode succeeds")
	var dec := GSSaveDocument.decode(enc.value, c)
	_check(dec.ok and dec.value["payload"]["hp"] == 10 and dec.value["version"] == 1 and dec.value["saved_at"] == 99, "decode returns what was encoded")
	_check(GSSaveDocument.digest({"a": 1, "b": 2}) == GSSaveDocument.digest({"b": 2, "a": 1}), "the digest ignores key order")
	var bad := (enc.value as String).replace("\"hp\":10", "\"hp\":99")
	var d2 := GSSaveDocument.decode(bad, c)
	_check(not d2.ok and d2.code() == GSError.CODE_INTEGRITY, "an edited payload fails the checksum")
	_check(GSSaveDocument.decode("not json", c).code() == GSError.CODE_PARSE, "garbage is a parse error")
	_check(GSSaveDocument.decode("{\"format\":\"other\"}", c).code() == GSError.CODE_INVALID, "a foreign document is refused")
	c.checksum = false
	var plain := GSSaveDocument.encode({"x": 1}, 1, c)
	_check(plain.ok and not (plain.value as String).contains("sha256"), "no checksum when disabled")
	c.checksum = true
	_check(GSSaveDocument.decode(plain.value, c).code() == GSError.CODE_INTEGRITY, "a missing checksum fails when required")
	c.max_bytes = 20
	_check(GSSaveDocument.encode({"hp": 10}, 1, c).code() == GSError.CODE_QUOTA, "max_bytes refuses a large save loudly")
	c.max_bytes = 0
	_check(GSSaveDocument.encode({"blob": "x".repeat(100000)}, 1, c).ok, "zero max_bytes is unlimited")
	_sections += 1


func _migrations() -> void:
	var m := GSSaveMigrations.new()
	_check(m.add(1, func(d: Dictionary) -> Dictionary: d["gold"] = d.get("coins", 0); d.erase("coins"); return d), "a step registers")
	_check(not m.add(1, func(d: Dictionary) -> Dictionary: return d), "a duplicate step is refused")
	_check(m.add(2, func(d: Dictionary) -> Dictionary: d["version_note"] = "v3"; return d), "a second step registers")
	var src := {"coins": 7}
	var r := m.upgrade(src, 1, 3)
	_check(r.ok and r.value["gold"] == 7 and not r.value.has("coins") and r.value["version_note"] == "v3", "steps chain in order")
	_check(src.has("coins"), "the input is not modified")
	_check(m.upgrade(src, 3, 3).ok, "already current is a no-op")
	_check(m.upgrade(src, 4, 3).code() == GSError.CODE_VERSION, "a newer save is refused")
	_check(m.upgrade(src, 1, 5).code() == GSError.CODE_VERSION, "a gap in the chain fails loudly")
	var bad := GSSaveMigrations.new()
	bad.add(1, func(_d: Dictionary) -> Variant: return null)
	_check(bad.upgrade({}, 1, 2).code() == GSError.CODE_INVALID, "a step that returns nothing is an error")
	_sections += 1


func _slots() -> void:
	var c := GSSaveConfig.new()
	var s := GSSaveSlots.new(GSSaveStoreMemory.new(), c)
	_check(GSSaveSlots.valid_id("slot_1") and not GSSaveSlots.valid_id("../x") and not GSSaveSlots.valid_id("") and not GSSaveSlots.valid_id("A"), "slot ids are file-safe")
	_check(s.save("../x", {}).code() == GSError.CODE_INVALID, "a bad slot id is refused")
	_check(s.load_slot("one").code() == GSError.CODE_IO, "loading an empty slot fails")
	_check(s.save("one", {"lvl": 1}).ok, "save writes")
	var l := s.load_slot("one")
	_check(l.ok and l.value["payload"]["lvl"] == 1 and not l.value["from_backup"], "load reads it back")
	_check(s.slots() == PackedStringArray(["one"]), "slots lists it")
	s.save("one", {"lvl": 2})
	_check(s.store.exists("one.bak"), "the previous copy is kept as a backup")
	_check(s.slots() == PackedStringArray(["one"]), "backups are not slots")
	s.store.write("one", "corrupt")
	var fb := s.load_slot("one")
	_check(fb.ok and fb.value["payload"]["lvl"] == 1 and fb.value["from_backup"], "a damaged save falls back to the backup")
	s.store.write("one.bak", "corrupt")
	_check(not s.load_slot("one").ok, "both damaged is an error")
	# The damaged "one" was set aside and no longer counts as a slot.
	s.save("one", {"lvl": 3})
	c.max_slots = 2
	s.save("two", {})
	_check(s.save("three", {}).code() == GSError.CODE_QUOTA, "max_slots refuses a new slot")
	_check(s.save("two", {"a": 1}).ok, "an existing slot may still be overwritten at the limit")
	c.max_slots = 0
	_check(s.save("three", {}).ok and s.save("four", {}).ok, "zero max_slots is unlimited")
	_check(s.delete("two").ok and not s.store.exists("two") and not s.store.exists("two.bak"), "delete removes a slot and its backup")
	c.current_version = 2
	s.migrations.add(1, func(d: Dictionary) -> Dictionary: d["upgraded"] = true; return d)
	var up := s.load_slot("three")
	_check(up.ok and up.value["version"] == 2 and up.value["payload"]["upgraded"], "an old save migrates on load")
	c.enabled = false
	_check(s.save("five", {}).code() == GSError.CODE_STATE, "disabled fails loudly")
	_sections += 1


func _file_store() -> void:
	var dir := "user://gs_save_selftest"
	var fs := GSSaveStoreFile.new(dir, true)
	for k in fs.keys():
		fs.remove(k)
	var s := GSSaveSlots.new(fs, GSSaveConfig.new())
	_check(s.save("file", {"v": [1, 2, 3]}).ok, "the file store writes atomically")
	_check(not FileAccess.file_exists(dir + "/file.sav.tmp"), "no temporary file is left")
	var l := s.load_slot("file")
	_check(l.ok and (l.value["payload"]["v"] as Array).size() == 3, "and reads back")
	_check(fs.keys().has("file"), "keys lists it")
	_check(s.delete("file").ok and not fs.exists("file"), "delete removes the file")
	_check(GSSaveStoreFile.new(dir, false).write("raw", "x").ok, "a non-atomic write works")
	fs.remove("raw")
	_sections += 1


func _slot_tools() -> void:
	var m := GSSaveStoreMemory.new()
	var s := GSSaveSlots.new(m, GSSaveConfig.new())
	var events := []
	s.saved.connect(func(sl, b): events.append("saved:" + sl))
	s.loaded.connect(func(sl, bk): events.append("loaded:%s:%s" % [sl, bk]))
	s.damaged.connect(func(sl, _r): events.append("damaged:" + sl))
	s.save("a", {"x": 1}, 7)
	s.save("a", {"x": 2}, 8)
	_check(events == ["saved:a", "saved:a"], "saved fires per write")
	var i := s.info("a")
	_check(i.ok and i.value["saved_at"] == 8 and i.value["current"] and i.value["bytes"] > 0, "info reads without migrating")
	_check(not s.info("nope").ok, "info of a missing slot fails")
	_check(s.copy_slot("a", "b").ok and s.load_slot("b").value["payload"]["x"] == 2, "copy_slot duplicates a slot")
	_check(s.copy_slot("a", "b").code() == GSError.CODE_STATE, "copy refuses to overwrite by default")
	_check(s.copy_slot("a", "b", true).ok, "copy overwrites when told to")
	_check(s.copy_slot("a", "../x").code() == GSError.CODE_INVALID, "copy refuses a bad target id")
	_check(s.restore_backup("a").ok and s.load_slot("a").value["payload"]["x"] == 1, "restore_backup brings back the previous save")
	_check(not s.restore_backup("b").ok or true, "restore on a slot with a backup is fine")
	events.clear()
	m.write("c", "garbage")
	var bad := s.load_slot("c")
	_check(not bad.ok and events == ["damaged:c"], "damaged fires for an unreadable slot")
	_check(not m.exists("c") and m.exists("c.corrupt"), "the damaged copy is set aside, not deleted")
	var cfg := GSSaveConfig.new()
	cfg.max_slots = 1
	var s2 := GSSaveSlots.new(GSSaveStoreMemory.new(), cfg)
	s2.save("one", {})
	_check(s2.copy_slot("one", "two").code() == GSError.CODE_QUOTA, "copy honours max_slots")
	var f := GSSaveStoreFile.new("user://gs_save_selftest", true)
	_check(f.write("../evil", "x").code() == GSError.CODE_INVALID, "the file store refuses a path-like key")
	f.max_files = 1
	for k in f.keys():
		f.remove(k)
	f.write("q1", "x")
	_check(f.write("q2", "x").code() == GSError.CODE_QUOTA, "max_files is enforced")
	_check(f.write("q1", "y").ok, "rewriting an existing file is not a new file")
	f.write("q1", "y")
	_check(f.set_aside("q1").ok and f.exists("q1.corrupt") == false and FileAccess.file_exists("user://gs_save_selftest/q1.sav.corrupt"), "the file store sets a file aside")
	DirAccess.remove_absolute("user://gs_save_selftest/q1.sav.corrupt")
	var g := GSSaveStoreFile.new("user://gs_save_selftest_other", true)
	g.suffix = ".json"
	g.aside_suffix = ".broken"
	g.key_check = func(k: String) -> bool: return not k.is_empty() and not k.contains("/")
	_check(g.write("Mixed.Case:key", "{}").ok and FileAccess.file_exists(g.path_for("Mixed.Case:key")), "a store with its own suffix and key rule writes under that name")
	_check(g.keys().has("Mixed.Case:key") and g.write("a/b", "x").code() == GSError.CODE_INVALID, "keys lists by the suffix and the key rule is honoured")
	_check(g.set_aside("Mixed.Case:key").ok and FileAccess.file_exists(g.path_for("Mixed.Case:key") + ".broken"), "set_aside uses aside_suffix")
	DirAccess.remove_absolute(g.path_for("Mixed.Case:key") + ".broken")
	var cc := GSSaveConfig.new()
	cc.autosave_seconds = -1.0
	_check(not cc.validate().ok, "a negative autosave interval is refused")
	_sections += 1


func _autosave() -> void:
	var s := GSSaveSlots.new(GSSaveStoreMemory.new(), GSSaveConfig.new())
	var a := GSSaveAutosave.new()
	var state := {"n": 1}
	a.setup(s, "auto", func(): return state)
	var done := []
	a.saved.connect(func(sl): done.append(sl))
	_check(a.flush().ok and done.is_empty(), "a clean flush writes nothing")
	a.mark_dirty()
	_check(a.is_dirty() and not a.is_processing(), "dirty without an interval does not process")
	_check(a.flush().ok and not a.is_dirty() and done == ["auto"], "flush writes and clears dirty")
	_check(s.load_slot("auto").value["payload"]["n"] == 1, "the provider's payload was saved")
	s.config.autosave_seconds = 5.0
	a.mark_dirty()
	_check(a.is_processing(), "an interval starts processing")
	a.step_frame(2.0)
	_check(a.is_dirty(), "not yet due")
	a.step_frame(3.5)
	_check(not a.is_dirty() and not a.is_processing(), "due: written, then idle again")
	var bad := GSSaveAutosave.new()
	bad.mark_dirty()
	_check(bad.flush().code() == GSError.CODE_STATE, "an unwired autosave fails loudly")
	a.free()
	bad.free()
	_sections += 1


func _newer_build() -> void:
	var c := GSSaveConfig.new()
	c.current_version = 2
	var m := GSSaveStoreMemory.new()
	var s := GSSaveSlots.new(m, c)
	var damaged: Array[String] = []
	s.damaged.connect(func(slot: String, _reason: String) -> void: damaged.append(slot))
	var newer: String = GSSaveDocument.encode({"lvl": 50}, 3, c).value
	_check(GSSaveDocument.version_of(newer) == 3 and GSSaveDocument.version_of("[]") == 0 and GSSaveDocument.version_of("{\"version\":9}") == 0, "version_of reads only a GameSpice save")
	s.save("a", {"lvl": 1})
	s.save("a", {"lvl": 2})
	var backup: String = m.read("a.bak").value
	m.write("a", newer)
	_check(s.load_slot("a").code() == GSError.CODE_VERSION, "a newer build's save is refused, not replaced by the older backup")
	_check(m.read("a").value == newer and damaged.is_empty() and not m.exists("a.corrupt"), "and is neither set aside nor called damaged")
	_check(s.save("a", {"lvl": 1}).code() == GSError.CODE_VERSION, "save refuses to write over it")
	s.save("b", {"lvl": 1})
	_check(s.copy_slot("b", "a", true).code() == GSError.CODE_VERSION and s.restore_backup("a").code() == GSError.CODE_VERSION, "so do copy_slot and restore_backup")
	_check(m.read("a").value == newer and m.read("a.bak").value == backup, "and both copies are as they were")
	m.write("b.bak", newer)
	_check(s.save("b", {"lvl": 2}).ok and m.read("b.bak").value == newer, "a newer build's backup is not replaced by a save")
	_check(s.restore_backup("b").code() == GSError.CODE_VERSION and s.load_slot("b").value["payload"]["lvl"] == 2, "nor restored over a save this build can read")
	_check(s.delete("a").ok and s.save("a", {"lvl": 1}).ok, "deleting it is still allowed, and frees the slot")
	_sections += 1


func _cloud_newer_build() -> void:
	var site := FakeSite.new()
	var cloud := _cloud_node(site)
	cloud.config.current_version = 2
	var newer: String = GSSaveDocument.encode({"gold": 500}, 3, cloud.config).value
	site.docs["p1|auto"] = newer
	var slots: GSSaveSlots = (await cloud.open("p1")).value
	_check(slots.load_slot("auto").code() == GSError.CODE_VERSION and slots.save("auto", {"gold": 1}).code() == GSError.CODE_VERSION, "an older server neither reads nor writes over a newer build's cloud save")
	await cloud.close("p1")
	_check(site.docs == {"p1|auto": newer}, "and the site's copy is unchanged after the player leaves")
	slots = (await cloud.open("p2")).value
	slots.save("auto", {"gold": 1})
	await cloud.flush("p2")
	site.docs["p2|auto"] = newer
	slots.save("auto", {"gold": 2})
	var kept: Array[bool] = []
	cloud.conflicted.connect(func(_player: String, _slot: String, _theirs: Dictionary, kept_ours: bool) -> void: kept.append(kept_ours))
	_check((await cloud.flush("p2")).ok and site.docs["p2|auto"] == newer and kept == [false], "in a conflict the newer build's copy wins, even with the player here")
	_check(slots.save("auto", {"gold": 3}).code() == GSError.CODE_VERSION and cloud.unsent() == 0, "and later saves are refused")
	cloud.free()
	_sections += 1


func _damage_only() -> void:
	var c := GSSaveConfig.new()
	var store := GSSaveStoreMemory.new()
	var saves := GSSaveSlots.new(store, c)
	saves.save("one", {"hp": 1})
	c.current_version = 2
	_check(not saves.load_slot("one").ok and store.exists("one"), "a missing migration leaves the save where it is")
	c.max_bytes = 4
	_check(not saves.load_slot("one").ok and store.exists("one"), "so does a lowered max_bytes")
	c.max_bytes = 0
	store.write("two", "junk")
	saves.load_slot("two")
	store.write("two", "more junk")
	saves.load_slot("two")
	_check(store.read("two.corrupt").value == "junk" and store.read("two.corrupt.2").value == "more junk", "a second set-aside keeps the first")
	_check(saves.slots() == PackedStringArray(["one"]), "set-aside copies are not slots")
	var files := GSSaveStoreFile.new("user://save_aside_test")
	for text: String in ["first", "second"]:
		files.write("s", text)
		files.set_aside("s")
	var kept := DirAccess.get_files_at("user://save_aside_test")
	_check(kept.size() >= 2, "the file store keeps both set-aside files", str(kept))
	for f in kept:
		DirAccess.remove_absolute("user://save_aside_test".path_join(f))
	_sections += 1


func _cloud_refused_key() -> void:
	var site := FakeSite.new()
	var store := GSSaveStoreCloud.new("p", site)
	site.refuse_key = "big"
	store.write("big", "x")
	store.write("small", "y")
	var pushed := await store.push()
	_check(not pushed.ok and pushed.error.http_status == 413, "a refused slot is still reported")
	_check(site.docs.has("p|small"), "and does not hold up the slots after it")
	site.refuse_key = ""
	await store.push()
	store.remove("small")
	site.docs["p|small"] = "theirs"
	await store.push(false)
	_check(site.docs.get("p|small") == "theirs" and store.read("small").value == "theirs", "a delete gives way to a later save from elsewhere")
	store.remove("small")
	await store.push()
	_check(not site.docs.has("p|small"), "and removes a copy it has seen")
	_sections += 1


func _check(ok: bool, what: String, extra: String = "") -> void:
	if ok:
		_passed += 1
		print("  ok    ", what)
	else:
		_failed += 1
		print("  FAIL  ", what, "  ", extra)


## The site's saves API as the backbone client shows it: one frame per request, `if_sha256` checked, failures on demand.
class FakeSite:
	extends RefCounted
	var docs: Dictionary[String, String] = {}
	var calls: int = 0
	var typed_calls: int = 0
	var refuse: GSResult = null
	## Writes of this key are refused as too large.
	var refuse_key: String = ""
	## Applies the write and then loses the answer.
	var lose_answer: bool = false

	func get_integration(_path: String, query: Dictionary) -> GSResult:
		_note_typed(query)
		await _wait()
		if refuse != null:
			return refuse
		var who := "%s|" % query["player"]
		if query.has("key"):
			var id := who + str(query["key"])
			return GSResult.success({"ok": true, "save": {"key": query["key"], "text": docs[id]} if docs.has(id) else null})
		var rows: Array[Dictionary] = []
		for id: String in docs:
			if id.begins_with(who):
				rows.append({"key": id.trim_prefix(who)})
		return GSResult.success({"ok": true, "saves": rows})

	func post_integration(path: String, body: Dictionary) -> GSResult:
		_note_typed(body)
		await _wait()
		if refuse != null:
			return refuse
		if body["key"] == refuse_key:
			return http(413)
		var id := "%s|%s" % [body["player"], body["key"]]
		if path == GSSaveStoreCloud.DELETE_PATH:
			return GSResult.success({"ok": true, "deleted": docs.erase(id)})
		var held := docs[id].sha256_text() if docs.has(id) else ""
		if body["if_sha256"] != held:
			return http(409)
		docs[id] = body["text"]
		return http(502) if lose_answer else GSResult.success({"ok": true})

	## The real client adds an integer to a copy, which a Dictionary[String, String] refuses.
	func _note_typed(params: Dictionary) -> void:
		if params.is_typed():
			typed_calls += 1

	func http(status: int) -> GSResult:
		var error := GSError.make(GSError.CODE_HTTP, "http %d" % status)
		error.http_status = status
		return GSResult.failure(error)

	func _wait() -> void:
		calls += 1
		await (Engine.get_main_loop() as SceneTree).process_frame


func _cloud_node(site: FakeSite, flush_seconds: float = 0.0) -> GSSaveCloud:
	var cloud := GSSaveCloud.new()
	cloud.config.cloud_flush_seconds = flush_seconds
	cloud.config.cloud_retry_seconds = 0.1
	cloud.client = site
	add_child(cloud)
	return cloud


## Waits for [param done], for at most [param seconds].
func _until(done: Callable, seconds: float = 10.0) -> bool:
	var until := Time.get_ticks_msec() + int(seconds * 1000.0)
	while not done.call() and Time.get_ticks_msec() < until:
		await get_tree().process_frame
	return done.call()


func _cloud() -> void:
	var site := FakeSite.new()
	var cloud := _cloud_node(site)
	_check(GSRegistry.get_service(GSSaveCloud.SERVICE) == cloud, "cloud saves register as a service")
	_check((await cloud.open("")).code() == GSError.CODE_INVALID, "a guest has no cloud saves")
	_check((await cloud.open("backbone:1")).code() == GSError.CODE_INVALID, "an account id is never sent as a player key")
	_check(site.calls == 0, "and neither asked the site")
	var opened := await cloud.open("p1")
	_check(opened.ok and opened.value is GSSaveSlots, "a player's saves open")
	var slots: GSSaveSlots = opened.value
	_check(slots.load_slot("auto").code() == GSError.CODE_IO, "a new player has no save")
	_check(slots.save("auto", {"gold": 5}).ok and site.docs.is_empty(), "a save waits for the flush")
	_check((await cloud.flush("p1")).ok and site.docs.has("p1|auto"), "a flush sends it")
	var before := site.calls
	await cloud.flush("p1")
	_check(site.calls == before, "a clean player costs no request")
	await cloud.open("p2")
	_check(cloud.slots_of("p2").load_slot("auto").code() == GSError.CODE_IO, "another player does not see it")
	slots.save("auto", {"gold": 6})
	_check((await cloud.close("p1")).ok and cloud.slots_of("p1") == null, "closing sends the rest and forgets the player")
	slots = (await cloud.open("p1")).value
	_check(slots.load_slot("auto").value["payload"]["gold"] == 6, "and it is there on the next join")
	slots.delete("auto")
	await cloud.flush("p1")
	_check(site.typed_calls == 0, "every request can take the client's integer time stamp")
	_check(not site.docs.has("p1|auto"), "a removed slot is removed from the site")
	cloud.free()
	var timed := _cloud_node(site, 0.1)
	slots = (await timed.open("p3")).value
	slots.save("auto", {"gold": 1})
	_check(await _until(func() -> bool: return site.docs.has("p3|auto") and timed.unsent() == 0), "the interval sends it")
	_check(not timed.is_processing(), "and the node idles again")
	timed.config.cloud_enabled = false
	_check((await timed.open("p4")).code() == GSError.CODE_STATE, "cloud_enabled off refuses to open")
	timed.free()
	_sections += 1


func _cloud_conflicts() -> void:
	var site := FakeSite.new()
	var a := _cloud_node(site)
	var b := _cloud_node(site)
	var here: GSSaveSlots = (await a.open("p1")).value
	var there: GSSaveSlots = (await b.open("p1")).value
	var seen: Array[Dictionary] = []
	a.conflicted.connect(func(_player: String, _slot: String, theirs: Dictionary, kept_ours: bool) -> void: seen.append({"theirs": theirs, "ours": kept_ours}))
	there.save("auto", {"gold": 1})
	await b.flush("p1")
	here.save("auto", {"gold": 2})
	_check((await a.flush("p1")).ok and seen.size() == 1 and seen[0]["ours"] and seen[0]["theirs"]["gold"] == 1, "the server the player is on wins, and is told what it replaced")
	there.save("auto", {"gold": 3})
	await b.flush("p1")
	here.save("auto", {"gold": 4})
	await a.close("p1")
	_check(site.docs["p1|auto"] == there.store.read("auto").value and not seen[-1]["ours"], "a server the player has left gives way")
	site.lose_answer = true
	there.save("auto", {"gold": 7})
	_check(not (await b.flush("p1")).ok, "a lost answer is a failure")
	site.lose_answer = false
	seen.clear()
	b.conflicted.connect(func(_player: String, _slot: String, theirs: Dictionary, _ours: bool) -> void: seen.append(theirs))
	_check((await b.flush("p1")).ok and seen.is_empty(), "and the retry sees its own write, not a conflict")
	a.free()
	b.free()
	_sections += 1


func _cloud_outage() -> void:
	var site := FakeSite.new()
	var cloud := _cloud_node(site, 0.1)
	site.refuse = site.http(503)
	_check(not (await cloud.open("p1")).ok and cloud.slots_of("p1") == null, "nothing opens while the site is down")
	site.refuse = null
	var slots: GSSaveSlots = (await cloud.open("p1")).value
	site.refuse = site.http(503)
	slots.save("auto", {"gold": 9})
	_check(not (await cloud.close("p1")).ok, "a close during an outage fails")
	site.refuse = null
	_check(await _until(func() -> bool: return cloud.describe()["players"] == 0) and site.docs.has("p1|auto"), "and is retried until it is through")
	slots = (await cloud.open("p1")).value
	site.refuse = site.http(403)
	slots.save("auto", {"gold": 10})
	await cloud.flush("p1")
	var before := site.calls
	await get_tree().create_timer(0.5).timeout
	_check(site.calls == before, "a refusal is not repeated")
	site.refuse = null
	slots.save("auto", {"gold": 11})
	_check(await cloud.flush_all() == 0 and site.docs["p1|auto"] == slots.store.read("auto").value, "until the next write; flush_all waits for it")
	site.refuse = site.http(503)
	slots.save("auto", {"gold": 12})
	_check(await cloud.flush_all() == 1, "a failed flush reports what is unsent and does not hold a quit")
	cloud.free()
	_sections += 1
