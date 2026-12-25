# Silt

A macOS menu bar app that watches how fast iOS simulators and Android emulators
grow on disk, and resets them with what that costs you shown up front.

On a Flutter machine these are the largest and fastest-growing things on disk,
and the growth is invisible — nobody has ever looked at an AVD and thought
"that is 18 GB now". So Silt tracks the **rate**, not just the total, and when
you reset something it tells you what is gone for good and how many minutes it
takes to get going again.

Requires macOS 13 or later. No dependencies.

## Install

```sh
make identities   # once: find which signing certificate actually works
make install      # build Silt.app, install it, launch it
```

Then look in the **menu bar**, top right — there is no Dock icon by design.
Turn on **Open at login** in the settings menu and you can forget about it.

`make run` skips the bundling and runs from source while developing.
`make help` lists everything.

## Status

Working, and read-only until you say otherwise.

Scanning, history and growth are done. Reset actions are wired to the real
commands behind a confirmation, but **dry run is on by default**, and comes back
on each time Silt starts. The switch is in the settings menu, and a badge in the
footer always shows which mode you are in. While it is on, confirming an action
shows the exact command instead of running it.

The app is not notarized, so it only runs on the machine that built it. See
[docs/SHARING.md](docs/SHARING.md).

## What it does

Scans your simulators, emulators, simulator runtimes and SDK system images each
time you open it; keeps a history of their sizes; and reports growth over the
last 30 days. Runtimes and system images are listed apart from the devices that
run on them, with what uses each one.

Things you probably do not need are pointed out at the top: anything nothing
depends on, and any runtime kept only by empty simulators you have not opened
for two weeks. Each reset action shows what it frees *and* what getting it back
costs — a wipe is two minutes, a runtime is a multi-gigabyte download — and
deleting a runtime or system image names the devices that will stop working.

Nothing leaves the machine. No network, no telemetry.

[docs/DESIGN.md](docs/DESIGN.md) covers how it works and the decisions behind
it.

## What's left to do

- **No background scans.** Opening the panel scans, but there is no timer and
  the growth notification from the design is not built — so growth only
  accumulates when you open the panel.
- **No deleting in bulk.** The review screen lists everything that looks unused,
  but each item is still opened and deleted on its own.
- **No team policy file.** Retain these API levels, keep at most N AVDs, erase
  anything untouched for 30 days.
- **No auto-update.** Sparkle is the usual answer for a Mac app shipped outside
  the App Store.
- **No Developer ID.** Until there is one, the app cannot be handed to anyone
  else as a binary.
- **No licence file.** Needs deciding before this repo goes public.

## Documentation

- [docs/BUILDING.md](docs/BUILDING.md) — the Mac build and distribution chain
  from scratch, written for someone coming from Android tooling. What a `.app`
  actually is, what each build step does, and what to do when macOS refuses to
  launch the app.
- [docs/SHARING.md](docs/SHARING.md) — giving Silt to someone else, and what
  Apple requires before you can.
- [docs/DESIGN.md](docs/DESIGN.md) — how it works, and why it works that way.
