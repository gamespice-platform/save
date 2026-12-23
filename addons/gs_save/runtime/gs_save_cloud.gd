class_name GSSaveCloud
extends Node

## Cloud saves for a game server: a signed-in player's saves, kept on the GameSpice site for this app. [method open] a player when they join, use the [GSSaveSlots] it gives, [method close] them when they leave. Writes are sent every [member GSSaveConfig.cloud_flush_seconds] and retried through an outage.
##
## The server is the authority: the site takes these saves from a server credential only (scopes `SAVES_READ` and `SAVES_WRITE`), never from a player, and the credential decides which app they belong to. The client is GameSpice Auth's `gs_backbone_client`, found by name, so GameSpice Auth is not a dependency.

const CHANNEL := "save.cloud"
const SERVICE := &"gs_save_cloud"
## An account id, which must never leave as a player key.
const ACCOUNT_PREFIX := "backbone:"

## Two servers wrote the same save. [param theirs] is the site's copy, migrated ({} when it cannot be read); [param kept_ours] says whether this server's replaced it.
signal conflicted(player: String, slot: String, theirs: Dictionary, kept_ours: bool)
## Saves could not be sent. They are kept and retried while [param retrying].
signal failed(player: String, error: GSError, retrying: bool)

var config: GSSaveConfig = GSSaveConfig.new()
## Shared by every player's slots.
var migrations: GSSaveMigrations = GSSaveMigrations.new()
var client: Object = null
var client_service: StringName = &"gs_backbone_client"

var _seats: Dictionary[String, Seat] = {}
var _wait: float = 0.0
var _busy: bool = false


## One open player.
class Seat:
	extends RefCounted
	var store: GSSaveStoreCloud
	var slots: GSSaveSlots
	## Opens not yet closed; 0 while the last saves are still on their way.
	var opens: int = 1
	var failures: int = 0
	## The site refused these saves; nothing is sent until the game writes again.
	var refused: bool = false


func _ready() -> void:
	set_process(false)
	GSRegistry.register(SERVICE, self)


func _exit_tree() -> void:
	GSRegistry.unregister_instance(SERVICE, self)
	var lost := unsent()
	if lost > 0:
		GSLog.warn(CHANNEL, "closing with unsent saves; await flush_all() before quitting", {"players": lost})


## Whether a save could be sent now: cloud saves are on and this server has a backbone client.
func is_available() -> bool:
	if not config.enabled or not config.cloud_enabled:
		return false
	if not is_instance_valid(client):
		client = GSRegistry.get_service(client_service)
	return client != null and client.has_method(&"post_integration") and client.has_method(&"get_integration")


## Reads [param player]'s saves; the value is their [GSSaveSlots]. [param player] is the key the backbone issued for them here (the `scoped_key` claim); a guest has none and is refused. On failure nothing is open: play on without saving, or try again.
func open(player: String) -> GSResult:
	if player.is_empty() or player.begins_with(ACCOUNT_PREFIX):
		return GSResult.fail(GSError.CODE_INVALID, "not a player key: cloud saves need a signed-in player")
	if not is_available():
		return GSResult.fail(GSError.CODE_STATE, "cloud saves are off or this server has no backbone client")
	if _seats.has(player):
		return _reopen(player)
	var store := GSSaveStoreCloud.new(player, client)
	store.current_version = config.current_version
	var got := await store.fetch()
	if not got.ok:
		return got
	if _seats.has(player):
		return _reopen(player)
	var seat := Seat.new()
	seat.store = store
	seat.slots = GSSaveSlots.new(store, _slot_config())
	seat.slots.migrations = migrations
	store.changed.connect(_on_changed.bind(player))
	store.conflicted.connect(_on_conflicted.bind(player))
	_seats[player] = seat
	return GSResult.success(seat.slots)


## [param player]'s slots, or null when they are not open.
func slots_of(player: String) -> GSSaveSlots:
	var seat: Seat = _seats.get(player)
	return seat.slots if seat != null and seat.opens > 0 else null


## [param player] left. Sends what is unsent and forgets them; through an outage it keeps trying for [member GSSaveConfig.cloud_close_attempts].
func close(player: String) -> GSResult:
	var seat: Seat = _seats.get(player)
	if seat == null or seat.opens == 0:
		return GSResult.success(null)
	seat.opens -= 1
	return await _push(player, seat)


## Sends [param player]'s unsent saves now.
func flush(player: String) -> GSResult:
	var seat: Seat = _seats.get(player)
	if seat == null:
		return GSResult.success(null)
	return await _push(player, seat)


## Sends everybody's unsent saves, for at most [member GSSaveConfig.cloud_quit_seconds]. Await it before quitting. Returns how many players still have unsent saves.
func flush_all() -> int:
	var waiting: Dictionary[String, bool] = {}
	for player: String in _seats:
		if _seats[player].store.is_dirty():
			waiting[player] = true
	for player: String in waiting.keys():
		_flush_one(player, waiting)
	var until := Time.get_ticks_msec() + int(config.cloud_quit_seconds * 1000.0)
	while not waiting.is_empty() and is_inside_tree():
		if config.cloud_quit_seconds > 0.0 and Time.get_ticks_msec() >= until:
			break
		await get_tree().process_frame
	return unsent()


## How many players have saves the site does not hold yet.
func unsent() -> int:
	var count := 0
	for seat: Seat in _seats.values():
		count += 1 if seat.store.is_dirty() else 0
	return count


func describe() -> Dictionary[String, Variant]:
	return {"available": is_available(), "players": _seats.size(), "unsent": unsent()}


## Whether sending the same request again can work: transport errors, 429 and 5xx, and a client that is pausing. Any other refusal cannot.
static func worth_retry(res: GSResult) -> bool:
	if res.ok:
		return false
	if res.error.retry_after > 0.0 or res.error.code == GSError.CODE_RATE_LIMITED:
		return true
	var status := res.error.http_status
	return (res.is_retryable() and status == 0) or status == 409 or status == 429 or status >= 500


func _flush_one(player: String, waiting: Dictionary[String, bool]) -> void:
	await flush(player)
	waiting.erase(player)


func _reopen(player: String) -> GSResult:
	var seat := _seats[player]
	seat.opens += 1
	seat.failures = 0
	return GSResult.success(seat.slots)


## The site replaces a document whole, so a backup slot would only double the traffic.
func _slot_config() -> GSSaveConfig:
	var c := config.duplicate() as GSSaveConfig
	c.keep_backup = false
	return c


func _push(player: String, seat: Seat) -> GSResult:
	var res := await seat.store.push(seat.opens > 0)
	if res.ok:
		seat.failures = 0
		seat.refused = false
	else:
		_note_failure(player, seat, res)
	if seat.opens == 0 and (seat.refused or not seat.store.is_dirty()) and _seats.get(player) == seat:
		_seats.erase(player)
	return res


func _note_failure(player: String, seat: Seat, res: GSResult) -> void:
	seat.failures += 1
	var given_up := seat.opens == 0 and config.cloud_close_attempts > 0 and seat.failures >= config.cloud_close_attempts
	seat.refused = given_up or not worth_retry(res)
	if seat.refused or seat.failures == 1:
		GSLog.result(CHANNEL, "a player's saves were not sent" if seat.refused else "a player's saves were not sent; retrying", res)
	failed.emit(player, res.error, not seat.refused)
	if not seat.refused:
		_wake(_retry_delay(seat.failures, res.error.retry_after))


func _retry_delay(failures: int, asked: float) -> float:
	var delay := config.cloud_retry_seconds * pow(2.0, mini(failures - 1, 16))
	if config.cloud_retry_max_seconds > 0.0:
		delay = minf(delay, config.cloud_retry_max_seconds)
	return maxf(delay, asked)


func _on_changed(player: String) -> void:
	var seat: Seat = _seats.get(player)
	if seat == null:
		GSLog.warn(CHANNEL, "a save was written after its player was closed, and is dropped")
		return
	seat.refused = false
	if config.cloud_flush_seconds > 0.0 and not is_processing():
		_wake(config.cloud_flush_seconds)


func _on_conflicted(key: String, theirs: String, kept_ours: bool, player: String) -> void:
	GSLog.info(CHANNEL, "another server saved this player too", {"slot": key, "kept_ours": kept_ours})
	var payload: Dictionary[Variant, Variant] = {}
	var dec := GSSaveDocument.decode(theirs, config)
	if dec.ok:
		var up := migrations.upgrade(dec.value["payload"], dec.value["version"], config.current_version)
		if up.ok:
			payload.assign(up.value)
	conflicted.emit(player, key, payload, kept_ours)


func _wake(delay: float) -> void:
	_wait = maxf(delay, 0.1)
	set_process(true)


func _process(delta: float) -> void:
	_wait -= delta
	if _wait <= 0.0 and not _busy:
		_send_due()


func _send_due() -> void:
	_busy = true
	set_process(false)
	for player: String in _seats.keys():
		var seat: Seat = _seats.get(player)
		if seat != null and seat.store.is_dirty() and not seat.refused:
			await _push(player, seat)
	_busy = false
	if is_processing() or config.cloud_flush_seconds <= 0.0:
		return
	# Written while the round was out, or behind a failure that is not worth waiting for.
	for seat: Seat in _seats.values():
		if seat.store.is_dirty() and not seat.refused:
			_wake(config.cloud_flush_seconds)
			return
