# How Silt works, and why it works that way

## Four moving parts

**Ask.** `SimctlScanner` shells out to `xcrun simctl list devices --json` and
`xcrun simctl runtime list --json`. `AndroidScanner` reads `~/.android/avd` and
the SDK's `system-images` folder directly. `DeviceScanner` runs both. Nothing
touches CoreSimulator's files behind `CoreSimulatorService`'s back — that is
how people corrupt their simulator set.

**Relate.** Every device carries the key of the runtime or system image it is
built on, and `Inventory` answers what follows from that: what uses this
download, what breaks if it goes, and what is probably not needed.

**Remember.** `HistoryStore` keeps one size row per item in
`~/Library/Application Support/Silt/history.json`. Scans within the same hour
share a row, because the panel scans every time it opens. A scan that finds a
cleanup starts a new row instead: the one before it is the only record of how big
things had become. That table is the whole product: it turns a size into "gained
6.2 GB in nine days". JSON is fine at this volume; swap in SQLite when retention
outgrows one file.

A row that cannot be read is skipped, and the file it came from is kept next to
the new one as `history-damaged-<date>.json`. Reading "no history" out of a
damaged file and saving over it would lose months to one bad line.

**Act.** `Actions` maps each item to the same commands you would run by hand —
`simctl erase`, `simctl delete`, `simctl runtime delete`, or removing an AVD's
qcow2 images and `snapshots/`. Every action carries a `RestoreCost`, because
the real currency is rebuild minutes, not gigabytes.

Nothing leaves the machine. No network, no telemetry, and the only thing
written outside the app bundle is that one JSON file.

## Measurement

**Allocated size, not logical size.** `DiskUsage` uses `lstat`'s `st_blocks`,
because `userdata-qemu.img.qcow2` and the simulator runtime disk images are
sparse. Hardlinks are deduplicated on `(st_dev, st_ino)`.

**What something takes up is not what deleting it frees.** An APFS clone has an
inode of its own and reports its whole size, but deleting it only gives back what it
does not share. Xcode keeps clones of simulators for tests in
`~/Library/Developer/XCTestDevices`, and one 8.4 GB simulator turned out to free
2.2 GB. So sizes count clones in full, and "Frees" is measured apart from them, by
`DiskUsage.removal`, from what APFS says no other file uses. Runtimes are the
exception: they are disk images that `simctl` reports the size of.

**"Frees" errs on the low side.** APFS says that a file may share its space,
not with what. Space shared between two files that both go is therefore not counted,
nor is a compressed file that ever had a clone, because its own share always reads as
zero. In the simulators measured that came to at most 23 MB and 303 MB. The number of
clones APFS reports would narrow it down, but it is wrong for clones that were edited
and for compressed ones. A note says how much looks shared. Local Time Machine
snapshots are not taken into account: they can hold on to deleted files for a while.

**Simulators are measured, not looked up.** `simctl` has a size for each, but leaves
compressed files out of it: about 300 MB of system data in every simulator that has
been used. The breakdown then added up to more than the total. Now both are the same
walk. It costs time: with eleven simulators, measured side by side, a scan went from
0.8 to about 3 seconds, and it can take three times that on a busy Mac. The last known
sizes stay on screen meanwhile.

**The history still keeps `simctl`'s number.** Every earlier row has it, and growth is
only a difference, so the 300 MB would have looked like growth on the day of the
switch. `DiskItem.notInHistory` is what it leaves out, and the chart adds that back so
its line ends at the size on screen.

**Logs are tracked apart from data.** Neither `simctl erase` nor `simctl delete`
removes `~/Library/Logs/CoreSimulator/<UDID>`, so neither action claims them.

**Orphans are computed, not guessed.** A runtime is unused when no device
references its identifier; a system image is unused when no AVD's
`image.sysdir.1` points at it, by its place in the SDK or by a full path.

**An emulator is its `.ini` file, not its folder.** `<name>.ini` holds the name
the emulator goes by and a `path=` to a folder that can be anywhere and be called
anything. Listing `.avd` folders missed the ones stored elsewhere and got renamed
ones wrong. Folders that no `.ini` points to are listed too, since they still take
up space. Deleting an emulator deletes whatever `path=` says, so the folder has to
look like an emulator's and can never be the home folder or one above it. Two
`.ini` files can point to one folder, as after copying one by hand. Anything done to
one emulator is then done to both, so Silt changes neither and names the other
`.ini`.

**A link is followed, and goes with what it led to.** Emulators and images get moved to
another disk with a link left in their place. Sizes, open files and deletion are always
about the folder behind it. The link is removed as well, once it leads nowhere:
`avdmanager` cannot make an emulator where a dead one is left, and only says "AVD not
created". A link can also lead to something else entirely, and then a name or a place
says nothing: `X.avd` can be somebody's documents, and so can the second folder below
`android-36`. So what is behind a link has to look like an emulator or an image by the
files in it, wherever on the way the link is, and no image is deleted while another
leads to the same folder.

**"Could not read" is never "nothing there".** Each scanner names the kinds it
could not list. Their last known sizes stay in the panel and in the history, and
no runtime or system image is called unused, or offered for deletion, while the
devices that might need it are unknown. An app opened from Finder does not see an
`ANDROID_AVD_HOME` set in a shell, so a missing emulator folder counts as unknown
too. So do a missing SDK while there are emulators, an emulator or a system image on
a disk that is not connected, an `.ini` that cannot be read, and an emulator whose
`config.ini` does not say what it runs on. Any folder on the way can be a link to that disk, so the links are followed
one by one: the system only says that something is missing.

**"Unavailable" is not the same as gone.** simctl also says it of simulators whose
runtime the selected Xcode cannot run. Only one whose runtime is no longer listed
has lost it.

**"In use" is not the same as needed.** A runtime can be held by nothing but
simulators that are empty and have not been started for two weeks. Those are
suggested too, since on paper they are in use and nobody would think to look. A
new download looks exactly the same, so there has to be a sign that it has been
here that long: its last use, its first row in the history, or, for what was
already there when the history began, its date on disk.

**The header is the change on disk, not a sum of growth.** Adding up each
surviving item's growth never sees what was deleted, and once reported +1.7 GB
for a month in which the total fell by 7.5.

**An emulator's history starts when it was made.** Its id is its name, and the next
emulator can have the same one. Measured against the old one, an emulator that had
gained 5 GB was shown as 12 GB smaller. So sizes from before its folder was created
are left out. Looking for a gap in the rows would not do: a deleted emulator is often
replaced before the next scan. Wiping keeps the folder, and with it the history.
Simulators need none of this, because their ids are never used again.

**Charts are placed by time, not by scan.** Scans bunch up on the days the panel
was open; spacing them evenly drew one busy afternoon as most of a month.

## Safety

**Nothing is deleted unless the call says so.** `Actions.perform` takes `dryRun`
as an argument, and it is true unless a caller passes false. It used to be a
global, so switching it during the last check of a live action made that action
do nothing and still be reported as done. The switch is also disabled while
something is under way.

**Only a download can be "undone".** Erased data does not come back, so the
confirmation says that it is gone for good, and then what it takes to carry on.
Wiping takes the snapshots too, because they belong to the data that is wiped, and
leaves `userdata.img`, the factory state an emulator starts from. Android Studio's
own wipe does the same with both. A wiped emulator also needs room to create its data
partition again, a fifth more than the partition's size, and the confirmation warns
when there will not be any.

**Nothing is claimed that did not happen.** What someone else has deleted since the
scan is reported as already gone, not as freed. A runtime that simctl marks as not
deletable is neither suggested nor offered.

**Dry run gates the effect, not the process.** The same confirmation and the
same checks are shown whether it is on or off. The one difference is a running
device: a live run waits until it has been shut down, while a rehearsal lists
the shutdown as the first command. It used to block there too, but "Quit it"
does nothing in a dry run, so there was no way to get past it.

**Deleting a download counts what runs on it.** A runtime is never "running"
itself, so checking only the item let one be deleted from under a booted
simulator. `Actions.perform` takes the whole scan and refuses while any device
built on the item is running, and the confirmation names what will stop working.

**What is running is asked again at the last moment.** The scan on screen can be
minutes old, and a device started since is exactly the one not to touch. The
devices are listed again rather than looked up, because it may not have existed
yet, and without an answer nothing is touched. A device that has come to need a
download since the confirmation was drawn stops the deletion even when it is not
running, because the confirmation did not name it. `Actions.performConfirmed` does all
of this. A system image is also checked for open files, which catches an emulator Silt
does not know about.

**An action belongs to one emulator, not to a name.** An emulator's id is its name.
Delete one, make another with that name, and it usually gets the same folder too, so a
confirmation or a page left open could delete an emulator nobody had asked about. Each
action keeps the folder, the `.ini` and the creation dates of both from the scan it was
worked out from, and `Actions.perform` refuses when any of them is different now. The
folder's date is not enough: `avdmanager create avd --force` empties the folder and uses
it again. Comparing with the item on screen is not enough either, because after a scan
that already is the new one. A confirmation that a scan finds outdated is closed, and
the panel says why.

**Running devices are never acted on — but you can stop them from here.**
A simulator counts as running in every state except "Shutdown" and "Creating",
because its data is in use while it boots and shuts down too. An emulator is
running when another process has files in its folder open. Its lock files only say
that it is worth asking: they are often left behind, with the number of a process
that is long gone. `lsof` says nothing both when nobody uses a folder and when it
cannot look inside, so Silt checks that it can read the folder first. When
something is running the confirmation offers to quit it rather than sending you
elsewhere.

**Stopping is a shutdown, never a kill.** `simctl shutdown` for a simulator,
`adb emu kill` for an emulator — resolving which serial runs which AVD by
asking each one its name, since `adb devices` only reports `emulator-5554`.
Nothing signals a process: an emulator's qcow2 image half-written by a SIGKILL
is exactly the corruption this app exists to avoid causing. `adb` answers before
the emulator is gone, so Silt waits until its files are closed before scanning
again. A device that was already closed some other way counts as stopped, and a
failure is followed by a scan too, so the confirmation never waits for a device that
is no longer running.

**No command is waited for forever.** A `simctl` that hung used to leave the scan
running, or the buttons disabled, until Silt was restarted. A command that only reads
is ended when it is late, and counts as "could not read". One that changes something
is never interrupted, since half an erase is worse than a slow one: Silt stops waiting
and says that it may still finish. That is also what happens when a caller does not
say which of the two it is. An answer that is cut off counts as none, because half of
what `lsof` has to say could read as "nobody uses it". For the same reason an `lsof`
that was killed, or that complains, has not answered either.

**Quitting waits for the action under way.** A wipe removes several files, and an
emulator that has lost only some of them may not start. The app's own menu waits
first and quits then. For a quit from outside, such as logging out or `make install`,
macOS is asked to wait. The menu cannot rely on that: when the quit is asked for from
a task, macOS waits for an answer that is queued behind it, and Silt would hang.

**A runtime is never deleted while Xcode is open**, or while nobody can say whether it
is. `pgrep` is asked because it sees the processes of every user, and runtimes are
shared by all of them. Quitting Xcode is deliberately *not* offered. It is someone's
editor, and their unsaved work is not Silt's to gamble with.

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

**The outcome never appears before what it changed.** A scan measures everything and
takes seconds. If that were the only update, the panel would say "Shut down iPhone 18
Pro" and still offer to quit it. So every live action ends by listing the devices
again, which takes a fraction of a second, and by measuring the one it emptied. The
message and the corrected list are shown together, and the scan follows. A scan that
was already under way is thrown away when it finishes, because it may have read the
disk before the change.

**`removesItem` decides where to navigate, not how much is lost.** Erasing a
simulator destroys its data, but the device survives, so its screen stays open.

**The action result lives above the footer, not inside a screen.** The screen
that starts an action may be gone by the time there is something to report.

## Presentation

**Runtimes and system images are not devices.** They sit in their own group
under each platform, with what uses them instead of a trend line. They have a
fixed size, so any change in one is a reinstall rather than growth.

**Names are the ones people use.** "Android 16, 16 KB pages" rather than
`android-36 · google_apis_ps16k`, and two runtimes never share a name: one made
for a single device says which, and failing that the build is shown.

**Small devices are folded away.** Anything under 500 MB collapses into one row,
because most simulators are near-empty shells that would otherwise bury the
three or four that cost real space. A running device is never folded.

**The panel has a minimum height.** Without it, folding the small items away
collapsed the whole window; a steady size is easier to live with than one that
jumps every scan. The most a list can take depends on the screen and on what is
around it, which is measured: a fixed allowance was too small as soon as a warning
or a long result was showing.

**A flat sparkline is not drawn at all.** A trend line with no variation reads
as a stray slider rather than as information.
