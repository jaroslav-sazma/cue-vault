# Security of Cue Vault

What Cue: Vault & View (for Google Drive) stores on the Mac, how it is signed, how it keeps the
vault and changes only its own disk, and the risks that remain. The vault's file format — the key
derivation, the key wrapping, the segment encryption and the archive profile — is specified in the
launcher repository's [`docs/vault-format.md`][vault-format]; this file does not repeat it. The
launcher's [`docs/security-audit.md`][audit] reviews the phone's side, which opens the same file
read-only.

## What the Mac stores

| What | Where | Protection | Removed |
|---|---|---|---|
| Vault key: the `key_id` and the content key (CEK) of the configured vault; Release builds only | data protection keychain: generic password of service `app.cue.vault`, account the vault ID in hex, label `Cue Vault`, access group `ZMAK33FWYB.app.cue.vault` | `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` with `.userPresence`: every read asks for Touch ID or the Mac's password; never synced or restored to another Mac | **Forget This Vault…** or opening another vault; replaced when the password changes or the master password is entered again |
| Vault settings: a bookmark to the vault file, its last known path, its vault ID, **Open in Finder After Unlocking**, **Lock Even When Files Are Open** | the app's defaults, `app.cue.vault`, keys `vaultBookmark`, `vaultPath`, `vaultID`, `vaultOpenInFinder`, `vaultForceAutoLock` | none needed: no secret | **Forget This Vault…**, all but the two switches |
| Session key: the passphrase of the session's disk image, 32 random bytes from `SecRandomCopyBytes` as 64 hex digits, one per unlock | the app's memory only; handed to `diskutil` once at the image's creation and once at each attach, through a pipe to its standard input | never written, never logged, never in a command line; overwritten (`memset_s`) when the session ends | at the lock, or with the app when it ends otherwise |
| The unlocked vault's content, with what Finder moved into the volume's own Trash, `.Trashes` | `~/Library/Application Support/Cue Vault/Session/session.asif`: an encrypted, dynamically sized ASIF disk image made for each unlock (`diskutil image create --encrypt`), whose one APFS volume **Vault** (**Trezor** when the app speaks Czech) is attached at `Session/Mount`, never under `/Volumes`, and listed by Finder like any disk while a session of this run has it writable, hidden from Finder (`nobrowse`) while read-only or taken over from an earlier run | macOS's disk image encryption under the session key, so the file on the startup disk is unreadable without the memory of the app that made it; the `Session` folder is the user's, 0700, without an ACL and excluded from Time Machine, checked before every create, attach and mount, its exclusion read from the folder's own attribute and set again before every create; `Session/Mount` is 0500 while nothing is mounted on it, so nothing lands in it on the startup disk; the volume has ownership off, so that folder is what keeps other accounts out; Spotlight kept out (see [The vault](#the-vault)) | ejected and deleted at the lock, which a quit, logout, restart or shutdown makes first; after a crash of the app, at its next start (saved or discarded at the user's choice); after a restart the app did not lock first, deleted unread at the next start; one that cannot be attached again, at the user's **Close Without Saving…**, or unread at the next start after a logout, restart or shutdown that found it so |
| Session record, `Session/session.json`, from the attach to the lock: the vault ID, the volume's UUID and device name, the mark of the vault file the unlock read (its length and 136-byte header, absent for a session taken over without a record), whether the whole vault is on the volume, whether a lock saved the content and the name of the home folder's link | beside the image | none needed: no key, no digest, nothing from inside the vault | with the image |
| Home folder link, `~/Vault` (`~/Trezor` when the app speaks Czech; `~/Vault 2` and on, as Finder numbers a copy, while an item of the user's bears the name), while the session's volume is mounted writable at `Session/Mount` and shown by Finder (not taken over): a symbolic link whose target is that path | the user's home folder; made only where nothing bears the name, which the session record holds, written before the link is made wherever a record exists already, and only a link to exactly that path counts as the app's own, so a file, folder or other link of any of these names is never touched | none needed: a path only, no secret; the volume behind it is reachable only through `Session`, as without the link | at every unmount and eject and after a failed mount; one a crash left, at the next start, by the name the record holds |
| Emergency copies (`<name> <UTC time>.cuevault`): what a lock could not write into the vault file, because it was gone or neither it nor a conflict copy could be written | `~/Library/Application Support/Cue Vault/Unsaved/`, made 0700 | the vault's own encryption, under the password in force when each was written | by the user only |
| Vault conflict copies (`<name>.conflict.cuevault`), written when the file changed after the unlock | beside the vault file, so synced with it | the vault's own encryption | by the user only |
| The vault's notices and the notice that a disk tool is not answering | Notification Center, as the app's own notifications | what macOS grants other apps over Notification Center; never a name from inside the vault | replaced by the next notice of the same kind; the waiting notice when the tool ends, at the quit and at the next start |

The app keeps no backups of the vault file: the only history of the vault is the version history of
wherever the user keeps the file, Google Drive's for a synced folder.

While the vault is unlocked its key, its header and the session key stay in memory; the app never
holds a whole container, archive or file of the vault. An unlock, a lock and a password change
stream them, so the app's memory holds one segment of the container (64 KiB and its tag) and one
read buffer at a time, besides the snapshot records, one per entry, that an unlock and a lock keep:
each a path, a size and a modification time. The last notice, with the name of the item it is about
where it has one, stays in memory for the window until the app quits.

Debug builds are the bundle `app.cue.vault.debug`: their defaults (`app.cue.vault.debug` in the
table's place) and notification permission are their own, while the files above are shared with
Release. A Debug build keeps no vault key: it asks for the master password at every unlock. A copy
of either that starts while another runs exits before it reads anything, so two copies never attach,
lock or take over the same session.

## Keychain and signing

The vault's key is the app's only keychain item, in the data protection keychain, which only Release
builds reach: it belongs to the access group `ZMAK33FWYB.app.cue.vault`, which only code signed by
the team with that group in its entitlements can read, and every read asks the user for Touch ID or
the Mac's password. The data protection keychain needs a restricted entitlement that an ad-hoc
signature cannot carry, so Debug builds, which stay ad hoc, store no key. The session key never goes
into the keychain.

The build for others is exported from a Release archive with the team's Developer ID certificate, a
secure timestamp and a Developer ID provisioning profile, then notarized and stapled, and so is the
disk image that carries it (`CONTRIBUTING.md`, "Release"). The owner's local Release builds are
signed with an Apple Development certificate and launch only on a Mac registered to the team. Both
carry three entitlements, all granted by their provisioning profile: `keychain-access-groups` with
the group `ZMAK33FWYB.app.cue.vault`, the only one the app claims itself
(`Vault/Vault.entitlements`), and the app's and the team's identifiers that signing with a profile
adds, `com.apple.application-identifier` (`ZMAK33FWYB.app.cue.vault`) and
`com.apple.developer.team-identifier` (`ZMAK33FWYB`). They run under the hardened runtime
(`--options=runtime`) and without `get-task-allow`: macOS refuses injected libraries
(`DYLD_INSERT_LIBRARIES` and libraries signed by neither Apple nor the team) and gives no other
process of the user the app's task port, so its memory — the keys among it — cannot be read or
patched from outside without root. Debug builds are signed ad hoc and run without the hardened
runtime: Xcode moves a Debug build's code into a separate ad-hoc signed library, which the runtime's
library validation refuses to load, and Xcode adds `get-task-allow` for the debugger.

The app is not App Sandboxed, and cannot be: it runs `diskutil`, `mdutil` and `qlmanage` on the
user's behalf, which a sandboxed app may not. It makes no network connection of its own; Google
Drive for desktop, a separate app, syncs the vault file.

## The app's lifetime

The app runs only while the vault gives it a reason. With no window shown, it quits unless the vault
is unlocked, an operation or a password prompt runs, or a flow the user started is still going; a
lock that ends while no window is open quits it, and a notice the window has not shown brings the
window back. A hidden app counts as showing a window only if one was on screen when it was hidden.
The decision is taken whenever a window closes, the app is hidden or shown again, or the vault's
state changes, never on a timer, and the app opts out of automatic termination. So while the vault
is locked or not set up, nothing of the app stays in memory once its windows are closed, and while
it is unlocked, the app stays to lock it at the screen lock, sleep, a switch to another user or a
logout. The password prompt is a window of its own that opens and brings the app forward even while
no other window is open, so a lock that needs the master password never waits unseen.

## The vault

The vault is one encrypted file in a folder the user picks, usually one that Google Drive for
desktop syncs. The app reads and writes it only on the Mac's disk and never connects anywhere for
it. Until the user sets up a vault, nothing of it runs: no file, bookmark or keychain item is read
and no observer is registered.

- **Unlocking.** The app reads the file through a coordinated read, which has Google Drive download
  it first, and checks its header against the stored vault ID. Release builds read the key from the
  keychain, which asks for Touch ID or the Mac's password, and use it only once it opens the file's
  first segment; when the item is missing, cannot be read, opens nothing or holds another `key_id` —
  the password was changed on another device — the app asks for the master password and stores the
  key it unwraps. The file stays open from the coordinated read on, so a replacement under its name
  meanwhile leaves the app on the file it opened. Before anything is made, the app checks the free
  space (see **Room** below) and clears what an earlier session left (see **Surviving the app**). It
  then creates the session's image with a new session key, attaches it, writes the session record
  and streams the file onto the volume in one pass: every segment is authenticated before anything
  from it is written out, the archive is checked against the format's profile as it is read, and no
  link, absolute path or `..` reaches the volume. A segment that fails, a truncated file or an
  archive that breaks the profile stops the unlock part way; the image is then ejected and deleted
  with whatever had been written, so a damaged file leaves nothing behind, and what was written was
  never outside the encrypted image. Running out of room on the volume (`ENOSPC`) says that the Mac
  lacks the space. Only once the whole vault is on the volume does the record say so, with the
  file's mark, which tells a later start that the session holds something worth saving; an unlock
  that cannot write that record fails and removes its image.
- **The session's disk.** The image is created only where nothing is, in the private `Session`
  folder, by `diskutil image create --encrypt blank --format ASIF` with the one APFS volume
  **Vault**, or **Trezor** when the app speaks Czech (`VaultDiskName`), and the session key on
  standard input (`--stdinpassphrase`), which writes a new file and touches no existing disk. It is
  attached with `diskutil image attach --mountPoint` and the key again, which mounts its one volume
  at the private mount point; no step mounts it under `/Volumes`. While a session of this run has it
  writable, the volume is not hidden (`nobrowse`): Finder lists it under Locations with an eject
  button, and other software sees its name and size as it sees any disk's, while its files stay
  behind the private folder. The app never opens a Finder window whose target is the volume's root,
  which Finder shows bare, without toolbar and sidebar, whether it is asked for the mount point, a
  link to it or an item on it: **Show in Finder** and the window after an unlock reveal the home
  folder's link instead (`activateFileViewerSelecting`), which a double-click opens in that ordinary
  window, or, when no link could be made, open the home folder, whose sidebar lists the disk. The
  link is made only while the volume is mounted writable at the mount point and Finder shows it, and
  every link of the app's, a link to exactly the mount point under the disk's name in either
  language or a numbered one, goes whenever nothing is mounted there, and beside the one in use, so
  a link a crash left behind does not stay. Every read-only mount — a lock's, and the one a lock
  that saved but could not eject leaves — is `nobrowse`, and so is the writable mount of a session
  taken over from an earlier run (see **Surviving the app**): Finder neither lists it nor offers to
  eject it, and the app makes no link to it and offers no **Show in Finder**. An image attached
  again after it was ejected is attached with `--noMount` and then mounted read-only at the mount
  point (`diskutil mount readOnly`), checked like every mount, so its device stays writable for a
  mount after a lock that could not save, and nothing writes to it before the lock reads it. The app
  reads back from the attach's plist the image's devices and its one APFS volume — of the name the
  unlock gave it when it is new, of any name when attached again, as Finder may have renamed it
  since — asks `diskutil info` for that volume's UUID, requires the devices to be the ones the
  IORegistry lists under the session file's image, an image attached again to bring back the
  recorded UUID before anything is mounted, and the volume to be mounted at the mount point as
  asked, writable or read-only. Before every create, attach and mount the app checks with `lstat`
  that the `Session` folder is a folder, not a link, the user's, mode 0700 and without an ACL — it
  creates it so when it is missing — and that `Mount` inside it is a folder; it changes nothing
  otherwise. `Mount` is kept at mode 0500 while nothing is mounted on it, so that nothing can be put
  into it on the startup disk beneath, where the mounted volume would hide it: right before an
  attach or a mount the app opens it to 0700, through a descriptor and only if nothing is mounted
  there (its device is the `Session` folder's) and it is empty but for a `.DS_Store`, which Finder
  leaves after showing it and the app removes through that descriptor. It closes it again after
  every unmount and eject, after an attach or a mount that failed — also when the attach itself went
  through and a check after it did not — whenever a check of the session leaves nothing mounted on
  it, after every lock that leaves nothing mounted on it — also one an unmount the app did not make
  set off, which then failed before it mounted anything, was refused or was cancelled at its
  password prompt — and at every start, so that a crash between opening and mounting is corrected. A
  mount point that holds anything else is closed again and refuses the attach or mount; **Show
  Folder**, offered then, opens it to 0700, again only while nothing is mounted on it, so the user
  can move out what is there, and the next attempt closes it. Nothing is written into the mount
  point by its path: the app opens the mount point (`O_DIRECTORY`, `O_NOFOLLOW`) and keeps the
  descriptor only once `fstatfs`, the volume UUID (`fgetattrlist`) and the descriptor's own path
  show it to be the root of the session's volume mounted there; the marker `.metadata_never_index`
  and every extracted folder and file are then made relative to it (`openat`, `mkdirat`,
  `O_NOFOLLOW`, a file only with `O_EXCL`). Should the volume be unmounted meanwhile, a write
  through it fails instead of landing in the empty folder beneath. `mdutil -i off` takes a path, so
  the mount is checked the same way right before it. Nothing is extracted when the marker cannot be
  made, when a run of `mdutil` was stopped, when `mdutil -s` could not be run or ended with a
  failure, or when it still reports indexing on: the image is deleted and the user is told why.
- **Only its own disk.** Every change to a disk — `diskutil mount`, `unmount` and `eject`, forced or
  not, and the app's own unmount without force, at an unlock, a lock, a discard or the cleanup of a
  failed unlock — runs only once a check made immediately before it finds the disk to be the
  session's own. The app reads the IORegistry's `AppleDiskImageDevice` entries (IOKit) and takes the
  session's image to be the one whose `DiskImageURL`, resolved with `realpath`, is the session file:
  listed exactly once, its `owner-uid` the user's, and the BSD names below it its devices. Every
  command addresses the volume by the UUID recorded at the attach, never by a disk's number
  (`diskN`), which macOS gives to the next disk once one is detached, and runs only after a fresh
  `diskutil info -plist <UUID>` describes that UUID as an APFS volume on a disk image whose device
  is one of the session image's devices; a mount also needs the volume unmounted and the mount point
  ready, empty and with nothing mounted on it. An unmount without force goes to the kernel itself
  first, `unmount(2)` with `MNT_NOFOLLOW`, rather than through `diskutil`, so DiskArbitration asks
  no other app to approve it, and an eject without force comes only after such an unmount: besides
  the same check, the path the call addresses has to be the place `diskutil` gives as the volume's
  mount point, the two compared after `realpath`, and a descriptor opened there has to show, by
  `fstatfs`, the volume UUID and the descriptor's own path, the root of the session's volume mounted
  exactly there; the descriptor is closed before the call, as it would hold the volume itself, and
  the call addresses that path. macOS gives a user no unmount by file system ID — there is no
  `MNT_BYFSID`, the `VFS_CTL_UMOUNT` sysctl needs root, and `funmount(2)` is refused while its own
  descriptor holds the root — so the path is the tightest address there is (see **The unmount by
  path** under [Residual risks](#residual-risks)). DiskArbitration learns of such an unmount only a
  moment after it, and until then `diskutil` still gives the mount point, which the check of a mount
  or an eject would refuse; after the call the app asks `diskutil` again, every 100 ms for at most 2
  s, until it describes the volume unmounted. One the kernel refuses as busy (`EBUSY`) is asked for
  once more through `diskutil unmount` without force, which asks the way Finder's eject does, after
  a check of its own as for any `diskutil` command: a root service such as `revisiond`, which keeps
  the versions database `.DocumentRevisions-V100` open once an app like Preview opened a file on
  the volume, lets go only when DiskArbitration asks, and libproc cannot see a root process's
  descriptors. Its outcome is read from the volume's state afterwards; a volume still mounted then
  names the first program of the user's that libproc (`proc_listpidspath`) finds holding something
  on it, other than the app, and no message of `diskutil` is read. The image is created only while
  nothing is at its path and the folder is private, and attached only while the IORegistry lists no
  image of that file and the file is a regular file of the user's with no other link. The app
  formats no device: the one file system it makes is the one `diskutil image create` puts into the
  new image file. The tools run without a shell, from absolute paths, with an environment of their
  own (`PATH` and `LC_ALL=C` only). In the code a disk-changing command exists only as a value the
  check makes (`VaultSessionGuard`: a `VerifiedDiskCommand`, or a `VerifiedUnmount` for
  `unmount(2)`), and only the file that runs the tools (`Vault/Diskutil.swift`) can run one;
  `diskutil info` for a UUID or a device name is the only command that reaches the tool without it.
  A check that fails, or cannot read its facts, runs nothing: an unlock fails and says why, and a
  lock keeps the vault unlocked and says whether it saved first (**Vault saved, disk left**, or
  **Vault not saved**).
- **Room.** The image is sparse: its virtual size, twice the vault file's length or the length and 8
  GiB, whichever is larger, rounded up to whole GiB, costs nothing until it is written, but it is
  never made larger than the startup disk's free space less 20 GiB, as measured at the unlock. An
  unlock whose image would not hold the archive and 512 MiB more within that limit is refused before
  anything is made. A lock whose content changed needs the new file's length and 256 MiB more free
  where the file is staged, the system's replacement directory for the vault file's volume, and is
  refused with the vault unlocked otherwise. The app sets no size limit of its own on the content.
- **While unlocked**, and from the start of an unlock, the app watches the screen lock, sleep, a
  switch to another user (`NSWorkspace.sessionDidResignActiveNotification`), a logout, restart or
  shutdown (`NSWorkspace.willPowerOffNotification`) and unmounts
  (`NSWorkspace.didUnmountNotification`), so that what happens during an unlock locks the vault
  right after it. An unmount or eject of the session's volume that the app did not make itself —
  Finder's Eject, Disk Utility, a tool that forces it while files are open — locks the vault: after
  any unmount the app checks, through the mount point's descriptor, whether the session's volume is
  still mounted there, and when the last operation on the disk had left it mounted there and it no
  longer is — or a lock had found it mounted elsewhere and could not unmount it there, and
  `diskutil info` now finds it unmounted or detached — it runs an ordinary lock (see **Locking**).
  That lock mounts the volume read-only at the private mount point while its image is still
  attached, attaches an image that was ejected again with the session key, without a mount, finds
  its one APFS volume whatever its name and mounts it read-only there only if it brings back the
  recorded volume UUID, and then saves and ejects as any lock; the ejected image of a session a lock
  had saved is deleted, as nothing is lost. An eject unmounts the volume before it detaches the
  image, so a lock may come in between — the one the eject set off, or any lock it cuts short, as
  while that lock saves — and find the volume gone from the mount point or the image detached; the
  lock then starts over, at most twice, as the detach may come only after its first new start, and
  posts nothing of the failure the eject caused. An eject that comes during the lock's own unmount
  makes that unmount fail, or its descriptor find the volume gone from the mount point; the lock
  then reads the volume's state again and goes on to its read-only mount when the volume is
  unmounted by then, or starts over when its image is detached, as above. An eject that finishes a
  saved lock's own eject counts as done. The app's own unmounts are over before it looks, the volume
  mounted again or left unmounted by a failure that posted its notice, which no unmount after it
  turns into a lock. A volume mounted anywhere else is unmounted without force and mounted back at
  the mount point by a lock, and one that is busy there makes the lock answer as for an open file,
  with **Lock Anyway** where the user asked for the lock. An attach that fails, or a check after it,
  keeps the session and its key in memory and the image file as it is: the vault stays unlocked, the
  notice **Vault still unlocked** says that its disk is not available right now, with what the
  attach answered as its detail, and the next lock or unlock tries again. Should the image never
  come back, the user's **Close Without Saving…** — in the window, in the alert of a lock the user
  asked for and, as **Quit Without Saving**, of a quit — ends the session after a confirmation: it
  tries the attach once more and, only while that still fails and the IORegistry lists no image of
  the file, deletes the image file and the record and drops the key, so the changes since the unlock
  are lost and the vault file stays as it was; an image that came back is kept and mounted again. A
  logout, restart or shutdown cannot wait for such a disk and asks nothing: its quit drops the key
  and goes ahead, and the next start deletes the image unread and posts **Last session's changes
  lost**. Only that, the user's choice, an image that is gone, or one of a session taken over from
  an earlier run, whose key is gone, loses the changes not yet saved; the app then deletes what is
  left and says so. **Show in Finder**, in the window and the menus, and the Finder window after an
  unlock, are offered only while the volume is mounted writable at the mount point and Finder shows
  it: never for a session taken over from an earlier run, whose **Show in Finder** is left out, nor
  while read-only.
- **Locking** — from the window, the File or Dock menu, the screen lock, a switch to another user,
  sleep, quitting or a logout — first brings the volume back as above and has the key: in memory
  since the unlock or, for a session taken over from an earlier run, from the keychain or the master
  password. It then unmounts the volume without force, through `unmount(2)` as above, or, when the
  kernel finds it busy, through `diskutil unmount`, and mounts it again read-only and `nobrowse` at
  the same mount point, unless it is mounted read-only there already, as an image attached again is,
  so nothing changes between reading the content and ejecting the disk. A refused unmount, as when a
  file on the volume is held open, writes nothing and keeps the vault unlocked and writable: a lock
  the user asked for shows an alert naming the program libproc found holding the volume, and offers
  **Lock Anyway**; an automatic lock posts a notice instead, unless the user turned on **Lock Even
  When Files Are Open**, which makes it lock anyway. The lock reads the volume through the mount
  point's descriptor — the folders with `fdopendir` and `fstatat`, the files with `openat`,
  following no link — and compares a snapshot of it with the unlock's: every file's path in NFC,
  size and modification time to the nanosecond, and every folder's path; folder times and the junk
  the archive leaves out do not count. Unchanged content is not written, and nothing is staged for
  it. Changed content is checked against the archive's profile from its paths and sizes alone, then
  streamed once through the archive into the seal, with the same key under a new `nonce_prefix`,
  straight into a staged file, which is flushed to the disk through the drive's own cache
  (`F_FULLFSYNC`; `fsync` answers for it where it fails otherwise than with a write error, as on a
  file system without it) and checked to have the sealed header and the length the archive gives;
  the mount is checked again after the pass, so the empty folder beneath is never taken for the
  vault's content. If the file is still the one the vault was unlocked from by its mark, the staged
  file replaces it under a coordinated write (`NSFileCoordinator`, `replaceItemAt`). Under that
  write the app first opens the file there again and compares its length and 136-byte header, whose
  `nonce_prefix` every write draws anew, with the mark; it reads them with the materialization of
  dataless files turned off, so that no placeholder is downloaded inside the coordination, and a
  file that differs, is gone or cannot be read so is not replaced. Whenever the file is not the one
  unlocked, found so at the decision or under the write, the new content goes beside it as a
  conflict copy. If the file is gone — neither its bookmark nor its path leads to it, or they lead
  into the `Session` folder — or the replacement or the conflict copy cannot be written, the staged
  file goes into the `Unsaved` folder; should a failed replacement have taken the staged file with
  it, the vault stays unlocked. Wherever the staged file ends up, it is flushed the same way once
  more there, so that the drive holds it under its name before the image goes; a flush that fails
  there is only logged, the file being in place by then. A file that is there but cannot be read
  keeps the vault unlocked. Whenever the content could not be saved, the volume is mounted writable
  again and the vault stays unlocked. The record says unsaved again before the volume is ever
  mounted writable — after a save that failed, or when someone else made it writable — and a record
  that cannot be written keeps it from being mounted so, so that a crash never leaves a writable
  volume behind a record that a start would remove without asking. What Finder moved into the
  volume's Trash folder, `.Trashes`, is left out of the snapshot and the archive like the volume's
  other system folders, so an item moved there has left the content and counts as a change; it is
  never read, copied or compared, and goes with the image. Once saved, the record says so, with the
  new file's mark, and the volume is unmounted without force as above and its image then ejected
  with `diskutil eject`, by force only after that was refused, as the content is saved and the
  volume read-only by then; the eject counts only once the IORegistry no longer lists the image, and
  a refused one leaves the volume read-only and the vault unlocked on saved content, with the record
  saying it is saved: the next lock finds the volume read-only at the mount point, writes nothing
  and only ejects it, and a start after a crash removes it without asking. Then the image file and
  the record are deleted — the image only while it is detached and still a regular file of the
  user's with one link — the session key leaves memory and `qlmanage -r cache` clears Quick Look's
  previews. The archive leaves out `.DS_Store` and AppleDouble `._*` files anywhere and the volume's
  system folders at its top, and keeps names, contents and modification times, never permissions,
  Finder tags or extended attributes; a `._*` item that is no AppleDouble file is not saved at all,
  and keeps the vault unlocked, so it is never lost.
- **Lock Anyway.** Only the user's choice — **Lock Anyway** after a refused unmount, **Lock Anyway
  and Quit** at a quit, or **Lock Even When Files Are Open** for the locks of the screen lock, sleep
  and a switch to another user — and a logout, restart or shutdown — known by the quit Apple event's
  reason, or by `NSWorkspace.willPowerOffNotification` when the event carries none; a quit with no
  Apple event, the app's own Quit, is never one — unmount the volume by force
  (`diskutil unmount force`), which closes the files apps hold open on it; the lock then goes on as
  above. Content that cannot be saved anywhere — an item the archive cannot hold, no key, no room —
  still keeps the vault unlocked, and a quit or a logout is cancelled; only an image that cannot be
  attached again lets a quit the user confirmed, or a logout, go ahead without saving, as above.
  While the vault is open the app also turns sudden termination off, so a logout's quit reaches it.
- **Surviving the app.** The image outlives the app only when the app crashes or is killed: it then
  stays attached and mounted at the private mount point until the next start or a restart. A start
  with a vault set up looks for what an earlier session left. An attached image of the session file
  whose record says the unlock finished is taken over as unlocked (`status.recovered`) and mounted
  again at the mount point, writable — also when a crash in the middle of a lock left it read-only —
  and `nobrowse`, through the checked unmount and mount where it is not so already: with no session
  key, its image could not be attached again after an eject, so it stays out of Finder's sidebar and
  desktop until it is saved or discarded, and gets no home folder link and no **Show in Finder**
  even while a refused unmount left it browsable. The user saves it with an ordinary lock, which
  asks for the key, as the record holds none, and writes the content even if it did not change, as
  no snapshot survived; or discards it — offered unless its record says a lock saved it — which
  ejects the image, by force if need be, and deletes it, or only deletes its files when it is no
  longer attached; one that cannot be removed stays unlocked with a notice. An attached image whose
  record is missing or cannot be read is taken over the same way, its volume found as the one APFS
  volume on the image's devices, but without the vault file's mark, so saving it writes a conflict
  copy rather than over the file. An attached image whose record says a lock saved it is removed
  without asking while its volume is read-only or unmounted, or taken over read-only to be locked
  when it cannot be; one that something mounted writable since may hold changes made after the save,
  so it is taken over like an unsaved one, its record saying so first. An attached image whose
  unlock never finished holds nothing to save and is removed. An image file that is no longer
  attached, as after a restart, can never be attached again, its key gone with the app's memory: it
  is deleted unread, and when its record says it held content no lock saved, the notice **Last
  session's changes lost** says so. An image the IORegistry lists more than once, or as attached by
  another user, or a list that cannot be read, is left alone with a notice, and an unlock refuses to
  make another while it is there.
- **Changing the password** needs the current one and writes the file under a new key, decrypting
  the current file segment by segment straight into the new seal in a staged file, which replaces it
  under the same coordinated write, after the same check of the file there, so the old password
  opens only older copies — Google Drive's version history, conflict and emergency copies written
  before — never the new one; a file changed meanwhile is left as it is, and the change fails and
  says so. While the vault is unlocked, the change goes ahead only while the volume's snapshot is
  the unlock's and the file is the one unlocked, and the session then seals under the new key.
- **Notices.** The vault's notifications stay in Notification Center and may show on the lock
  screen, so none names a file from inside the vault: an unsupported item, a name the archive cannot
  hold or a file that could not be read is described in general. The item itself appears only with
  the last notice in the main window, held in memory until the app quits.
- **Opening a file from Finder.** For a `.cuevault` handed over by Finder, or picked with **Open
  Vault…**, the app reads only the header's first 136 bytes until the user confirms what to do: the
  configured vault unlocks, a copy of it or another vault is offered with a question first. A file
  inside the `Session` folder is never adopted, created or relocated to as the vault itself, and one
  the bookmark follows there counts as missing.
- **The file gone behind the app.** At every start with a vault set up and whenever the app becomes
  active (`NSApplication.didBecomeActiveNotification`, observed only while a vault is set up), the
  app resolves the bookmark and the path as an unlock does — on a copy of the settings and off the
  queue of the vault's operations, so that a File Provider slow to answer holds up no lock — and
  looks only at what is there, reading nothing of the file, so nothing is downloaded. A file that is
  gone or in the Trash shows **Vault file not found** and, once per detection and only while the
  vault is locked, an alert that offers **Locate Vault…**, **Remove from Cue Vault…** — **Forget
  This Vault…** after a confirmation — and **Not Now**, and names Google Drive's version history
  only for a file kept in a Google Drive folder; it waits until no other flow of the app shows an
  alert, such as the offer of a session from an earlier run. When the file's place is missing, empty
  or unreadable itself — the account's folder under `~/Library/CloudStorage`, as while Google Drive
  for desktop is signed out, or a volume under `/Volumes` — the app lists that folder's names, says
  that the place is not available and offers no removal.
- **Deleted when.** The lock deletes the image, the record, the session key and the home folder's
  link, with any other link of the app's a crash left, and so does **Close Without Saving…** for an
  image that cannot be attached again; the empty `Session` folder and its `Mount` folder, closed
  (0500), stay. **Forget This Vault…** deletes the keychain item and the vault's settings, never the
  file, its conflict copies or the emergency copies. Opening another vault deletes the previous
  one's keychain item.

## Residual risks

- **Code running as the same user, in Debug builds.** Without the hardened runtime and with
  `get-task-allow`, it can attach a debugger with the developer tools' consent or launch the app
  with an injected library, and read the vault's key, the session key and the content from memory
  while the vault is unlocked. Debug builds are for development.
- **Code running as the same user, in Release builds.** It cannot read the app's memory, and the
  keychain asks the user before it hands out the key. It can read and write the user's files: the
  defaults — among them the bookmark to the vault file, so it can point the app at another file,
  which then has to open with the vault's own key or master password — and, while the vault is
  unlocked, the **Vault** disk itself.
- **The unlocked vault.** While it is unlocked, the **Vault** disk is open to every process of the
  user, like any disk: malware running as the user reads it, and an app the user opens a file in may
  keep its own copy — a cache, an autosave, a recent-items entry. Quick Look's cache is cleared at
  every lock, but previews made in between and the lists of recent items live outside the disk.
- **Tools that follow links from the home folder.** While the vault is unlocked, the home folder's
  link leads a backup or sync tool that follows symbolic links to the open files; the Time Machine
  exclusion on the `Session` folder does not cover what such a tool copies through the link. Time
  Machine and Spotlight do not follow links.
- **Plaintext in memory.** The image is encrypted on the startup disk, but what is read from the
  volume or written to it passes through macOS's file cache in memory unencrypted, as with any
  encrypted disk, and may stay there for a while after the lock. Under memory pressure macOS may
  write pages of memory to its swap, which macOS encrypts.
- **A crashed app leaves the session open.** After a crash or a kill, the image stays attached and
  its volume readable at the private mount point by the user's processes, and by root, until the
  next start of the app saves or discards it, or a restart detaches it.
- **An eject the app did not make.** The lock it sets off saves what is on the volume, but a session
  taken over from an earlier run has no session key, so once its image is ejected it cannot be
  attached again and its unsaved changes are lost, as the notice says. Its volume is mounted
  `nobrowse`, so Finder offers no eject for it, but Disk Utility, `diskutil` or another app still
  can. An eject from Finder unmounts the volume before it detaches the image; should the lock's
  read-only mount come in between, the eject may fail in Finder while the vault still locks.
- **Other accounts and root.** Other accounts on the Mac cannot reach the volume through its mount
  point, whose folder is the user's and 0700, nor read the image file in that folder; they can see
  that a disk named Vault, or Trezor, is mounted there and how large it is. The volume itself has
  ownership off, so root — and so any administrator who uses `sudo` — reads and writes all of it
  while it is unlocked.
- **Unsaved edits in document apps.** An app that read a file from the disk and closed it does not
  hold the disk, so a lock, an automatic one included, goes ahead under it: edits not yet saved in
  that app never reach the vault, and saving them later fails or lands elsewhere.
- **Lock Anyway**, and an automatic lock while **Lock Even When Files Are Open** is on, take the
  volume from the apps that hold files on it: what they had not saved is lost, and so is anything
  they write afterwards.
- **Change detection by metadata.** A lock writes only when a file's path, size or modification
  time, to the nanosecond, changed, or a file or folder came or went. macOS sets the modification
  time at every write, so only a program that sets it back on purpose, with the size unchanged,
  could keep an edit from being saved.
- **No backups.** The app keeps no copies of its own: the history of the vault is Google Drive's
  version history, which keeps earlier versions for 30 days or 100 versions unless one is kept
  forever, and a vault outside a synced folder has none. A lock writes over the file whenever its
  content changed, deletions included.
- **The Mac's password opens the vault on this Mac.** `.userPresence` accepts it in place of Touch
  ID, so whoever knows it unlocks the vault here without the master password.
- **The master password alone guards the file.** A copy taken from Google Drive can be attacked
  offline; PBKDF2 with 600 000 iterations slows that down, and only a long passphrase stops it. A
  forgotten master password loses the vault: nothing else opens it.
- **Spotlight.** `mdutil -i off` may need rights the app lacks; then the marker file alone keeps
  Spotlight out, and where macOS still reports indexing on, the vault is not unlocked. `mdutil -s`
  ends with status 0 for its own errors as well — measured on macOS 27.2, "Error: unknown indexing
  state." for a path that is no volume — so only a run that was stopped, could not be started or
  ended with another status leaves the state unchecked and the vault locked; an answer that does not
  say indexing is on counts as off, and what keeps Spotlight out then is the marker, without which
  nothing is extracted. `mdutil -i off` takes a path: should the volume be unmounted between the
  check right before it and the tool, it would address the folder beneath on the startup disk, whose
  indexing a user without root rights cannot turn off. What keeps Spotlight off which mount: the
  writable mount of a session of this run carries the marker `.metadata_never_index`, made before
  anything is extracted, and is checked with `mdutil -s`; the read-only mounts, a lock's and that of
  an image attached again, are read-only, so no index store can be written onto them, `nobrowse` and
  carry the marker the unlock made; the writable mount of a session taken over from an earlier run
  is `nobrowse` and carries the marker too. Measured on macOS 27.2, `mdutil -s` reports "Indexing
  disabled." for the writable mount and "Indexing and searching disabled." for the `nobrowse` ones,
  the read-only and the taken-over writable alike, and no `.Spotlight-V100` appears on any of them;
  a fresh volume without the marker at the same mount point reported "Indexing disabled." as well,
  writable or read-only, hidden or not, so the marker and `nobrowse` do not depend on each other.
- **What the check knows the disk by.** The check knows the session's image by the file it is
  attached from and the user who attached it, and the volume by its UUID, which `diskutil` resolves
  when the command runs. No single fact proves the disk: a crafted image can carry any volume UUID,
  the recorded one included, so the check relies on the three together — the image's `DiskImageURL`
  is the session file in the private folder, its `owner-uid` is the user, and the volume on its
  devices has the UUID recorded at the attach. Another image attached by the same user from the
  session file's path, with a volume of the recorded UUID, would pass; only the same user or root
  can put one there, in a folder only they can open, and both can change the user's disks without
  the app.
- **The unmount by path.** The app's own `unmount(2)` addresses the path a descriptor proved, right
  before, to be the root of the session's volume, and the descriptor is closed for the call: in the
  moment between, a process of the same user or root could unmount the volume and mount another file
  system of the user's at that path, which the call would then unmount, without force. Only the
  user's own mounts are at stake, as a user may unmount no one else's, and both can change the
  user's disks without the app. The call is a system call, not a tool: no notice reports it should
  it hang, and **Stop Waiting** cannot end it; it writes out first what the volume still holds in
  memory.
- **Deleted images in local snapshots.** The lock deletes the session's image, but an APFS local
  snapshot of the startup disk taken while it existed — Time Machine makes them hourly where it is
  on, even for folders it excludes from backups, and other tools may make them — can keep its blocks
  until the snapshot is thinned or deleted. What such a snapshot keeps is the encrypted image, whose
  key never left the memory of the app that made it.
- **A power cut right after a lock.** The new vault file is flushed through the drive's cache before
  it replaces the old one and once more where it ends up, and only then is the session's image
  ejected and deleted. `F_FULLFSYNC`, which asks that of the drive, exists on APFS, HFS+, FAT and
  UDF; on any other file system, a network volume among them, and wherever it fails otherwise than
  with an input/output error or for lack of space, `fsync` answers for it, which leaves what the
  drive still holds in its cache to the drive, and a file system that takes `F_FULLFSYNC` without
  passing it on to the drive is not told apart from one that does. A power cut in the seconds after
  a lock may then lose the new file there, with the image already gone.
- **A startup disk that fills up during a session.** The image is sparse and grows on the startup
  disk as the vault's disk fills; should the startup disk run out of space meanwhile, writes inside
  the image fail with input/output errors in the apps writing them. The app caps the image's size at
  the free space it measured at the unlock less 20 GiB, so the vault's disk alone never fills the
  startup disk, refuses an unlock that would not fit, and checks the space a lock's staged file
  needs before it writes one; other files written meanwhile can still fill the startup disk, and the
  app does not watch the free space in between.
- **A hung disk tool.** No tool is timed out: a `diskutil`, `mdutil` or `qlmanage` that never
  returns holds up every later vault operation, a quit's lock included. After 30 seconds a
  notification names the tool and the step, never anything from inside the vault, and offers **Stop
  Waiting**: it sends `SIGTERM` to that tool and, pressed again once the notification is back while
  the tool has not ended, `SIGKILL`. The signal goes only to the process the runner spawned, and
  only until it has exited, while `waitpid` has not reaped it, so a process number macOS gave to
  another process is never hit. A stopped tool counts as failed, and every caller fails closed: a
  stopped read of a disk's facts runs no change, a stopped unmount or eject leaves the vault
  unlocked with its content on its volume, a stopped Spotlight check or setup step ends the unlock
  and removes its image through the checked path. `diskutil` hands its work to macOS, which may
  still carry it out after the tool has ended, so the outcome is read from the disk's state again;
  an image a stopped attach left attached without a finished unlock is removed by the next start or
  unlock. Without notifications allowed nothing reports the wait; the vault then waits until the
  tool returns or is killed by other means, and a restart while a lock waits loses what was not yet
  saved. The app's own unmount is no tool: should it hang, as on a file system that stops answering,
  no notification reports it and **Stop Waiting** cannot end it.
- **The last notice ends with the app.** A notice whose item the notification cannot name is shown
  in the window until the app quits; the app does not quit before the window has shown it, but once
  it has and the window is closed, only Notification Center keeps the notice, without the item.
- **Signing.** The distributed build is notarized, so Gatekeeper opens it after the usual question
  for an app from the internet. Its Developer ID certificate lasts five years, and the secure
  timestamp keeps a build signed while the certificate was valid running after it expires, unless
  Apple revokes it. The owner's local Release build runs only on Macs registered to the team; its
  certificate and profile last a year and are renewed only with an active membership, and once the
  profile expires it does not launch until it is rebuilt.

[audit]: https://github.com/jaroslav-sazma/cue-launcher/blob/main/docs/security-audit.md
[vault-format]: https://github.com/jaroslav-sazma/cue-launcher/blob/main/docs/vault-format.md
