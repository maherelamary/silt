# From source code to an app you can double-click

Written for someone who knows Android and Flutter but has never shipped a Mac
app. Nothing here assumes Xcode knowledge.

## The one idea that makes the rest make sense

**A Mac app is a folder, not a file.**

`Silt.app` looks like a single icon in Finder, but it is a directory with a
required layout. Finder just hides that from you. Right-click any app and choose
*Show Package Contents* to see inside.

```
Silt.app/
└── Contents/
    ├── Info.plist          ← metadata: name, id, version, settings
    ├── MacOS/
    │   └── Silt            ← the actual compiled program
    ├── Resources/
    │   └── AppIcon.icns    ← the icon
    └── _CodeSignature/     ← added by codesign
```

That is the whole mystery. An `.apk` is a zip with a manifest inside; a `.app`
is a folder with a plist inside. Same idea, different packaging.

Everything below is just: compile the program, put it in that folder shape, and
prove who made it.

## Step 1 — Compile

```sh
swift build -c release --arch arm64 --arch x86_64
```

- `-c release` is the optimized build. The default is `debug`, which is slower
  but compiles faster — that is what `swift run` uses.
- The two `--arch` flags build for both Apple Silicon and Intel and fuse them
  into one binary. This is called a **universal binary**. Android ships separate
  ABI splits; macOS puts both architectures in the same file.

Output lands in `.build/apple/Products/Release/Silt` — a command-line
executable. Double-clicking it would open a Terminal window, not an app. It is
not an app yet, because it is not in the folder shape.

## Step 2 — Build the folder

Create the directories, copy the binary in:

```sh
mkdir -p build/Silt.app/Contents/MacOS
cp "$(swift build -c release --show-bin-path)/Silt" build/Silt.app/Contents/MacOS/Silt
```

## Step 3 — Info.plist

This is the closest thing to `AndroidManifest.xml`. It is an XML file of
key/value pairs telling macOS how to treat the app. The ones that matter here:

| Key | What it does |
|---|---|
| `CFBundleExecutable` | which file in `MacOS/` to run |
| `CFBundleIdentifier` | reverse-DNS id — same idea as an Android `applicationId`. Set by `BUNDLE_ID` in the Makefile |
| `CFBundleShortVersionString` | the version users see |
| `LSMinimumSystemVersion` | `13.0` — like `minSdkVersion` |
| **`LSUIElement`** | `true` means "no Dock icon, no menu bar at the top" — this is what makes it a menu bar app rather than a window app |
| `CFBundleIconFile` | which `.icns` in `Resources/` to use |

Without a valid `Info.plist` the folder is not an app and macOS refuses to
launch it.

## Step 4 — The icon

macOS wants one `.icns` file containing the icon at every size from 16px to
1024px, so it looks right in Finder list view, Launchpad, and Get Info. The menu
bar symbol is separate: `Sources/Silt/MenuBarIcon.swift` draws it in code.

You do not build that file by hand. You put the images in a folder named
`AppIcon.iconset` with exact filenames (`icon_16x16.png`, `icon_16x16@2x.png`,
… `icon_512x512@2x.png`) and run Apple's converter:

```sh
iconutil -c icns Resources/AppIcon.iconset -o build/Silt.app/Contents/Resources/AppIcon.icns
```

Two sizes are left out on purpose: `icon_16x16.png` and `icon_32x32.png`. With
either one there, macOS 27 shrinks the icon onto a grey plate at that size.
Without them it scales a larger one down. `icon_16x16@2x.png` is a simpler
drawing, because the full picture is too detailed to read that small.

## Step 5 — Signing

Signing attaches a cryptographic signature saying *who built this and that
nobody changed it since*. It is the same concept as signing an APK with a
keystore. macOS checks it on every launch.

There are three tiers, and the difference matters:

| Certificate | What it is for |
|---|---|
| **Developer ID Application** | apps distributed outside the App Store — the only one that works on other people's Macs |
| **Apple Development** | building and running on your own machines |
| ad-hoc (`-`) | no certificate at all |

```sh
security find-identity -v -p codesigning     # see what you have
codesign --force --sign "Apple Development: …" build/Silt.app
```

Ad-hoc works, but the signature is different on every build, so macOS treats
each rebuild as a brand-new app — settings like "Open at login" quietly stop
working. Any real certificate is a stable identity and fixes that.

For a Developer ID build there are two extra flags, both required by
notarization later:

```sh
codesign --force --options runtime --timestamp --sign "Developer ID Application: …" build/Silt.app
```

`--options runtime` enables the **hardened runtime**, a set of security
restrictions. `--timestamp` records a trusted timestamp so the signature stays
valid after the certificate expires.

## Step 6 — Notarization

Since macOS 10.15, a signature alone is not enough to run on someone else's Mac.
Apple also wants to have *seen* the app.

You upload it, an automated service scans it for malware, and returns a ticket.
No humans, no review, usually two to five minutes. It is not the App Store.

```sh
xcrun notarytool submit build/Silt-0.1.0.dmg --keychain-profile silt-notary --wait
xcrun stapler staple build/Silt-0.1.0.dmg
```

**Stapling** attaches the ticket to the file so it validates even on a Mac with
no internet.

Skip this and a colleague double-clicking your app gets:

> "Silt is damaged and can't be opened. You should move it to the Trash."

That message is badly worded and has nothing to do with damage. It means *not
notarized*.

Notarization needs a **Developer ID Application** certificate. An Apple
Development certificate cannot be notarized.

## Step 7 — The .dmg

A `.dmg` is a disk image — a virtual drive. Double-clicking mounts it and opens
a window. The convention is a window containing your app next to a shortcut to
`/Applications`, so the user drags one onto the other.

```sh
hdiutil create -volname Silt -srcfolder staging/ -ov -format UDZO build/Silt-0.1.0.dmg
```

The `.dmg` is what you hand to a person. It is the closest equivalent to an apk.

## The whole thing, translated

| Android | macOS |
|---|---|
| `AndroidManifest.xml` | `Info.plist` |
| `applicationId` | `CFBundleIdentifier` |
| `minSdkVersion` | `LSMinimumSystemVersion` |
| ABI splits | universal binary (both arches in one file) |
| `assembleRelease` | `swift build -c release` + assembling the bundle |
| keystore signing | `codesign` with a Developer ID |
| Play Store review | notarization (automated, minutes) |
| `.apk` you send someone | `.dmg` you send someone |

## What you actually run

All seven steps are wrapped up:

```sh
make install     # steps 1-5, then quit the running copy, replace it and launch
make dmg         # …plus step 7
make notarize    # …plus step 6
make run         # skip all of it, run from source while developing
```

`make run` and `make install` build different things. `make run` is a debug
build executed straight from `.build/`; `make install` is a release build,
assembled into a bundle, signed, and placed in `/Applications`. Changing the
code changes both, but you have to re-run whichever one you are using.

## When something looks wrong

**"I changed the code but the app looks the same."** You ran the old one.
`swift run` rebuilds automatically; a copy already sitting in `/Applications`
does not. Re-run `make install`.

**"Silt is damaged and can't be opened."** Not notarized. Expected on any Mac
other than the one that built it.

**"Silt.app was not opened because it contains malware."** Almost never actual
malware. macOS shows this when the certificate you signed with has been
**revoked**. Revocation is how Apple kills genuinely malicious signed software,
so a revoked developer certificate trips the same alarm.

`codesign --verify` will happily call such a signature valid — revocation is
checked online, by Gatekeeper, at launch. The only place it shows up is:

```sh
spctl --assess --type execute --verbose=4 build/Silt.app
# build/Silt.app: CSSMERR_TP_CERT_REVOKED
```

`make identities` tests every certificate in your keychain and tells you which
ones are still good. `make app` also detects this and falls back to ad-hoc
signing so the build still launches locally.

A certificate can be revoked without you doing anything: a teammate cleaning up
the developer portal, a membership change, or a replacement being issued. Check
at developer.apple.com under Certificates, delete the dead one from Keychain
Access so tools stop picking it, and generate a fresh one in Xcode under
Settings → Accounts → Manage Certificates.

**"No such module 'SiltCore'."** You opened a single file instead of the
package. Use `open Package.swift`, or run from the project root.

**The app launches but nothing appears.** It has no Dock icon by design —
`LSUIElement`. Look in the menu bar, top right.
