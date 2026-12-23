[![Save - GameSpice addon](https://raw.githubusercontent.com/gamespice-platform/save/main/docs/banner.png)](https://moddingcommunity.com/a/137-gs-save)

Godot 4.7+ addon for save games: slots, versioned documents with migrations, atomic writes, integrity checks and a pluggable local or cloud store that works on desktop, mobile and in the browser. Part of the [GameSpice](https://github.com/gamespice-platform) addon family. It needs only [GameSpice Core](https://github.com/gamespice-platform/core).

A save is a JSON payload wrapped in a small envelope (format, version, time, sha256). `GSSaveSlots` writes it to named slots through a `GSSaveStore`, keeps the previous copy as a backup, and on load verifies the checksum, falls back to the backup if the newest copy is damaged, and runs your migrations up to the current version.

## What it does

| Feature | State |
| --- | --- |
| Named slots over a pluggable store (`GSSaveSlots`, `GSSaveStore`) | Works |
| Versioned documents with migrations up to `current_version` | Works |
| sha256 checksum in a small envelope | Works |
| Atomic writes, previous copy kept as a backup | Works |
| Damaged saves set aside as `<slot>.sav.corrupt`, never deleted | Works |
| Autosave and save on exit or pause (`GSSaveAutosave`) | Works |
| Local file store on desktop, mobile and in the browser | Works |
| Cloud saves for signed-in players, kept on the GameSpice site (`GSSaveCloud`) | Works from a game server; not from a player's own game |
| Your own cloud | You write a `GSSaveStore` over your service |
| Encryption | Not provided: the checksum catches damage and casual edits only |

## Install / Getting started

1. Copy `addons/gs_save/` and `addons/gs_core/` into your project.
2. Enable gs-save in *Project > Project Settings > Plugins*.

```bash
git clone https://github.com/gamespice-platform/save
cp -r save/addons/gs_save your-project/addons/   # then enable the plugin; copy gs_core too
```

## Quick start

```gdscript
var cfg := GSSaveConfig.from_files().value     # defaults, cfg/addon/gs_save/*.yml, GS_SAVE_*, --save-*
cfg.current_version = 2
var slots := GSSaveSlots.new(GSSaveStoreFile.new(cfg.directory, cfg.atomic_writes), cfg)
slots.migrations.add(1, func(d: Dictionary) -> Dictionary:
    d["gold"] = d.get("coins", 0)                # a step turns version N into N+1
    d.erase("coins")
    return d)

var r := slots.save("slot_1", {"gold": 120, "level": 4})
if not r.ok:
    push_warning(str(r.error))
var loaded := slots.load_slot("slot_1")          # value: {payload, version, saved_at, from_backup}
```

Write a different `GSSaveStore` (`read`, `write`, `remove`, `exists`, `keys`) to save somewhere else. `GSSaveStoreMemory` is there for tests and servers that never persist.

## Cloud saves

`GSSaveCloud` keeps a signed-in player's saves on the GameSpice site, for your app. It runs on the game server. The server needs [GameSpice Auth](https://github.com/gamespice-platform/auth)'s backbone client, with a credential that has the `SAVES_READ` and `SAVES_WRITE` scopes.

```gdscript
var cloud := GSSaveCloud.new()
add_child(cloud)

# A player joined. `key` is the scoped_key the site gave for them; a guest has none.
var opened := await cloud.open(key)
if opened.ok:
    var slots: GSSaveSlots = opened.value        # the same slots as above, with migrations and checksums
    slots.save("main", {"gold": 120})

await cloud.close(key)                           # they left: sends what is unsent
await cloud.flush_all()                          # before the server quits
```

| Rule | Why |
| --- | --- |
| Only a server credential can read or write | The server decides what a player has earned; a player cannot edit their own save |
| The credential picks the app | No request can name another app's saves |
| Writes are sent every `cloud_flush_seconds` | A server that is killed can lose up to that much; `flush_all()` avoids it on a normal quit |
| An outage is retried, a refusal is not | A refused save is tried again when the game next writes one; `failed` tells you about both |
| Two servers, one player: the server they are on wins | `conflicted` hands you the copy that was replaced, so you can merge |
| A save from a newer build always stays | An older server cannot load it or save over it (`CODE_VERSION`), and it wins a conflict |

A game on GameSpice Game does not need this code: override `_cloud_save_slot()` and `_cloud_save_loaded()` on the module.

The site also limits the size of a save and the requests per player. Its administrator sets those limits; 0 is unlimited.

## Settings

Every number is a field on `GSSaveConfig`. A zero in a limit means unlimited. Ranges are inspector slider limits, not enforced caps.

| Setting | Default | What it does |
| --- | --- | --- |
| `enabled` | true | Off, saves and loads fail with a state error. |
| `current_version` | 1 | The version this build writes; older saves migrate up to it. |
| `checksum` | true | Write and require a sha256 over the payload. |
| `max_bytes` | 0 | Largest accepted document; 0 is unlimited. |
| `max_slots` | 0 | Most slots a player may hold; 0 is unlimited. |
| `keep_backup` | true | Keep the previous copy and fall back to it. |
| `directory` | `user://saves` | Where the file store writes. |
| `atomic_writes` | true | Write a temporary file and rename it into place. |
| `set_aside_damaged` | true | When both copies are damaged, move the newest to `<slot>.sav.corrupt` (never deleted). |
| `autosave_seconds` | 0 | Interval for `GSSaveAutosave` while dirty; 0 saves only on flush, exit or pause. |
| `save_on_exit` | true | `GSSaveAutosave` flushes when the game closes or is paused. |
| `max_files` | 0 | Most files the file store holds; 0 is unlimited. |
| `cloud_enabled` | true | Off, `GSSaveCloud` opens nobody. |
| `cloud_flush_seconds` | 15 | How often changed saves are sent; 0 sends only on flush and close. |
| `cloud_retry_seconds` | 5 | Wait after a failure; doubles each time. |
| `cloud_retry_max_seconds` | 300 | Longest such wait; 0 is unlimited. |
| `cloud_close_attempts` | 10 | Tries after a player left; 0 is unlimited. |
| `cloud_quit_seconds` | 5 | Longest `flush_all()` waits; 0 waits until every save is sent or refused. |

## Slot tools and autosave

`slots.info(slot)` reads the version, time and size without migrating. `copy_slot(from, to, overwrite)` duplicates a slot, `restore_backup(slot)` is the player's undo for the last save. `GSSaveSlots` emits `saved`, `loaded` and `damaged`.

A slot whose version is above `current_version` was written by a newer build. `load_slot`, `save`, `copy_slot` onto it and `restore_backup` fail with `CODE_VERSION` and leave it alone; only `delete` removes it. Tell the player to update.

`GSSaveAutosave` is a node: call `setup(slots, "auto", provider)`, then `mark_dirty()` whenever something worth saving changed. It writes every `autosave_seconds` while dirty and on close or pause, and does not process at all while clean. `GSSaveStoreFile` rejects keys that are not plain file names, writes through the shared atomic writer (with the browser flush), and offers `set_aside(key)`.

## What it is not

- Not game settings: GameSpice Settings holds options with scopes and server policy. A save holds a player's progress.
- Not achievements, statistics or leaderboards: those are reported to the backbone by their own addons.
- Not content delivery: that is GameSpice Cloud.
- Not a cloud save for a player's own game: the site accepts saves from a game server only.
- Not encryption. The checksum catches damage and casual edits, it does not stop a determined player. A server that cares keeps the state itself.

## Test

```bash
godot --headless --path . --import
godot --headless --path . res://examples/save_selftest.tscn
```

The self-test is offline and exits non-zero on any failure.

## Used by

### Zee's Games

Zee's Games is a collection of games I made on GameSpice, for demonstration and for fun. They show what the platform can do, and they run on live servers you can join. Anybody can create games on GameSpice, and each addon is its own repository and can be used separately from the games and from the rest of GameSpice.

All fourteen games vendor it:

- [Fatal Contact](https://zeesgames.com/fatal-contact)
- [Airdrift](https://zeesgames.com/airdrift)
- [Playlot](https://zeesgames.com/playlot)
- [Hungario](https://zeesgames.com/hungario)
- [Buses From Hell](https://zeesgames.com/buses-from-hell)
- [Smash Copter](https://zeesgames.com/smash-copter)
- [Zombie Zone](https://zeesgames.com/zombie-zone)
- [Hide n Seek](https://zeesgames.com/hide-n-seek)
- [Prop Hunt](https://zeesgames.com/prop-hunt)
- [Murder Mystery](https://zeesgames.com/murder-mystery)
- [Deathrun](https://zeesgames.com/deathrun)
- [Wipeout](https://zeesgames.com/wipeout)
- [Dangerous Delivery](https://zeesgames.com/dangerous-delivery)
- [Look At Me](https://zeesgames.com/look-at-me)

The whole collection is at [zeesgames.com](https://zeesgames.com).

## Status

GameSpice is still a big work in progress and in active development. A lot of it works, but it is not ready yet.

GameSpice and the games built on it are now over 1.5 million lines of code as a whole. There is a lot to it, and that is a big part of why things take time. It is developed by one person right now, [gamemann](https://github.com/gamemann).

Expect rough edges and breaking changes. No dates are promised. Report problems on the [issue tracker](https://github.com/gamespice-platform/save/issues).

## Licence

MIT. See [LICENSE](LICENSE). Only the TMC back-end web infrastructure is not open source.
