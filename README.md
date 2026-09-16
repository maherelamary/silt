# Silt

A macOS menu bar app that watches how fast iOS simulators and Android emulators
grow on disk, and resets them with the cost of undoing it shown up front.

On a Flutter machine these are the largest and fastest-growing things on disk,
and the growth is invisible — nobody has ever looked at an AVD and thought
"that is 18 GB now". So Silt tracks the **rate**, not just the total, and when
you reset something it tells you what getting it back will cost you in minutes.

Requires macOS 13 or later. No dependencies.

## Install

```sh
make identities   # once: find which signing certificate actually works
make install      # build Silt.app, install it, launch it
```

Then look in the **menu bar**, top right — there is no Dock icon by design.
Tick **Open at login** in the footer and you can forget about it.

`make run` skips the bundling and runs from source while developing.
`make help` lists everything.

## Status

Working, and read-only until you say otherwise.

Scanning, history and growth are done. Reset actions are wired to the real
commands behind a confirmation, but **dry run is on by default** — the toggle
is in the panel footer. While it is on, confirming an action shows the exact
command instead of running it; everything before that point behaves identically
either way.

The app is not notarized, so it only runs on the machine that built it. See
[docs/SHARING.md](docs/SHARING.md).

## What it does

Scans your simulators, emulators, simulator runtimes and SDK system images;
records one size row per item per scan; and reports growth as a rate. Items
nothing depends on are flagged as unused. Each reset action shows what it frees
*and* what getting it back costs — a wipe is two minutes, a runtime is a
multi-gigabyte download.

Nothing leaves the machine. No network, no telemetry.

[docs/DESIGN.md](docs/DESIGN.md) covers how it works and the decisions behind
it.

## What's left to do

- **Scans are manual.** No timer, and the growth notification from the design
  is not built — so growth only accumulates when you open the panel.
- **No unused-items screen.** Orphans are summarised in the banner but there is
  no way to review and reclaim them in one pass.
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
