class_name GSSaveStore
extends RefCounted

## Where save text lives. A store holds opaque strings under keys; the slot logic above it does not know whether that is a folder, browser storage or a cloud service. Every method returns a [GSResult].


## The text under [param key]; fails with CODE_IO when there is none.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func read(_key: String) -> GSResult:
	return GSResult.fail(GSError.CODE_UNSUPPORTED, "store does not implement read")


func write(_key: String, _text: String) -> GSResult:
	return GSResult.fail(GSError.CODE_UNSUPPORTED, "store does not implement write")


func remove(_key: String) -> GSResult:
	return GSResult.fail(GSError.CODE_UNSUPPORTED, "store does not implement remove")


func exists(_key: String) -> bool:
	return false


func keys() -> PackedStringArray:
	return PackedStringArray()


## Keeps an unreadable entry for a person to recover and frees its key; the value is where it went. Stores that cannot do this say so.
func set_aside(_key: String) -> GSResult:
	return GSResult.fail(GSError.CODE_UNSUPPORTED, "store does not implement set_aside")


## [param base], numbered from 2 until [param taken] says it is free: an earlier set-aside
## copy is somebody's progress too.
static func make_free_name(base: String, taken: Callable) -> String:
	var name := base
	var count := 1
	while taken.call(name):
		count += 1
		name = "%s.%d" % [base, count]
	return name
