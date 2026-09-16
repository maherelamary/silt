# Giving Silt to someone else

macOS will not launch an app built on another machine unless it is signed with
a **Developer ID Application** certificate *and* notarized by Apple. A
development certificate — what most people have — is not enough.

That constraint shapes every option below.

## 1. They build it themselves

Works today, costs nothing, needs no certificate decisions:

```sh
git clone <repo> && cd silt
make identities
make install
```

They sign with their own certificate, so macOS is satisfied. The only
prerequisite is Xcode's command line tools. For an internal tool this is
usually the right answer, not a workaround.

## 2. A Homebrew tap

The same thing with a friendlier face — `brew install <your-org>/tap/silt`.
Still no certificate needed, because it compiles on their machine rather than
shipping a binary. Worth setting up if you want it to feel like a product
internally.

## 3. A signed, notarized `.dmg`

The only option that works for someone who will not open a terminal.
Prerequisites, in order:

1. **A paid Apple Developer account.**
2. **A Developer ID Application certificate**, created at developer.apple.com
   by the **Account Holder** of the team. Only they can make one, and they are
   limited in number, so teams usually create one and share the exported
   `.p12`.
3. **An app-specific password** from appleid.apple.com — not your Apple ID
   password — stored once:
   ```sh
   xcrun notarytool store-credentials silt-notary \
       --apple-id you@example.com \
       --team-id YOUR_TEAM_ID \
       --password xxxx-xxxx-xxxx-xxxx
   ```
4. **`make notarize`**, which builds, signs, submits to Apple, waits for the
   verdict and staples the ticket to the `.dmg`.

Step 4 is impossible without step 2. Everything else is already written.

## What happens if you skip notarization

Whoever you send it to gets:

> "Silt is damaged and can't be opened. You should move it to the Trash."

That message has nothing to do with damage. It only ever means *not notarized*.

There is an escape hatch worth knowing but not relying on: **Open Anyway**
under System Settings → Privacy & Security can let someone run an un-notarized
app after it has been blocked once. Apple has tightened this repeatedly and the
behaviour differs between releases, so test it with one person before promising
it to a team. It is a per-person, per-app chore either way — fine for two
people, not a distribution strategy.

## Which to pick

- Two or three developers who live in a terminal → **option 1**, today.
- You want it to feel like a real internal tool → **option 2**.
- Anyone who should never see a terminal → **option 3**, and start by asking
  the Account Holder for the Developer ID. It is a five-minute job for them and
  unlocks everything else permanently.
