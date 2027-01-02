class_name GSSaveStoreCloud
extends GSSaveStoreMemory

## One player's saves on the GameSpice site, held in memory so [GSSaveSlots] can use them like any other store. [method fetch] fills it once, [method push] sends what changed since. [GSSaveCloud] owns the timing; a game does not use this class directly.

const PATH := "saves"
const DELETE_PATH := "saves/delete"
const HTTP_CONFLICT := 409

## A write or remove needs a [method push].
signal changed
## The site held a newer save under [param key] than the one read here. [param kept_ours] says which copy stays.
signal conflicted(key: String, theirs: String, kept_ours: bool)
signal _push_ended

var player: String = ""
## `post_integration(path, body)` and `get_integration(path, query)`, both awaited: GameSpice Auth's backbone client.
var client: Object = null
## The save version this build writes. A site copy above it wins every conflict, because this build cannot read what it would replace. 0 = no check.
var current_version: int = 0

## key -> sha256 of the copy on the site; a key it has none of is absent.
var _remote: Dictionary[String, String] = {}
## key -> true, for every key that differs from the site.
var _dirty: Dictionary[String, bool] = {}
var _pushing: bool = false


func _init(p_player: String = "", p_client: Object = null) -> void:
	player = p_player
	client = p_client


func write(key: String, text: String) -> GSResult:
	if _data.get(key) == text:
		return GSResult.success(null)
	_data[key] = text
	_mark(key)
	return GSResult.success(null)


func remove(key: String) -> GSResult:
	if _data.erase(key):
		_mark(key)
	return GSResult.success(null)


func set_aside(key: String) -> GSResult:
	var moved := super(key)
	if moved.ok:
		_mark(key)
		_mark(moved.value)
	return moved


func is_dirty() -> bool:
	return not _dirty.is_empty()


## Reads every save the player has. All or nothing: a store that read half would overwrite what it did not see.
func fetch() -> GSResult:
	var listed := await _ask({"player": player})
	if not listed.ok:
		return listed
	for row: Dictionary in (listed.value as Dictionary).get("saves", []):
		var key := str(row["key"])
		var got := await _read_remote(key)
		if not got.ok:
			return got
		if got.value != null:
			_data[key] = str(got.value["text"])
	return GSResult.success(null)


## Sends every change. [param keep_ours] settles a conflict: true overwrites the site's later copy (the player is here now), unless a newer build wrote it, false gives way to it (they left, and play on elsewhere). A key the site refuses for good does not hold up the others; any other failure stops the round. Unsent keys stay for the next call, and the first refusal is returned.
func push(keep_ours: bool = true) -> GSResult:
	while _pushing:
		await _push_ended
	_pushing = true
	var res := GSResult.success(null)
	for key: String in _dirty.keys():
		var sent := await _push_key(key, keep_ours)
		if sent.ok:
			continue
		if not _refuses_key(sent):
			res = sent
			break
		if res.ok:
			res = sent
	_pushing = false
	_push_ended.emit()
	return res


## Whether the site turned down this one document (too large, bad key), as opposed to
## the credential, the rate or the connection.
# hot-script: rules read once per refused upload
static func _refuses_key(res: GSResult) -> bool:
	var status := res.error.http_status
	return status >= 400 and status < 500 and status not in [401, 403, 408, HTTP_CONFLICT, 429]


func _mark(key: String) -> void:
	_dirty[key] = true
	changed.emit()


func _push_key(key: String, keep_ours: bool) -> GSResult:
	if not _data.has(key):
		var held := await _check_delete(key, keep_ours)
		if not held.ok or held.value == true:
			return held
		var gone := await _send(DELETE_PATH, {"player": player, "key": key})
		if gone.ok:
			_remote.erase(key)
			if not _data.has(key):
				_dirty.erase(key)
		return gone
	var text: String = _data[key]
	var res := await _post_text(key, text)
	if not res.ok and res.error.http_status == HTTP_CONFLICT:
		res = await _settle(key, text, keep_ours)
	# Written again while the request was out: still dirty.
	if res.ok and _data.get(key) == text:
		_dirty.erase(key)
	return res


## The delete has no precondition on the site, so the copy there is read first. One that
## was saved elsewhere since gives way to the delete on the same terms as a write does;
## the value is true when it is kept instead.
# hot-script: rules once per deleted slot, around two requests
func _check_delete(key: String, keep_ours: bool) -> GSResult:
	if not _remote.has(key):
		return GSResult.success(false)
	var seen := _remote[key]
	var got := await _read_remote(key)
	if not got.ok:
		return got
	if got.value == null or _remote[key] == seen:
		return GSResult.success(false)
	var theirs := str(got.value["text"])  # perf-lint: allow string_build once per conflicting delete
	var keep := keep_ours and not _is_newer(theirs)
	conflicted.emit(key, theirs, keep)
	if keep:
		return GSResult.success(false)
	_data[key] = theirs
	_dirty.erase(key)
	return GSResult.success(true)


func _post_text(key: String, text: String) -> GSResult:
	var res := await _send(PATH, {"player": player, "key": key, "text": text, "if_sha256": _remote.get(key, "")})
	if res.ok:
		_remote[key] = text.sha256_text()
	return res


## The site's copy is not the one this store last saw.
func _settle(key: String, text: String, keep_ours: bool) -> GSResult:
	var got := await _read_remote(key)
	if not got.ok:
		return got
	if got.value != null:
		var theirs := str(got.value["text"])
		if theirs == text:
			# Our own write, whose answer was lost on the way back.
			return GSResult.success(null)
		var keep := keep_ours and not _is_newer(theirs)
		conflicted.emit(key, theirs, keep)
		if not keep:
			_data[key] = theirs
			_dirty.erase(key)
			return GSResult.success(null)
	return await _post_text(key, text)


func _is_newer(text: String) -> bool:
	return current_version > 0 and GSSaveDocument.version_of(text) > current_version


## The site's row for [param key], or null when there is none; its hash becomes the one the next write is checked against.
func _read_remote(key: String) -> GSResult:
	var res := await _ask({"player": player, "key": key})
	if not res.ok:
		return res
	var row: Variant = (res.value as Dictionary).get("save")
	if row is Dictionary and row.get("text") is String:
		_remote[key] = str(row["text"]).sha256_text()
		return GSResult.success(row)
	_remote.erase(key)
	return GSResult.success(null)


## Untyped on purpose, as in [method _send]: the client adds an integer `ts` to a copy of it.
func _ask(query: Dictionary) -> GSResult:  # perf-lint: allow untyped_array the client adds an int to a copy
	if not is_instance_valid(client):
		return GSResult.fail(GSError.CODE_STATE, "no backbone client")
	return _answer(await client.call(&"get_integration", PATH, query))


func _send(path: String, body: Dictionary) -> GSResult:  # perf-lint: allow untyped_array the client adds an int to a copy
	if not is_instance_valid(client):
		return GSResult.fail(GSError.CODE_STATE, "no backbone client")
	return _answer(await client.call(&"post_integration", path, body))


static func _answer(raw: Variant) -> GSResult:
	var res := raw as GSResult
	if res == null:
		return GSResult.fail(GSError.CODE_INTERNAL, "the client returned something that is not a GSResult")
	if res.ok and not (res.value is Dictionary):
		return GSResult.fail(GSError.CODE_PARSE, "the site's answer is not an object")
	return res
