# How Silt works, and why it works that way

## Three moving parts

**Ask.** `SimctlScanner` shells out to `xcrun simctl list devices --json` and
`xcrun simctl runtime list --json`. `AndroidScanner` reads `~/.android/avd` and
the SDK's `system-images` folder directly. `DeviceScanner` runs both. Nothing
touches CoreSimulator's files behind `CoreSimulatorService`'s back — that is
how people corrupt their simulator set.

**Remember.** `HistoryStore` appends one size row per item per scan to
`~/Library/Application Support/Silt/history.json`. That table is the whole
product: it turns a size into "gained 6.2 GB in nine days". JSON is fine at
this volume; swap in SQLite when retention outgrows one file.

**Act.** `Actions` maps each item to the same commands you would run by hand —
`simctl erase`, `simctl delete`, `simctl runtime delete`, or removing an AVD's
qcow2 images and `snapshots/`. Every action carries a `RestoreCost`, because
the real currency is rebuild minutes, not gigabytes.

Nothing leaves the machine. No network, no telemetry, and the only thing
written outside the app bundle is that one JSON file.

## Measurement

**Allocated size, not logical size.** `DiskUsage` uses `lstat`'s `st_blocks`.
`userdata-qemu.img.qcow2` and the simulator runtime disk images are sparse, and
CoreSimulator leans on APFS clonefile, so summing logical sizes over-reports
what deleting would actually give back. Hardlinks and clones are deduplicated
on `(st_dev, st_ino)`.

**Simulator sizes come from `dataPathSize` by default.** Walking every
simulator's data folder is exact but slow. `SimctlScanner(preciseSizing: true)`
does the walk — but it changes the *meaning* of the stored number (logical
versus allocated), so growth will read oddly for one scan either side of the
change.

**Logs are tracked apart from data.** `simctl erase` does not remove
`~/Library/Logs/CoreSimulator/<UDID>`, so the erase action only claims
`bytes - logBytes`.

**Orphans are computed, not guessed.** A runtime is unused when no device
references its identifier; a system image is unused when no AVD's
`image.sysdir.1` points at it.

## Safety

**Dry run gates the effect, not the process.** The confirmation, the guards and
the checks all run identically whether it is on or off. What you rehearse is
what happens the day you turn it off.

**Running devices are never acted on — but you can stop them from here.**
Simulators report `state == "Booted"`; AVDs are detected by their lock files,
but a stale lock left by a crashed emulator is not believed if `pgrep`
positively contradicts it. When something is running the confirmation offers to
quit it rather than sending you elsewhere.

**Stopping is a shutdown, never a kill.** `simctl shutdown` for a simulator,
`adb emu kill` for an emulator — resolving which serial runs which AVD by
asking each one its name, since `adb devices` only reports `emulator-5554`.
Nothing signals a process: an emulator's qcow2 image half-written by a SIGKILL
is exactly the corruption this app exists to avoid causing.

**A runtime is never deleted while Xcode is open.** Quitting Xcode is
deliberately *not* offered. It is someone's editor, and their unsaved work is
not Silt's to gamble with.

**`adb` is located from the SDK's default path as well as the environment.** An
app launched from Finder inherits none of the shell's variables, so
`ANDROID_SDK_ROOT` from a `.zshrc` is simply absent.

## State and navigation

**Selection is an id, never a copy of the item.** Holding a snapshot let a
detail screen outlive the thing it described — delete an emulator and you were
left looking at a page for something that no longer existed. An id stops
resolving, so the invalid state cannot be represented. The same applies to a
pending confirmation, which must survive its device being stopped from inside
that very sheet.

**`removesItem` is kept separate from `isDestructive`.** They coincide today,
but they mean different things — erasing a simulator is destructive while the
device survives — and only one of them should decide where to navigate.

**The action result lives above the footer, not inside a screen.** The screen
that starts an action may be gone by the time there is something to report.

## Presentation

**Small items are folded away.** Anything under 500 MB collapses into one
"N smaller items" row, because most simulators are near-empty shells that would
otherwise bury the three or four that cost real space.

**The panel has a minimum height.** Without it, folding the small items away
collapsed the whole window; a steady size is easier to live with than one that
jumps every scan.

**A flat sparkline is not drawn at all.** A trend line with no variation reads
as a stray slider rather than as information.
