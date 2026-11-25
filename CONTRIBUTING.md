# Contributing to Cue Vault

Thank you for looking into it. This file is for anyone who wants to build Cue: Vault & View (for
Google Drive), change it or help with a release; what it does and how to use it is in the
[README](README.md). The vault file's format belongs to the launcher
[Cue: React & Act](https://github.com/jaroslav-sazma/cue-launcher), whose repository holds its
specification, its reference script and its test vectors.

## Contents

- [Reporting bugs and security issues](#reporting-bugs-and-security-issues)
- [Building](#building)
- [Signing](#signing)
- [Rules the code follows](#rules-the-code-follows)
- [Tests](#tests)
- [The vault format and the launcher](#the-vault-format-and-the-launcher)
- [Debugging](#debugging)
- [Release](#release)
- [Repository layout](#repository-layout)
- [Commits and pull requests](#commits-and-pull-requests)

---

## Reporting bugs and security issues

A **bug** goes into an issue in this repository. Say which version of the app you run — **About Cue
Vault** shows it, as `1.0.0 (1)` — and the macOS version. Then describe the steps that lead to it
and what you expected instead. A log helps: the command under [Debugging](#debugging) prints what
the app writes, without anything from inside the vault. Never attach a vault file, a password or the
names of the files in a vault.

A **vulnerability** never goes into a public issue. [SECURITY.md](SECURITY.md) describes how to
report it privately.

---

## Building

The app is SwiftUI with system frameworks only, built for macOS 27 and Apple silicon. It needs Xcode
with the macOS 27 SDK on an Apple silicon Mac. Open `Vault.xcodeproj`, or build from the command
line in the repository root:

```bash
xcodebuild -scheme Vault -configuration Debug -derivedDataPath build build   # the app
xcodebuild -scheme Vault -configuration Debug -derivedDataPath build test    # the tests
```

DerivedData stays in `build/` inside the repository, which is not under version control; the built
app is `build/Build/Products/Debug/Cue Vault.app`. The source folders `Vault/`, `VaultModel/` and
`VaultTests/` are synchronized with the file system, so a new file in one of them needs no change to
the project file; a new target does.

A Debug build is the bundle `app.cue.vault.debug`, shown as *Cue: Vault & View debug*. It is signed
ad hoc, so it builds without an Apple account, and it keeps no vault key: it asks for the master
password at every unlock. A Release build needs the maintainer's team to sign it, see
[Signing](#signing).

Debug and Release builds share `~/Library/Application Support/Cue Vault/` — the session's image with
its mount point and the emergency copies — while their defaults, notification permission and vault
settings follow the bundle identifier. So only one of them runs at a time: a copy started while
either runs exits at once, before it reads anything, so that two copies never attach, lock or take
over the same session. Both declare the vault's document type, so a double-clicked `.cuevault` goes
to whichever Launch Services picks; if that is the copy not running, it starts, exits and the file
is not opened — open it with **Open Vault…** in the running copy instead.

---

## Signing

Only the app's Release configuration is signed for real: automatically, with an Apple Development
certificate of the maintainer's team `ZMAK33FWYB`, and with `Vault/Vault.entitlements`, which claims
`keychain-access-groups` with the app's own group, `$(AppIdentifierPrefix)app.cue.vault`. It lets
the vault keep its key in the data protection keychain, behind Touch ID or the Mac's password. Only
a provisioning profile can grant it, so a Release build works only where Xcode is signed in to the
team and the Mac is registered with it; from the command line it needs `-allowProvisioningUpdates`:

```bash
xcodebuild -scheme Vault -configuration Release -derivedDataPath build -allowProvisioningUpdates build
```

A fork that signs its own builds uses its own team and, as `NOTICE` asks, a bundle identifier other
than `app.cue.vault`.

Release builds run under the hardened runtime and without `get-task-allow`:
`CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` keeps the debugger entitlement out, and
`OTHER_CODE_SIGN_FLAGS = "--options=runtime"` repeats the runtime flag, harmlessly.
`codesign -dv --entitlements -` on a built app shows the authority, the team, the runtime flag and
the entitlements.

Debug builds run without the hardened runtime, because Xcode moves a Debug build's code into a
separate ad-hoc signed library that library validation would refuse to load, and Xcode adds
`get-task-allow` for the debugger. They carry no entitlement either: a build that claims a
restricted entitlement without a provisioning profile does not launch. Without the keychain access
group the data protection keychain refuses every item, so a Debug build keeps no vault key. What
this means for the key is in [docs/security.md](docs/security.md).

The app is not App Sandboxed, and cannot be: it runs `diskutil`, `mdutil` and `qlmanage` on the
user's behalf, which a sandboxed app may not.

---

## Rules the code follows

These are the conventions a change is reviewed against. Most of them exist because the app holds
someone's most sensitive files and changes disks on their Mac.

- **macOS 27 and Apple silicon are the floor.** The deployment target is macOS 27 and `ARCHS` is
  `arm64`, so there is no availability check and no fallback below it.
- **It runs only while there is a reason.** The app is a regular Dock app with no menu-bar item and
  no login item. With no window shown it quits, unless the vault is unlocked, an operation or a
  password prompt runs, or a flow the user started — its alerts, panels and the steps between them —
  is still going; a notice the main window has not shown brings the window back instead. A hidden
  app counts as showing a window only if one was on screen when it was hidden, so an app hidden by
  Hide Others with its window closed still quits once the vault locks. `VaultLifetime` in
  `VaultModel/VaultLifetime.swift` makes that decision as a pure function; the app delegate asks it
  whenever a window closes, the app is hidden or shown again, or the vault's status, its password
  prompt or a flow changes, never on a timer. The delegate leaves no window decision to SwiftUI's
  defaults: closing the last window never quits the app by itself, and a click on the Dock icon or
  on a notification brings the main window when it is not open. The main window always opens at a
  start — the delegate opens it itself when SwiftUI presented none, as at a launch that opens a file
  — and is never restored as closed, and the app opts out of automatic termination, so it is either
  running with a reason or gone.
- **Event-driven only.** Every flow starts with a user's action or a callback from the system: an
  unlock or a lock asked for, the screen locking, sleep, a switch to another user, a logout, an
  unmount, a file opened from Finder. The one timer is the one-shot of a disk tool's run: armed when
  the tool starts and cancelled the moment it returns, it posts the notification that the tool is
  not answering after 30 s, and after each **Stop Waiting** brings it back after 5 s while the tool
  has not ended. Within an operation, the app's own unmount waits for DiskArbitration to notice it,
  asking `diskutil` again every 100 ms for at most 2 s. With nothing to do, the app has nothing
  scheduled.
- **One operation at a time.** The engine (`VaultEngine`, an actor) runs one operation at a time, in
  the order asked, password prompts included, so a disk tool that hangs holds up every later one, a
  quit's lock included, until the user's **Stop Waiting** ends it. Every tool runs through the one
  private runner in `Vault/Diskutil.swift`: no shell, absolute paths, an environment of its own
  (`PATH` and `LC_ALL=C`), off the cooperative thread pool. It signals only its own child, and only
  until that child has exited, before `waitpid` reaps it; a stopped tool counts as failed and every
  caller fails closed, a lock keeping the vault unlocked with its content on its volume. The app's
  own unmount, a system call, is no tool: no notification reports it, and **Stop Waiting** cannot
  end it.
- **The vault stays out of the way.** Until the user sets one up, nothing of it runs: no file,
  bookmark or keychain item is read and no observer registered. Its observers of the screen lock,
  sleep, a switch to another user, a logout and unmounts exist only while it is being unlocked or is
  unlocked, its volume mounted or not. While one is set up, the app checks at every start and
  whenever it becomes active that the vault file is still where its bookmark or path leads, reading
  nothing of it, and raises one alert per detection when it is gone (`VaultFileAlerts` in
  `VaultModel/VaultFileCheck.swift`); the lookup runs off the engine's queue on a copy of the
  settings, so a slow File Provider holds up no lock, and its alert waits until no flow of the app
  shows one of its own.
- **The session's image.** Each unlock creates a new encrypted, sparse ASIF image,
  `Session/session.asif` in `~/Library/Application Support/Cue Vault/`, with a random passphrase
  (`SessionKey`) that lives only in the app's memory and reaches `diskutil` only on its standard
  input; the image is attached at `Session/Mount`, never under `/Volumes`, its one volume named
  **Vault**, or **Trezor** in Czech (`VaultDiskName`), shown by Finder while a session of this run
  has it writable and hidden from it (`nobrowse`) while read-only or taken over from an earlier run,
  whose image could not be attached again after an eject, and only after the `Session` folder is
  checked to be the user's, 0700 and without an ACL. While it is mounted writable and shown by
  Finder — never for a session taken over from an earlier run — a link in the home folder leads to
  it, named as the disk or numbered beside an item of the user's of that name, and a link of the
  app's left by a crash, under either language's name, goes; the app never opens a Finder window on
  the volume's root, which Finder shows bare, and reveals that link instead (`VaultFinderTarget`),
  and offers **Show in Finder** only while the link may exist. `Session/session.json`
  (`VaultSessionRecord`) records the vault ID, the volume, the mark of the vault file (absent for a
  session taken over without a record), `finished` once the whole vault is on the volume `saved`
  once a lock saved it and left it read-only and `link`, the home folder link's name, never a key or
  anything from inside the vault, so that a start after a crash can take the session over, remove a
  saved one without asking while its volume is still read-only or delete what a restart left
  unreadable; an unlock that cannot write it fails. `Session/Mount` stays 0500 while nothing is
  mounted on it — closed again after every outcome that leaves nothing mounted there and at every
  start — and is opened only right before a mount, and only while it is empty but for a Finder
  `.DS_Store`, which is removed; one that holds anything else refuses the mount
  (`.mountFolderNotEmpty` at an unlock), and **Show Folder** opens it for the user while nothing is
  mounted on it. The unlock streams the vault onto the volume in one pass, each segment
  authenticated before its content is written, and a failure deletes the whole image. A lock
  unmounts the volume — without force by `unmount(2)` itself, so DiskArbitration asks no other app,
  and only when the kernel refuses it as busy once more by `diskutil unmount` without force, which
  asks the way Finder's eject does: a system service such as `revisiond`, which keeps the versions
  database `.DocumentRevisions-V100` open once an app like Preview opened a file there, lets go
  only when asked, and libproc cannot see it; an eject that makes that unmount fail lets the lock go
  on or start over as that eject's lock (`VaultUnmountRace`) — and mounts it again read-only before
  it reads anything, writes the vault file only when the snapshot of paths, sizes and modification
  times differs from the unlock's, records the new file's mark, and ejects the unmounted image and
  deletes it from there; what Finder moved into the volume's Trash (`.Trashes`) is left out of the
  snapshot and the archive, so a deleted item counts as removed, and goes with the image. A lock
  that cannot save leaves the volume writable and the vault unlocked, and one whose eject fails
  leaves it read-only, so that the next lock only ejects. The record says unsaved before the volume
  is ever mounted writable again, and one that cannot be written keeps it from that
  (`VaultWritableMount`). An unmount or eject of the volume the app did not make itself — Finder's
  Eject, say — locks the vault, but only when the last operation on the disk had left the volume
  mounted at the mount point, or a lock had found it mounted elsewhere and left it there: it is
  mounted again read-only, or its image attached again without a mount, its volume found by the
  recorded UUID whatever Finder renamed it to, and then mounted read-only, and saved and ejected as
  by any lock. An eject that cuts any lock short, its save included, starts that lock over, at most
  twice. An image that cannot be attached again keeps the session and its key
  (`status.diskUnavailable`, the attach's answer in the notice's detail) until the user's **Close
  Without Saving…**, or **Quit Without Saving** at a quit, deletes it after a confirmation and one
  more attempt, or a logout, restart or shutdown, which cannot wait, drops the key and leaves the
  image for the next start to delete; only those, a gone image or a gone key lose it. There are no
  backups: what the vault file cannot take goes into a conflict copy beside it or, when the file is
  gone or cannot be written, into the `Unsaved` folder. The app never writes over a file that
  changed since the unlock, which the replacement checks again under its coordinated write, never
  names a file from inside the vault in a notification, and never logs or stores the master
  password, the keys or the content outside the encrypted image. Only the user's **Lock Anyway**, at
  a lock or a quit, and a logout, restart or shutdown unmount the volume by force, and so does an
  automatic lock while the user's **Lock Even When Files Are Open** is on; otherwise an automatic
  lock never does. The UI asks for passwords only through `VaultController.passwordPrompt`, which
  the password window answers.
- **Only the vault's own disk.** No command that changes a disk runs without the verified identity
  of the session's image, and none names a disk by its number (`diskN`), which macOS hands to the
  next disk once one is detached. Right before each mount, unmount or eject, the app reads the
  IORegistry's `AppleDiskImageDevice` entries (IOKit) and `diskutil info -plist` of the recorded
  volume UUID, and `VaultSessionGuard` in `VaultModel/VaultSession.swift` builds the command only
  when the image is the one whose `DiskImageURL` is the session file, listed once and attached by
  the user, and the volume is an APFS volume of that UUID on one of its devices; the command then
  addresses the volume by its UUID. The app's own unmount without force is no `diskutil` command but
  `unmount(2)` of the path `diskutil` gives as the volume's mount point, compared canonicalized,
  where a descriptor opened right before showed the root of the session's volume mounted, closed
  again for the call (`VaultSessionGuard.unmount` makes the `VerifiedUnmount`): macOS gives a user
  no unmount by file system ID, so the path is as tight as it gets. A volume the kernel finds busy
  gets one `diskutil unmount` without force (`VaultSessionGuard.politeUnmount`, after an identity
  check of its own), and one still mounted after that names the program libproc finds holding it.
  The image is created only where nothing is, in the private folder, and attached only while it is
  not, from a regular file of the user's with one link. The app formats no device. The runner, the
  passphrase handling and the `unmount(2)` call stay private to `Vault/Diskutil.swift`, and only
  `diskutil info` of a UUID or a device name reaches the tool without the check. Nothing is written
  into the mount point by its path: `VaultDirectory` (`VaultModel/VaultDirectory.swift`) opens it,
  keeps it only once its file system is confirmed as the session's volume mounted there, and the
  extraction, the Spotlight marker and the lock's reading of the volume go through it with `openat`,
  `mkdirat`, `fdopendir` and `fstatat`, following no link. The guard is safety-critical: a change to
  its logic is decided with the maintainer first.
- **Never a disk command by hand.** While developing or testing, never run a disk-changing command —
  `diskutil` other than `info` and `list`, `hdiutil` other than `info`, `newfs_*`, `dd`, a mount,
  unmount, attach, detach or eject — by hand or from a shell pipeline, and never let a script build
  one from output it has not checked. An experiment that changes a disk belongs in a standalone
  probe program, kept outside the repository's sources (under `build/`, say), that acts only on
  image files it created itself in a scratch folder of its own and on devices it has proven, from
  the IORegistry and `diskutil info`, to be backed by exactly those files, and aborts on any doubt;
  a probe that runs the app's own code does so on a copy of the sources whose `VaultPlaces` and
  settings point at its scratch folder and a defaults suite of its own. A probe opens no Finder
  window. Read every other disk with `info` and `list` only. The one exception is
  `hdiutil create -srcfolder` in `tools/release.sh`, which writes a new image file and attaches only
  the temporary image it builds from that folder, never an existing disk; only the maintainer runs
  it.
- **Never the whole vault in memory.** A vault has no size limit but the Mac's free space, so no
  code path takes or returns a whole container, archive or file: the codec, the archive and the file
  access pass them through the readers, writers and sinks of `VaultModel/VaultStream.swift` and
  `VaultArchiveSink`, a segment of 64 KiB at a time. An unlock reads the file once, a lock reads
  only the volume's metadata for its snapshot and its content once, to seal it, only when it
  changed, and a password change re-encrypts from the open file into a staged one.
- **Never fight sleep.** No power assertion of any kind. When the Mac sleeps, the vault locks and
  the app goes quiet.
- **No third-party dependencies.** System frameworks only, which is also why there is no updater.
- **Content stays out of the logs.** Logging goes through `os.Logger` under the subsystem
  `app.cue.vault`. Nothing from inside the vault is logged above debug level. At debug level every
  tool run, every `unmount(2)` and every identity check logs how long it took, with the tool and its
  verbs only — `diskutil mount readOnly`, say — never a path, a UUID or a size.
- **No colon in the file name.** Finder cannot show one, so the app is `Cue Vault.app` and "Cue:
  Vault & View (for Google Drive)" is only its display name.
- **Comments are for what the code cannot say.** A workaround, a trap or a contract that is not
  obvious gets a comment; a description of what a function does does not.
- **English, with a Czech translation of the UI.** Code, identifiers, comments, commit messages,
  documentation, test names and assertion messages are in English. The app's text is English with a
  Czech translation in the String Catalog `Vault/Localizable.xcstrings`, and every new or changed
  user-facing string gets its Czech translation there in the same change, with plural variations
  wherever a number appears; a catalog with an untranslated or stale Czech entry is not finished.
  SwiftUI localizes its literals by itself; any other text that reaches the user — an alert, a
  panel, a menu item, a notification, an error or a notice, in `VaultModel/` too — goes through
  `String(localized:)`. Messages that come from the system or a disk tool pass through as they are,
  and the product names, file and folder names and the wording of the log messages stay in English;
  the disk's name is translated — *Vault*, in Czech *Trezor* (`VaultDiskName`) — and so is its link
  in the home folder. The Czech addresses the user formally and uses the launcher's words: the vault
  is a *trezor*, its password the *heslo trezoru*, Google Drive *Disk Google*. macOS chooses the
  language: Czech when Czech comes before English among the user's preferred languages, English
  otherwise.

---

## Tests

```bash
xcodebuild -scheme Vault -configuration Debug -derivedDataPath build test
```

`VaultTests` is a Swift Testing bundle that runs without the app as its host. It can therefore test
only `VaultModel/` — the container codec and its archive, the session image's guard and sizing, the
lock decisions, the notices and the app's lifetime — which is compiled into both the app and the
tests; logic worth a test belongs there. The tests never touch a disk, the keychain or the network,
and read what `diskutil` printed only from `fixtures/session/`. One trap: `#expect` cannot take a
mutating call, so bind its result to a `let` first.

- `VaultTests.swift` holds the codec to the format's vectors: the streaming writer reproduces every
  positive `.cuevault` file byte for byte from its inputs, the reader opens it with its password and
  with its key as a stored key, every negative case fails with exactly its category (this reader
  always knows the file's length, so a case's `error_streaming` does not apply), every accepted case
  opens to its entries byte for byte, every password normalizes to its bytes, and the header read
  from a file's first 136 bytes matches the one parsed with the file's length. The vectors go
  through the same streams as the app, in memory, and the tests check that no read or write is
  larger than a sealed segment. The streaming cases seal and open a vault of several segments
  through real files, with files that cross segment boundaries, an empty file and empty folders,
  parse an archive in pieces of any size, snapshot a vault unpacked onto a folder in one pass like
  its unlock, and seal a changed folder in one pass like a lock, refusing a file that grows or
  shrinks behind its entry; the archive's cases check the plan's refusals from the paths and sizes
  alone, the format's limits among them, and a scan through a folder's descriptor that refuses links
  and FIFOs. The vectors derive their keys with 100 000 PBKDF2 iterations, so the suite stays fast;
  a writer's default of 600 000 is tested only as a constant.
- `VaultPolicyTests.swift` covers the vault's pure decisions: whether and where a lock writes
  (`VaultLockTarget`), the mark the replacement compares the file it overwrites by (`VaultFileMark`:
  the same length and header, nothing else; the comparison itself runs inside the coordinated write
  in the app and is checked by hand), the snapshot that decides whether anything changed and every
  change it has to notice, a file moved into the disk's Trash among them, an archive extracted the
  way an unlock does it — through a `VaultDirectory` of a temporary folder, with the check of the
  mount injected — and read back to its entries, an extraction or a read that meets a link and goes
  nothing through it, an extraction that meets an existing item, a folder whose check fails and gets
  nothing, the junk a lock leaves out, the notices that never name a file from the vault, the notice
  a failed lock's archive gives — a file too large for the format told apart from a name the vault
  cannot keep — and the names of conflict and emergency copies.
- `VaultSessionTests.swift` covers the session's image: its size against the vault and the free
  space, the room a staged file needs, the reading of what `diskutil image attach --plist` and
  `diskutil info -plist` printed, the program a busy volume names (`VaultHolder`), the disk's and
  the link's names in both languages and the only names a link a record holds may bear, what a lock
  does when the volume goes under its own unmount (`VaultUnmountRace`), and `VaultSessionGuard` —
  the exact command of every step for the session's own volume, the volume named as asked, none of
  them hiding it from Finder and the read-only attach without a mount, the unmount without force
  only for the root of the session's volume where `diskutil` says it is mounted, and only for that
  path, compared canonicalized, and a refusal, with nothing run, for another user, an image listed
  twice or not attached, another UUID, device, bus or file system, a malformed name, a mounted
  volume or a mount point not ready, an image file that is already there, not the user's or not
  private — together with the folder rule, the mount point's identity, what a start makes of a
  session an earlier run left (taken over, offered without a record, removed when saved or
  unfinished, lost or stale), the record that holds no key and carries `finished`, `saved` and the
  link's name, and decodes without that name, the record saying unsaved before a writable mount, and
  no such mount when it cannot be written, the unlock's one pass, which discards the image on every
  failure after it exists, the check of a staged file against its sealed header and length, its
  flush to the disk with the errors that keep `fsync` from answering for `F_FULLFSYNC`, and what an
  answer of `mdutil -s` says of Spotlight (`SpotlightCheck`), a run that was stopped or failed
  leaving it unchecked. The fixtures in `fixtures/session/` were printed on macOS 27 for a throwaway
  session image by a probe as described under
  [Never a disk command by hand](#rules-the-code-follows), with paths replaced by placeholders; when
  a macOS release changes that output, capture it again the same way.
- `VaultToolWaitTests.swift` covers the notification of a disk tool that does not answer: shown only
  once a run is overdue and hidden at its end, handed over to another overdue run, **Stop Waiting**
  asking the tool to end first and killing it after that, no signal once the tool has exited, and a
  text that names only the tool and the step; and the debug log's name of a run, its verbs without a
  path, a UUID or a size.
- `VaultLifetimeTests.swift` covers when the app keeps running: a shown window always keeps it, an
  idle vault with no window quits it, an unlocked vault, an operation, a prompt or a flow keep it,
  nothing is decided before the start is over, a notice not shown yet brings the window back, and a
  hidden app counts as showing a window only if one was on screen when it was hidden; and which quit
  is a logout's, restart's or shutdown's, which locks anyway without asking: one whose Apple event
  gives that reason, or any after the system announced a logout, until a quit is refused, which
  cancels that logout.
- `VaultDriveFolderTests.swift` covers the folder a new vault defaults to: the Google Drive
  accounts in a fixed order, the one writable folder of an account whatever its name in the user's
  language, a known name among several and the decomposed form a name may have on disk, never the
  read-only root, and which paths count as in Google Drive or another File Provider location; and
  when a folder is refused for a new vault: only a permission or a read-only volume turns it down
  (`EACCES`, `EROFS`), any other error is left to the write and its system text, and a refused
  permission is named as the folder's only when a new vault is created, never at a lock's
  replacement or a conflict copy.
- `VaultFileCheckTests.swift` covers the check of the vault file at a start or an activation: which
  folder stands for the place a file is kept in — a Google Drive account's or another File Provider
  domain's under `~/Library/CloudStorage`, a volume under `/Volumes` — when that place counts as
  away, and the alerts: one per detection, none for a gone file while the vault is unlocked and one
  after the lock, a place away said also while unlocked, and the unlock's own prompt counting for
  the detection.
- `VectorFileTests.swift` is the parity test described below.

The tests run without the app as their host, so its String Catalog is not there: what
`VaultModel/` says comes out in English, and the tests assert the English.

The rest — the tools themselves, the IORegistry, the runner's timer and signals, the keychain, the
coordinated file access, the windows and the app's lifetime as AppKit carries it out — needs the
system and is tested by hand on a Mac, with a Debug build pointed at a scratch folder rather than
the vault you use.

---

## The vault format and the launcher

The vault container is specified in the launcher's [`docs/vault-format.md`][vault-format], beside
its reference implementation [`scripts/cuevault.py`][cuevault] and its canonical test vectors in
`fixtures/vault/`, all three dedicated to the public domain under CC0-1.0 (`NOTICE`,
`LICENSES/CC0-1.0.txt`). This repository never restates the spec. The Swift codec,
`VaultModel/VaultContainer.swift` and `VaultModel/VaultArchive.swift`, follows the spec and the
vectors, never the Python code.

This repository's `fixtures/vault/` holds an identical copy of `vectors.json` and the `*.cuevault`
files — not their README, which keeps the provenance in the launcher — so a clone of this repository
tests on its own. The copy is never edited here: the vectors change in the launcher repository
(through `scripts/cuevault.py vectors`, checked with `--check`), and `tools/sync-vectors.sh` copies
them over — from the sibling checkout `../../Android/Launcher` by default, or from the path given as
its only argument — removes vectors the launcher no longer has and prints what changed.

The tests read the vectors from `fixtures/vault/`; `VAULT_VECTORS_DIR` reads them from another
directory. `VAULT_LAUNCHER_DIR` points at a launcher checkout; by default the tests look for one at
`../../Android/Launcher` from this repository's root, and a path with no launcher in it stands for a
clone on its own. While a launcher checkout with `docs/vault-format.md` is found, the parity test in
`VectorFileTests` fails on any vector file that is missing on one side or differs by a byte, and the
spec test — the format's version, limits and junk names against the Swift constants — runs; without
one the parity test checks the copy alone and the spec test is skipped. From `xcodebuild` an
environment variable reaches the tests only with the prefix `TEST_RUNNER_`, which it strips:

```bash
TEST_RUNNER_VAULT_LAUNCHER_DIR=/nonexistent xcodebuild -scheme Vault -configuration Debug -derivedDataPath build test
```

A change to the format lands as a pair of commits: the specification, the script and the vectors in
the launcher repository, and the codec with the synced vectors here.

---

## Debugging

**Logs.** The app logs under the subsystem `app.cue.vault`:

```bash
/usr/bin/log stream --level debug --predicate 'subsystem == "app.cue.vault"'
```

The full path matters in zsh, whose builtin `log` shadows the system tool, and debug events reach
only `log stream`, never `log show`. The category `vault` follows the engine, `screen` the screen
lock and sleep, `notifications` the notices.

**A slow lock.** At debug level the category `vault` gives the duration of every tool run and
identity check, so the step that waited shows. `diskutil mount` goes through DiskArbitration, which
first lets every app registered for it approve the mount: one that does not answer holds a lock's
read-only remount up for about ten seconds, after which DiskArbitration goes ahead without it. The
app's own unmount without force, `unmount(2)`, asks no app, and its eject comes only after that
unmount, so no unmount approval is asked either; a forced `diskutil unmount force` still goes
through DiskArbitration. That was measured on macOS 27.2 with an approval client of a probe's own,
matched to the probe's volume alone: a lock took about 1.1 s with a client that answered unmount
approvals only after 14 s, and 11.7 s with one that did so for mounts. Only when the kernel refuses
`unmount(2)` as busy — the log shows `unmount(2): … Resource busy` — does the app ask once through
`diskutil unmount`, the next `tool diskutil unmount` line, and then a slow approver holds the lock
up as it would Finder's eject. That happens once an app like Preview has opened a file on the
volume: `revisiond`, a root service that libproc does not show, keeps the versions database
`.DocumentRevisions-V100` open until DiskArbitration asks it to let go.

---

## Release

A build for anyone else is a disk image signed with the team's Developer ID, notarized by Apple and
stapled, outside the Mac App Store. Only the maintainer can make one: `tools/release.sh` does all of
it with the team's certificate and notary credentials.

### The version

`MARKETING_VERSION` is the version people see (`CFBundleShortVersionString`) and
`CURRENT_PROJECT_VERSION` the build number (`CFBundleVersion`); both are set alike in the Debug and
Release configurations of the app and the tests, and **About Cue Vault** shows them as `1.0.0 (1)`.
A new version raises `MARKETING_VERSION` by [Semantic Versioning](https://semver.org/) and the build
number by one. Every image handed out carries a build number of its own: the script refuses a
version and build whose image is still in `build/release/`. A run whose image goes to nobody is a
rehearsal, and deleting its folder lets the same version and build run again.

### One-time setup

1. **Developer ID Application certificate.** Xcode › Settings › Accounts › the team › **Manage
   Certificates…** › **+** › **Developer ID Application**. Only the team's Account Holder can create
   it. Created there, its private key stays in the login keychain, which the script needs to sign
   the disk image; a certificate Xcode manages in the cloud would sign the app but not the image. It
   is valid for five years. Export it with its key to a password-protected `.p12` kept off the Mac:
   a team gets only a few Developer ID certificates, and a revoked one can make Gatekeeper refuse
   what it signed. The certificate the other Cue: apps use serves this one too.
2. **Notary credentials.** An app-specific password from `account.apple.com` › Sign-In and Security
   › App-Specific Passwords, then once in Terminal
   `xcrun notarytool store-credentials cue-notary --apple-id <Apple ID> --team-id ZMAK33FWYB`,
   pasting the password when asked. The credentials go into the login keychain under the profile
   `cue-notary`, which the other Cue: apps share; the environment variable `NOTARY_PROFILE` names
   another.
3. **The Developer ID profile.** Nothing to do by hand: the first export with
   `-allowProvisioningUpdates` has Xcode create a Developer ID provisioning profile for
   `app.cue.vault`; the app's own keychain access group needs nothing more.

### A release run

In Terminal, outside any sandbox, from the repository root, with everything committed:

```bash
tools/release.sh
```

The script refuses a working tree with uncommitted changes, a missing Developer ID certificate of
the team, or notary credentials that do not work. It runs the tests, archives the Release
configuration and exports the archive with `tools/ExportOptions.plist` (`developer-id`, automatic
signing, team `ZMAK33FWYB`), which re-signs the app with the Developer ID certificate, a secure
timestamp and the Developer ID profile. It checks the export — a valid signature, the Developer ID
authority and team, the hardened runtime, the timestamp, the keychain access group
`ZMAK33FWYB.app.cue.vault`, no `get-task-allow`, the bundle identifier and the version from the
project — sends the app to the notary service and staples it. A disk image then holds the app, a
link to `/Applications`, `LICENSE` and `NOTICE`, and is signed, notarized and stapled in turn;
Gatekeeper's assessment of both closes the run. Each notarization announces itself and then waits
silently for Apple's verdict, which can take tens of minutes. Signing the image may ask once whether
`codesign` may use the Developer ID key; **Always Allow** lets later runs through.

Everything lands in `build/release/<version>-<build>/`: `Cue-Vault-<version>.dmg` with its
`.sha256`, the exported app and `Vault.xcarchive`, whose dSYM symbolicates a crash report from that
build. `build/` is not under version control, so the archive and the image are copied somewhere
lasting. The last lines give the version, the commit and the embedded profile's expiry; that commit
gets the tag `v<version>`.

A local Release build (`xcodebuild … -configuration Release build`) stays signed with the Apple
Development certificate and runs only on a Mac registered to the team; only the script's export is
for others.

### Before handing the image to anyone

- **Source.** The app is GPL-3.0-or-later, so whoever receives the image must be able to get the
  corresponding source (section 6): this repository at the tagged commit, or the source handed over
  with the image. The image carries `LICENSE` and `NOTICE`.
- **A first install.** On a Mac or a user account that never ran Cue Vault, open the image from a
  download (a browser or AirDrop, so that it is quarantined), drag Cue Vault to Applications and
  start it. Gatekeeper should ask only whether to open an app downloaded from the internet. Then set
  up a vault and check that unlocking it asks for Touch ID, which only the keychain access group
  gives.
- **The maintainer's own Mac.** The Developer ID build is signed by another certificate than the
  local Release build, so the vault's key stored by one is still readable by the other — both carry
  the same access group — but macOS may ask again for notifications.

### Updates

There is no updater: it would be a third-party framework or a network service. A new version is
downloaded and replaces the app in Applications. Its bundle identifier, team and access group stay
the same, so the vault's key in the keychain, the settings and the permissions carry over.

---

## Repository layout

| Path | Contents |
|---|---|
| `Vault/` | the app: the scenes and menus (`VaultApp`, `VaultCommands`), the main window, the Settings window, the sheets, the password window, the recovery sheet and the About window; the app delegate that takes files from Finder, keeps the app running only while there is a reason, serves the Dock menu and locks the vault before a quit; the controller, the engine and the file flows with their alerts; the session's image (`SessionDisk`) with its IORegistry reading; `Diskutil`, the only way to `diskutil`, `mdutil` and `qlmanage` and to the app's own `unmount(2)`, with the session key; the keychain item; the file access, conflict and emergency copies; the notifications; the screen observer; the single-instance check; the String Catalog with the Czech translation, `Localizable.xcstrings`; the icon and the entitlements of the Release build, `Vault.entitlements` |
| `VaultModel/` | the pure logic, compiled into the app and the tests: the vault container and its archive with its extraction, the lock decision and the mark the replacement checks the file by, the notices and the names of conflict and emergency copies (`VaultPolicy`), the folder a new vault defaults to in Google Drive (`VaultDriveFolder`), the check of the vault file at a start or an activation and its alerts (`VaultFileCheck`), the session image's sizing, plist reading, identity guard, folder rule, record, snapshot and one-pass fill, the disk's and the link's names, the holder of a busy volume and what a lock makes of an eject under its own unmount (`VaultSession`), the descriptor of the mount point everything written into or read from the volume goes through (`VaultDirectory`), the streams everything of the vault passes through (`VaultStream`), the wait for a disk tool, the app's lifetime and whether a quit is a logout's |
| `VaultTests/` | the Swift Testing bundle, the vector and parity tests included |
| `Support/Vault-Info.plist` | the app's extra Info.plist keys: the vault's document type `app.cue.vault.container` (`.cuevault`), which it exports and opens, and the opt-out of automatic termination |
| `tools/release.sh`, `tools/ExportOptions.plist` | the release script and its Developer ID export options |
| `tools/sync-vectors.sh` | copies the vault vectors from the launcher repository |
| `fixtures/vault/` | the vault format's test vectors, a copy of the launcher's canonical `vectors.json` and `*.cuevault` files; CC0-1.0, not GPL |
| `fixtures/session/` | what `diskutil` printed for a throwaway session image — the attach, the volume mounted writable and read-only, unmounted and gone — and what the IORegistry listed for it, paths replaced with placeholders; read by `VaultSessionTests`; this repository's own |
| `docs/security.md` | what the Mac stores, how the app is signed, how it keeps to its own disk and the risks that remain |
| `README.md` | the user documentation |
| `CONTRIBUTING.md` | this file |
| `SECURITY.md` | how to report a vulnerability, with pointers to the threat model |
| `PRIVACY.md` | the privacy policy |
| `LICENSE`, `NOTICE`, `LICENSES/` | the GPL text; the license notice with its section 7 terms and the CC0 dedication of the vectors; the CC0 text |
| `CLAUDE.md` | conventions for AI executors working in this repository |

---

## Commits and pull requests

- Commit messages follow [Conventional Commits](https://www.conventionalcommits.org/) and are in
  English: `feat: …`, `fix: …`, `docs: …`, `refactor: …`, `test: …`, `build: …`.
- Keep a pull request to one concern. Before opening it, run the tests and read the README, this
  file and `docs/security.md` against the change: a behaviour a user sees is not finished until the
  README describes it, a change to the build, the tests or the rules above not until this file does,
  and a change to what the Mac stores, signs or trusts not until `docs/security.md` does — and
  `PRIVACY.md` when a data flow changes. Prose in every `.md` file is hard-wrapped at 100
  characters; tables and fenced blocks stay on one line.
- A change to the vault format starts in the launcher repository, as described under
  [The vault format and the launcher](#the-vault-format-and-the-launcher).
- Contributions are accepted under the project's license, GPL-3.0-or-later. The vectors in
  `fixtures/vault/` are CC0-1.0 and change only in the launcher repository.

[vault-format]: https://github.com/jaroslav-sazma/cue-launcher/blob/main/docs/vault-format.md
[cuevault]: https://github.com/jaroslav-sazma/cue-launcher/blob/main/scripts/cuevault.py
