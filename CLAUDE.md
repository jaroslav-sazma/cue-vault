# Cue Vault (app.cue.vault) — instructions for AI executors

"Cue: Vault & View (for Google Drive)", short form "Cue Vault": a macOS app that keeps certificates
and other sensitive files in one encrypted vault file, best in the user's Google Drive, and unlocks
it on the Mac into an encrypted disk image made for each unlock. A regular Dock app with no menu-bar
item and no login item; SwiftUI, bundle id `app.cue.vault`, GPL-3.0-or-later; Debug builds are
`app.cue.vault.debug`, "Cue: Vault & View debug". Part of the owner's Cue: family of apps; the vault
started in the Mac app "Cue: Relay & Reply" and moved here, and has nothing to do with that app any
more. The repo will be public at https://github.com/jaroslav-sazma/cue-vault. `CONTRIBUTING.md`
carries the rules in human terms, the tests and the release — read it first; `README.md` is the user
documentation, `docs/security.md` the security model.

## Naming
- The `.app` file name never contains a colon, which Finder cannot show: the product is
  `Cue Vault.app`; "Cue: Vault & View (for Google Drive)" lives only in `CFBundleDisplayName`. The
  app menu, **About Cue Vault** and **Quit Cue Vault** use the file name.
- Prose names the product in full, "Cue: Vault & View (for Google Drive)", or by the short form "Cue
  Vault"; the launcher is "Cue: React & Act", and "Cue: Relay & Reply" appears only where the
  vault's history needs it. A bare "Cue:" stays only where it quotes what a screen shows or stands
  for the name the family shares, as in `NOTICE`.
- The Swift module is `CueVault`; targets and source folders are `Vault` (the app), `VaultModel`
  (the pure, testable logic) and `VaultTests`.
- The exported document type is `app.cue.vault.container` (extension `cuevault`).

## Hard rules
- macOS 27 is the deployment target and Apple silicon the only architecture (`ARCHS = arm64`). No
  legacy fallbacks, no availability checks below the floor.
- Design is current native macOS: SwiftUI with Liquid Glass where macOS uses it, system controls, a
  standard Settings scene. No custom lookalike controls where a system control exists.
- The app is not App Sandboxed and never will be: it spawns `diskutil`, `mdutil` and `qlmanage` and
  reads the IORegistry's disk image devices.
- The app runs only while there is a reason. With no window shown it quits (`NSApp.terminate`),
  unless the vault is unlocked or its disk mounted, an operation runs, a password prompt is open or
  a user's flow — its alerts, panels and the steps between them, `VaultController.during` — is still
  going; a notice the main window has not shown brings the window back instead. A hidden app counts
  as showing a window only if one was on screen when it was hidden (`VaultLifetime.windowShown`), so
  Hide Others does not keep a windowless app running. `VaultLifetime.verdict`
  (`VaultModel/VaultLifetime.swift`) is that decision as a pure function with tests;
  `AppDelegate.reconsider` asks it whenever a window closes, the app is hidden or shown again, and
  whenever `VaultController.onChange` reports a change of the status, the prompt, a flow or a notice
  — never on a timer or by polling. The delegate leaves no window decision to SwiftUI's defaults:
  closing the last window never quits by itself (`applicationShouldTerminateAfterLastWindowClosed`
  is false), and a click on the Dock icon or on the body of one of the app's notifications brings
  the main window when it is not open. The main window always opens at a start
  (`.defaultLaunchBehavior(.presented)`, `.restorationBehavior(.disabled)`), and the delegate opens
  it itself once the launch is done if SwiftUI presented none, as a launch that opens a file may; it
  opens it through the `openWindow` that `VaultCommands` hands over, as the menus exist from the
  launch on and outlive every window. The app opts out of automatic termination, and nothing quits
  before the first status is known and the main window was shown once. The password prompt is an
  AppKit window (`VaultPasswordPanel`) so it can open and activate the app while no scene window is
  open. While a quit waits for its lock, the lifetime decides nothing.
- Event-driven only: every flow starts with a user's action or an OS callback. The only timer is the
  one-shot a disk tool's run arms when the tool is spawned, which after 30 s posts the notification
  that the tool is not answering and after each **Stop Waiting** waits 5 s to bring it back while
  the tool has not ended (one per run, cancelled the moment the tool returns, none while no tool
  runs); within an operation, the app's own unmount polls `diskutil info` every 100 ms for at most
  2 s until DiskArbitration has noticed it (`SessionDisk.awaitUnmounted`). Never fight sleep: no
  power assertion of any kind.
- The vault runs nothing until the user sets one up: no file, bookmark or keychain read and no
  observer of its own. Its screen and sleep observers (`ScreenObserver`, registered with the first
  listener and removed with the last), its user-switch
  (`NSWorkspace.sessionDidResignActiveNotification`), logout
  (`NSWorkspace.willPowerOffNotification`) and unmount (`NSWorkspace.didUnmountNotification`)
  listeners exist only while it is being unlocked or is unlocked. The activation observer
  (`NSApplication.didBecomeActiveNotification`) behind the cheap check of the vault file
  (`VaultFileAlerts`, one alert per detection and none on top of a flow's own, nothing of the file
  read, the lookup off the engine's queue) exists only while a vault is set up.
- No RAM disk and no backups. Each unlock creates a new encrypted, sparse ASIF image,
  `Session/session.asif` under `~/Library/Application Support/Cue Vault/`, with a random passphrase
  (`SessionKey`) held only in memory and handed to `diskutil` only on its standard input, never in
  an argument, a file, the keychain or a log; it is attached at `Session/Mount`, never under
  `/Volumes`, its one volume named by `VaultDiskName` (Vault, Trezor in Czech), not hidden (no
  `nobrowse`) while a session of this run has it writable, so Finder lists it as any disk, but
  `nobrowse` in every read-only mount and in the writable mount of a session taken over from an
  earlier run, and only once the `Session` folder checks out as the user's, 0700 and without an ACL.
  `Session/session.json` holds the vault ID, the volume, the vault file's mark, whether the unlock
  finished, whether a lock saved and the home folder link's name — never a key, a digest or anything
  from inside the vault. The unlock checks the free space first (`VaultSessionSizing`), then streams
  the vault onto the volume in one pass, each segment authenticated before its content is written;
  any failure after the image exists deletes it. A lock takes the key first, then unmounts the
  volume (without force by `unmount(2)` itself, so DiskArbitration asks no other app, and only when
  the kernel answers `EBUSY` once more by a `diskutil unmount` without force, which asks the way
  Finder's eject does — a root service such as `revisiond`, holding the versions database
  `.DocumentRevisions-V100` after Preview opened a file there, lets go only then;
  `VaultKernelUnmount`, `VaultDiskutilUnmount`) and mounts it again read-only before it reads
  anything, writes only when the metadata snapshot (`VaultSnapshot`) differs from the unlock's,
  seals in one pass into a staged file, and ejects the unmounted image and deletes it from there;
  what Finder moved into the volume's `.Trashes` is left out of the snapshot and the archive and
  goes with the image, so a deleted item counts as removed and nothing of it leaves the image. A
  lock that cannot save leaves the volume writable and the vault unlocked, and one whose eject fails
  leaves it read-only with the record saying saved, so the next lock only ejects. The record says
  unsaved before the volume is ever mounted writable again (`VaultWritableMount`). An eject that
  makes the lock's own unmount fail is that eject's lock (`VaultUnmountRace`). An unmount or eject
  the app did not make — Finder's Eject — locks the vault (`VaultLockTrigger.ejected`), but only
  when the last operation on the disk left the volume mounted at the mount point
  (`Session.leftMounted`), or a lock left it mounted elsewhere (`Session.mountedElsewhere`) and it
  is gone from there too: mounted read-only again while the image is attached, or the image attached
  again with `--noMount`, its volume found by the recorded UUID whatever its name, and mounted
  read-only, then saved and ejected as by any lock; an eject that cuts any lock short, its save
  included, starts that lock over, at most twice. `Session/Mount` is 0500 while nothing is mounted
  on it — closed again at every start and after every outcome that leaves nothing mounted there —
  and opened only right before a mount, only while empty but for a Finder `.DS_Store`, or by **Show
  Folder** while nothing is mounted on it. Only a gone image or a gone key loses a session unasked;
  an attach that fails keeps it (`status.diskUnavailable`) until the user's **Close Without
  Saving…** or **Quit Without Saving** deletes the image after a confirmation and one more attempt,
  or a logout, restart or shutdown drops the key and leaves the image for the next start. Only the
  user's **Lock Anyway** (after `.busy(process:)` at a lock or a quit), a logout, restart or
  shutdown, and an automatic lock while **Lock Even When Files Are Open** is on unmount by force;
  otherwise an automatic lock posts the busy notice instead. At a start, an attached image of ours
  with a finished unlock, or without a readable record, is taken over (`status.recovered`: saving is
  a normal lock, `discardRecovered()` throws it away, offered unless its record says a lock saved
  it), one saved before is removed without asking while its volume is read-only or unmounted (taken
  over when something made it writable), one whose unlock never finished is removed, a detached
  leftover is deleted (with the notice `last-session-lost` when it held unsaved content), and one
  that cannot be confirmed is left alone. While the session's volume is mounted writable at the
  mount point and browsable — never in a taken-over session, nor read-only — a symbolic link to it
  sits in the home folder, named as the disk or, beside an item of the user's of that name, numbered
  as Finder numbers a copy, its name in the record — only a link to exactly that path is the app's
  own, made and removed by `SessionDisk` alone; every name either language (`VaultDiskName.bases`)
  may have given it is swept for such a link whenever nothing is mounted there and beside a new one.
  The app never opens a Finder window on the volume's root, which Finder shows bare: it reveals that
  link (`VaultFinderTarget`), or opens the home folder when there is none, and offers **Show in
  Finder** only while the link may exist (`status.inFinder`), never in a taken-over session. The app
  never quits with the vault unlocked: a quit or logout whose content cannot be saved anywhere is
  cancelled, while one whose content was saved onto a disk that could not be removed goes ahead, and
  so does one whose disk cannot be attached at all — a quit only after **Quit Without Saving**. It
  never writes over a file that changed since the unlock (a conflict copy instead; the replacement
  checks the mark again under its coordinated write), keeps every unsaved change somewhere (the
  `Unsaved` folder only when the file is gone or neither it nor a conflict copy can be written; an
  ordinary lock stays unlocked while the file is merely unreadable), never lets the `Session` folder
  hold the vault itself, never names a file from inside the vault in a notification (only the main
  window shows it), and never logs or writes the master password, the keys or the content outside
  the encrypted image. The engine runs one operation at a time in the order asked, so a disk tool
  that hangs holds up every later one, a quit's lock included, until the user's **Stop Waiting** on
  its notification ends it; the app's own `unmount(2)` gets neither. Every tool goes through the one
  private runner in `Vault/Diskutil.swift`, which signals only its own child, and only until it has
  exited, before `waitpid` reaps it; a stopped tool counts as failed and every caller fails closed,
  a lock keeping the vault unlocked with its content on its volume. The UI asks for passwords only
  through `VaultController.passwordPrompt`. The container format is the launcher's spec, never
  restated here.
- The identity check comes before every disk-changing command. No mount, unmount or eject runs
  without the verified identity of the session's image, and none addresses a disk by its `diskN`
  name, which macOS gives to the next disk once one is detached: right before the command,
  `SessionDisk` reads the IORegistry's `AppleDiskImageDevice` entries (the one whose `DiskImageURL`
  is the session file, listed once, `owner-uid` the user) and `diskutil info -plist` of the recorded
  volume UUID, and `VaultSessionGuard` (`VaultModel/VaultSession.swift`) builds the command only
  when the volume is an APFS volume of that UUID on one of that image's devices; the command
  addresses the volume by its UUID. The one change that is no `diskutil` command, the app's own
  unmount without force, is `unmount(2)` of the path `diskutil` gives as the volume's mount point,
  both canonicalized, where a descriptor opened right before showed the root of the session's volume
  mounted, the descriptor closed for the call (`VaultSessionGuard.unmount` makes the
  `VerifiedUnmount`; macOS gives a user no unmount by fsid); its `EBUSY` is followed by one
  `diskutil unmount` without force (`VaultSessionGuard.politeUnmount`, after an identity check of
  its own), and a volume still mounted after that names the holder through libproc, never through
  `diskutil`'s words. The image is created only where nothing is, in the private folder, and
  attached only while it is not, from a regular file of the user's with one link. The app formats no
  device. The runner, the passphrase and the `unmount(2)` call stay private to
  `Vault/Diskutil.swift`; only `diskutil info` of a UUID or a device name reaches the tool without
  the check. A check that fails runs nothing. Nothing is written into the mount point by its path,
  and the lock reads no content by it: only through a `VaultDirectory` of it whose file system was
  confirmed as the session's volume, with `openat`/`mkdirat`/`fdopendir`/`fstatat` and no link
  followed. The guard is safety-critical: its logic is never changed without the owner's decision.
- Never run a disk-changing command by hand. While developing or testing, never run one — `diskutil`
  other than `info` and `list`, `hdiutil` other than `info`, `newfs_*`, `dd`, a mount, unmount,
  attach, detach or eject — by hand or in a shell pipeline, and never let a script build one from
  parsed output it has not checked. An experiment that changes a disk runs only in a standalone,
  verified probe program outside the repo's sources (under `build/`) that acts only on image files
  it created itself in a scratch folder and on devices it proved, from the IORegistry and
  `diskutil info`, to be backed by exactly those files, and aborts on any doubt; one that runs the
  app's own code does so on a copy of the sources whose `VaultPlaces` and settings point at its
  scratch folder and a defaults suite of its own, and no probe opens a Finder window; read every
  other disk with `info` and `list` only. The one exception is `hdiutil create -srcfolder` in
  `tools/release.sh`, which writes a new image file and attaches only the temporary image it builds
  from that folder, never an existing disk; only the owner runs it.
- Nothing holds the whole vault in memory, and the app sets no size limit of its own: no API takes
  or returns a whole container, archive or file of it. Everything streams through
  `VaultModel/VaultStream.swift` and `VaultArchiveSink` a segment at a time; an unlock extracts the
  file in one pass, a lock compares the volume's metadata snapshot first and seals it in one pass
  only when it changed, and a password change re-encrypts from the open file into a staged one.
- Zero third-party dependencies, ever — system frameworks only.
- Logging goes through `os.Logger`, subsystem `app.cue.vault`. Nothing from inside the vault is
  logged above debug. Every tool run, every `unmount(2)` and every identity check logs its duration
  at debug level, with the tool and its verbs only (`VaultTool.verb`), never a path, a UUID or a
  size.
- Comments are kept to a minimum: only workarounds, traps and non-obvious contracts. No descriptive
  doc comments.
- The crypto or container format, the disk guard's design, platform behaviour that contradicts what
  the code assumes, or a hard-to-reverse choice between architectures is not decided alone: stop and
  ask the owner.

## Language
Code, identifiers, comments, commit messages, docs, test names and assertion messages are in
English. The UI is English with a Czech translation, as in "Cue: Pick & Place (for Google Photos)":
every user-facing string is localizable through `Vault/Localizable.xcstrings` (English base, `cs`),
and every new or changed one gets its Czech translation there in the same change, counts with plural
variations; a String Catalog with an untranslated or stale `cs` entry is not finished. SwiftUI
literals are localized by themselves; a plain `String` that reaches the UI — alerts, panels, menu
items, notifications, error and notice texts, also in `VaultModel/` — goes through
`String(localized:)`. Raw system and tool output passes through untranslated, and so do the product
names, file and folder names and the wording of log messages; the disk's name, and its link's, is
translated (`VaultDiskName`: Vault, Trezor in Czech). Czech addresses the user formally, as "Cue:
Pick & Place (for Google Photos)" does. It names things as the launcher does — the vault "trezor",
its password "heslo trezoru", Google Drive "Disk Google" — and Google's Mac app by Google's own
Czech name, "Disk Google pro počítač". macOS picks the language: Czech when it comes before English
among the user's preferred languages, English otherwise. The tests run without the app's bundle, so
`VaultModel/` strings come out in English there and the tests assert the English.

## Documentation
`README.md` is the user documentation, written for someone using the app, with the labels the app
shows. `CONTRIBUTING.md` is the contributor documentation: building, signing, the rules above in
human terms, tests, the vectors, debugging, the release and the repository layout.
`docs/security.md` is what the Mac stores, how the app is signed, how it keeps the vault and its own
disk and what risk remains, current state only, never how it got there. `SECURITY.md` says how to
report a vulnerability and points to the threat model; `PRIVACY.md` is the privacy policy. The
launcher's README describes the phone's side, and the two READMEs link to each other.

**Every change ends with a review of these docs**, in this order:
1. Does the change touch something one of them already describes? Then update that passage — a
   behaviour change is not finished until the README matches it, a change to the build, the tests,
   the release or the rules not until CONTRIBUTING does, and a change to what the Mac stores, signs
   or trusts not until `docs/security.md`, and `PRIVACY.md` where a data flow changes, do.
2. Does it not? Then judge whether it belongs in one of them: anything a user has to know, set up or
   work around goes into the README, anything a contributor has to know goes into CONTRIBUTING,
   internal refactors go into neither. If it belongs, write it in and say in the handover what was
   added and where.

Prose in every `.md` file is hard-wrapped at **100 characters**, counted in characters, not bytes.
Tables, fenced blocks and ASCII diagrams stay on one line however long they get, and a wrap never
lands inside a `code span` or a `[link](target)`, nor leaves a line starting with `- `, `+ `, `1. `,
`#` or `>`. Editing a sentence in the middle of a paragraph means re-wrapping the whole paragraph.
What a change needs checked on real hardware goes into the handover to the owner, never into a new
file.

## Build
```bash
xcodebuild -scheme Vault -configuration Debug -derivedDataPath build build
xcodebuild -scheme Vault -configuration Debug -derivedDataPath build test
xcodebuild -scheme Vault -configuration Release -derivedDataPath build -allowProvisioningUpdates build
```
DerivedData stays in `build/` inside the repo. Inside the sandbox the Swift macro plugin server
fails (`swift-plugin-server` "produced malformed response"), so every build and test fails: run
xcodebuild with the sandbox off, a step the user approves. `Vault/`, `VaultModel/` and `VaultTests/`
are file-system-synchronized groups: adding a file needs no `project.pbxproj` edit, a new target
does. `VaultModel/` compiles into both the app and the tests. The `VaultTests` bundle (Swift
Testing) runs without the app as host, so only `VaultModel/` is testable; it never touches a disk,
the keychain or the network, and reads `diskutil` output only from `fixtures/session/`. `#expect`
cannot take a mutating call: bind the result to a `let` first. Launching the built app goes through
Launch Services, which the sandbox blocks: hand the `open` command to the owner, never launch it
yourself.

Only the Release configuration is signed for real, automatically, with an Apple Development
certificate of the owner's team `ZMAK33FWYB` and `Vault/Vault.entitlements`:
`keychain-access-groups` with `$(AppIdentifierPrefix)app.cue.vault`, which the vault's key in the
data protection keychain needs. Only a provisioning profile can grant it; from the command line the
build needs `-allowProvisioningUpdates`. Release builds run under the hardened runtime and without
`get-task-allow` (`CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO`). Debug builds are signed ad hoc and
claim no entitlement, so a Debug build keeps no vault key and asks for the master password at every
unlock; no ad-hoc configuration may claim the entitlement, as a build claiming a restricted
entitlement without a profile does not launch. Release and Debug share
`~/Library/Application Support/Cue Vault/`, so only one of them runs at a time (`SingleInstance`).

A build for anyone else comes only from `tools/release.sh` (with `tools/ExportOptions.plist`), run
by the owner in Terminal; it needs the owner's Developer ID certificate, the notary credentials
under the keychain profile `cue-notary` and Apple's servers, so an agent never runs it.
CONTRIBUTING's "Release" describes the setup and the run. The version is `MARKETING_VERSION` and the
build number `CURRENT_PROJECT_VERSION`, set alike in the app's and the tests' configurations; every
image handed out gets a new build number.

Commits: Conventional Commits, in English, ending with the trailer
`Co-Authored-By: Claude <noreply@anthropic.com>` — no model name. Once the repo is public every
commit goes into public history. Push only when the owner asks.

## Peer projects
- The vault container's spec `docs/vault-format.md`, its reference implementation
  `scripts/cuevault.py` and its vectors in `fixtures/vault/` live in the repo of the launcher Cue:
  React & Act, [cue-launcher](https://github.com/jaroslav-sazma/cue-launcher), checked out at
  `../../Android/Launcher` from this one; all are CC0-1.0, not GPL (`NOTICE`,
  `LICENSES/CC0-1.0.txt`). This repo never restates the spec. It vendors a byte-identical copy of
  the `*.json` and `*.cuevault` files of `fixtures/vault/` (the README with the provenance lives
  only in the launcher), so a standalone clone tests out of the box. Never edit the copy: vectors
  change in the launcher repo only (through `scripts/cuevault.py vectors`, then `--check`), and
  `tools/sync-vectors.sh` copies them here (default source the sibling launcher, or pass its path).
  The tests read `VAULT_VECTORS_DIR` and `VAULT_LAUNCHER_DIR`; from xcodebuild these need the prefix
  `TEST_RUNNER_` (for example `TEST_RUNNER_VAULT_LAUNCHER_DIR=/nonexistent` for a standalone run).
  While the launcher sits beside this repo, the parity test in `VectorFileTests` fails on any vector
  file that differs and the spec test runs; without it the parity test passes on the copy alone and
  the spec test is skipped. A change to the format lands as a pair of commits, the launcher's and
  this repo's with the Swift codec (`VaultModel/VaultContainer.swift`,
  `VaultModel/VaultArchive.swift`) and the synced vectors.
- The launcher opens the same vault file read-only on Android; its README's Vault section describes
  that side and links here. The launcher's own CLAUDE.md, section "Running commands", has the rules
  for Gradle and adb.
- The siblings on the Mac, "Cue: Relay & Reply" at `../Bridge` and "Cue: Pick & Place (for Google
  Photos)" at `../Google Photos`, set the conventions this repo follows — the docs, the release
  script, the design language — but share no code with it.

Logs: `/usr/bin/log stream --level debug --predicate 'subsystem == "app.cue.vault"'` — zsh shadows
`log` with a builtin, and debug events never reach `log show`.
